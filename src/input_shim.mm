// Keyboard and mouse for the iOS player.
//
// The iOS trampoline only sees hardware keys through UIKeyCommand (key-repeat based, no proper
// key-up, often not delivered at all) and the mouse only as touches. The macOS game expects desktop
// semantics (held WASD, raw mouse deltas with a locked cursor), so the player's legacy InputManager
// is fed directly:
//   keys    UIPress (responder chain) + GCKeyboard -> UnitySetKeyboardKeyState; typed characters
//           -> the IMGUI event queue
//   mouse   on a Mac: AppKit NSEvent local monitor (buttons, raw deltas, scroll); elsewhere GCMouse
//           and UIKit pointer events. Cursor position from hover.
//   cursor  Cursor.lockState == Locked -> hidden, dissociated cursor (Mac) / UIKit pointer lock
// BW_MOUSE_SCALE scales mouse deltas (default 1 = points, like the macOS player).
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#include <dlfcn.h>
#include <unordered_set>
#include "il2cpp_helpers.h"

extern "C" void UnitySetKeyboardKeyState(int key, int state);
extern "C" void UnitySendKeyboardCommand(UIKeyCommand* command, int code);
extern "C" UIView* UnityGetGLView();
extern "C" UIViewController* UnityGetGLViewController();
class InputManager;
InputManager& GetInputManager();   // player internal (__Z15GetInputManagerv)

// InputManager field offsets (6000.3.17f1 iOS player; from InputBindings::GetMouse* / InputEndFrame)
static const size_t kMouseDelta = 0xa8;   // float x, y   (zeroed by InputEndFrame every frame)
static const size_t kMouseScroll = 0xb0;  // float x, y   (zeroed by InputEndFrame every frame)
static const size_t kMousePos = 0xb8;     // float x, y   (pixels, origin bottom-left)
static float* IMField(size_t off) { return (float*)((char*)&GetInputManager() + off); }

// ------------------------------------------------------------------ keyboard
static int HidToUnityKey(GCKeyCode hid)
{
    long u = (long)hid;
    if (u >= 0x04 && u <= 0x1D) return 'a' + (int)(u - 0x04);
    if (u >= 0x1E && u <= 0x26) return '1' + (int)(u - 0x1E);
    if (u >= 0x3A && u <= 0x45) return 282 + (int)(u - 0x3A);    // F1..F12
    if (u >= 0x68 && u <= 0x6A) return 294 + (int)(u - 0x68);    // F13..F15
    if (u >= 0x59 && u <= 0x61) return 257 + (int)(u - 0x59);    // Keypad1..9
    switch (u)
    {
        case 0x27: return '0';
        case 0x28: return 13;   case 0x29: return 27;   case 0x2A: return 8;    case 0x2B: return 9;
        case 0x2C: return 32;   case 0x2D: return '-';  case 0x2E: return '=';  case 0x2F: return '[';
        case 0x30: return ']';  case 0x31: return '\\'; case 0x32: return '\\'; case 0x33: return ';';
        case 0x34: return '\''; case 0x35: return '`';  case 0x36: return ',';  case 0x37: return '.';
        case 0x38: return '/';  case 0x39: return 301;  case 0x46: return 316;  case 0x47: return 302;
        case 0x48: return 19;   case 0x49: return 277;  case 0x4A: return 278;  case 0x4B: return 280;
        case 0x4C: return 127;  case 0x4D: return 279;  case 0x4E: return 281;  case 0x4F: return 275;
        case 0x50: return 276;  case 0x51: return 274;  case 0x52: return 273;  case 0x53: return 300;
        case 0x54: return 267;  case 0x55: return 268;  case 0x56: return 269;  case 0x57: return 270;
        case 0x58: return 271;  case 0x62: return 256;  case 0x63: return 266;  case 0x64: return '\\';
        case 0x67: return 272;
        case 0xE0: return 306;  case 0xE1: return 304;  case 0xE2: return 308;  case 0xE3: return 310;
        case 0xE4: return 305;  case 0xE5: return 303;  case 0xE6: return 307;  case 0xE7: return 309;
    }
    return 0;
}

