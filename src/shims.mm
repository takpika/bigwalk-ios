// Runtime shims that bridge the macOS build's expectations onto Unity's iOS player.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include "il2cpp_helpers.h"

extern "C" void il2cpp_add_internal_call(const char* name, const void* method);
extern "C" void* il2cpp_resolve_icall(const char* name);
extern "C" void DeviceTuningEarly();
extern "C" void DeviceTuningRegisterIcalls();
extern "C" void InputShimRegisterIcalls();
extern "C" void InputShimInit();

// ---------------------------------------------------------------------------------------------
// Native audio plugins. On macOS Unity discovers AudioPlugin*.bundle at startup; the iOS player only
// knows statically registered ones, so load the (retagged) bundle and hand its entry point over.
struct UnityAudioEffectDefinition;
typedef int (*GetAudioEffectDefinitionsFn)(UnityAudioEffectDefinition***);
extern "C" void UnityRegisterAudioPlugin(GetAudioEffectDefinitionsFn fn);

static void RegisterDynamicAudioPlugins()
{
    NSString* fw = NSBundle.mainBundle.privateFrameworksPath;
    for (NSString* name in @[@"AudioPluginDissonance"])
    {
        void* h = dlopen([fw stringByAppendingPathComponent: name].UTF8String, RTLD_NOW | RTLD_GLOBAL);
        auto fn = h ? (GetAudioEffectDefinitionsFn)dlsym(h, "UnityGetAudioEffectDefinitions") : nullptr;
        if (fn) UnityRegisterAudioPlugin(fn);
        else NSLog(@"[shim] audio plugin %@ unavailable: %s", name, dlerror());
    }
}

// ---------------------------------------------------------------------------------------------
// Microphone.Start blocks the main thread until the permission prompt is answered; ask
// asynchronously at launch instead (voice chat), so gameplay never freezes on it.
static void RequestMicrophoneAccess()
{
    if (@available(iOS 17.0, *)) [AVAudioApplication requestRecordPermissionWithCompletionHandler: ^(BOOL) {}];
    else [AVAudioSession.sharedInstance requestRecordPermission: ^(BOOL) {}];
}

// ---------------------------------------------------------------------------------------------
// While the microphone is in use FMOD switches the audio session to PlayAndRecord, which iOS routes to
// the earpiece. Unity's "Force iOS Speakers when Recording" player setting would add DefaultToSpeaker,
// but the game's player settings are the macOS ones. Add it (and high-quality Bluetooth output) whenever
// the session is in PlayAndRecord; headphones still take precedence over the speaker.
static void KeepSpeakerOutput()
{
    AVAudioSession* session = AVAudioSession.sharedInstance;
    if (![session.category isEqualToString: AVAudioSessionCategoryPlayAndRecord]) return;
    AVAudioSessionCategoryOptions want = session.categoryOptions | AVAudioSessionCategoryOptionDefaultToSpeaker
                                       | AVAudioSessionCategoryOptionAllowBluetoothA2DP;
    if (want != session.categoryOptions)
        [session setCategory: session.category mode: session.mode options: want error: nil];
}

static void ObserveAudioSession()
{
    if (NSProcessInfo.processInfo.isiOSAppOnMac) return;
    // a category change is reported as a route change
    [NSNotificationCenter.defaultCenter addObserverForName: AVAudioSessionRouteChangeNotification object: nil
                                                     queue: NSOperationQueue.mainQueue usingBlock: ^(NSNotification*) { KeepSpeakerOutput(); }];
}

// ---------------------------------------------------------------------------------------------
// The iOS EOS SDK's OpenSSL has its build machine's cert.pem path compiled in, so libwebsockets
// (EOS lobbies / Connect Messaging) trusts no root CA and fails with "self signed certificate in
// certificate chain". Point OpenSSL at the CA bundle shipped in the app.
static void ConfigureOpenSSLTrust()
{
    NSString* pem = [NSBundle.mainBundle pathForResource: @"cacert" ofType: @"pem"];
    if (pem && !getenv("SSL_CERT_FILE")) setenv("SSL_CERT_FILE", pem.UTF8String, 1);
}

