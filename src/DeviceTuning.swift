// Tuning for running the desktop build on an iPhone / iPad:
//   - texture mip limit: desktop textures don't fit the per-app memory budget. Applied before the first
//     level loads and held fixed afterwards: re-uploading every texture at runtime briefly doubles
//     texture memory, which is what got the app killed when changing graphics quality.
//   - landscape only: the game's player settings carry Unity's default (portrait) iOS orientation.
//   - resolution: the game's settings offer Screen.resolutions, which the iOS player reports as just the
//     native size. Offer steps of it (100/85/70/50 %, same aspect) for the screen the game is on. A chosen
//     size (Screen.SetResolution) lowers Unity's view's contentScaleFactor, so the drawable is that size
//     and iOS scales it to the screen with filtering (otherwise the view keeps a native-size drawable and
//     the lower-resolution image is stretched into it unfiltered).
//   - frame rate: the iOS player runs at 30 fps unless Application.targetFrameRate is set, which the game
//     never does (desktop players go by vSync), and it honours QualitySettings.vSyncCount, which the
//     game's quality levels set to 2 (every other refresh: 30 fps). iOS always syncs to the display, so
//     vSyncCount is kept at 0 and an unset frame rate (-1) means the display's maximum.
// BW_TEX_MIP_LIMIT / Info.plist BWTextureMipLimit override the limit (default 2 on devices, 0 on a Mac);
// BW_KEEP_ORIENTATION=1 leaves orientation alone.
import UIKit

enum DeviceTuning {
    private static var earlyDone = false

    /// The first managed call after player data (QualitySettings) is loaded and before the game loads its
    /// first level comes through the Application.platform icall (Shims.swift), which calls this.
    static func early() {
        if earlyDone { return }
        earlyDone = true
        forceLandscape()
        enforceMipLimit()
        Engine_SetTargetFrameRate(resolveFrameRate(Engine_GetTargetFrameRate()))
        Engine_SetVSyncCount(0)
    }

    /// Once the Unity view exists (re-applies orientation after the view controller is up)
    static func start() {
        forceLandscape()
        enforceMipLimit()
        restoreResolution()
    }

    // ------------------------------------------------------------------ orientation
    private static func forceLandscape() {
        if isMac || getenv("BW_KEEP_ORIENTATION") != nil { return }
        Engine_SetOrientationEnabled(4, 1)
        Engine_SetOrientationEnabled(8, 1)
        Engine_SetOrientationEnabled(1, 0)
        Engine_SetOrientationEnabled(2, 0)
        Engine_RequestOrientation(5)   // AutoRotation within the enabled set
    }

    // ------------------------------------------------------------------ frame rate
    fileprivate static func resolveFrameRate(_ requested: Int32) -> Int32 {
        requested > 0 ? requested : Int32(max(UIScreen.main.maximumFramesPerSecond, 30))
    }

    // ------------------------------------------------------------------ texture mip limit
    private static let mipLimit: Int32 = {
        if let env = getenv("BW_TEX_MIP_LIMIT") { return Int32(atoi(env)) }
        if let plist = Bundle.main.object(forInfoDictionaryKey: "BWTextureMipLimit") as? NSNumber { return plist.int32Value }
        return isMac ? 0 : 2
    }()

    /// On a device the limit is fixed; on a Mac it is only a floor.
    fileprivate static func clampMip(_ v: Int32) -> Int32 {
        (!isMac && mipLimit > 0) ? mipLimit : max(v, mipLimit)
    }

    fileprivate static func enforceMipLimit() {
        let cur = Engine_GetGlobalTextureMipmapLimit()
        let want = clampMip(cur)
        if want != cur { Engine_SetGlobalTextureMipmapLimit(want) }
    }

    // ------------------------------------------------------------------ icalls
    typealias IntSetter = @convention(c) (Int32) -> Void
    fileprivate static var setGlobalMip: IntSetter?
    fileprivate static var setMasterLimit: IntSetter?
    fileprivate static var setTargetFrameRate: IntSetter?
    fileprivate static var setVSyncCount: IntSetter?
    fileprivate static var setQuality: (@convention(c) (Int32, Bool) -> Void)?
    fileprivate static var setResolution: (@convention(c) (Int32, Int32, Int32, UnsafePointer<BWRefreshRate>?) -> Void)?

    static func registerIcalls() {
        // keep the limit, the frame rate and vSync off when the game applies its own graphics settings
        setGlobalMip = Icall.wrap("UnityEngine.QualitySettings::set_globalTextureMipmapLimit") { DeviceTuning.setGlobalMip?(DeviceTuning.clampMip($0)) }
        setMasterLimit = Icall.wrap("UnityEngine.QualitySettings::set_masterTextureLimit") { DeviceTuning.setMasterLimit?(DeviceTuning.clampMip($0)) }
        setTargetFrameRate = Icall.wrap("UnityEngine.Application::set_targetFrameRate") { DeviceTuning.setTargetFrameRate?(DeviceTuning.resolveFrameRate($0)) }
        setVSyncCount = Icall.wrap("UnityEngine.QualitySettings::set_vSyncCount") { _ in DeviceTuning.setVSyncCount?(0) }
        setQuality = Icall.wrap("UnityEngine.QualitySettings::SetQualityLevel") { level, expensive in
            DeviceTuning.setQuality?(level, expensive)
            DeviceTuning.enforceMipLimit()
            Engine_SetVSyncCount(0)   // the level brings its own vSyncCount
        }
        if !isMac {   // a Mac window has the desktop's real choices
            Icall.add("UnityEngine.Screen::get_resolutions_Injected", getResolutions)
            setResolution = Icall.wrap("UnityEngine.Screen::SetResolution_Injected") { w, h, mode, rate in
                DeviceTuning.gameSetResolution(w, h, mode, rate)
            }
        }
    }

