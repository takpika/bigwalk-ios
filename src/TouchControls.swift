// Touch controls for playing on a phone/tablet, drawn in the game's style (SwiftUI).
//
// Input reaches the game as a real controller: a GCVirtualController in hidden mode (iOS 17+, the system
// draws nothing and we feed it with setValue/setPosition), so Rewired sees a normal gamepad. Actions the
// game binds to L3 / R3 / Menu (sprint / sit / start), which Apple's virtual controller can't carry, and
// text chat (keyboard only) are sent as the keys from the game's keyboard map. Looking around = dragging
// on the right side, delivered like mouse movement (mouse-look binding). Menu / chat / mute use glyphs
// from the game's own icon font (HouseHouseIcons, extracted from its data by tools/extract_icon_font.py;
// SF Symbols when it isn't bundled); the mute glyph follows the voice-chat state.
//
// Shown only while the player is on touch, has no physical controller, and the game has the cursor
// locked (gameplay, not menus).   BW_TOUCH_CONTROLS=always | off overrides.
import CoreText
import GameController
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// ------------------------------------------------------------------ the game's palette
extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: opacity)
    }
    static let ink = Color(hex: 0x1C2347)      // outline / glyphs (dark navy)
    static let paper = Color(hex: 0xF7F4EC)    // off-white
    static let gameYellow = Color(hex: 0xEEC548)
    static let gameRed = Color(hex: 0xB8341A)
    static let gameBlue = Color(hex: 0x2F55A4)
}

/// A slightly irregular, hand-drawn looking blob (like the game's icon), deterministic per seed
struct Blob: Shape {
    var seed: Int
    var wobble: CGFloat = 0.045

    func path(in r: CGRect) -> Path {
        let n = 40
        let c = CGPoint(x: r.midX, y: r.midY), rx = r.width / 2, ry = r.height / 2
        let p1 = CGFloat(seed % 97) * 0.13, p2 = CGFloat(seed % 31) * 0.41, p3 = CGFloat(seed % 13) * 0.77
        let pts = (0..<n).map { i -> CGPoint in
            let t = 2 * .pi * CGFloat(i) / CGFloat(n)
            let k = 1 + wobble * (sin(3 * t + p1) * 0.6 + sin(5 * t + p2) * 0.3 + sin(11 * t + p3) * 0.25)
            return CGPoint(x: c.x + cos(t) * rx * k, y: c.y + sin(t) * ry * k)
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var p = Path()
        p.move(to: mid(pts[n - 1], pts[0]))
        for i in 0..<n { p.addQuadCurve(to: mid(pts[i], pts[(i + 1) % n]), control: pts[i]) }
        p.closeSubpath()
        return p
    }
}

struct BlobFace: View {
    var seed: Int
    var fill: Color
    var line: CGFloat
    var shadow = true

    var body: some View {
        Blob(seed: seed)
            .fill(fill)
            .overlay(Blob(seed: seed).stroke(Color.ink, style: StrokeStyle(lineWidth: line, lineJoin: .round)))
            .shadow(color: .black.opacity(shadow ? 0.25 : 0), radius: 3, y: 2)
    }
}

// ------------------------------------------------------------------ the virtual controller
@available(iOS 17.0, *)
private enum VirtualPad {
    static var pad: GCVirtualController?
    static var connected = false

    static func connect() {
        if pad == nil {
            let cfg = GCVirtualController.Configuration()
            cfg.isHidden = true   // we draw the controls; the system draws nothing
            cfg.elements = [GCInputLeftThumbstick, GCInputRightThumbstick, GCInputButtonA, GCInputButtonB, GCInputButtonY,
                            GCInputLeftShoulder, GCInputRightShoulder, GCInputLeftTrigger, GCInputRightTrigger]
            pad = GCVirtualController(configuration: cfg)
        }
        pad?.connect { error in connected = error == nil }
    }

    static func disconnect() {
        connected = false
        pad?.disconnect()
    }

    static func button(_ element: String, _ down: Bool) {
        if connected { pad?.setValue(down ? 1 : 0, forButtonElement: element) }
    }

    static func stick(_ p: CGPoint) {
        if connected { pad?.setPosition(p, forDirectionPadElement: GCInputLeftThumbstick) }
    }
}

/// What a button sends: a pad element (A, B, ...) or a key from the game's keyboard map
enum ControlInput {
    case pad(String)
    case key(Int32)

