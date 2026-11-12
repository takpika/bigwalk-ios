// Mouse pointer support for the game's menus.
//
// The game's UI (Rewired's input module) takes two pointers: Unity's mouse position, and the game's own
// virtual pointer (a Rewired PlayerMouse, which the game draws as its cursor and moves with the mouse's
// movement). For the mouse to count at all, Unity has to report one (Input.mousePresent, overridden in
// InputShim.swift) and, on touch devices, the module needs allowMouseInputIfTouchSupported, which the
// game leaves off.
//
// The game's cursor is set to follow the hardware pointer, but Rewired only does that when it assigned the
// mouse to the player at start, which on iOS it doesn't (no mouse then): left alone, the cursor sits in
// the middle of the screen. Where no system pointer exists (the trackpad on the iPhone while the game is
// on an external display), the pointer position is tracked here from the movement, reported as Unity's
// mouse position, and put on the game's cursor every frame. iPad and Mac report their pointer's position
// through hover (InputShim.swift).
import GameController
import SwiftUI
import UIKit

enum MouseCursor {
    private static var trackpad = false   // external-display trackpad in use

    // A mouse on an iPhone only works through AssistiveTouch, which shows its own pointer and turns clicks
    // into touches, so mice count only on iPad and Mac.
    private static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone && !isMac }
    private static var mouseInUse: Bool { GCMouse.current != nil && !isPhone }

    /// The game is actually on the external display (judged by where Unity's view is, not by a flag)
    private static var gameOnExternalDisplay: Bool {
        guard #available(iOS 16.0, *), let scene = UnityGetGLView()?.window?.windowScene else { return false }
        return scene.session.role == .windowExternalDisplayNonInteractive
    }
    private static var noSystemPointer: Bool { trackpad && gameOnExternalDisplay }

    // pointer position in the view's pixels, origin bottom-left (like Input.mousePosition)
    private static var position: CGPoint?

    private static func viewPixels(_ gl: UIView) -> CGSize {
        CGSize(width: gl.bounds.width * gl.contentScaleFactor, height: gl.bounds.height * gl.contentScaleFactor)
    }

    private static func placedPosition(_ gl: UIView) -> CGPoint {
        if let position { return position }
        let size = viewPixels(gl)
        let p = CGPoint(x: size.width / 2, y: size.height / 2)
        position = p
        return p
    }

    /// Relative pointer movement from the trackpad (points of the game's screen, y down). Also reported as
    /// mouse movement: that is how Rewired, and so the game, notices the mouse is in use.
    static func move(by dx: CGFloat, _ dy: CGFloat) {
        InputShim.addMouseDelta(Float(dx), Float(-dy))   // Unity "Mouse Y" is up-positive
        guard noSystemPointer, let gl = UnityGetGLView() else { return }
        let size = viewPixels(gl)
        let p = placedPosition(gl)
        // movement in 1080p pixels: the same speed relative to any screen, whatever resolution it renders at
        let native = (gl.window?.screen ?? UIScreen.main).nativeScale
        let k = max(1, gl.bounds.height * native / 1080) * (size.width / (gl.bounds.width * native))
        let next = CGPoint(x: min(max(p.x + dx * k, 0), size.width - 1), y: min(max(p.y - dy * k, 0), size.height - 1))
        position = next
        InputShim.setMousePosition(Float(next.x), Float(next.y))
    }

    static func setTrackpad(_ on: Bool) { trackpad = on; position = nil }

    // ------------------------------------------------------------------ the game's UI and cursor
    private static let inputModuleClass = Il2Cpp.klassAnywhere("Rewired.Integration.UnityUI", "RewiredStandaloneInputModule")
    private static let setAllowMouse = Il2Cpp.method(inputModuleClass, "set_allowMouseInputIfTouchSupported", 1)
    private static let playerMouseClass = Il2Cpp.klassAnywhere("Rewired.Components", "PlayerMouse")
    private static let setScreenPosition = Il2Cpp.method(playerMouseClass, "set_screenPosition", 1)

    /// allowMouseInputIfTouchSupported on every UI module: on while a pointer is in use, off otherwise
    /// (touches would also count as mouse clicks)
    private static func allowMouseInUI(_ allow: Bool) {
        guard let setAllowMouse else { return }
        for module in Il2Cpp.findAll(inputModuleClass) { Il2Cpp.invoke(setAllowMouse, module, value: allow) }
    }

    // The game's cursor (first active Rewired PlayerMouse component), held through a GC handle; objects
    // come and go with scenes.
    private static var playerMouse: RawPtr?

    private static func setPlayerMouse(_ obj: RawPtr?) {
        if let playerMouse { il2cpp_gchandle_free(playerMouse) }
        playerMouse = obj.flatMap { il2cpp_gchandle_new($0, false) }
    }

    private static func findPlayerMouse() { setPlayerMouse(Il2Cpp.findAll(playerMouseClass).first) }

    /// The pointer position onto the game's cursor (and Unity's mouse position, which other code may move)
    private static func moveGameCursor() {
        guard let gl = UnityGetGLView() else { return }
        let p = placedPosition(gl)
        InputShim.setMousePosition(Float(p.x), Float(p.y))
        guard let handle = playerMouse, let mouse = il2cpp_gchandle_get_target(handle), setScreenPosition != nil else { return }
        let (x, y) = InputShim.viewToScreen(Float(p.x), Float(p.y))   // Unity screen coordinates
        var threw = false
        Il2Cpp.invoke(setScreenPosition, mouse, value: SIMD2<Float>(x, y), threw: &threw)   // throws once the object is destroyed
        if threw { setPlayerMouse(nil) }
    }

    // ------------------------------------------------------------------ ticking
    private static var frame = 0
    private static var active = false

    fileprivate static func tick() {
        let pointer = noSystemPointer || mouseInUse
        if pointer && frame % 60 == 0 { allowMouseInUI(true); findPlayerMouse() }
        frame += 1
        if pointer != active {
            if !pointer { allowMouseInUI(false) }
            active = pointer
        }
        let own = pointer && noSystemPointer
        if own { moveGameCursor() }
        CursorOverlay.update(show: own && !InputShim.cursorLocked, at: position)
    }

    private static let ticker = Ticker()

    static func start() {
        CADisplayLink(target: ticker, selector: #selector(Ticker.tick)).add(to: .main, forMode: .common)
    }
}

