// Tuning for running the desktop build on an iPhone / iPad:
//   - texture mip limit: desktop textures don't fit the per-app memory budget. Applied before the
//     first level loads and held fixed afterwards: re-uploading every texture at runtime briefly
//     doubles texture memory, which is what got the app killed when changing graphics quality.
//   - landscape only: the game's player settings carry Unity's default (portrait) iOS orientation.
// BW_TEX_MIP_LIMIT / Info.plist BWTextureMipLimit override the limit (default 2 on devices, 0 on a Mac);
// BW_KEEP_ORIENTATION=1 leaves orientation alone.
#import <Foundation/Foundation.h>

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
static void W_setGlobalMip(int v) { o_setGlobalMip(ClampMip(v)); }
static void W_setMasterLimit(int v) { o_setMasterLimit(ClampMip(v)); }
static void W_setQuality(int level, bool expensive) { o_setQuality(level, expensive); EnforceMipLimit(); }

extern "C" void DeviceTuningRegisterIcalls()
{
    struct { const char* name; void** orig; void* wrap; } hooks[] = {
        {"UnityEngine.QualitySettings::set_globalTextureMipmapLimit", (void**)&o_setGlobalMip, (void*)W_setGlobalMip},
        {"UnityEngine.QualitySettings::set_masterTextureLimit", (void**)&o_setMasterLimit, (void*)W_setMasterLimit},
        {"UnityEngine.QualitySettings::SetQualityLevel", (void**)&o_setQuality, (void*)W_setQuality},
    };
    for (auto& h : hooks)
        if ((*h.orig = il2cpp_resolve_icall(h.name))) il2cpp_add_internal_call(h.name, h.wrap);
}
