// Foldable iPhone (iPhone Duo), inner screen in portrait (fold horizontal: the laptop orientation): the
// game takes the upper half and the touch controls the lower half, folded or flat. When it is folded (the
// laptop posture: half open, lower half on the table) and the game wants touches (menus: cursor free, no
// physical controller), the game slides down into the lower half, where it can be touched, and back up
// when play resumes, the device is opened flat or the software keyboard comes up (it takes the lower half). There is no trackpad here.
//
// The hinge's status comes from UIHingeInteraction, the fold from the screen's division region
// (UIView.reservedRegions(kind: .division)). Portrait is allowed while the inner screen is in use (hinge
// partially or fully open): it is landscape with the fold vertical (book), so the fold is horizontal in
// portrait. Folded shut (the outer screen) the game stays landscape. iOS 27.1 and later.
import GameController
import SwiftUI
import UIKit

enum FoldLayout {
    /// The touch controls' area while the game is split around the fold (nil: the whole screen)
    static var controlsArea: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return Laptop.split?.bottom
    }

    static func attach(to view: UIView) {
        guard !isMac, #available(iOS 27.1, *) else { return }
        Laptop.attach(to: view)
    }
}

/// Behind the game while it is split: the fold band, and the half the game isn't in
struct FoldBackdrop: View {
    var body: some View { Color.ink.ignoresSafeArea() }
}

@available(iOS 27.1, *)
private enum Laptop {
    static var hinge = UIHinge.Status.unknown
    static var split: (top: CGRect, bottom: CGRect)?
    static var gameDown = false
    static var backdrop: UIHostingController<FoldBackdrop>?
    static var portraitAllowed = false
    static var lastWhy = ""

    static func attach(to view: UIView) {
        view.addInteraction(UIHingeInteraction { _, update in
            let status = update.hinge?.status ?? .unknown
            if status != hinge { NSLog("[shim] hinge: status %d, angle %.0f°", status.rawValue, (update.hinge?.angle ?? 0) * 180 / .pi) }
            hinge = status
            Laptop.update()
        })
        // the fold's region has no change notification (it moves with rotation): poll
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in Laptop.update() }
    }

    private static func allowPortrait(_ on: Bool) {
        guard on != portraitAllowed, !isMac, getenv("BW_KEEP_ORIENTATION") == nil else { return }
        portraitAllowed = on
        Engine_SetOrientationEnabled(1, on ? 1 : 0)
        Engine_SetOrientationEnabled(2, on ? 1 : 0)
        Engine_RequestOrientation(5)   // AutoRotation within the enabled set
        UnityGetGLViewController()?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    /// The inner screen is in use
    private static var open: Bool { hinge == .partiallyOpen || hinge == .fullyOpen }

    /// The halves above and below a horizontal fold, in `root`'s coordinates. The fold's region may be
    /// inactive while the device is flat, so inactive ones count too; without one, the middle of a portrait
    /// inner screen.
    private static func halves(of root: UIView) -> (top: CGRect, bottom: CGRect)? {
        let b = root.bounds
        guard open, b.height > b.width else { return nil }
        let regions = root.reservedRegions(kind: .division, options: .includeInactive).filter { $0.frame.width > $0.frame.height }
        let fold = (regions.first(where: \.isActive) ?? regions.first)?.frame ?? CGRect(x: 0, y: b.midY, width: b.width, height: 0)
        let top = CGRect(x: 0, y: 0, width: b.width, height: max(fold.minY, 0))
        let bottom = CGRect(x: 0, y: fold.maxY, width: b.width, height: max(b.height - fold.maxY, 0))
        return top.height > 100 && bottom.height > 100 ? (top, bottom) : nil
    }

    /// Where the game goes: the same size in both halves (so sliding doesn't resize it), against the fold
    private static func gameFrame(_ s: (top: CGRect, bottom: CGRect), down: Bool) -> CGRect {
        let h = min(s.top.height, s.bottom.height)
        return down ? CGRect(x: 0, y: s.bottom.minY, width: s.bottom.width, height: h)
                    : CGRect(x: 0, y: s.top.maxY - h, width: s.top.width, height: h)
    }

    static func update() {
        allowPortrait(open)
        guard let gl = UnityGetGLView(), let root = gl.superview else { return }
        let next = ExternalDisplay.isActive ? nil : halves(of: root)
        // slide down only in the laptop posture (folded); flat, the upper half can be touched where it is
        let down = next != nil && hinge == .partiallyOpen && !InputShim.cursorLocked && !TouchControls.hasPhysicalController
            && !SoftwareKeyboard.visible   // it takes the lower half: the game stays above it
        if next != nil {
            let pads = GCController.controllers().map { "\($0.vendorName ?? "?")/\($0.productCategory)\($0.extendedGamepad != nil ? "+gamepad" : "")" }
            let why = "hinge \(hinge.rawValue), keyboard \(SoftwareKeyboard.visible), cursor locked \(InputShim.cursorLocked), controller \(TouchControls.hasPhysicalController) \(pads)"
            if why != lastWhy { NSLog("[shim] fold split: game %@ (%@)", down ? "down" : "up", why); lastWhy = why }
        }

        defer { if split != nil { keepAspect(gl) } }
        switch (split, next) {
        case (nil, nil):
            return
        case (nil, let s?):   // into the split
            split = s
            gameDown = down
            let backdrop = self.backdrop ?? UIHostingController(rootView: FoldBackdrop())
            self.backdrop = backdrop
            backdrop.view.frame = root.bounds
            backdrop.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            root.insertSubview(backdrop.view, at: 0)
            gl.autoresizingMask = []
            gl.frame = gameFrame(s, down: down)
            gl.layoutIfNeeded()
            clearRequestedResolution(gl)
            NSLog("[shim] fold split: game %@, controls %@", NSCoder.string(for: gl.frame), NSCoder.string(for: s.bottom))
            TouchControls.layoutChanged()
        case (_?, nil):       // out of it: the game takes the whole screen again
            split = nil
            gameDown = false
            backdrop?.view.removeFromSuperview()
            gl.frame = root.bounds
            gl.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            gl.layoutIfNeeded()
            ExternalDisplay.useFullResolution(gl, gl.window?.screen ?? UIScreen.main)
            NSLog("[shim] fold split ended")
            TouchControls.layoutChanged()
        case (let old?, let s?):
            if old != s {      // rotated / fold moved
                split = s
                gameDown = down
                gl.frame = gameFrame(s, down: down)
                clearRequestedResolution(gl)
                TouchControls.layoutChanged()
            } else if down != gameDown {   // menus <-> play: slide the game between the halves
                gameDown = down
                UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction]) {
                    gl.frame = gameFrame(s, down: down)
                }
            }
        }
    }
}

