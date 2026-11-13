// Keyboard and mouse for the iOS player.
//
// The iOS trampoline only sees hardware keys through UIKeyCommand (key-repeat based, no proper key-up,
// often not delivered at all) and the mouse only as touches. The macOS game expects desktop semantics
// (held WASD, raw mouse deltas with a locked cursor), so the player's legacy InputManager is fed directly:
//   keys    UIPress (responder chain) + GCKeyboard -> UnitySetKeyboardKeyState; typed characters -> the
//           IMGUI event queue
//   mouse   on a Mac: AppKit NSEvent local monitor (buttons, raw deltas, scroll); elsewhere GCMouse and
//           UIKit pointer events. Cursor position from hover.
//   cursor  Cursor.lockState == Locked -> hidden, dissociated cursor (Mac) / UIKit pointer lock
// BW_MOUSE_SCALE scales mouse deltas (default 1 = points, like the macOS player).
import GameController
import UIKit
import UIKit.UIGestureRecognizerSubclass

enum KeyCode {
    static let mouse0: Int32 = 323, mouse1: Int32 = 324, mouse2: Int32 = 325
    static let escape: Int32 = 27, enter: Int32 = 13, leftShift: Int32 = 304
}

enum InputShim {
    // ------------------------------------------------------------------ the player's InputManager
    // field offsets (6000.3.17f1 iOS player; from InputBindings::GetMouse* / InputEndFrame)
    private static let mouseDeltaOffset = 0xa8    // float x, y   (zeroed by InputEndFrame every frame)
    private static let mouseScrollOffset = 0xb0   // float x, y   (zeroed by InputEndFrame every frame)
    private static let mousePosOffset = 0xb8      // float x, y   (pixels, origin bottom-left)

    private static func field(_ offset: Int) -> UnsafeMutablePointer<Float> {
        (Engine_GetInputManager() + offset).assumingMemoryBound(to: Float.self)
    }

    /// Mouse movement (also the touch controls' look-drag: the game's mouse-look binding). Unity "Mouse Y"
    /// is up-positive.
    static func addMouseDelta(_ dx: Float, _ dy: Float) {
        let d = field(mouseDeltaOffset)
        d[0] += dx; d[1] += dy
    }

    static func addScroll(_ dx: Float, _ dy: Float) {
        let s = field(mouseScrollOffset)
        s[0] += dx; s[1] += dy
    }

    /// Mouse position in the view's pixels, origin bottom-left
    static func setMousePosition(_ x: Float, _ y: Float) {
        let (sx, sy) = viewToScreen(x, y)
        let p = field(mousePosOffset)
        p[0] = sx; p[1] = sy
    }

    /// Unity's screen coordinates differ from the view's pixels when the game renders at a lower
    /// resolution (Screen.SetResolution scales the rendered image to the view): convert view pixels to them.
    static func viewToScreen(_ x: Float, _ y: Float) -> (Float, Float) {
        guard let v = UnityGetGLView() else { return (x, y) }
        let s = v.contentScaleFactor, w = Float(v.bounds.width * s), h = Float(v.bounds.height * s)
        guard w > 0, h > 0 else { return (x, y) }
        return (x * Float(Engine_ScreenWidth()) / w, y * Float(Engine_ScreenHeight()) / h)
    }

    // ------------------------------------------------------------------ keys
    private static var down = Set<Int32>()

    static func setKey(_ code: Int32, _ pressed: Bool) {
        guard code > 0 else { return }
        if pressed { down.insert(code) } else { down.remove(code) }
        UnitySetKeyboardKeyState(code, pressed ? 1 : 0)
    }

    private static func releaseAll() { for k in down { setKey(k, false) } }