private final class Ticker: NSObject {
    @objc func tick() { MouseCursor.tick() }
}

// ------------------------------------------------------------------ the cursor image
// The game's own: its player settings' default cursor. Desktop players hand that texture to the OS at
// start; the iOS player ignores it and never even loads it. Follow the reference in the player settings
// (instance id at PlayerSettings + 0x1bc, hot spot at + 0x1c0, from PlayerSettings::Transfer in Unity
// 6000.3's iOS player), have the engine load the texture from the game's data, and read its pixels
// through Unity.
enum GameCursorImage {
    private static let core = Il2Cpp.core
    private static let textureClass = Il2Cpp.klass(core, "UnityEngine", "Texture")
    private static let texture2DClass = Il2Cpp.klass(core, "UnityEngine", "Texture2D")

    private static func size(_ texture: RawPtr) -> (Int32, Int32) {
        let getW = Il2Cpp.method(textureClass, "get_width", 0), getH = Il2Cpp.method(textureClass, "get_height", 0)
        return (Il2Cpp.unbox(Il2Cpp.invoke(getW, texture), 0), Il2Cpp.unbox(Il2Cpp.invoke(getH, texture), 0))
    }

    /// Texture2D -> CGImage through GetPixels32 (EncodeToPNG was stripped from the game's code). Rows come
    /// bottom-up. nil if the texture isn't CPU-readable.
    private static func image(from texture: RawPtr?) -> CGImage? {
        guard let texture, let getPixels = Il2Cpp.method(texture2DClass, "GetPixels32", 0) else { return nil }
        let (w, h) = size(texture)
        var threw = false
        guard let pixels = Il2Cpp.invoke(getPixels, texture, threw: &threw), !threw, w > 0, h > 0,
              il2cpp_array_length(pixels) == UInt(w * h) else { return nil }
        let row = Int(w) * 4
        let src = Il2Cpp.arrayData(pixels)   // Color32: r, g, b, a
        var rgba = Data(count: row * Int(h))
        rgba.withUnsafeMutableBytes { dst in
            for y in 0..<Int(h) { dst.baseAddress!.advanced(by: y * row).copyMemory(from: src + (Int(h) - 1 - y) * row, byteCount: row) }
        }
        guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        return CGImage(width: Int(w), height: Int(h), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// A CPU-readable copy through the GPU, for a texture that only lives on the GPU
    private static func readableCopy(_ texture: RawPtr?) -> RawPtr? {
        let rt = Il2Cpp.klass(core, "UnityEngine", "RenderTexture"), graphics = Il2Cpp.klass(core, "UnityEngine", "Graphics")
        guard let texture, let texture2DClass,
              let getTemp = Il2Cpp.method(rt, "GetTemporary", 3, "System.Int32") ?? Il2Cpp.method(rt, "GetTemporary", 2, "System.Int32"),
              let release = Il2Cpp.method(rt, "ReleaseTemporary", 1),
              let getActive = Il2Cpp.method(rt, "get_active", 0), let setActive = Il2Cpp.method(rt, "set_active", 1),
              let blit = Il2Cpp.method(graphics, "Blit", 2, "UnityEngine.Texture", "UnityEngine.RenderTexture"),
              let ctor = Il2Cpp.method(texture2DClass, ".ctor", 2, "System.Int32", "System.Int32"),
              let readPixels = Il2Cpp.method(texture2DClass, "ReadPixels", 3, "UnityEngine.Rect"),
              let apply = Il2Cpp.method(texture2DClass, "Apply", 0) else { return nil }
        let (w, h) = size(texture)
        guard w > 0, h > 0 else { return nil }
        // argument values: width, height, 0, and a Rect (x, y, width, height)
        let values = RawPtr.allocate(byteCount: 32, alignment: 8)
        defer { values.deallocate() }
        values.storeBytes(of: w, as: Int32.self)
        values.storeBytes(of: h, toByteOffset: 4, as: Int32.self)
        values.storeBytes(of: Int32(0), toByteOffset: 8, as: Int32.self)
        values.storeBytes(of: SIMD4<Float>(0, 0, Float(w), Float(h)), toByteOffset: 16, as: SIMD4<Float>.self)
        let width = values, height = values + 4, zero = values + 8, rect = values + 16
        let temp = Il2Cpp.invoke(getTemp, nil, [width, height, zero])
        Il2Cpp.invoke(blit, nil, [texture, temp])
        let previous = Il2Cpp.invoke(getActive)
        Il2Cpp.invoke(setActive, nil, [temp])
        let copy = il2cpp_object_new(texture2DClass)
        Il2Cpp.invoke(ctor, copy, [width, height])
        Il2Cpp.invoke(readPixels, copy, [rect, zero, zero])
        Il2Cpp.invoke(apply, copy)
        Il2Cpp.invoke(setActive, nil, [previous])
        Il2Cpp.invoke(release, nil, [temp])
        return copy
    }

    /// The image and its hot spot (image pixels, from the top left)
    static func load() -> (CGImage, CGPoint)? {
        guard let settings = Engine_GetPlayerSettings() else { return nil }
        let id = settings.load(fromByteOffset: 0x1bc, as: Int32.self)
        let hotspot = CGPoint(x: CGFloat(settings.load(fromByteOffset: 0x1c0, as: Float.self)),
                              y: CGFloat(settings.load(fromByteOffset: 0x1c4, as: Float.self)))
        guard id != 0, let object = Engine_ReadObjectFromPersistentManager(BWEntityId(value: id)) else { return nil }
        let texture = Engine_ScriptingWrapperFor(object)
        guard let image = image(from: texture) ?? image(from: readableCopy(texture)) else { return nil }
        return (image, hotspot)
    }
}

// ------------------------------------------------------------------ the cursor on screen (SwiftUI)
/// Drawn over the game, sized relative to the screen like the desktop cursor
final class CursorModel: ObservableObject {
    @Published var image: CGImage?
    @Published var hotspot = CGPoint(x: 1, y: 1)   // image pixels
    @Published var tip = CGPoint.zero               // points in the overlay
    @Published var scale: CGFloat = 1               // image pixels -> points
    @Published var visible = false
}

struct CursorView: View {
    @ObservedObject var model: CursorModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.visible {
                cursor.offset(x: model.tip.x - model.hotspot.x * model.scale, y: model.tip.y - model.hotspot.y * model.scale)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    @ViewBuilder private var cursor: some View {
        if let image = model.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.medium)
                .frame(width: CGFloat(image.width) * model.scale, height: CGFloat(image.height) * model.scale)
        } else {
            PlainArrow().frame(width: 23 * model.scale, height: 33 * model.scale)
        }
    }
}

/// Fallback while the game's texture can't be read: a plain arrow (tip at 1, 1 of 23 x 33)
struct PlainArrow: View {
    var body: some View {
        GeometryReader { geo in
            let k = geo.size.width / 23
            let shape = Path { p in
                p.addLines([CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 27), CGPoint(x: 8, y: 21), CGPoint(x: 13, y: 32),
                            CGPoint(x: 18, y: 30), CGPoint(x: 13, y: 19), CGPoint(x: 22, y: 19)].map { CGPoint(x: $0.x * k, y: $0.y * k) })
                p.closeSubpath()
            }
            shape.fill(.white).overlay(shape.stroke(.black, lineWidth: 2 * k))
        }
    }
}

