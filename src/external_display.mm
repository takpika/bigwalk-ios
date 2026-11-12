// External display (USB-C / AirPlay): the game fills the external screen and the iPhone becomes the
// controller: the touch controls in play, a trackpad that moves the game's cursor in menus (mouse_cursor.mm).
//
// iOS hands us the screen instead of mirroring because Info.plist declares a scene for
// UIWindowSceneSessionRoleExternalDisplayNonInteractive with this delegate (iOS 26 and earlier) and
// Unity's view controller registers it as a scene accessory (iOS 27 and later). On connect, Unity's view
// moves into a window on that screen; on disconnect it moves back.
#import <UIKit/UIKit.h>

extern "C" UIView* UnityGetGLView();
extern "C" void TouchControlsSetExternalDisplay(bool on);    // touch_controls.mm
extern "C" bool InputShimCursorLocked();                     // input_shim.mm
extern "C" void InputShimSetKey(int code, bool down);
extern "C" void InputShimAddScroll(float dx, float dy);
extern "C" void InputShimSetTrackpadActive(bool on);
extern "C" void MouseCursorMoveBy(float dx, float dy, bool addDelta);   // mouse_cursor.mm
extern "C" void MouseCursorSetTrackpad(bool on);

static const int kMouse0 = 323;   // Unity KeyCode.Mouse0
static UIColor* Ink()   { return [UIColor colorWithRed: 0x1C / 255.0 green: 0x23 / 255.0 blue: 0x47 / 255.0 alpha: 1]; }
static UIColor* Paper() { return [UIColor colorWithRed: 0xF7 / 255.0 green: 0xF4 / 255.0 blue: 0xEC / 255.0 alpha: 1]; }

static UIWindow* g_extWindow;
static UIView* g_phoneBackdrop;    // takes the game's place on the iPhone
static __weak UIView* g_home;      // where Unity's view lives normally
static NSUInteger g_homeIndex;
static CGFloat g_homeScale;
static NSTimer* g_modeTimer;

// ------------------------------------------------------------------ trackpad (on the iPhone)
// one finger moves the cursor, tap clicks, press-and-hold then move drags, two fingers scroll
@interface BWTrackpad : UIView <UIGestureRecognizerDelegate>
@property (nonatomic) BOOL dragging;
@end

@implementation BWTrackpad
- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame: frame]))
    {
        self.multipleTouchEnabled = YES;
        UIPanGestureRecognizer* move = [[UIPanGestureRecognizer alloc] initWithTarget: self action: @selector(move:)];
        move.maximumNumberOfTouches = 1;
        move.delegate = self;
        UIPanGestureRecognizer* scroll = [[UIPanGestureRecognizer alloc] initWithTarget: self action: @selector(scroll:)];
        scroll.minimumNumberOfTouches = 2;
        UITapGestureRecognizer* tap = [[UITapGestureRecognizer alloc] initWithTarget: self action: @selector(tap:)];
        UILongPressGestureRecognizer* hold = [[UILongPressGestureRecognizer alloc] initWithTarget: self action: @selector(hold:)];
        hold.minimumPressDuration = 0.35;
        hold.allowableMovement = 12;
        hold.delegate = self;
        for (UIGestureRecognizer* g in @[move, scroll, tap, hold]) [self addGestureRecognizer: g];

        UILabel* hint = [UILabel new];
        hint.text = @"⌖";
        hint.font = [UIFont systemFontOfSize: 64 weight: UIFontWeightLight];
        hint.textColor = [Paper() colorWithAlphaComponent: 0.15];
        [hint sizeToFit];
        hint.center = CGPointMake(frame.size.width / 2, frame.size.height / 2);
        hint.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
                              | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [self addSubview: hint];
    }
    return self;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)b
{
    return YES;   // hold (button down) + move (cursor) = drag
}
- (void)move:(UIPanGestureRecognizer*)g
{
    CGPoint d = [g translationInView: self];
    [g setTranslation: CGPointZero inView: self];
    CGFloat speed = hypot(d.x, d.y);
    CGFloat gain = 1.4 + MIN(speed / 12.0, 1.6);   // slow = precise, fast = covers the screen
    MouseCursorMoveBy((float)(d.x * gain), (float)(d.y * gain), true);   // moves the game's own cursor
}
- (void)scroll:(UIPanGestureRecognizer*)g
{
    CGPoint d = [g translationInView: self];
    [g setTranslation: CGPointZero inView: self];
    InputShimAddScroll((float)(d.x / 20.0), (float)(-d.y / 20.0));   // finger up = content up, like a trackpad
}
- (void)tap:(UITapGestureRecognizer*)g
{
    InputShimSetKey(kMouse0, true);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ InputShimSetKey(kMouse0, false); });
}
- (void)hold:(UILongPressGestureRecognizer*)g
{
    if (g.state == UIGestureRecognizerStateBegan) { self.dragging = YES; InputShimSetKey(kMouse0, true); }
    else if (g.state >= UIGestureRecognizerStateEnded && self.dragging) { self.dragging = NO; InputShimSetKey(kMouse0, false); }
}
@end

