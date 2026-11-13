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

// ------------------------------------------------------------------ layout
enum ControlID: CaseIterable { case jump, use, crouch, drop, sit, sprint, waveLeft, waveRight, menu, chat, mute }

struct ControlSpec {
    var id: ControlID
    var center: CGPoint
    var size: CGFloat
    var seed: Int
    var fill: Color
    var icon: ControlIcon
    var label: String
    var input: ControlInput
    var mirrored = false
}

/// Where everything is, for a given area and safe-area insets. Computed once by the drawing (SwiftUI) and
/// handed to the touch handling (ControlsTouchSurface), so both always agree.
struct ControlsLayout {
    static let stickRadius: CGFloat = 60
    var size = CGSize.zero
    var buttons: [ControlSpec] = []
    var stickZone = CGRect.zero      // where a thumb on the left grabs the stick
    var stickRest = CGPoint.zero     // where the stick sits when idle
    var lookZone = CGRect.zero       // drag to look

    init(size: CGSize, insets: UIEdgeInsets) {
        self.size = size
        let W = size.width, H = size.height
        let L = insets.left + 18, R = W - insets.right - 18, B = H - max(insets.bottom, 12) - 10, T = insets.top + 12
        stickZone = CGRect(x: 0, y: H * 0.35, width: W * 0.42, height: H * 0.65)
        stickRest = CGPoint(x: L + 90, y: B - 90)
        lookZone = CGRect(x: W * 0.42, y: 0, width: W * 0.58, height: H)
        func add(_ id: ControlID, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ seed: Int, _ fill: Color, _ icon: ControlIcon,
                 _ label: String, _ input: ControlInput, mirrored: Bool = false) {
            buttons.append(ControlSpec(id: id, center: CGPoint(x: x, y: y), size: size, seed: seed, fill: fill, icon: icon,
                                       label: label, input: input, mirrored: mirrored))
        }
        // right thumb cluster: jump big, use / drop / crouch around it
        add(.jump, R - 62, B - 60, 92, 11, .gameYellow, .symbol("arrow.up"), "Jump", .pad(GCInputButtonA))
        add(.use, R - 160, B - 40, 72, 23, .gameRed, .symbol("hand.raised.fill"), "Use", .pad(GCInputLeftShoulder))
        add(.crouch, R - 40, B - 158, 64, 41, .paper, .symbol("arrow.down"), "Crouch", .pad(GCInputButtonB))
        add(.drop, R - 148, B - 140, 64, 37, .gameBlue, .symbol("arrow.down.to.line"), "Drop", .pad(GCInputRightShoulder))
        add(.sit, R - 250, B - 38, 64, 53, .paper, .symbol("chair.fill"), "Sit", .key(Int32(UInt8(ascii: "z"))))
        // left: sprint above the stick, waves at the top corners' inner side
        add(.sprint, L + 40, B - 225, 70, 59, .gameRed, .symbol("figure.run"), "Sprint", .key(KeyCode.leftShift))
        add(.waveLeft, L + 40, T + 40, 58, 61, .paper, .symbol("hand.wave.fill"), "Wave left", .pad(GCInputLeftTrigger))
        add(.waveRight, R - 40, T + 40, 58, 67, .paper, .symbol("hand.wave.fill"), "Wave right", .pad(GCInputRightTrigger), mirrored: true)
        // top centre: menu / chat / mute (pad Y = mute; the icon follows the voice state)
        add(.menu, W / 2 + 40, T + 30, 50, 71, .ink, .glyph(.menu), "Menu", .key(KeyCode.escape))
        add(.chat, W / 2 - 40, T + 30, 50, 73, .ink, .glyph(.chat), "Chat", .key(KeyCode.enter))
        add(.mute, W / 2 - 120, T + 30, 50, 79, .ink, .glyph(.voiceOn), "Mute", .pad(GCInputButtonY))
    }