    func send(_ down: Bool) {
        switch self {
        case .pad(let element): if #available(iOS 17.0, *) { VirtualPad.button(element, down) }
        case .key(let code): InputShim.setKey(code, down)
        }
    }
}

// ------------------------------------------------------------------ views
/// Glyphs of the game's icon font, with SF Symbols standing in when the font isn't bundled
enum GameGlyph: UInt32 {
    case menu = 0xE317, chat = 0xE019, voiceOn = 0xE017, voiceMuted = 0xE018

    static let fontName = "HouseHouseIcons-Regular"
    static let available: Bool = {
        if let url = Bundle.main.url(forResource: "HouseHouseIcons", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return UIFont(name: fontName, size: 12) != nil
    }()

    var symbol: String {
        switch self {
        case .menu: return "line.3.horizontal"
        case .chat: return "bubble.left.fill"
        case .voiceOn: return "mic.fill"
        case .voiceMuted: return "mic.slash.fill"
        }
    }
}

enum ControlIcon {
    case symbol(String)
    case glyph(GameGlyph)
}

/// A press-and-hold button: icon only, centred (the label is for accessibility)
struct ControlButton: View {
    var size: CGFloat
    var seed: Int
    var fill: Color
    var icon: ControlIcon
    var label: String
    var input: ControlInput
    var mirrored = false
    @GestureState private var pressed = false

    var body: some View {
        ZStack {
            BlobFace(seed: seed, fill: fill, line: 3.5).padding(3)
            iconView.scaleEffect(x: mirrored ? -1 : 1, y: 1)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .scaleEffect(pressed ? 0.9 : 1)
        .opacity(pressed ? 1 : 0.82)
        .animation(.easeOut(duration: 0.06), value: pressed)
        .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
        .onChange(of: pressed) { input.send($0) }
        .accessibilityLabel(label)
    }

    private var ink: Color { fill == .ink ? .paper : .ink }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case .glyph(let g) where GameGlyph.available:
            Text(String(UnicodeScalar(g.rawValue).map(Character.init) ?? " "))
                .font(.custom(GameGlyph.fontName, size: size * 0.52))
                .foregroundColor(ink)
        case .glyph(let g):
            symbol(g.symbol)
        case .symbol(let name):
            symbol(name)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: size * 0.38, weight: .heavy)).foregroundColor(ink)
    }
}

/// Analog stick: the base appears where the thumb lands inside its zone (left side of the screen)
struct StickView: View {
    var rest: CGPoint   // where the base sits when idle, in the zone
    @GestureState private var drag: (origin: CGPoint, knob: CGPoint)? = nil
    private let radius: CGFloat = 60

    var body: some View {
        let origin = drag?.origin ?? rest, knob = drag?.knob ?? rest
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
            BlobFace(seed: 7, fill: Color.paper.opacity(0.35), line: 4, shadow: false)
                .frame(width: 140, height: 140).position(origin)
            BlobFace(seed: 3, fill: .gameYellow, line: 3.5)
                .frame(width: 64, height: 64).position(knob)
        }
        .opacity(0.85)
        .gesture(DragGesture(minimumDistance: 0).updating($drag) { value, state, _ in
            let o = value.startLocation
            var dx = value.location.x - o.x, dy = value.location.y - o.y
            let d = hypot(dx, dy)
            if d > radius { dx *= radius / d; dy *= radius / d }
            state = (o, CGPoint(x: o.x + dx, y: o.y + dy))
            if #available(iOS 17.0, *) { VirtualPad.stick(CGPoint(x: dx / radius, y: -dy / radius)) }   // up = +y for the pad
        })
        .onChange(of: drag == nil) { released in
            if released, #available(iOS 17.0, *) { VirtualPad.stick(.zero) }
        }
    }
}

/// Right side: drag to look (sent like mouse movement)
struct LookArea: View {
    @GestureState private var last = CGSize.zero
    private static let scale = Float(getenv("BW_LOOK_SCALE").map { atof($0) } ?? 1.6)

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($last) { value, state, _ in
                let dx = value.translation.width - state.width, dy = value.translation.height - state.height
                InputShim.addMouseDelta(Float(dx) * Self.scale, -Float(dy) * Self.scale)
                state = value.translation
            })
    }
}

final class ControlsModel: ObservableObject {
    @Published var muted = false
}

