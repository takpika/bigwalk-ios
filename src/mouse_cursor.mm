// Mouse pointer support for the game's menus.
//
// The game's UI (Rewired's input module) takes two pointers: Unity's mouse position, and the game's own
// virtual pointer (a Rewired PlayerMouse, which the game draws as its cursor and moves with the mouse's
// movement). For the mouse to count at all, Unity has to report one (Input.mousePresent, overridden in
// input_shim.mm) and, on touch devices, the module needs allowMouseInputIfTouchSupported, which the game
// leaves off.
//
// The game's cursor is set to follow the hardware pointer, but Rewired only does that when it assigned the
// mouse to the player at start, which on iOS it doesn't (no mouse then): left alone, the cursor sits in
// the middle of the screen. Where no system pointer exists (the trackpad on the iPhone while the game is
// on an external display), the pointer position is tracked here from the movement, reported as Unity's
// mouse position, and put on the game's cursor every frame. iPad and Mac report their pointer's position
// through hover (input_shim.mm).
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#include "il2cpp_helpers.h"

extern "C" UIView* UnityGetGLView();
extern "C" void InputShimSetMousePosition(float x, float y);   // view pixels
extern "C" void InputShimViewToScreen(float* x, float* y);
extern "C" void InputShimAddMouseDelta(float dx, float dy);
extern "C" bool InputShimCursorLocked();

static bool g_trackpad = false;   // external-display trackpad in use

// A mouse on an iPhone only works through AssistiveTouch, which shows its own pointer and turns clicks
// into touches, so mice count only on iPad and Mac.
static bool IsPhone()
{
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone && !NSProcessInfo.processInfo.isiOSAppOnMac;
}
static bool MouseInUse() { return GCMouse.current != nil && !IsPhone(); }

// The game is actually on the external display (judged by where Unity's view is, not by a flag)
static bool GameOnExternalDisplay()
{
    if (@available(iOS 16.0, *))
    {
        UIWindowScene* scene = UnityGetGLView().window.windowScene;
        return scene && [scene.session.role isEqualToString: UIWindowSceneSessionRoleExternalDisplayNonInteractive];
    }
    return false;
}
static bool NoSystemPointer() { return g_trackpad && GameOnExternalDisplay(); }

// Pointer position in screen pixels, origin bottom-left (like Input.mousePosition)
static float g_x, g_y;
static bool g_placed = false;

static void ScreenSize(float* w, float* h)
{
    UIView* gl = UnityGetGLView();
    *w = (float)(gl.bounds.size.width * gl.contentScaleFactor);
    *h = (float)(gl.bounds.size.height * gl.contentScaleFactor);
}

// Relative pointer movement from the trackpad (points of the game's screen, y down). Also reported as
// mouse movement: that is how Rewired, and so the game, notices the mouse is in use.
extern "C" void MouseCursorMoveBy(float dx, float dy, bool addDelta)
{
    if (addDelta) InputShimAddMouseDelta(dx, -dy);   // Unity "Mouse Y" is up-positive
    if (!NoSystemPointer()) return;
    float w, h;
    ScreenSize(&w, &h);
    if (!g_placed) { g_x = w / 2; g_y = h / 2; g_placed = true; }
    // movement in 1080p pixels: the same speed relative to any screen, whatever resolution it renders at
    UIView* gl = UnityGetGLView();
    float k = MAX(1.0f, (float)(gl.bounds.size.height * (gl.window.screen ?: UIScreen.mainScreen).nativeScale) / 1080.0f) * (w / (float)(gl.bounds.size.width * (gl.window.screen ?: UIScreen.mainScreen).nativeScale));
    g_x = MIN(MAX(g_x + dx * k, 0), w - 1);
    g_y = MIN(MAX(g_y - dy * k, 0), h - 1);
    InputShimSetMousePosition(g_x, g_y);
}

extern "C" void MouseCursorSetTrackpad(bool on) { g_trackpad = on; g_placed = false; }

static void* FindAll(void* klass)
{
    static void* find = il2::MethodSig(il2::Klass(il2::Core(), "UnityEngine", "Object"), "FindObjectsOfType", 2, "System.Type");
    if (!klass || !find) return nullptr;
    bool includeInactive = false;
    void* a[2] = { il2::TypeObject(klass), &includeInactive };
    return il2::Invoke(find, nullptr, a);
}