    /// HID usage -> Unity KeyCode
    static func unityKey(_ hid: Int) -> Int32 {
        switch hid {
        case 0x04...0x1D: return Int32(UInt8(ascii: "a")) + Int32(hid - 0x04)
        case 0x1E...0x26: return Int32(UInt8(ascii: "1")) + Int32(hid - 0x1E)
        case 0x3A...0x45: return 282 + Int32(hid - 0x3A)   // F1..F12
        case 0x68...0x6A: return 294 + Int32(hid - 0x68)   // F13..F15
        case 0x59...0x61: return 257 + Int32(hid - 0x59)   // Keypad1..9
        default: break
        }
        let table: [Int: Int32] = [
            0x27: 48, 0x28: 13, 0x29: 27, 0x2A: 8, 0x2B: 9, 0x2C: 32, 0x2D: 45, 0x2E: 61, 0x2F: 91,
            0x30: 93, 0x31: 92, 0x32: 92, 0x33: 59, 0x34: 39, 0x35: 96, 0x36: 44, 0x37: 46,
            0x38: 47, 0x39: 301, 0x46: 316, 0x47: 302, 0x48: 19, 0x49: 277, 0x4A: 278, 0x4B: 280,
            0x4C: 127, 0x4D: 279, 0x4E: 281, 0x4F: 275, 0x50: 276, 0x51: 274, 0x52: 273, 0x53: 300,
            0x54: 267, 0x55: 268, 0x56: 269, 0x57: 270, 0x58: 271, 0x62: 256, 0x63: 266, 0x64: 92,
            0x67: 272,
            0xE0: 306, 0xE1: 304, 0xE2: 308, 0xE3: 310, 0xE4: 305, 0xE5: 303, 0xE6: 307, 0xE7: 309,
        ]
        return table[hid] ?? 0
    }

    private static func hook(keyboard: GCKeyboard) {
        keyboard.keyboardInput?.keyChangedHandler = { _, _, code, pressed in
            TouchControls.noteInput(.keyboardMouse)
            setKey(unityKey(code.rawValue), pressed)
        }
    }