// ---------------------------------------------------------------------------------------------
// Internal-call overrides (registered right after the engine's own, before any game code runs)

// Application.platform: passed through unchanged (IPhonePlayer). The wrapper only marks the first
// managed call after player data is loaded and before the first level, which is where the device
// tuning hooks in.
static int (*o_Application_get_platform)();
static int Shim_Application_get_platform() { DeviceTuningEarly(); return o_Application_get_platform(); }

// Screen.mainWindowDisplayInfo is desktop-only and missing from the iOS player (the game reads it in
// BaseManager.Awake). Fill UnityEngine.DisplayInfo for the device screen; value-type field offsets
// from il2cpp metadata include the 16-byte object header.
static void SetField(void* klass, void* base, const char* name, const void* v, size_t n)
{
    if (void* f = il2cpp_class_get_field_from_name(klass, name)) memcpy((char*)base + il2cpp_field_get_offset(f) - 16, v, n);
}
static void Shim_Screen_GetMainWindowDisplayInfo_Injected(void* out)
{
    void* diK = il2::Klass(il2::Core(), "UnityEngine", "DisplayInfo");
    void* rrK = il2::Klass(il2::Core(), "UnityEngine", "RefreshRate");
    void* riK = il2::Klass(il2::Core(), "UnityEngine", "RectInt");
    if (!diK) return;
    CGRect nb = UIScreen.mainScreen.nativeBounds;   // portrait pixels
    int w = (int)MAX(nb.size.width, nb.size.height), h = (int)MIN(nb.size.width, nb.size.height), zero = 0;
    uint64_t handle = 0;
    SetField(diK, out, "handle", &handle, 8);
    SetField(diK, out, "width", &w, 4);
    SetField(diK, out, "height", &h, 4);
    if (void* f = il2cpp_class_get_field_from_name(diK, "refreshRate"); f && rrK)
    {
        char* rr = (char*)out + il2cpp_field_get_offset(f) - 16;
        uint32_t num = (uint32_t)UIScreen.mainScreen.maximumFramesPerSecond, den = 1;
        SetField(rrK, rr, "numerator", &num, 4);
        SetField(rrK, rr, "denominator", &den, 4);
    }
    if (void* f = il2cpp_class_get_field_from_name(diK, "workArea"); f && riK)
    {
        char* wa = (char*)out + il2cpp_field_get_offset(f) - 16;
        SetField(riK, wa, "m_XMin", &zero, 4);
        SetField(riK, wa, "m_YMin", &zero, 4);
        SetField(riK, wa, "m_Width", &w, 4);
        SetField(riK, wa, "m_Height", &h, 4);
    }
    void* name = il2cpp_string_new(UIDevice.currentDevice.model.UTF8String);
    SetField(diK, out, "name", &name, sizeof(void*));
}

// called at the end of RegisterAllStrippedInternalCalls (IcallRegistration.cpp)
extern "C" void ShimOverrideInternalCalls()
{
    il2cpp_add_internal_call("UnityEngine.Screen::GetMainWindowDisplayInfo_Injected", (const void*)Shim_Screen_GetMainWindowDisplayInfo_Injected);
    DeviceTuningRegisterIcalls();
    InputShimRegisterIcalls();
    if ((o_Application_get_platform = (int (*)())il2cpp_resolve_icall("UnityEngine.Application::get_platform")))
        il2cpp_add_internal_call("UnityEngine.Application::get_platform", (const void*)Shim_Application_get_platform);
}

// ---------------------------------------------------------------------------------------------
// called from RegisterFeatures() during framework warm-up, before the engine starts
extern "C" void ShimRegisterFeatures()
{
    ConfigureOpenSSLTrust();
    InputShimInit();
    RequestMicrophoneAccess();
    ObserveAudioSession();
    RegisterDynamicAudioPlugins();
}
