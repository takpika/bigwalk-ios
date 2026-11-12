// Tuning for running the desktop build on an iPhone / iPad:
//   - texture mip limit: desktop textures don't fit the per-app memory budget. Applied before the
//     first level loads and held fixed afterwards: re-uploading every texture at runtime briefly
//     doubles texture memory, which is what got the app killed when changing graphics quality.
//   - landscape only: the game's player settings carry Unity's default (portrait) iOS orientation.
// BW_TEX_MIP_LIMIT / Info.plist BWTextureMipLimit override the limit (default 2 on devices, 0 on a Mac);
// BW_KEEP_ORIENTATION=1 leaves orientation alone.
//   - resolution: the game's settings offer Screen.resolutions, which the iOS player reports as just the
//     native size. Offer steps of it (100/85/70/50 %, same aspect) for the screen the game is on. A chosen
//     size (Screen.SetResolution) lowers Unity's view's contentScaleFactor, so the drawable is that size
//     and iOS scales it to the screen with filtering (otherwise the view keeps a native-size drawable and
//     the lower-resolution image is stretched into it unfiltered).
//   - frame rate: the iOS player runs at 30 fps unless Application.targetFrameRate is set, which the game
//     never does (desktop players go by vSync), and it honours QualitySettings.vSyncCount, which the
//     game's quality levels set to 2 (every other refresh: 30 fps). iOS always syncs to the display, so
//     vSyncCount is kept at 0 and an unset frame rate (-1) means the display's maximum.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

static bool IsRealDevice() { return !NSProcessInfo.processInfo.isiOSAppOnMac; }

// Engine icall implementations (the managed setter was stripped from the game's assemblies)
int QualitySettings_Get_Custom_PropGlobalTextureMipmapLimit();
void QualitySettings_Set_Custom_PropGlobalTextureMipmapLimit(int);
enum EnabledOrientation : int {};   // 1 portrait, 2 upside down, 4 landscape left, 8 landscape right
void Screen_CUSTOM_SetOrientationEnabled(EnabledOrientation orientation, unsigned char enabled);
void Screen_CUSTOM_RequestOrientation(ScreenOrientation orientation);   // ScreenOrientation: UnityInterface.h

static void ForceLandscape()
{
    if (!IsRealDevice() || getenv("BW_KEEP_ORIENTATION")) return;
    Screen_CUSTOM_SetOrientationEnabled((EnabledOrientation)4, 1);
    Screen_CUSTOM_SetOrientationEnabled((EnabledOrientation)8, 1);
    Screen_CUSTOM_SetOrientationEnabled((EnabledOrientation)1, 0);
    Screen_CUSTOM_SetOrientationEnabled((EnabledOrientation)2, 0);
    Screen_CUSTOM_RequestOrientation((ScreenOrientation)5);   // AutoRotation within the enabled set
}

int Application_Get_Custom_PropTargetFrameRate();
void Application_Set_Custom_PropTargetFrameRate(int fps);
void QualitySettings_Set_Custom_PropVSyncCount(int count);

static int DisplayMaxFPS() { return (int)MAX(UIScreen.mainScreen.maximumFramesPerSecond, 30); }
static int ResolveFrameRate(int requested) { return requested > 0 ? requested : DisplayMaxFPS(); }

// Screen.resolutions: Unity's BlittableArrayWrapper { data, size, mode }; mode 2 = native memory the
// managed side copies and doesn't free (see Marshalling::BlittableArrayMarshaller::Unmarshal).
struct BlittableArrayWrapper { void* data; int32_t size; int32_t mode; };
struct ResolutionEntry { int32_t width, height; uint32_t refreshNumerator, refreshDenominator; };
extern "C" UIView* UnityGetGLView();

static void Shim_Screen_get_resolutions(BlittableArrayWrapper* out)
{
    static ResolutionEntry list[4];
    UIView* view = UnityGetGLView();
    CGFloat scale = (view.window.screen ?: UIScreen.mainScreen).nativeScale;   // the screen's full resolution
    CGSize points = view ? view.bounds.size : UIScreen.mainScreen.bounds.size;
    int w = (int)MAX(points.width, points.height) * scale, h = (int)MIN(points.width, points.height) * scale;
    uint32_t hz = (uint32_t)(view.window.screen ?: UIScreen.mainScreen).maximumFramesPerSecond;
    const double steps[4] = { 0.5, 0.7, 0.85, 1.0 };   // ascending, like Unity's list
    for (int i = 0; i < 4; ++i)
        list[i] = { (int32_t)lround(w * steps[i] / 2) * 2, (int32_t)lround(h * steps[i] / 2) * 2, hz, 1 };
    out->data = list;
    out->size = 4;
    out->mode = 2;
}