extern "C" void* il2cpp_resolve_icall(const char*);
extern "C" void il2cpp_add_internal_call(const char*, const void*);
extern "C" void TouchControlsNoteInput(int kind);   // touch_controls.mm (2 = keyboard/mouse)
extern "C" void MouseCursorStart();                  // mouse_cursor.mm
static std::unordered_set<int> g_down;
static void SetKey(int code, bool down)
{
    if (code <= 0) return;
    if (down) g_down.insert(code); else g_down.erase(code);
    UnitySetKeyboardKeyState(code, down ? 1 : 0);
}
extern "C" void InputShimSetKey(int code, bool down) { SetKey(code, down); }
// look-drag from the touch controls: same path as mouse movement (game's mouse-look binding)
extern "C" void InputShimAddMouseDelta(float dx, float dy)
{
    float* d = IMField(kMouseDelta);
    d[0] += dx; d[1] += dy;
}
// Input.mousePresent: iOS reports no mouse, so the game's UI (Rewired's input module) ignores mouse
// input. Report one while a pointer is in use: the external-display trackpad, or a connected mouse
// (see mouse_cursor.mm).
static bool g_trackpadActive = false;
static bool (*o_mousePresent)();
static bool Shim_Input_GetMousePresentInternal() { return g_trackpadActive || GCMouse.current != nil || (o_mousePresent && o_mousePresent()); }
extern "C" void InputShimSetTrackpadActive(bool on) { g_trackpadActive = on; }
extern "C" void InputShimRegisterIcalls()
{
    if ((o_mousePresent = (bool (*)())il2cpp_resolve_icall("UnityEngine.Input::GetMousePresentInternal")))
        il2cpp_add_internal_call("UnityEngine.Input::GetMousePresentInternal", (const void*)Shim_Input_GetMousePresentInternal);
}

// Unity's screen coordinates differ from the view's pixels when the game renders at a lower resolution
// (Screen.SetResolution scales the rendered image to the view): convert view pixels to them.
int Screen_Get_Custom_PropWidth();
int Screen_Get_Custom_PropHeight();
extern "C" void InputShimViewToScreen(float* x, float* y)
{
    UIView* v = UnityGetGLView();
    CGFloat s = v.contentScaleFactor, w = v.bounds.size.width * s, h = v.bounds.size.height * s;
    if (w > 0 && h > 0) { *x *= Screen_Get_Custom_PropWidth() / w; *y *= Screen_Get_Custom_PropHeight() / h; }
}

// mouse position in the view's pixels, origin bottom-left (trackpad / drawn cursor: mouse_cursor.mm)
extern "C" void InputShimSetMousePosition(float x, float y)
{
    InputShimViewToScreen(&x, &y);
    float* pos = IMField(kMousePos);
    pos[0] = x; pos[1] = y;
}
extern "C" void InputShimAddScroll(float dx, float dy)
{
    float* s = IMField(kMouseScroll);
    s[0] += dx; s[1] += dy;
}
// Unity turns touches into mouse clicks/drags; off while the touch controls own the screen
extern "C" void InputShimSetTouchMouseSimulation(bool on)
{
    static void* setSim = nullptr;
    if (!setSim) setSim = il2::MethodSig(il2::Klass("UnityEngine.InputLegacyModule", "UnityEngine", "Input"), "set_simulateMouseWithTouches", 1, nullptr);
    if (setSim) { void* a[1] = { &on }; il2::Invoke(setSim, nullptr, a); }
}
static void ReleaseAll()
{
    auto keys = g_down;
    for (int k : keys) SetKey(k, false);
}

static void HookKeyboard(GCKeyboard* kb)
{
    kb.keyboardInput.keyChangedHandler = ^(GCKeyboardInput* input, GCControllerButtonInput* key, GCKeyCode code, BOOL pressed) {
        TouchControlsNoteInput(2);
        SetKey(HidToUnityKey(code), pressed);
    };
}

// ------------------------------------------------------------------ mouse
static float g_mouseScale = 1.0f;
static bool g_gcMouseMoved = false;
static bool g_nsMouse = false;   // NSEvent monitor active (preferred mouse source)
static void HookMouse(GCMouse* mouse)
{
    GCMouseInput* mi = mouse.mouseInput;
    mi.mouseMovedHandler = ^(GCMouseInput* m, float dx, float dy) {
        g_gcMouseMoved = true;
        if (g_nsMouse) return;
        float* d = IMField(kMouseDelta);
        d[0] += dx * g_mouseScale;
        d[1] += dy * g_mouseScale;   // GCMouse y is up-positive, same as Unity "Mouse Y"
    };
    mi.leftButton.pressedChangedHandler = ^(GCControllerButtonInput*, float, BOOL p) { if (!g_nsMouse) SetKey(323, p); };
    mi.rightButton.pressedChangedHandler = ^(GCControllerButtonInput*, float, BOOL p) { if (!g_nsMouse) SetKey(324, p); };
    mi.middleButton.pressedChangedHandler = ^(GCControllerButtonInput*, float, BOOL p) { if (!g_nsMouse) SetKey(325, p); };
    for (NSUInteger i = 0; i < mi.auxiliaryButtons.count && i < 4; ++i)
    {
        int code = 326 + (int)i;
        mi.auxiliaryButtons[i].pressedChangedHandler = ^(GCControllerButtonInput*, float, BOOL p) { if (!g_nsMouse) SetKey(code, p); };
    }
    mi.scroll.valueChangedHandler = ^(GCControllerDirectionPad*, float x, float y) {
        if (g_nsMouse) return;
        float* s = IMField(kMouseScroll);
        s[0] += x; s[1] += y;
    };
}