static BWTrackpad* g_trackpad;

// Menus (cursor free): the trackpad. Play (cursor locked): the touch controls (touch_controls.mm).
static void UpdateMode()
{
    bool menu = !InputShimCursorLocked();
    g_trackpad.hidden = !menu;
    if (!menu && g_trackpad.dragging) { g_trackpad.dragging = NO; InputShimSetKey(kMouse0, false); }
}

// ------------------------------------------------------------------ connect / disconnect

// Hosts the text-input view for the software keyboard (trampoline Keyboard.mm): the keyboard must be
// on the iPhone, not on the non-interactive external screen.
extern "C" UIView* ShimKeyboardHostView()
{
    return g_phoneBackdrop ?: UnityGetGLView();
}

// The game's resolution setting belongs to the screen it was chosen on (aspect included): when the game
// moves to another screen, render at that screen's full resolution again (lower steps are offered for
// it in the settings, device_tuning.mm).
struct RefreshRate { uint32_t numerator, denominator; };
enum FullscreenMode : int { kFullScreenWindow = 1 };
void Screen_CUSTOM_SetResolution(int width, int height, FullscreenMode mode, const RefreshRate& rate);
static void UseFullResolution(UIView* gl, UIScreen* screen)
{
    int w = (int)lround(gl.bounds.size.width * screen.nativeScale), h = (int)lround(gl.bounds.size.height * screen.nativeScale);
    RefreshRate rate = { (uint32_t)screen.maximumFramesPerSecond, 1 };
    Screen_CUSTOM_SetResolution(w, h, kFullScreenWindow, rate);
}

static void MoveGameTo(UIView* parent, NSUInteger index, CGFloat scale)
{
    UIView* gl = UnityGetGLView();
    [gl removeFromSuperview];
    [parent insertSubview: gl atIndex: MIN(index, parent.subviews.count)];
    gl.frame = parent.bounds;
    gl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gl.contentScaleFactor = scale;   // drawable size = bounds x scale
}