    /// Hardware keys through the responder chain (UIPress has the HID usage and proper key-up)
    fileprivate static func handle(presses: Set<UIPress>, down pressed: Bool) {
        TouchControls.noteInput(.keyboardMouse)
        for p in presses {
            guard let key = p.key else { continue }
            let code = unityKey(key.keyCode.rawValue)
            setKey(code, pressed)
            // typed characters -> IMGUI event queue (Event.PopEvent; used by IMGUI and TMP_InputField on desktop)
            if pressed, !key.characters.isEmpty {
                let cmd = UIKeyCommand(input: key.characters, modifierFlags: key.modifierFlags, action: #selector(NSObject.description))
                UnitySendKeyboardCommand(cmd, code)
            }
        }
    }

    private static func installPresses(_ view: UIView) {
        guard let cls = object_getClass(view) else { return }
        let began: @convention(block) (AnyObject, Set<UIPress>, UIPressesEvent?) -> Void = { _, p, _ in handle(presses: p, down: true) }
        let ended: @convention(block) (AnyObject, Set<UIPress>, UIPressesEvent?) -> Void = { _, p, _ in handle(presses: p, down: false) }
        let canBecomeFirst: @convention(block) (AnyObject) -> Bool = { _ in true }
        class_replaceMethod(cls, #selector(UIResponder.pressesBegan(_:with:)), imp_implementationWithBlock(began), "v@:@@")
        class_replaceMethod(cls, #selector(UIResponder.pressesEnded(_:with:)), imp_implementationWithBlock(ended), "v@:@@")
        class_replaceMethod(cls, #selector(UIResponder.pressesCancelled(_:with:)), imp_implementationWithBlock(ended), "v@:@@")
        class_replaceMethod(cls, #selector(getter: UIResponder.canBecomeFirstResponder), imp_implementationWithBlock(canBecomeFirst), "B@:")
        view.becomeFirstResponder()
    }

    // ------------------------------------------------------------------ mouse
    private static var mouseScale: Float = 1
    private static var gcMouseMoved = false
    private static var appKitMouse = false   // NSEvent monitor active (preferred mouse source on a Mac)

    private static func hook(mouse: GCMouse) {
        guard let mi = mouse.mouseInput else { return }
        mi.mouseMovedHandler = { _, dx, dy in
            gcMouseMoved = true
            if !appKitMouse { addMouseDelta(dx * mouseScale, dy * mouseScale) }   // GCMouse y is up-positive, like "Mouse Y"
        }
        func button(_ b: GCControllerButtonInput?, _ code: Int32) {
            b?.pressedChangedHandler = { _, _, p in if !appKitMouse { setKey(code, p) } }
        }
        button(mi.leftButton, KeyCode.mouse0)
        button(mi.rightButton, KeyCode.mouse1)
        button(mi.middleButton, KeyCode.mouse2)
        for (i, b) in (mi.auxiliaryButtons ?? []).prefix(4).enumerated() { button(b, 326 + Int32(i)) }
        mi.scroll.valueChangedHandler = { _, x, y in if !appKitMouse { addScroll(x, y) } }
    }

    // Pointer position/deltas from UIKit. GCMouse only sees real HID devices, so UIKit is the fallback for
    // deltas (used until GCMouse has reported movement) and the only source of the absolute cursor position.
    private static var lastPixel: CGPoint?

    fileprivate static func pointer(at p: CGPoint, in v: UIView) {
        let s = v.contentScaleFactor
        let px = CGPoint(x: p.x * s, y: (v.bounds.height - p.y) * s)
        setMousePosition(Float(px.x), Float(px.y))
        if let last = lastPixel, !gcMouseMoved, !appKitMouse {
            addMouseDelta(Float(px.x - last.x) / Float(s) * mouseScale, Float(px.y - last.y) / Float(s) * mouseScale)
        }
        lastPixel = px
    }

    fileprivate static func pointerLeft() { lastPixel = nil }

    /// Indirect-pointer (mouse/trackpad) touches: the button mask -> Mouse0/1/2, and the position while dragging
    fileprivate static func pointer(touches: Set<UITouch>, event: UIEvent?, in view: UIView, ended: Bool) {
        for t in touches where t.type == .indirectPointer {
            if !appKitMouse {
                var m = ended ? [] : (event?.buttonMask ?? [])
                if !ended && m.isEmpty { m = .primary }
                setKey(KeyCode.mouse0, m.contains(.primary))
                setKey(KeyCode.mouse1, m.contains(.secondary))
                setKey(KeyCode.mouse2, m.contains(UIEvent.ButtonMask.button(3)))
            }
            pointer(at: t.location(in: view), in: view)
        }
    }

    // ------------------------------------------------------------------ AppKit mouse (Mac)
    // iOS apps on a Mac run inside AppKit. UIKit only delivers a mouse-button touch once the button is
    // released (AppKit tracks the click first), so for desktop semantics tap the NSEvent stream directly
    // through a local event monitor (objc runtime; no AppKit linkage needed).
    private enum NSEventType {
        static let lDown = 1, lUp = 2, rDown = 3, rUp = 4, moved = 5, lDrag = 6, rDrag = 7, scroll = 22, oDown = 25, oUp = 26, oDrag = 27
    }

    private static func handle(appKitEvent object: AnyObject) {
        TouchControls.noteInput(.keyboardMouse)
        let e = unsafeBitCast(object, to: (any BWAppKitEvent).self)
        let t = Int(e.type)
        switch t {
        case NSEventType.lDown, NSEventType.lUp: setKey(KeyCode.mouse0, t == NSEventType.lDown)
        case NSEventType.rDown, NSEventType.rUp: setKey(KeyCode.mouse1, t == NSEventType.rDown)
        case NSEventType.oDown, NSEventType.oUp:
            let b = e.buttonNumber   // 2 = middle, 3.. = extra
            if (2...6).contains(b) { setKey(KeyCode.mouse0 + Int32(b), t == NSEventType.oDown) }
        case NSEventType.moved, NSEventType.lDrag, NSEventType.rDrag, NSEventType.oDrag:
            addMouseDelta(Float(e.deltaX) * mouseScale, -Float(e.deltaY) * mouseScale)   // AppKit: down-positive
        case NSEventType.scroll:
            let k: Float = e.hasPreciseScrollingDeltas ? 0.1 : 1   // trackpad pixels -> wheel "lines", like the macOS player
            addScroll(Float(e.scrollingDeltaX) * k, Float(e.scrollingDeltaY) * k)
        default: break
        }
    }

    private static func installAppKitMonitor() {
        guard let cls = NSClassFromString("NSEvent"),
              let m = class_getClassMethod(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")) else { return }
        typealias Add = @convention(c) (AnyClass, Selector, UInt64, @escaping @convention(block) (AnyObject) -> AnyObject?) -> AnyObject?
        let types = [NSEventType.lDown, NSEventType.lUp, NSEventType.rDown, NSEventType.rUp, NSEventType.moved, NSEventType.lDrag,
                     NSEventType.rDrag, NSEventType.scroll, NSEventType.oDown, NSEventType.oUp, NSEventType.oDrag]
        let mask = types.reduce(UInt64(0)) { $0 | (1 << UInt64($1)) }
        let monitor = unsafeBitCast(method_getImplementation(m), to: Add.self)(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:"), mask) { e in
            handle(appKitEvent: e)
            return e
        }
        appKitMouse = monitor != nil
    }

    // ------------------------------------------------------------------ cursor lock
    private(set) static var cursorLocked = false
    private static var appActive = true

    private static func installPointerLock(_ vc: UIViewController) {
        let prefers: @convention(block) (AnyObject) -> Bool = { _ in cursorLocked }
        var cls: AnyClass? = object_getClass(vc)
        while let c = cls, c != UIViewController.self {
            class_replaceMethod(c, #selector(getter: UIViewController.prefersPointerLocked), imp_implementationWithBlock(prefers), "B@:")
            cls = class_getSuperclass(c)
        }
    }

    // UIKit pointer lock only engages for full-screen iPad apps, so on a Mac lock the way the macOS player
    // does: dissociate the cursor from mouse movement (raw deltas keep coming from NSEvent) and hide it.
    private static let associateMouse: (@convention(c) (Int32) -> Int32)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGAssociateMouseAndMouseCursorPosition").map { unsafeBitCast($0, to: (@convention(c) (Int32) -> Int32).self) }
    private static var cursorHidden = false

    private static func applyMacCursorLock(_ lock: Bool) {
        _ = associateMouse?(lock ? 0 : 1)
        if let cursor = NSClassFromString("NSCursor") as AnyObject?, lock != cursorHidden {
            _ = cursor.perform(NSSelectorFromString(lock ? "hide" : "unhide"))
            cursorHidden = lock
        }
    }

    private static let getLockState = Il2Cpp.method(Il2Cpp.klass(Il2Cpp.core, "UnityEngine", "Cursor"), "get_lockState", 0)

    private static func pollCursorState() {
        // the player turns touches into Mouse0 every frame; on a Mac the buttons come from AppKit instead
        if appKitMouse { setTouchMouseSimulation(false) }
        let want = Il2Cpp.unbox(Il2Cpp.invoke(getLockState), Int32(0)) == 1   // CursorLockMode.Locked
        guard want != cursorLocked else { return }
        cursorLocked = want
        UnityGetGLViewController()?.setNeedsUpdateOfPrefersPointerLocked()
        if appActive { applyMacCursorLock(want) }
    }

    // ------------------------------------------------------------------ Unity's UI and touches
    // Input.mousePresent: iOS reports no mouse, so the game's UI (Rewired's input module) ignores mouse
    // input. Report one while a pointer is in use: the external-display trackpad, or a connected mouse
    // (see MouseCursor.swift).
    static var trackpadActive = false
    fileprivate static var mousePresent: (@convention(c) () -> Bool)?

    static func registerIcalls() {
        mousePresent = Icall.wrap("UnityEngine.Input::GetMousePresentInternal") {
            InputShim.trackpadActive || GCMouse.current != nil || (InputShim.mousePresent?() ?? false)
        }
    }

    private static let setSimulateMouse = Il2Cpp.method(Il2Cpp.klass("UnityEngine.InputLegacyModule", "UnityEngine", "Input"), "set_simulateMouseWithTouches", 1)

    /// Unity turns touches into mouse clicks/drags; off while the touch controls own the screen
    static func setTouchMouseSimulation(_ on: Bool) {
        Il2Cpp.invoke(setSimulateMouse, nil, value: on)
    }

    // ------------------------------------------------------------------ start-up
    private static let hoverTarget = HoverTarget()

    private static func attach(view: UIView, controller vc: UIViewController) {
        DeviceTuning.start()
        let hover = UIHoverGestureRecognizer(target: hoverTarget, action: #selector(HoverTarget.hover(_:)))
        hover.cancelsTouchesInView = false
        view.addGestureRecognizer(hover)
        view.addGestureRecognizer(PointerObserver())
        installPresses(view)
        TouchControls.attach(to: view)
        FoldLayout.attach(to: view)
        ExternalDisplay.register(with: vc)
        MouseCursor.start()
        installPointerLock(vc)
        pollCursorState()
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            pollCursorState()
            if let vc = UnityGetGLViewController() { ExternalDisplay.register(with: vc) }   // follows Unity replacing its view controller
        }
    }

    static func start() {
        if let s = getenv("BW_MOUSE_SCALE") { mouseScale = Float(atof(s)) }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { n in
            if let kb = n.object as? GCKeyboard { hook(keyboard: kb) }
        }
        nc.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { n in
            if let m = n.object as? GCMouse { hook(mouse: m) }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            releaseAll()
            appActive = false
            if cursorLocked { applyMacCursorLock(false) }   // give the cursor back while in the background
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            appActive = true
            if cursorLocked { applyMacCursorLock(true) }
        }
        SoftwareKeyboard.start()
        installAppKitMonitor()
        if let kb = GCKeyboard.coalesced { hook(keyboard: kb) }
        GCMouse.mice().forEach { hook(mouse: $0) }
        // attach to the Unity view once it exists
        DispatchQueue.main.async {
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { t in
                guard let view = UnityGetGLView(), let vc = UnityGetGLViewController() else { return }
                t.invalidate()
                attach(view: view, controller: vc)
            }
        }
    }
}

private final class HoverTarget: NSObject {
    @objc func hover(_ g: UIHoverGestureRecognizer) {
        guard let view = g.view else { return }
        if g.state == .ended || g.state == .cancelled { InputShim.pointerLeft(); return }
        InputShim.pointer(at: g.location(in: view), in: view)
    }
}

/// Observes indirect-pointer touches without interfering with Unity's own touch handling
private final class PointerObserver: UIGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
    }
    private func apply(_ touches: Set<UITouch>, _ event: UIEvent?, ended: Bool) {
        if let view { InputShim.pointer(touches: touches, event: event, in: view, ended: ended) }
    }
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent) { apply(t, e, ended: false) }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent) { apply(t, e, ended: false) }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent) { apply(t, e, ended: true); state = .failed }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent) { apply(t, e, ended: true); state = .failed }
    override func canPrevent(_ g: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by g: UIGestureRecognizer) -> Bool { false }
}

/// Whether the software keyboard is on screen, judged by how much of the screen it covers: with a hardware
/// keyboard iOS still announces a "keyboard" (a small bar, or nothing visible at all). The touch controls
/// hide while it is up (they would cover the input bar's buttons), and on a foldable the game stays above it.
enum SoftwareKeyboard {
    private(set) static var visible = false

    fileprivate static func start() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { n in
            let frame = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
            let screen = (n.object as? UIScreen ?? UnityGetGLView()?.window?.screen ?? UIScreen.main).bounds
            visible = frame.intersection(screen).height > 150
        }
        nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in visible = false }
    }
}

/// The software keyboard's input was confirmed (Done button / Return; trampoline Keyboard.mm). The desktop
/// game sends a chat message or a post on the Enter key, not on the keyboard's "done" status: press it.
@_cdecl("ShimKeyboardSubmitted")
public func shimKeyboardSubmitted() {
    InputShim.setKey(KeyCode.enter, true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { InputShim.setKey(KeyCode.enter, false) }   // held for a few frames
}