    /// The button under a point (a little larger than drawn, for thumbs)
    func button(at p: CGPoint) -> ControlSpec? {
        buttons.filter { hypot(p.x - $0.center.x, p.y - $0.center.y) <= $0.size / 2 + 8 }
            .min { hypot(p.x - $0.center.x, p.y - $0.center.y) < hypot(p.x - $1.center.x, p.y - $1.center.y) }
    }
}

// ------------------------------------------------------------------ state
final class ControlsModel: ObservableObject {
    @Published var muted = false
    /// The container's UIKit safe-area insets, over the controls' area (as the UIKit controls used: SwiftUI's
    /// own insets differ, e.g. on the left in landscape)
    @Published var insets = UIEdgeInsets.zero
    @Published var pressed = Set<ControlID>()
    @Published var stick: (origin: CGPoint, knob: CGPoint)?   // nil: at rest
}

// ------------------------------------------------------------------ touches
/// One multi-touch surface under the drawing: each finger goes to a button, the stick or the look area by
/// where it lands, independently of the others. (Separate SwiftUI gestures don't share fingers reliably: a
/// lone touch on a button went unrecognized unless another finger was already on the stick.)
final class ControlsTouchSurface: UIView {
    private enum Role { case button(ControlSpec), stick(origin: CGPoint), look(last: CGPoint) }
    private var roles: [ObjectIdentifier: Role] = [:]
    private let model: ControlsModel
    private static let lookScale = Float(getenv("BW_LOOK_SCALE").map { atof($0) } ?? 1.6)

    init(model: ControlsModel) {
        self.model = model
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        NSLog("[shim] touch controls: surface %@, layout for %@, insets %@", NSCoder.string(for: bounds),
              NSCoder.string(for: layout.size), NSCoder.string(for: model.insets))
    }