static void Attach(UIWindowScene* scene)
{
    UIView* gl = UnityGetGLView();
    if (!gl || !gl.superview || g_extWindow) return;
    g_home = gl.superview;
    g_homeIndex = [g_home.subviews indexOfObject: gl];
    g_homeScale = gl.contentScaleFactor;

    g_phoneBackdrop = [[UIView alloc] initWithFrame: g_home.bounds];
    g_phoneBackdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    g_phoneBackdrop.backgroundColor = Ink();
    g_trackpad = [[BWTrackpad alloc] initWithFrame: g_phoneBackdrop.bounds];
    g_trackpad.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [g_phoneBackdrop addSubview: g_trackpad];
    [g_home insertSubview: g_phoneBackdrop atIndex: g_homeIndex];

    g_extWindow = [[UIWindow alloc] initWithWindowScene: scene];
    g_extWindow.rootViewController = [UIViewController new];
    UIView* ext = g_extWindow.rootViewController.view;
    ext.backgroundColor = UIColor.blackColor;
    MoveGameTo(ext, 0, scene.screen.scale);
    [ext layoutIfNeeded];
    UseFullResolution(gl, scene.screen);
    g_extWindow.hidden = NO;
    NSLog(@"[shim] game moved to the external display (%.0fx%.0f)", ext.bounds.size.width, ext.bounds.size.height);
    UpdateMode();
    g_modeTimer = [NSTimer scheduledTimerWithTimeInterval: 0.1 repeats: YES block: ^(NSTimer*) { UpdateMode(); }];
    InputShimSetTrackpadActive(true);
    MouseCursorSetTrackpad(true);
    TouchControlsSetExternalDisplay(true);
}

static void Detach()
{
    if (!g_extWindow) return;
    [g_modeTimer invalidate]; g_modeTimer = nil;
    if (g_trackpad.dragging) InputShimSetKey(kMouse0, false);
    InputShimSetTrackpadActive(false);
    MouseCursorSetTrackpad(false);
    UIView* home = g_home;
    [g_phoneBackdrop removeFromSuperview];
    if (home) { MoveGameTo(home, g_homeIndex, g_homeScale); [home layoutIfNeeded]; UseFullResolution(UnityGetGLView(), UIScreen.mainScreen); }
    g_phoneBackdrop = nil; g_trackpad = nil;
    g_extWindow.hidden = YES;
    g_extWindow = nil;
    TouchControlsSetExternalDisplay(false);
}

@interface BWExternalDisplayScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic) BOOL connected;
@end

// iOS 27: external display scenes must be registered at runtime as a scene accessory, by a view
// controller that stays visible on the iPhone: Unity's (its view is the container that keeps Unity's view
// on the iPhone, see trampoline UnityAppController+ViewHandling.mm). Unity may replace that controller
// (orientation changes), so this is called periodically and registers with the current one.
extern "C" void ExternalDisplayRegister(UIViewController* vc)
{
    if (NSProcessInfo.processInfo.isiOSAppOnMac || !vc) return;
    if (@available(iOS 27.0, *))
    {
        static UISceneAccessoryRegistration* registration;
        static __weak UIViewController* registeredWith;
        if (registeredWith == vc) return;
        if (registration && registeredWith) [registeredWith unregisterSceneAccessory: registration];
        registeredWith = vc;
        UISceneConfiguration* config = [UISceneConfiguration configurationWithName: @"External Display"
                                                                       sessionRole: UIWindowSceneSessionRoleExternalDisplayNonInteractive];
        config.delegateClass = BWExternalDisplayScene.class;
        registration = [vc registerSceneAccessory: [UISceneAccessory externalNonInteractiveSceneAccessoryWithConfiguration: config]];
        registration.enabled = YES;
    }
}

@implementation BWExternalDisplayScene
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options
{
    if (![scene isKindOfClass: UIWindowScene.class]) return;
    UIWindowScene* ws = (UIWindowScene*)scene;
    // the display may already be connected at launch, before Unity's view exists
    // (a newly connecting scene is still "unattached" here, so don't go by its activation state)
    __weak UIWindowScene* weakScene = ws;
    NSTimer* wait = [NSTimer scheduledTimerWithTimeInterval: 0.25 repeats: YES block: ^(NSTimer* t) {
        UIWindowScene* s = weakScene;
        if (!s || !self.connected) { [t invalidate]; return; }
        if (!UnityGetGLView().superview) return;
        [t invalidate];
        Attach(s);
    }];
    self.connected = YES;
    [wait fire];
}
- (void)sceneDidDisconnect:(UIScene*)scene
{
    NSLog(@"[shim] external display disconnected");
    self.connected = NO;
    Detach();
}
@end