enum CursorOverlay {
    private static let model = CursorModel()
    private static var host: UIHostingController<CursorView>?
    private static var attempts = 0
    private static var gameImage = false

    static func update(show: Bool, at pixel: CGPoint?) {
        guard show, let gl = UnityGetGLView(), let parent = gl.superview, let pixel else {
            if model.visible { model.visible = false }
            return
        }
        if !gameImage && attempts % 60 == 0, let loaded = GameCursorImage.load() {   // about once a second until it loads
            model.image = loaded.0
            model.hotspot = loaded.1
            gameImage = true
        }
        attempts += 1
        let view = overlay(on: parent)
        // desktop players show the texture's pixels as points: 64 on a ~960-point-high screen
        let scale = gl.bounds.height / 960
        let s = gl.contentScaleFactor
        let tip = gl.convert(CGPoint(x: pixel.x / s, y: gl.bounds.height - pixel.y / s), to: view)   // pixels, bottom-left -> points
        if model.scale != scale { model.scale = scale }
        if model.tip != tip { model.tip = tip }
        if !model.visible { model.visible = true }
    }

    /// A transparent hosting view over Unity's view, on top of everything there
    private static func overlay(on parent: UIView) -> UIView {
        let host = self.host ?? {
            let h = UIHostingController(rootView: CursorView(model: model))
            h.view.backgroundColor = .clear
            h.view.isUserInteractionEnabled = false
            h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.host = h
            return h
        }()
        let view = host.view!
        if view.superview !== parent || parent.subviews.last !== view {
            parent.addSubview(view)
            view.frame = parent.bounds
        }
        return view
    }
}