// Pointer position/deltas from UIKit. GCMouse only sees real HID devices, so UIKit is the
// fallback for deltas (used until GCMouse has reported movement) and the only source of the
// absolute cursor position.
static bool g_havePos = false;
static CGPoint g_lastPx;
static void PointerAt(UIView* v, CGPoint p)
{
    CGFloat s = v.contentScaleFactor;
    CGPoint px = CGPointMake(p.x * s, (v.bounds.size.height - p.y) * s);
    float sx = (float)px.x, sy = (float)px.y;
    InputShimViewToScreen(&sx, &sy);
    float* pos = IMField(kMousePos);
    pos[0] = sx; pos[1] = sy;
    if (g_havePos && !g_gcMouseMoved && !g_nsMouse)
    {
        float* d = IMField(kMouseDelta);
        d[0] += (float)(px.x - g_lastPx.x) / s * g_mouseScale;
        d[1] += (float)(px.y - g_lastPx.y) / s * g_mouseScale;
    }
    g_lastPx = px; g_havePos = true;
}

@interface BWHoverTarget : NSObject
@end
@implementation BWHoverTarget
- (void)hover:(UIHoverGestureRecognizer*)g
{
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) { g_havePos = false; return; }
    PointerAt(g.view, [g locationInView: g.view]);
}
@end
static BWHoverTarget* g_hoverTarget;

// Observes indirect-pointer (mouse/trackpad) touches without interfering with Unity's own
// touch handling: maps the button mask to Mouse0/1/2 and tracks the pointer while dragging.
@interface BWPointerObserver : UIGestureRecognizer
@end
@implementation BWPointerObserver
- (void)apply:(NSSet<UITouch*>*)touches event:(UIEvent*)e ended:(BOOL)ended
{
    for (UITouch* t in touches)
    {
        if (t.type != UITouchTypeIndirectPointer) continue;
        if (g_nsMouse) { PointerAt(self.view, [t locationInView: self.view]); continue; }
        UIEventButtonMask m = ended ? 0 : e.buttonMask;
        if (!ended && m == 0) m = UIEventButtonMaskPrimary;
        SetKey(323, (m & UIEventButtonMaskPrimary) != 0);
        SetKey(324, (m & UIEventButtonMaskSecondary) != 0);
        SetKey(325, (m & (1 << 2)) != 0);
        PointerAt(self.view, [t locationInView: self.view]);
    }
}
- (void)touchesBegan:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self apply: t event: e ended: NO]; }
- (void)touchesMoved:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self apply: t event: e ended: NO]; }
- (void)touchesEnded:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self apply: t event: e ended: YES]; self.state = UIGestureRecognizerStateFailed; }
- (void)touchesCancelled:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self apply: t event: e ended: YES]; self.state = UIGestureRecognizerStateFailed; }
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer*)g { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer*)g { return NO; }
@end