// allowMouseInputIfTouchSupported on every UI module: on while a pointer is in use, off otherwise
// (touches would also count as mouse clicks)
static void AllowMouseInUI(bool allow)
{
    static void* moduleK = il2::KlassAnywhere("Rewired.Integration.UnityUI", "RewiredStandaloneInputModule");
    static void* setter = moduleK ? il2::MethodSig(moduleK, "set_allowMouseInputIfTouchSupported", 1, nullptr) : nullptr;
    void* modules = setter ? FindAll(moduleK) : nullptr;
    for (uintptr_t i = 0, n = modules ? il2cpp_array_length(modules) : 0; i < n; ++i)
    {
        void* a[1] = { &allow };
        il2::Invoke(setter, il2::ArrayData(modules)[i], a);
    }
}

// The game's cursor (first active Rewired PlayerMouse component), held through a GC handle; objects
// come and go with scenes.
extern "C" void* il2cpp_gchandle_new(void* obj, bool pinned);   // Il2CppGCHandle: pointer-sized
extern "C" void* il2cpp_gchandle_get_target(void* handle);
extern "C" void il2cpp_gchandle_free(void* handle);
static void* g_playerMouse;
static void SetPlayerMouse(void* obj)
{
    if (g_playerMouse) il2cpp_gchandle_free(g_playerMouse);
    g_playerMouse = obj ? il2cpp_gchandle_new(obj, false) : nullptr;
}
static void FindPlayerMouse()
{
    static void* pmK = il2::KlassAnywhere("Rewired.Components", "PlayerMouse");
    void* mice = FindAll(pmK);
    SetPlayerMouse(mice && il2cpp_array_length(mice) ? il2::ArrayData(mice)[0] : nullptr);
}

// The cursor image: the game's own, its player settings' default cursor. Desktop players hand that
// texture to the OS at start; the iOS player ignores it and never even loads it. Follow the reference in
// the player settings (instance id at PlayerSettings + 0x1bc, hot spot at + 0x1c0, from
// PlayerSettings::Transfer in Unity 6000.3's iOS player), have the engine load the texture from the
// game's data, and encode it to PNG through Unity.
struct EntityId { int32_t value; };
class Object;
class PlayerSettings;
PlayerSettings& GetPlayerSettings();
Object* ReadObjectFromPersistentManager(EntityId id);
namespace Scripting { void* ScriptingWrapperFor(Object* object); }

static void* MethodWithParams(void* klass, const char* name, int argc, const char* p0, const char* p1 = nullptr)
{
    for (void* k = klass; k; k = il2cpp_class_get_parent(k))
    {
        void* it = nullptr;
        while (void* m = il2cpp_class_get_methods(k, &it))
        {
            if (strcmp(il2cpp_method_get_name(m), name) || (int)il2cpp_method_get_param_count(m) != argc) continue;
            if (p0 && strcmp(il2cpp_type_get_name(il2cpp_method_get_param(m, 0)), p0)) continue;
            if (p1 && strcmp(il2cpp_type_get_name(il2cpp_method_get_param(m, 1)), p1)) continue;
            return m;
        }
    }
    return nullptr;
}

// Texture2D -> UIImage through GetPixels32 (EncodeToPNG was stripped from the game's code). Rows come
// bottom-up. nil if the texture isn't CPU-readable.
static UIImage* ImageFromTexture(void* texture)
{
    const char* core = il2::Core();
    void* texK = il2::Klass(core, "UnityEngine", "Texture"), *tex2K = il2::Klass(core, "UnityEngine", "Texture2D");
    static void *getW = MethodWithParams(texK, "get_width", 0, nullptr), *getH = MethodWithParams(texK, "get_height", 0, nullptr);
    static void *getPixels = MethodWithParams(tex2K, "GetPixels32", 0, nullptr);
    if (!texture || !getW || !getH || !getPixels) return nil;
    int w = il2::Unbox<int>(il2::Invoke(getW, texture)), h = il2::Unbox<int>(il2::Invoke(getH, texture));
    bool threw = false;
    void* pixels = il2::Invoke(getPixels, texture, nullptr, &threw);
    if (threw || !pixels || w <= 0 || h <= 0 || il2cpp_array_length(pixels) != (uintptr_t)(w * h)) return nil;
    const uint8_t* src = (const uint8_t*)il2::ArrayData(pixels);   // Color32: r, g, b, a
    NSMutableData* rgba = [NSMutableData dataWithLength: (NSUInteger)w * h * 4];
    for (int y = 0; y < h; ++y) memcpy((uint8_t*)rgba.mutableBytes + (size_t)y * w * 4, src + (size_t)(h - 1 - y) * w * 4, (size_t)w * 4);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)rgba);
    CGImageRef cg = CGImageCreate(w, h, 8, 32, w * 4, cs, kCGBitmapByteOrderDefault | kCGImageAlphaLast, dp, nullptr, false, kCGRenderingIntentDefault);
    UIImage* image = cg ? [UIImage imageWithCGImage: cg] : nil;
    CGImageRelease(cg); CGDataProviderRelease(dp); CGColorSpaceRelease(cs);
    return image;
}