    /// Exactly what is drawn (set by ControlsView through ControlsTouchArea)
    var layout = ControlsLayout(size: .zero, insets: .zero)
    private var stickTaken: Bool { roles.values.contains { if case .stick = $0 { return true }; return false } }
    private var lookTaken: Bool { roles.values.contains { if case .look = $0 { return true }; return false } }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let layout = self.layout
        for t in touches {
            let p = t.location(in: self)
            if let b = layout.button(at: p) {
                roles[ObjectIdentifier(t)] = .button(b)
                if !model.pressed.contains(b.id) { b.input.send(true) }
                model.pressed.insert(b.id)
            } else if layout.stickZone.contains(p), !stickTaken {
                roles[ObjectIdentifier(t)] = .stick(origin: p)
                model.stick = (p, p)
            } else if layout.lookZone.contains(p), !lookTaken {
                roles[ObjectIdentifier(t)] = .look(last: p)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            switch roles[ObjectIdentifier(t)] {
            case .stick(let o):
                let r = ControlsLayout.stickRadius
                var dx = p.x - o.x, dy = p.y - o.y
                let d = hypot(dx, dy)
                if d > r { dx *= r / d; dy *= r / d }
                model.stick = (o, CGPoint(x: o.x + dx, y: o.y + dy))
                if #available(iOS 17.0, *) { VirtualPad.stick(CGPoint(x: dx / r, y: -dy / r)) }   // up = +y for the pad
            case .look(let last):
                InputShim.addMouseDelta(Float(p.x - last.x) * Self.lookScale, -Float(p.y - last.y) * Self.lookScale)
                roles[ObjectIdentifier(t)] = .look(last: p)
            default: break
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { end(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { end(touches) }

    private func end(_ touches: Set<UITouch>) {
        for t in touches { release(roles.removeValue(forKey: ObjectIdentifier(t))) }
    }

    private func release(_ role: Role?) {
        switch role {
        case .button(let b):
            let stillHeld = roles.values.contains { if case .button(let o) = $0 { return o.id == b.id }; return false }
            if !stillHeld { b.input.send(false); model.pressed.remove(b.id) }
        case .stick:
            model.stick = nil
            if #available(iOS 17.0, *) { VirtualPad.stick(.zero) }
        default: break
        }
    }

    /// Lets go of everything (the controls are being hidden)
    func cancelAll() {
        let held = roles.values
        roles.removeAll()
        held.forEach(release)
    }
}

struct ControlsTouchArea: UIViewRepresentable {
    let surface: ControlsTouchSurface
    let layout: ControlsLayout
    func makeUIView(context: Context) -> ControlsTouchSurface { surface.layout = layout; return surface }
    func updateUIView(_ view: ControlsTouchSurface, context: Context) { view.layout = layout }
}

// ------------------------------------------------------------------ drawing
/// A button's face: icon only, centred (the label is for accessibility)
struct ControlButton: View {
    var spec: ControlSpec
    var pressed: Bool
    var muted: Bool

    var body: some View {
        ZStack {
            BlobFace(seed: spec.seed, fill: spec.fill, line: 3.5).padding(3)
            iconView.scaleEffect(x: spec.mirrored ? -1 : 1, y: 1)
        }
        .frame(width: spec.size, height: spec.size)
        .scaleEffect(pressed ? 0.9 : 1)
        .opacity(pressed ? 1 : 0.82)
        .animation(.easeOut(duration: 0.06), value: pressed)
        .accessibilityLabel(spec.label)
    }

    private var ink: Color { spec.fill == .ink ? .paper : .ink }

    private var icon: ControlIcon {
        if spec.id == .mute { return .glyph(muted ? .voiceMuted : .voiceOn) }
        return spec.icon
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case .glyph(let g) where GameGlyph.available:
            Text(String(UnicodeScalar(g.rawValue).map(Character.init) ?? " "))
                .font(.custom(GameGlyph.fontName, size: spec.size * 0.52))
                .foregroundColor(ink)
        case .glyph(let g):
            symbol(g.symbol)
        case .symbol(let name):
            symbol(name)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: spec.size * 0.38, weight: .heavy)).foregroundColor(ink)
    }
}

struct ControlsView: View {
    @ObservedObject var model: ControlsModel
    let surface: ControlsTouchSurface

    var body: some View {
        GeometryReader { geo in
            let layout = ControlsLayout(size: geo.size, insets: model.insets)
            let origin = model.stick?.origin ?? layout.stickRest, knob = model.stick?.knob ?? layout.stickRest
            ZStack(alignment: .topLeading) {
                ControlsTouchArea(surface: surface, layout: layout)
                    .frame(width: geo.size.width, height: geo.size.height)
                Group {
                    // analog stick: the base appears where the thumb lands
                    BlobFace(seed: 7, fill: Color.paper.opacity(0.35), line: 4, shadow: false)
                        .frame(width: 140, height: 140).position(origin).opacity(0.85)
                    BlobFace(seed: 3, fill: .gameYellow, line: 3.5)
                        .frame(width: 64, height: 64).position(knob).opacity(0.85)
                    ForEach(layout.buttons, id: \.id) { spec in
                        ControlButton(spec: spec, pressed: model.pressed.contains(spec.id), muted: model.muted).position(spec.center)
                    }
                }
                .allowsHitTesting(false)   // touches: ControlsTouchSurface
            }
        }
        .ignoresSafeArea()
    }
}

// ------------------------------------------------------------------ visibility
enum TouchControls {
    enum InputKind { case none, touch, keyboardMouse, controller }

    private static var lastInput = InputKind.none
    private static var externalDisplay = false   // ExternalDisplay.swift: the game is on another screen
    private static let model = ControlsModel()
    private static let surface = ControlsTouchSurface(model: model)
    private static var host: UIHostingController<ControlsView>?

    static func noteInput(_ kind: InputKind) { lastInput = kind }

    private static var shown = false

    private static func build() -> UIHostingController<ControlsView>? {
        if let host { return host }
        // on the iPhone, also while the game is on an external display: the view controller's view (the container
        // of Unity's view; trampoline UnityAppController+ViewHandling.mm)
        guard let parent = UnityGetGLViewController()?.view ?? UnityGetGLView()?.superview else { return nil }
        let h = UIHostingController(rootView: ControlsView(model: model, surface: surface))
        h.view.backgroundColor = .clear
        h.view.isMultipleTouchEnabled = true
        h.view.isHidden = true
        parent.addSubview(h.view)
        host = h
        place(h.view)
        return h
    }

    /// The whole screen, or the lower half of a foldable in the laptop posture (FoldLayout.swift)
    private static func place(_ view: UIView) {
        guard let parent = view.superview else { return }
        if let area = FoldLayout.controlsArea {
            view.autoresizingMask = []
            view.frame = area
        } else {
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.frame = parent.bounds
        }
    }

    /// The container's safe-area insets over the controls' area
    private static func updateInsets() {
        guard let view = host?.view, let parent = view.superview else { return }
        let p = parent.safeAreaInsets, b = parent.bounds, f = view.frame
        let insets = UIEdgeInsets(top: max(0, p.top - f.minY), left: max(0, p.left - f.minX),
                                  bottom: max(0, f.maxY - (b.height - p.bottom)), right: max(0, f.maxX - (b.width - p.right)))
        if model.insets != insets { model.insets = insets }
    }

    /// The controls' area changed (FoldLayout.swift)
    static func layoutChanged() {
        if let view = host?.view { place(view) }
        evaluate()
    }

    /// BW_IGNORE_CONTROLLERS=1: as if none were connected (e.g. the simulator's own gamepad)
    private static let ignoreControllers = getenv("BW_IGNORE_CONTROLLERS") != nil

    static var hasPhysicalController: Bool {
        if ignoreControllers { return false }
        return GCController.controllers().contains { c in
            if #available(iOS 17.0, *), c === VirtualPad.pad?.controller { return false }
            return c.productCategory != "Touch Controller" && c.extendedGamepad != nil
        }
    }

    /// Releases everything the controls may hold (no stuck keys or buttons)
    private static func releaseAll() {
        surface.cancelAll()
        for element in [GCInputButtonA, GCInputButtonB, GCInputButtonY, GCInputLeftShoulder, GCInputRightShoulder,
                        GCInputLeftTrigger, GCInputRightTrigger] { ControlInput.pad(element).send(false) }
        for key in [Int32(UInt8(ascii: "z")), KeyCode.leftShift, KeyCode.escape, KeyCode.enter] { InputShim.setKey(key, false) }
        if #available(iOS 17.0, *) { VirtualPad.stick(.zero) }
    }

    @available(iOS 17.0, *)
    private static func setShown(_ show: Bool) {
        guard let host = build(), shown != show else { return }
        shown = show
        let view = host.view!
        if show {
            VirtualPad.connect()
            InputShim.setTouchMouseSimulation(false)
            view.superview?.bringSubviewToFront(view)
            updateInsets()
            if view.isHidden { view.alpha = 0; view.isHidden = false }
        } else {
            releaseAll()
            VirtualPad.disconnect()
            InputShim.setTouchMouseSimulation(!externalDisplay)   // with the game on an external display the iPhone's touches never reach it
        }
        // fade (the game may be sliding in or out under the controls, FoldLayout.swift)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
            view.alpha = show ? 1 : 0
        } completion: { _ in
            if !shown { view.isHidden = true }
        }
    }

    private static func evaluate() {
        guard #available(iOS 17.0, *) else { return }
        let want: Bool
        switch getenv("BW_TOUCH_CONTROLS").map({ String(cString: $0) }) {
        case "off": want = false
        case "always": want = true
        default:
            if externalDisplay || FoldLayout.controlsArea != nil {   // menus: the trackpad (ExternalDisplay.swift) / the game itself (FoldLayout.swift)
                want = !hasPhysicalController && InputShim.cursorLocked
            }
            else { want = lastInput == .touch && !hasPhysicalController && InputShim.cursorLocked }
        }
        setShown(want && !SoftwareKeyboard.visible)   // typing: the input bar's buttons must be reachable
        if want { updateInsets(); updateMuteIcon() }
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
