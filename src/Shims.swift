// Runtime shims that bridge the macOS build's expectations onto Unity's iOS player, and the two entry
// points the player calls: RegisterFeatures() and ShimOverrideInternalCalls().
import AVFoundation
import UIKit

let isMac = ProcessInfo.processInfo.isiOSAppOnMac

// called from the player's RegisterFeatures() (C++) during framework warm-up, before the engine starts
@_cdecl("_Z16RegisterFeaturesv")
public func registerFeatures() {
    configureOpenSSLTrust()
    InputShim.start()
    requestMicrophoneAccess()
    observeAudioSession()
    registerDynamicAudioPlugins()
}

// called at the end of RegisterAllStrippedInternalCalls (generated IcallRegistration.cpp), after the
// engine registered its own, before any game code runs
@_cdecl("ShimOverrideInternalCalls")
public func shimOverrideInternalCalls() {
    Icall.add("UnityEngine.Screen::GetMainWindowDisplayInfo_Injected", mainWindowDisplayInfo)
    DeviceTuning.registerIcalls()
    InputShim.registerIcalls()
    getPlatform = Icall.wrap("UnityEngine.Application::get_platform", shimGetPlatform)
}

/// Internal-call registration with C function pointers
enum Icall {
    static func add<F>(_ name: String, _ fn: F) {
        il2cpp_add_internal_call(name, unsafeBitCast(fn, to: UnsafeRawPointer.self))
    }
    /// Replaces an icall with `fn` and returns the original (nil, and nothing replaced, if it doesn't exist)
    static func wrap<F>(_ name: String, _ fn: F) -> F? {
        guard let orig = il2cpp_resolve_icall(name) else { return nil }
        add(name, fn)
        return unsafeBitCast(orig, to: F.self)
    }
}

// ---------------------------------------------------------------------------------------------
// Native audio plugins. On macOS Unity discovers AudioPlugin*.bundle at startup; the iOS player only
// knows statically registered ones, so load the (retagged) bundle and hand its entry point over.
private func registerDynamicAudioPlugins() {
    guard let frameworks = Bundle.main.privateFrameworksPath else { return }
    for name in ["AudioPluginDissonance"] {
        let handle = dlopen((frameworks as NSString).appendingPathComponent(name), RTLD_NOW | RTLD_GLOBAL)
        if let sym = handle.flatMap({ dlsym($0, "UnityGetAudioEffectDefinitions") }) {
            UnityRegisterAudioPlugin(unsafeBitCast(sym, to: GetAudioEffectDefinitionsFn.self))
        } else {
            NSLog("[shim] audio plugin %@ unavailable: %s", name, dlerror())
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Microphone.Start blocks the main thread until the permission prompt is answered; ask asynchronously
// at launch instead (voice chat), so gameplay never freezes on it.
private func requestMicrophoneAccess() {
    if #available(iOS 17.0, *) {
        AVAudioApplication.requestRecordPermission { _ in }
    } else {
        AVAudioSession.sharedInstance().requestRecordPermission { _ in }
    }
}

// ---------------------------------------------------------------------------------------------
// While the microphone is in use FMOD switches the audio session to PlayAndRecord, which iOS routes to
// the earpiece. Unity's "Force iOS Speakers when Recording" player setting would add DefaultToSpeaker,
// but the game's player settings are the macOS ones. Add it (and high-quality Bluetooth output) whenever
// the session is in PlayAndRecord; headphones still take precedence over the speaker.
private func keepSpeakerOutput() {
    let session = AVAudioSession.sharedInstance()
    guard session.category == .playAndRecord else { return }
    let want = session.categoryOptions.union([.defaultToSpeaker, .allowBluetoothA2DP])
    if want != session.categoryOptions { try? session.setCategory(session.category, mode: session.mode, options: want) }
}

private func observeAudioSession() {
    if isMac { return }
    // a category change is reported as a route change
    NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
        keepSpeakerOutput()
    }
}

// ---------------------------------------------------------------------------------------------
// The iOS EOS SDK's OpenSSL has its build machine's cert.pem path compiled in, so libwebsockets (EOS
// lobbies / Connect Messaging) trusts no root CA and fails with "self signed certificate in certificate
// chain". Point OpenSSL at the CA bundle shipped in the app.
private func configureOpenSSLTrust() {
    if let pem = Bundle.main.path(forResource: "cacert", ofType: "pem"), getenv("SSL_CERT_FILE") == nil {
        setenv("SSL_CERT_FILE", pem, 1)
    }
}

// ---------------------------------------------------------------------------------------------
// Application.platform: passed through unchanged (IPhonePlayer). The wrapper only marks the first managed
// call after player data is loaded and before the first level, which is where the device tuning hooks in.
private var getPlatform: (@convention(c) () -> Int32)?
private let shimGetPlatform: @convention(c) () -> Int32 = {
    DeviceTuning.early()
    return getPlatform?() ?? 0
}

// Screen.mainWindowDisplayInfo is desktop-only and missing from the iOS player (the game reads it in
// BaseManager.Awake). Fill UnityEngine.DisplayInfo for the device screen; value-type field offsets from
// il2cpp metadata include the 16-byte object header.
private func setField<T>(_ klass: RawPtr, _ base: RawPtr, _ name: String, _ value: T) {
    guard let f = il2cpp_class_get_field_from_name(klass, name) else { return }
    (base + il2cpp_field_get_offset(f) - 16).storeBytes(of: value, as: T.self)
}

private func fieldBase(_ klass: RawPtr, _ base: RawPtr, _ name: String) -> RawPtr? {
    il2cpp_class_get_field_from_name(klass, name).map { base + il2cpp_field_get_offset($0) - 16 }
}

private let mainWindowDisplayInfo: @convention(c) (RawPtr?) -> Void = { out in
    guard let out, let info = Il2Cpp.klass(Il2Cpp.core, "UnityEngine", "DisplayInfo") else { return }
    let screen = UIScreen.main
    let nb = screen.nativeBounds   // portrait pixels
    let w = Int32(max(nb.width, nb.height)), h = Int32(min(nb.width, nb.height))
    setField(info, out, "handle", UInt64(0))
    setField(info, out, "width", w)
    setField(info, out, "height", h)
    if let rate = Il2Cpp.klass(Il2Cpp.core, "UnityEngine", "RefreshRate"), let rr = fieldBase(info, out, "refreshRate") {
        setField(rate, rr, "numerator", UInt32(screen.maximumFramesPerSecond))
        setField(rate, rr, "denominator", UInt32(1))
    }
    if let rect = Il2Cpp.klass(Il2Cpp.core, "UnityEngine", "RectInt"), let wa = fieldBase(info, out, "workArea") {
        setField(rect, wa, "m_XMin", Int32(0))
        setField(rect, wa, "m_YMin", Int32(0))
        setField(rect, wa, "m_Width", w)
        setField(rect, wa, "m_Height", h)
    }
    setField(info, out, "name", il2cpp_string_new(UIDevice.current.model))
}