/// No requested rendering size while split: Unity then renders at the size of its view's drawable (the
/// resolution setting lowers the view's contentScaleFactor, DeviceTuning.swift). A requested size can't take
/// the game's landscape-shaped area here: Unity turns any requested size portrait while the interface is
/// portrait (TweakExtentsForOrientation in the iOS player), which squashed the picture into the half.
@available(iOS 27.1, *)
func clearRequestedResolution(_ gl: UIView) {
    var rate = BWRefreshRate(numerator: UInt32((gl.window?.screen ?? UIScreen.main).maximumFramesPerSecond), denominator: 1)
    Engine_SetResolution(0, 0, 1 /* FullScreenWindow */, &rate)
}

/// Unity's rendering size in the shape of the game's area: checked while split, in case something requests a
/// size again (logged once per change of shape)
@available(iOS 27.1, *)
private var lastMismatch: (Int32, Int32)?
@available(iOS 27.1, *)
private func keepAspect(_ gl: UIView) {
    let w = gl.bounds.width * gl.contentScaleFactor, h = gl.bounds.height * gl.contentScaleFactor
    let sw = Engine_ScreenWidth(), sh = Engine_ScreenHeight()
    guard w > 0, h > 0, sw > 0, sh > 0, abs(Double(sw) / Double(sh) - Double(w / h)) > 0.02 else { lastMismatch = nil; return }
    if lastMismatch.map({ $0 != (sw, sh) }) ?? true {
        NSLog("[shim] fold split: rendering %dx%d for a %.0fx%.0f area: clearing the requested size", sw, sh, w, h)
        lastMismatch = (sw, sh)
        clearRequestedResolution(gl)
    }
}

private func != (a: (top: CGRect, bottom: CGRect), b: (top: CGRect, bottom: CGRect)) -> Bool {
    a.top != b.top || a.bottom != b.bottom
}