// Hardware keys through the responder chain (UIPress has the HID usage and proper key-up).
static void HandlePresses(NSSet<UIPress*>* presses, bool down)
{
    TouchControlsNoteInput(2);
    for (UIPress* p in presses)
    {
        if (!p.key) continue;
        int uk = HidToUnityKey((GCKeyCode)p.key.keyCode);
        SetKey(uk, down);
        // typed characters -> IMGUI event queue (Event.PopEvent; used by IMGUI and TMP_InputField on desktop)
        if (down && p.key.characters.length)
        {
            UIKeyCommand* cmd = [UIKeyCommand keyCommandWithInput: p.key.characters modifierFlags: p.key.modifierFlags action: @selector(description)];
            UnitySendKeyboardCommand(cmd, uk);
        }
    }
}
static void BW_pressesBegan(id self, SEL _cmd, NSSet* p, UIPressesEvent* e) { HandlePresses(p, true); }
static void BW_pressesEnded(id self, SEL _cmd, NSSet* p, UIPressesEvent* e) { HandlePresses(p, false); }
static BOOL BW_canBecomeFirstResponder(id self, SEL _cmd) { return YES; }
static void InstallPresses(UIView* view)
{
    Class c = [view class];
    class_replaceMethod(c, @selector(pressesBegan:withEvent:), (IMP)BW_pressesBegan, "v@:@@");
    class_replaceMethod(c, @selector(pressesEnded:withEvent:), (IMP)BW_pressesEnded, "v@:@@");
    class_replaceMethod(c, @selector(pressesCancelled:withEvent:), (IMP)BW_pressesEnded, "v@:@@");
    class_replaceMethod(c, @selector(canBecomeFirstResponder), (IMP)BW_canBecomeFirstResponder, "B@:");
    [view becomeFirstResponder];
}

// ------------------------------------------------------------------ AppKit mouse
// iOS apps on a Mac run inside AppKit (UINSApplication). UIKit only delivers a mouse-button touch
// once the button is released (AppKit tracks the click first), so for desktop semantics tap the
// NSEvent stream directly via a local event monitor (objc runtime; no AppKit linkage needed).

enum { kLDown = 1, kLUp = 2, kRDown = 3, kRUp = 4, kMoved = 5, kLDrag = 6, kRDrag = 7, kScroll = 22, kODown = 25, kOUp = 26, kODrag = 27 };
static void HandleNSEvent(id e)
{
    TouchControlsNoteInput(2);
    unsigned long type = ((unsigned long (*)(id, SEL))objc_msgSend)(e, sel_getUid("type"));
    auto dbl = [&](const char* sel) { return ((double (*)(id, SEL))objc_msgSend)(e, sel_getUid(sel)); };
    switch (type)
    {
        case kLDown: SetKey(323, true); break;
        case kLUp: SetKey(323, false); break;
        case kRDown: SetKey(324, true); break;
        case kRUp: SetKey(324, false); break;
        case kODown: case kOUp: {
            long b = ((long (*)(id, SEL))objc_msgSend)(e, sel_getUid("buttonNumber"));  // 2 = middle, 3.. = extra
            if (b >= 2 && b <= 6) SetKey(323 + (int)b, type == kODown);
            break;
        }
        case kMoved: case kLDrag: case kRDrag: case kODrag: {
            float* d = IMField(kMouseDelta);
            d[0] += (float)dbl("deltaX") * g_mouseScale;
            d[1] -= (float)dbl("deltaY") * g_mouseScale;   // AppKit: down-positive; Unity "Mouse Y": up-positive
            break;
        }
        case kScroll: {
            bool precise = ((BOOL (*)(id, SEL))objc_msgSend)(e, sel_getUid("hasPreciseScrollingDeltas"));
            float k = precise ? 0.1f : 1.0f;   // trackpad pixels -> wheel "lines", like the macOS player
            float* sc = IMField(kMouseScroll);
            sc[0] += (float)dbl("scrollingDeltaX") * k;
            sc[1] += (float)dbl("scrollingDeltaY") * k;
            break;
        }
    }
}
static void InstallNSEventMonitor()
{
    Class ns = objc_getClass("NSEvent");
    if (!ns) return;
    unsigned long long mask = 0;
    for (int t : {kLDown, kLUp, kRDown, kRUp, kMoved, kLDrag, kRDrag, kScroll, kODown, kOUp, kODrag}) mask |= 1ull << t;
    id (^handler)(id) = ^id(id e) { HandleNSEvent(e); return e; };
    id mon = ((id (*)(Class, SEL, unsigned long long, id))objc_msgSend)(ns, sel_getUid("addLocalMonitorForEventsMatchingMask:handler:"), mask, handler);
    g_nsMouse = mon != nil;
}

// ------------------------------------------------------------------ cursor lock
static bool g_wantLock = false;
extern "C" bool InputShimCursorLocked() { return g_wantLock; }
static BOOL BW_prefersPointerLocked(id self, SEL _cmd) { return g_wantLock; }

static void InstallPointerLock(UIViewController* vc)
{
    for (Class c = [vc class]; c && c != [UIViewController class]; c = class_getSuperclass(c))
        class_replaceMethod(c, @selector(prefersPointerLocked), (IMP)BW_prefersPointerLocked, "B@:");
}