struct RefreshRate { uint32_t numerator, denominator; };
enum FullscreenMode : int {};
static void (*o_setResolution)(int, int, FullscreenMode, const RefreshRate*);
static void W_setResolution(int w, int h, FullscreenMode mode, const RefreshRate* rate)
{
    UIView* view = UnityGetGLView();
    if (view && view.bounds.size.width > 0 && w > 0)
    {
        CGFloat native = (view.window.screen ?: UIScreen.mainScreen).nativeScale;
        CGFloat points = MAX(view.bounds.size.width, view.bounds.size.height);
        view.contentScaleFactor = MIN(MAX(MAX(w, h) / points, 0.25), native);
    }
    o_setResolution(w, h, mode, rate);
}

static int g_mipLimit = 0;
static void ResolveMipLimit()
{
    static bool done = false;
    if (done) return;
    done = true;
    const char* env = getenv("BW_TEX_MIP_LIMIT");
    NSNumber* plist = [NSBundle.mainBundle objectForInfoDictionaryKey: @"BWTextureMipLimit"];
    g_mipLimit = env ? atoi(env) : plist ? plist.intValue : (IsRealDevice() ? 2 : 0);
}

// On a device the limit is fixed; on a Mac it is only a floor.
static int ClampMip(int v)
{
    ResolveMipLimit();
    return (IsRealDevice() && g_mipLimit > 0) ? g_mipLimit : MAX(v, g_mipLimit);
}

static void EnforceMipLimit()
{
    int cur = QualitySettings_Get_Custom_PropGlobalTextureMipmapLimit();
    if (int want = ClampMip(cur); want != cur) QualitySettings_Set_Custom_PropGlobalTextureMipmapLimit(want);
}

// The first managed call after player data (QualitySettings) is loaded and before the game loads
// its first level comes through our Application.platform icall (shims.mm), which calls this.
extern "C" void DeviceTuningEarly()
{
    static bool done = false;
    if (done) return;
    done = true;
    ForceLandscape();
    EnforceMipLimit();
    Application_Set_Custom_PropTargetFrameRate(ResolveFrameRate(Application_Get_Custom_PropTargetFrameRate()));
    QualitySettings_Set_Custom_PropVSyncCount(0);
}

// Once the Unity view exists (re-applies orientation after the view controller is up).
extern "C" void DeviceTuningStart()
{
    ForceLandscape();
    EnforceMipLimit();
}

// Keep the limit when the game applies its own graphics settings.
extern "C" void* il2cpp_resolve_icall(const char*);
extern "C" void il2cpp_add_internal_call(const char*, const void*);
static void (*o_setGlobalMip)(int);
static void (*o_setMasterLimit)(int);
static void (*o_setQuality)(int, bool);
static void (*o_setTargetFrameRate)(int);
static void W_setTargetFrameRate(int fps) { o_setTargetFrameRate(ResolveFrameRate(fps)); }
static void W_setGlobalMip(int v) { o_setGlobalMip(ClampMip(v)); }
static void W_setMasterLimit(int v) { o_setMasterLimit(ClampMip(v)); }
static void W_setQuality(int level, bool expensive)
{
    o_setQuality(level, expensive);
    EnforceMipLimit();
    QualitySettings_Set_Custom_PropVSyncCount(0);   // the level brings its own vSyncCount
}
static void (*o_setVSyncCount)(int);
static void W_setVSyncCount(int) { o_setVSyncCount(0); }

extern "C" void DeviceTuningRegisterIcalls()
{
    struct { const char* name; void** orig; void* wrap; } hooks[] = {
        {"UnityEngine.QualitySettings::set_globalTextureMipmapLimit", (void**)&o_setGlobalMip, (void*)W_setGlobalMip},
        {"UnityEngine.QualitySettings::set_masterTextureLimit", (void**)&o_setMasterLimit, (void*)W_setMasterLimit},
        {"UnityEngine.QualitySettings::SetQualityLevel", (void**)&o_setQuality, (void*)W_setQuality},
        {"UnityEngine.Application::set_targetFrameRate", (void**)&o_setTargetFrameRate, (void*)W_setTargetFrameRate},
        {"UnityEngine.QualitySettings::set_vSyncCount", (void**)&o_setVSyncCount, (void*)W_setVSyncCount},
    };
    for (auto& h : hooks)
        if ((*h.orig = il2cpp_resolve_icall(h.name))) il2cpp_add_internal_call(h.name, h.wrap);
    if (IsRealDevice())   // a Mac window has the desktop's real choices
    {
        il2cpp_add_internal_call("UnityEngine.Screen::get_resolutions_Injected", (const void*)Shim_Screen_get_resolutions);
        if ((o_setResolution = (void (*)(int, int, FullscreenMode, const RefreshRate*))il2cpp_resolve_icall("UnityEngine.Screen::SetResolution_Injected")))
            il2cpp_add_internal_call("UnityEngine.Screen::SetResolution_Injected", (const void*)W_setResolution);
    }
}