// a CPU-readable copy through the GPU, for a texture that only lives on the GPU
static void* ReadableCopy(void* texture)
{
    const char* core = il2::Core();
    void* texK = il2::Klass(core, "UnityEngine", "Texture"), *tex2K = il2::Klass(core, "UnityEngine", "Texture2D");
    void* rtK = il2::Klass(core, "UnityEngine", "RenderTexture"), *gK = il2::Klass(core, "UnityEngine", "Graphics");
    void *getW = MethodWithParams(texK, "get_width", 0, nullptr), *getH = MethodWithParams(texK, "get_height", 0, nullptr);
    void *getTemp3 = MethodWithParams(rtK, "GetTemporary", 3, "System.Int32"), *getTemp2 = MethodWithParams(rtK, "GetTemporary", 2, "System.Int32");
    void *release = MethodWithParams(rtK, "ReleaseTemporary", 1, nullptr);
    void *getActive = MethodWithParams(rtK, "get_active", 0, nullptr), *setActive = MethodWithParams(rtK, "set_active", 1, nullptr);
    void *blit = MethodWithParams(gK, "Blit", 2, "UnityEngine.Texture", "UnityEngine.RenderTexture");
    void *ctor = MethodWithParams(tex2K, ".ctor", 2, "System.Int32", "System.Int32");
    void *readPixels = MethodWithParams(tex2K, "ReadPixels", 3, "UnityEngine.Rect"), *apply = MethodWithParams(tex2K, "Apply", 0, nullptr);
    if (!texture || !getW || !getH || !(getTemp3 || getTemp2) || !release || !getActive || !setActive || !blit || !ctor || !readPixels || !apply) return nullptr;
    int w = il2::Unbox<int>(il2::Invoke(getW, texture)), h = il2::Unbox<int>(il2::Invoke(getH, texture)), zero = 0;
    if (w <= 0 || h <= 0) return nullptr;
    void* a3[3] = { &w, &h, &zero };
    void* rt = il2::Invoke(getTemp3 ?: getTemp2, nullptr, a3);
    void* a2[2] = { texture, rt };
    il2::Invoke(blit, nullptr, a2);
    void* previous = il2::Invoke(getActive, nullptr);
    void* a1[1] = { rt };
    il2::Invoke(setActive, nullptr, a1);
    void* copy = il2cpp_object_new(tex2K);
    void* size[2] = { &w, &h };
    il2::Invoke(ctor, copy, size);
    float rect[4] = { 0, 0, (float)w, (float)h };
    void* rp[3] = { rect, &zero, &zero };
    il2::Invoke(readPixels, copy, rp);
    il2::Invoke(apply, copy);
    void* prev[1] = { previous };
    il2::Invoke(setActive, nullptr, prev);
    il2::Invoke(release, nullptr, a1);
    return copy;
}

static UIImage* GameCursorImage(CGPoint* hotspot)
{
    char* settings = (char*)&GetPlayerSettings();
    EntityId id = { *(int32_t*)(settings + 0x1bc) };
    *hotspot = CGPointMake(((float*)(settings + 0x1c0))[0], ((float*)(settings + 0x1c0))[1]);
    Object* object = id.value ? ReadObjectFromPersistentManager(id) : nullptr;
    void* texture = object ? Scripting::ScriptingWrapperFor(object) : nullptr;
    UIImage* direct = ImageFromTexture(texture);
    void* copy = direct ? nullptr : ReadableCopy(texture);
    UIImage* image = direct ?: ImageFromTexture(copy);
    return image;
}

static UIImageView* g_cursor;
static bool g_gameImage = false;