    // ------------------------------------------------------------------ resolution
    // The game's settings offer Screen.resolutions: steps of the screen the game is on (fractions of its
    // native resolution). A chosen one is kept as that fraction: rendered through the view's
    // contentScaleFactor, in the shape of the area the game is in now (the game re-applies its size after the
    // area changed shape, e.g. the foldable's split or rotation, which would otherwise squash the picture),
    // and saved: desktop players save it themselves (the game relies on that), the iOS player doesn't.
    private static let steps: [CGFloat] = [0.5, 0.7, 0.85, 1.0]   // ascending, like Unity's list
    private static let savedFractionKey = "BWResolutionFraction"

    /// Pixels of an area at a scale: the same rounding for the offered sizes and the applied ones, so the
    /// game finds its choice in the list (2556x1179, not 1180)
    private static func pixels(_ size: CGSize, _ scale: CGFloat) -> (Int32, Int32) {
        (Int32((size.width * scale).rounded()), Int32((size.height * scale).rounded()))
    }

    private static func nativeScale(_ view: UIView) -> CGFloat { (view.window?.screen ?? UIScreen.main).nativeScale }

    /// Renders the game at `fraction` of the native resolution
    private static func apply(fraction: CGFloat, to view: UIView, mode: Int32, rate: UnsafePointer<BWRefreshRate>?) {
        let scale = nativeScale(view) * fraction
        view.contentScaleFactor = scale
        if FoldLayout.controlsArea != nil {   // split: no requested size (FoldLayout.swift), the scale is enough
            setResolution?(0, 0, mode, rate)
            return
        }
        let (w, h) = pixels(view.bounds.size, scale)
        setResolution?(w, h, mode, rate)
    }

    fileprivate static func gameSetResolution(_ w: Int32, _ h: Int32, _ mode: Int32, _ rate: UnsafePointer<BWRefreshRate>?) {
        guard let view = UnityGetGLView(), view.bounds.width > 0, view.bounds.height > 0, w > 0, h > 0 else {
            setResolution?(w, h, mode, rate)
            return
        }
        let longSide = max(view.bounds.width, view.bounds.height) * nativeScale(view)
        var fraction = min(max(CGFloat(max(w, h)) / longSide, 0.25), 1)
        if let step = steps.first(where: { abs($0 - fraction) < 0.01 }) { fraction = step }   // one of ours
        NSLog("[shim] SetResolution %dx%d from the game: %.0f%%", w, h, fraction * 100)
        UserDefaults.standard.set(Double(fraction), forKey: savedFractionKey)
        apply(fraction: fraction, to: view, mode: mode, rate: rate)
    }

    /// The saved choice, once the view exists (DeviceTuning.start)
    private static func restoreResolution() {
        guard !isMac, let view = UnityGetGLView(), view.bounds.width > 0 else { return }
        let fraction = CGFloat(UserDefaults.standard.double(forKey: savedFractionKey))
        guard fraction > 0, fraction < 0.999 else { return }
        NSLog("[shim] restoring the resolution: %.0f%%", fraction * 100)
        var rate = BWRefreshRate(numerator: UInt32((view.window?.screen ?? UIScreen.main).maximumFramesPerSecond), denominator: 1)
        apply(fraction: fraction, to: view, mode: 1 /* FullScreenWindow */, rate: &rate)
    }

    // Screen.resolutions: Unity's BlittableArrayWrapper { data, size, mode }; mode 2 = native memory the
    // managed side copies and doesn't free (see Marshalling::BlittableArrayMarshaller::Unmarshal).
    // An entry: width, height, refresh numerator, denominator.
    private static let resolutionList = UnsafeMutablePointer<Int32>.allocate(capacity: 4 * 4)
    private static let getResolutions: @convention(c) (RawPtr?) -> Void = { out in
        guard let out else { return }
        let view = UnityGetGLView()
        let screen = view?.window?.screen ?? UIScreen.main
        let points = view?.bounds.size ?? UIScreen.main.bounds.size
        let landscape = CGSize(width: max(points.width, points.height), height: min(points.width, points.height))
        for (i, step) in DeviceTuning.steps.enumerated() {
            let (w, h) = DeviceTuning.pixels(landscape, screen.nativeScale * step)
            let e = DeviceTuning.resolutionList + i * 4
            e[0] = w
            e[1] = h
            e[2] = Int32(screen.maximumFramesPerSecond)
            e[3] = 1
        }
        out.storeBytes(of: RawPtr(DeviceTuning.resolutionList), as: RawPtr.self)
        out.storeBytes(of: Int32(4), toByteOffset: 8, as: Int32.self)
        out.storeBytes(of: Int32(2), toByteOffset: 12, as: Int32.self)
    }
}
