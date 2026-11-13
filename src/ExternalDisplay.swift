// External display (USB-C / AirPlay): the game fills the external screen and the iPhone becomes the
// controller: the touch controls in play, a trackpad that moves the game's cursor in menus
// (MouseCursor.swift).
//
// iOS hands us the screen instead of mirroring because Info.plist declares a scene for
// UIWindowSceneSessionRoleExternalDisplayNonInteractive with this delegate (iOS 26 and earlier) and
// Unity's view controller registers it as a scene accessory (iOS 27 and later). On connect, Unity's view
// moves into a window on that screen; on disconnect it moves back.
import SwiftUI
import UIKit

// ------------------------------------------------------------------ the iPhone's screen (SwiftUI)
final class PhoneScreenModel: ObservableObject {
    @Published var menu = true   // cursor free: the trackpad; locked (play): the touch controls on top
}

struct PhoneScreen: View {
    @ObservedObject var model: PhoneScreenModel

    var body: some View {
        ZStack {
            Color.ink
            if model.menu {
                TrackpadSurface()
                Text("⌖")
                    .font(.system(size: 64, weight: .light))
                    .foregroundColor(Color.paper.opacity(0.15))
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

/// One finger moves the cursor, tap clicks, press-and-hold then move drags, two fingers scroll. SwiftUI has
/// no two-finger pan, so the gestures are UIKit recognizers on a plain view.
struct TrackpadSurface: UIViewRepresentable {
    func makeCoordinator() -> Trackpad { Trackpad() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        context.coordinator.install(on: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    static func dismantleUIView(_ view: UIView, coordinator: Trackpad) { coordinator.release() }
}

final class Trackpad: NSObject, UIGestureRecognizerDelegate {
    private var dragging = false

    func install(on view: UIView) {
        let move = UIPanGestureRecognizer(target: self, action: #selector(move(_:)))
        move.maximumNumberOfTouches = 1
        move.delegate = self
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scroll(_:)))
        scroll.minimumNumberOfTouches = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 12
        hold.delegate = self
        [move, scroll, tap, hold].forEach(view.addGestureRecognizer)
    }

    /// hold (button down) + move (cursor) = drag
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

    @objc private func move(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: g.view)
        g.setTranslation(.zero, in: g.view)
        let gain = 1.4 + min(hypot(d.x, d.y) / 12, 1.6)   // slow = precise, fast = covers the screen
        MouseCursor.move(by: d.x * gain, d.y * gain)       // moves the game's own cursor
    }

    @objc private func scroll(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: g.view)
        g.setTranslation(.zero, in: g.view)
        InputShim.addScroll(Float(d.x / 20), Float(-d.y / 20))   // finger up = content up, like a trackpad
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        InputShim.setKey(KeyCode.mouse0, true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { InputShim.setKey(KeyCode.mouse0, false) }
    }

    @objc private func hold(_ g: UILongPressGestureRecognizer) {
        if g.state == .began { dragging = true; InputShim.setKey(KeyCode.mouse0, true) }
        else if g.state.rawValue >= UIGestureRecognizer.State.ended.rawValue { release() }
    }

    func release() {
        if dragging { dragging = false; InputShim.setKey(KeyCode.mouse0, false) }
    }
}

// ------------------------------------------------------------------ connect / disconnect
enum ExternalDisplay {
    private static var window: UIWindow?
    private static var phone: UIHostingController<PhoneScreen>?   // takes the game's place on the iPhone
    private static let model = PhoneScreenModel()
    private static weak var home: UIView?                        // where Unity's view lives normally
    private static var homeIndex = 0
    private static var homeScale: CGFloat = 1
    private static var modeTimer: Timer?

    /// Hosts the text-input view for the software keyboard (trampoline Keyboard.mm): the keyboard must be
    /// on the iPhone, not on the non-interactive external screen.
    static var keyboardHostView: UIView? { phone?.view ?? UnityGetGLView() }

    /// The game is on an external display
    static var isActive: Bool { window != nil }

    // The game's resolution setting belongs to the screen it was chosen on (aspect included): when the game
    // moves to another screen, render at that screen's full resolution again (lower steps are offered for
    // it in the settings, DeviceTuning.swift).
    static func useFullResolution(_ gl: UIView, _ screen: UIScreen) {
        var rate = BWRefreshRate(numerator: UInt32(screen.maximumFramesPerSecond), denominator: 1)
        Engine_SetResolution(Int32((gl.bounds.width * screen.nativeScale).rounded()), Int32((gl.bounds.height * screen.nativeScale).rounded()),
                             1 /* FullScreenWindow */, &rate)
    }

    private static func moveGame(to parent: UIView, index: Int, scale: CGFloat) {
        guard let gl = UnityGetGLView() else { return }
        gl.removeFromSuperview()
        parent.insertSubview(gl, at: min(index, parent.subviews.count))
        gl.frame = parent.bounds
        gl.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        gl.contentScaleFactor = scale   // drawable size = bounds x scale
    }

    // Menus (cursor free): the trackpad. Play (cursor locked): the touch controls (TouchControls.swift).
    private static func updateMode() {
        let menu = !InputShim.cursorLocked
        if model.menu != menu { model.menu = menu }
    }

    fileprivate static func attach(_ scene: UIWindowScene) {
        guard let gl = UnityGetGLView(), let parent = gl.superview, window == nil else { return }
        home = parent
        homeIndex = parent.subviews.firstIndex(of: gl) ?? 0
        homeScale = gl.contentScaleFactor

        let phone = UIHostingController(rootView: PhoneScreen(model: model))
        phone.view.frame = parent.bounds
        phone.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.insertSubview(phone.view, at: homeIndex)
        self.phone = phone

        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        let ext = window.rootViewController!.view!
        ext.backgroundColor = .black
        moveGame(to: ext, index: 0, scale: scene.screen.scale)
        ext.layoutIfNeeded()
        useFullResolution(gl, scene.screen)
        window.isHidden = false
        self.window = window
        NSLog("[shim] game moved to the external display (%.0fx%.0f)", ext.bounds.width, ext.bounds.height)
        updateMode()
        modeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in updateMode() }
        InputShim.trackpadActive = true
        MouseCursor.setTrackpad(true)
        TouchControls.setExternalDisplay(true)
    }

    fileprivate static func detach() {
        guard let window else { return }
        modeTimer?.invalidate(); modeTimer = nil
        InputShim.setKey(KeyCode.mouse0, false)   // a drag in progress
        InputShim.trackpadActive = false
        MouseCursor.setTrackpad(false)
        phone?.view.removeFromSuperview()
        phone = nil
        if let home {
            moveGame(to: home, index: homeIndex, scale: homeScale)
            home.layoutIfNeeded()
            if let gl = UnityGetGLView() { useFullResolution(gl, UIScreen.main) }
        }
        window.isHidden = true
        self.window = nil
        TouchControls.setExternalDisplay(false)
    }

    // iOS 27: external display scenes must be registered at runtime as a scene accessory, by a view
    // controller that stays visible on the iPhone: Unity's (its view is the container that keeps Unity's
    // view on the iPhone, see trampoline UnityAppController+ViewHandling.mm). Unity may replace that
    // controller (orientation changes), so this is called periodically and registers with the current one.
    private static weak var registeredWith: UIViewController?
    private static var registration: AnyObject?

    static func register(with vc: UIViewController) {
        guard !isMac, #available(iOS 27.0, *), registeredWith !== vc else { return }
        if let old = registration as? UISceneAccessoryRegistration { registeredWith?.unregisterSceneAccessory(old) }
        registeredWith = vc
        let config = UISceneConfiguration(name: "External Display", sessionRole: .windowExternalDisplayNonInteractive)
        config.delegateClass = ExternalDisplayScene.self
        let r = vc.registerSceneAccessory(UISceneAccessory.externalNonInteractive(sceneConfiguration: config))
        r.isEnabled = true
        registration = r
    }
}

@_cdecl("ShimKeyboardHostView")
public func shimKeyboardHostView() -> UIView? { ExternalDisplay.keyboardHostView }

/// The scene delegate for the external display (named in Info.plist)
@objc(BWExternalDisplayScene)
final class ExternalDisplayScene: UIResponder, UIWindowSceneDelegate {
    private var connected = false

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        // the display may already be connected at launch, before Unity's view exists (a newly connecting
        // scene is still "unattached" here, so don't go by its activation state)
        connected = true
        let wait = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self, weak ws] t in
            guard let ws, self?.connected == true else { t.invalidate(); return }
            guard UnityGetGLView()?.superview != nil else { return }
            t.invalidate()
            ExternalDisplay.attach(ws)
        }
        wait.fire()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        NSLog("[shim] external display disconnected")
        connected = false
        ExternalDisplay.detach()
    }
}