// UIKit pointer lock only engages for full-screen iPad apps, so lock the way the macOS player does:
// dissociate the cursor from mouse movement (raw deltas keep coming from NSEvent) and hide it.
static void ApplyMacCursorLock(bool lock)
{
    static auto associate = (int (*)(int))dlsym(RTLD_DEFAULT, "CGAssociateMouseAndMouseCursorPosition");
    static bool hidden = false;
    if (associate) associate(lock ? 0 : 1);
    Class nsCursor = objc_getClass("NSCursor");
    if (nsCursor && lock != hidden)
    {
        ((void (*)(Class, SEL))objc_msgSend)(nsCursor, sel_getUid(lock ? "hide" : "unhide"));
        hidden = lock;
    }
}
static bool g_appActive = true;

static void PollCursorState()
{
    // the player turns touches into Mouse0 every frame; on a Mac the buttons come from AppKit instead
    if (g_nsMouse) InputShimSetTouchMouseSimulation(false);
    static void* getLock = nullptr;
    if (!getLock) getLock = il2::MethodSig(il2::Klass(il2::Core(), "UnityEngine", "Cursor"), "get_lockState", 0, nullptr);
    bool want = il2::Unbox<int>(il2::Invoke(getLock, nullptr)) == 1;  // CursorLockMode.Locked
    if (want != g_wantLock)
    {
        g_wantLock = want;
        UIViewController* vc = UnityGetGLViewController();
        [vc setNeedsUpdateOfPrefersPointerLocked];
        if (g_appActive) ApplyMacCursorLock(want);
    }
}


extern "C" void DeviceTuningStart();
extern "C" void TouchControlsAttach(UIView* view);
extern "C" void ExternalDisplayRegister(UIViewController* vc);
extern "C" void InputShimAttachToView()
{
    DeviceTuningStart();
    UIView* view = UnityGetGLView();
    UIViewController* vc = UnityGetGLViewController();
    if (!view || !vc) return;
    g_hoverTarget = [BWHoverTarget new];
    UIHoverGestureRecognizer* hover = [[UIHoverGestureRecognizer alloc] initWithTarget: g_hoverTarget action: @selector(hover:)];
    hover.cancelsTouchesInView = NO;
    [view addGestureRecognizer: hover];
    BWPointerObserver* obs = [[BWPointerObserver alloc] initWithTarget: nil action: nil];
    obs.cancelsTouchesInView = NO; obs.delaysTouchesBegan = NO; obs.delaysTouchesEnded = NO;
    [view addGestureRecognizer: obs];
    InstallPresses(view);
    TouchControlsAttach(view);
    ExternalDisplayRegister(vc);
    MouseCursorStart();
    InstallPointerLock(vc);
    PollCursorState();
    [NSTimer scheduledTimerWithTimeInterval: 0.1 repeats: YES block: ^(NSTimer*) {
        PollCursorState();
        ExternalDisplayRegister(UnityGetGLViewController());   // follows Unity replacing its view controller
    }];
}

extern "C" void InputShimInit()
{
    if (const char* s = getenv("BW_MOUSE_SCALE")) g_mouseScale = atof(s);
    NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName: GCKeyboardDidConnectNotification object: nil queue: NSOperationQueue.mainQueue usingBlock:^(NSNotification* n) { HookKeyboard(n.object); }];
    [nc addObserverForName: GCMouseDidConnectNotification object: nil queue: NSOperationQueue.mainQueue usingBlock:^(NSNotification* n) { HookMouse(n.object); }];
    [nc addObserverForName: UIApplicationWillResignActiveNotification object: nil queue: NSOperationQueue.mainQueue usingBlock:^(NSNotification*) {
        ReleaseAll();
        g_appActive = false;
        if (g_wantLock) ApplyMacCursorLock(false);   // give the cursor back while in the background
    }];
    [nc addObserverForName: UIApplicationDidBecomeActiveNotification object: nil queue: NSOperationQueue.mainQueue usingBlock:^(NSNotification*) {
        g_appActive = true;
        if (g_wantLock) ApplyMacCursorLock(true);
    }];
    InstallNSEventMonitor();
    if (GCKeyboard.coalescedKeyboard) HookKeyboard(GCKeyboard.coalescedKeyboard);
    for (GCMouse* m in GCMouse.mice) HookMouse(m);
    // attach to the Unity view once it exists
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSTimer scheduledTimerWithTimeInterval: 0.25 repeats: YES block: ^(NSTimer* t) {
            if (!UnityGetGLView() || !UnityGetGLViewController()) return;
            [t invalidate];
            InputShimAttachToView();
        }];
    });
}