struct ControlsView: View {
    @ObservedObject var model: ControlsModel

    var body: some View {
        GeometryReader { geo in
            let s = geo.safeAreaInsets, W = geo.size.width, H = geo.size.height
            let L = s.leading + 18, R = W - s.trailing - 18, B = H - max(s.bottom, 12) - 10, T = s.top + 12
            let stickTop = H * 0.35
            ZStack(alignment: .topLeading) {
                LookArea().frame(width: W * 0.58, height: H).offset(x: W * 0.42)
                StickView(rest: CGPoint(x: L + 90, y: B - 90 - stickTop))
                    .frame(width: W * 0.42, height: H * 0.65).offset(y: stickTop)
                // right thumb cluster: jump big, use / drop / crouch around it
                button(92, 11, .gameYellow, .symbol("arrow.up"), "Jump", .pad(GCInputButtonA)).position(x: R - 62, y: B - 60)
                button(72, 23, .gameRed, .symbol("hand.raised.fill"), "Use", .pad(GCInputLeftShoulder)).position(x: R - 160, y: B - 40)
                button(64, 41, .paper, .symbol("arrow.down"), "Crouch", .pad(GCInputButtonB)).position(x: R - 40, y: B - 158)
                button(64, 37, .gameBlue, .symbol("arrow.down.to.line"), "Drop", .pad(GCInputRightShoulder)).position(x: R - 148, y: B - 140)
                button(64, 53, .paper, .symbol("chair.fill"), "Sit", .key(Int32(UInt8(ascii: "z")))).position(x: R - 250, y: B - 38)
                // left: sprint above the stick, waves at the top corners' inner side
                button(70, 59, .gameRed, .symbol("figure.run"), "Sprint", .key(KeyCode.leftShift)).position(x: L + 40, y: B - 225)
                button(58, 61, .paper, .symbol("hand.wave.fill"), "Wave left", .pad(GCInputLeftTrigger)).position(x: L + 40, y: T + 40)
                button(58, 67, .paper, .symbol("hand.wave.fill"), "Wave right", .pad(GCInputRightTrigger), mirrored: true).position(x: R - 40, y: T + 40)
                // top centre: menu / chat / mute (pad Y = mute; the icon follows the voice state)
                button(50, 71, .ink, .glyph(.menu), "Menu", .key(KeyCode.escape)).position(x: W / 2 + 40, y: T + 30)
                button(50, 73, .ink, .glyph(.chat), "Chat", .key(KeyCode.enter)).position(x: W / 2 - 40, y: T + 30)
                button(50, 79, .ink, .glyph(model.muted ? .voiceMuted : .voiceOn), "Mute", .pad(GCInputButtonY)).position(x: W / 2 - 120, y: T + 30)
            }
        }
        .ignoresSafeArea()
    }

    private func button(_ size: CGFloat, _ seed: Int, _ fill: Color, _ icon: ControlIcon, _ label: String,
                        _ input: ControlInput, mirrored: Bool = false) -> some View {
        ControlButton(size: size, seed: seed, fill: fill, icon: icon, label: label, input: input, mirrored: mirrored)
    }
}

// ------------------------------------------------------------------ visibility
enum TouchControls {
    enum InputKind { case none, touch, keyboardMouse, controller }

    private static var lastInput = InputKind.none
    private static var externalDisplay = false   // ExternalDisplay.swift: the game is on another screen
    private static let model = ControlsModel()
    private static var host: UIHostingController<ControlsView>?

    static func noteInput(_ kind: InputKind) { lastInput = kind }

    private static var shown: Bool { host.map { !$0.view.isHidden } ?? false }

    private static func build() -> UIHostingController<ControlsView>? {
        if let host { return host }
        // on the iPhone, also while the game is on an external display: the view controller's view (the container
        // of Unity's view; trampoline UnityAppController+ViewHandling.mm)
        guard let parent = UnityGetGLViewController()?.view ?? UnityGetGLView()?.superview else { return nil }
        let h = UIHostingController(rootView: ControlsView(model: model))
        h.view.backgroundColor = .clear
        h.view.isMultipleTouchEnabled = true
        h.view.frame = parent.bounds
        h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        h.view.isHidden = true
        parent.addSubview(h.view)
        host = h
        return h
    }