// Fallback while the game's texture can't be read: a plain arrow
static UIImage* PlainCursorImage()
{
    UIGraphicsImageRenderer* r = [[UIGraphicsImageRenderer alloc] initWithSize: CGSizeMake(23, 33)];
    return [r imageWithActions: ^(UIGraphicsImageRendererContext* ctx) {
        UIBezierPath* p = [UIBezierPath bezierPath];   // tip at (1,1)
        [p moveToPoint: CGPointMake(1, 1)];
        [p addLineToPoint: CGPointMake(1, 27)];
        [p addLineToPoint: CGPointMake(8, 21)];
        [p addLineToPoint: CGPointMake(13, 32)];
        [p addLineToPoint: CGPointMake(18, 30)];
        [p addLineToPoint: CGPointMake(13, 19)];
        [p addLineToPoint: CGPointMake(22, 19)];
        [p closePath];
        [UIColor.whiteColor setFill]; [p fill];
        [UIColor.blackColor setStroke]; p.lineWidth = 2; [p stroke];
    }];
}

// An image view on top of the game, sized relative to the screen like the desktop cursor
static void DrawCursor(bool show)
{
    UIView* gl = UnityGetGLView();
    UIView* host = gl.superview;
    if (!show || !host) { g_cursor.hidden = YES; return; }
    static CGPoint hotspot;   // in image pixels
    if (!g_cursor)
    {
        g_cursor = [UIImageView new];
        g_cursor.userInteractionEnabled = NO;
        g_cursor.layer.magnificationFilter = kCAFilterLinear;
    }
    static int attempts = 0;
    if (!g_gameImage && attempts++ % 60 == 0)   // about once a second until the game's cursor loads
    {
        CGPoint spot;
        if (UIImage* image = GameCursorImage(&spot)) { g_cursor.image = image; hotspot = spot; g_gameImage = true; }
    }
    if (!g_cursor.image) { g_cursor.image = PlainCursorImage(); hotspot = CGPointMake(1, 1); }
    if (g_cursor.superview != host || host.subviews.lastObject != g_cursor) [host addSubview: g_cursor];   // on top
    CGFloat s = gl.contentScaleFactor;
    UIImage* image = g_cursor.image;
    CGFloat pixels = image.scale;                                                      // image points -> pixels
    // desktop players show the texture's pixels as points: 64 on a ~960-point-high screen
    CGFloat k = pixels * (gl.bounds.size.height / 960.0);                               // image points -> screen points
    CGPoint tip = [gl convertPoint: CGPointMake(g_x / s, gl.bounds.size.height - g_y / s) toView: host];   // pixels, bottom-left -> points
    g_cursor.frame = CGRectMake(tip.x - hotspot.x / pixels * k, tip.y - hotspot.y / pixels * k, image.size.width * k, image.size.height * k);
    g_cursor.hidden = NO;
}

// The pointer position onto the game's cursor (and Unity's mouse position, which other code may move)
static void MoveGameCursor()
{
    static void* pmK = il2::KlassAnywhere("Rewired.Components", "PlayerMouse");
    static void* setPos = pmK ? il2::MethodSig(pmK, "set_screenPosition", 1, nullptr) : nullptr;
    if (!g_placed)
    {
        float w, h;
        ScreenSize(&w, &h);
        g_x = w / 2; g_y = h / 2; g_placed = true;
    }
    InputShimSetMousePosition(g_x, g_y);
    void* mouse = g_playerMouse ? il2cpp_gchandle_get_target(g_playerMouse) : nullptr;
    if (!mouse || !setPos) return;
    float pos[2] = { g_x, g_y };   // Unity screen coordinates (the game may render at a lower resolution)
    InputShimViewToScreen(&pos[0], &pos[1]);
    void* a[1] = { pos };
    bool threw = false;
    il2::Invoke(setPos, mouse, a, &threw);   // throws once the object is destroyed
    if (threw) SetPlayerMouse(nullptr);
}

@interface BWPointerTicker : NSObject
@end
@implementation BWPointerTicker
- (void)tick:(CADisplayLink*)link
{
    static int frame = 0;
    static bool active = false;
    bool pointer = NoSystemPointer() || MouseInUse();
    bool second = frame++ % 60 == 0;
    if (pointer && second) { AllowMouseInUI(true); FindPlayerMouse(); }
    if (pointer != active) { if (!pointer) AllowMouseInUI(false); active = pointer; }
    bool own = pointer && NoSystemPointer();
    if (own) MoveGameCursor();
    DrawCursor(own && !InputShimCursorLocked());
}
@end

extern "C" void MouseCursorStart()
{
    static BWPointerTicker* ticker = [BWPointerTicker new];
    [[CADisplayLink displayLinkWithTarget: ticker selector: @selector(tick:)] addToRunLoop: NSRunLoop.mainRunLoop forMode: NSRunLoopCommonModes];
}