    private static var hasPhysicalController: Bool {
        GCController.controllers().contains { c in
            if #available(iOS 17.0, *), c === VirtualPad.pad?.controller { return false }
            return c.productCategory != "Touch Controller" && c.extendedGamepad != nil
        }
    }

    /// Releases everything the controls may hold (no stuck keys or buttons)
    private static func releaseAll() {
        for element in [GCInputButtonA, GCInputButtonB, GCInputButtonY, GCInputLeftShoulder, GCInputRightShoulder,
                        GCInputLeftTrigger, GCInputRightTrigger] { ControlInput.pad(element).send(false) }
        for key in [Int32(UInt8(ascii: "z")), KeyCode.leftShift, KeyCode.escape, KeyCode.enter] { InputShim.setKey(key, false) }
        if #available(iOS 17.0, *) { VirtualPad.stick(.zero) }
    }

    @available(iOS 17.0, *)
    private static func setShown(_ show: Bool) {
        guard let host = build(), shown != show else { return }
        if show {
            VirtualPad.connect()
            InputShim.setTouchMouseSimulation(false)
            host.view.superview?.bringSubviewToFront(host.view)
        } else {
            releaseAll()
            VirtualPad.disconnect()
            InputShim.setTouchMouseSimulation(!externalDisplay)   // with the game on an external display the iPhone's touches never reach it
        }
        host.view.isHidden = !show
    }

    private static func evaluate() {
        guard #available(iOS 17.0, *) else { return }
        let want: Bool
        switch getenv("BW_TOUCH_CONTROLS").map({ String(cString: $0) }) {
        case "off": want = false
        case "always": want = true
        default:
            if externalDisplay { want = !hasPhysicalController && InputShim.cursorLocked }   // menus: the trackpad (ExternalDisplay.swift)
            else { want = lastInput == .touch && !hasPhysicalController && InputShim.cursorLocked }
        }
        setShown(want)
        if want { updateMuteIcon() }
    }

    // The voice chat component: WorldManager.instance.dissonanceComms (only while in a world). Read
    // through two fields: a scene-wide search for it took over a second.
    private static let worldManagerClass = Il2Cpp.klassAnywhere("", "WorldManager")
    private static let instanceField = worldManagerClass.flatMap { il2cpp_class_get_field_from_name($0, "instance") }
    private static let commsField = worldManagerClass.flatMap { il2cpp_class_get_field_from_name($0, "dissonanceComms") }
    private static let isMuted = Il2Cpp.method(Il2Cpp.klassAnywhere("Dissonance", "DissonanceComms"), "get_IsMuted", 0)

    private static func voiceComms() -> RawPtr? {
        guard let instanceField, let commsField else { return nil }
        var world: RawPtr? = nil
        il2cpp_field_static_get_value(instanceField, &world)
        return world.flatMap { $0.load(fromByteOffset: il2cpp_field_get_offset(commsField), as: RawPtr?.self) }
    }

    private static func updateMuteIcon() {
        guard isMuted != nil, let comms = voiceComms() else { return }
        var threw = false
        let muted = Il2Cpp.unbox(Il2Cpp.invoke(isMuted, comms, threw: &threw), false)
        if !threw && model.muted != muted { model.muted = muted }
    }

    private static func watch(_ c: GCController) {
        if #available(iOS 17.0, *), c === VirtualPad.pad?.controller { return }
        guard c.productCategory != "Touch Controller", let pad = c.extendedGamepad else { return }
        pad.valueChangedHandler = { _, _ in noteInput(.controller) }
        noteInput(.controller)
    }

    static func attach(to unityView: UIView) {
        if isMac { return }   // Mac: keyboard/mouse
        unityView.addGestureRecognizer(TouchObserver())
        GCController.controllers().forEach(watch)
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { n in
            if let c = n.object as? GCController { watch(c) }
        }
        evaluate()
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in evaluate() }
    }

    static func setExternalDisplay(_ on: Bool) {
        externalDisplay = on
        if !shown { InputShim.setTouchMouseSimulation(!on) }   // controls hidden (menus)
        if let view = host?.view { view.superview?.bringSubviewToFront(view); evaluate() }
    }
}

/// Passive recognizer on the Unity view: notes finger touches without interfering with Unity
private final class TouchObserver: UIGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touches.contains(where: { $0.type == .direct }) { TouchControls.noteInput(.touch) }
        state = .failed
    }
    override func canPrevent(_ g: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by g: UIGestureRecognizer) -> Bool { false }
}
