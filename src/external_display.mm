// External display (USB-C / AirPlay): the game fills the external screen and the iPhone becomes the
// controller: the touch controls in play, a trackpad (with a drawn cursor) in menus.
//
// Info.plist declares a scene for UIWindowSceneSessionRoleExternalDisplayNonInteractive with this
// delegate, so iOS hands us the screen instead of mirroring. On connect, Unity's view moves into a
// window on that screen; on disconnect it moves back.
#import <UIKit/UIKit.h>
#include "il2cpp_helpers.h"

extern "C" UIView* UnityGetGLView();
extern "C" void TouchControlsSetExternalDisplay(bool on);    // touch_controls.mm
extern "C" bool InputShimCursorLocked();                     // input_shim.mm
extern "C" void InputShimSetKey(int code, bool down);
extern "C" void InputShimSetMousePosition(float x, float y);
extern "C" void InputShimAddScroll(float dx, float dy);

static const int kMouse0 = 323;   // Unity KeyCode.Mouse0
static UIColor* Ink()   { return [UIColor colorWithRed: 0x1C / 255.0 green: 0x23 / 255.0 blue: 0x47 / 255.0 alpha: 1]; }
static UIColor* Paper() { return [UIColor colorWithRed: 0xF7 / 255.0 green: 0xF4 / 255.0 blue: 0xEC / 255.0 alpha: 1]; }

static UIWindow* g_extWindow;
static UIView* g_phoneBackdrop;    // takes the game's place on the iPhone
static __weak UIView* g_home;      // where Unity's view lives normally
static NSUInteger g_homeIndex;
static CGFloat g_homeScale;
static NSTimer* g_modeTimer;

// ------------------------------------------------------------------ cursor (on the external screen)
static CALayer* g_cursor;
static CGPoint g_cursorPos;        // points in the external view

// The game's menu cursor (CursorManager.UIcursor): a texture it hands to Cursor.SetCursor, which only a
// desktop OS draws. Encode it to PNG through Unity and draw it ourselves.
static CALayer* GameCursor()
{
    void* cmK = il2::KlassAnywhere("", "CursorManager");
    void* getInstance = cmK ? il2::MethodSig(cmK, "get_instance", 0, nullptr) : nullptr;
    void* field = cmK ? il2cpp_class_get_field_from_name(cmK, "UIcursor") : nullptr;
    void* encode = il2::MethodSig(il2::Klass("UnityEngine.ImageConversionModule", "UnityEngine", "ImageConversion"), "EncodeToPNG", 1, nullptr);
    if (!getInstance || !field || !encode) return nil;
    bool threw = false;
    void* manager = il2::Invoke(getInstance, nullptr, nullptr, &threw);
    if (!manager || threw) return nil;
    char* data = (char*)manager + il2cpp_field_get_offset(field);   // struct CursorData { Texture2D texture; Vector2 hotSpot; }
    void* texture = *(void**)data;
    float hotX = *(float*)(data + 8), hotY = *(float*)(data + 12);
    if (!texture) return nil;
    void* args[1] = { texture };
    void* png = il2::Invoke(encode, nullptr, args, &threw);   // fails if the texture isn't CPU-readable
    if (!png || threw) return nil;
    size_t length = *(uintptr_t*)((char*)png + 24);
    UIImage* image = [UIImage imageWithData: [NSData dataWithBytes: il2::ArrayData(png) length: length]];
    if (!image) return nil;
    CGFloat k = MIN(1.0, 40.0 / MAX(image.size.width, image.size.height));   // about 40 pt at most
    CALayer* l = [CALayer layer];
    l.contents = (__bridge id)image.CGImage;
    l.bounds = CGRectMake(0, 0, image.size.width * k, image.size.height * k);
    l.anchorPoint = CGPointMake(hotX / image.size.width, hotY / image.size.height);   // hot spot: top-left origin, like the layer
    l.zPosition = 1000;
    return l;
}

// Fallback: an arrow in the game's colours
static CAShapeLayer* DrawnCursor()
{
    UIBezierPath* p = [UIBezierPath bezierPath];   // arrow, tip at (0,0)
    [p moveToPoint: CGPointMake(0, 0)];
    [p addLineToPoint: CGPointMake(0, 26)];
    [p addLineToPoint: CGPointMake(7, 20)];
    [p addLineToPoint: CGPointMake(12, 31)];
    [p addLineToPoint: CGPointMake(17, 29)];
    [p addLineToPoint: CGPointMake(12, 18)];
    [p addLineToPoint: CGPointMake(21, 18)];
    [p closePath];
    CAShapeLayer* l = [CAShapeLayer layer];
    l.path = p.CGPath;
    l.fillColor = Paper().CGColor;
    l.strokeColor = Ink().CGColor;
    l.lineWidth = 2.5;
    l.lineJoin = kCALineJoinRound;
    l.shadowOpacity = 0.3; l.shadowRadius = 2; l.shadowOffset = CGSizeMake(0, 1);
    l.zPosition = 1000;
    return l;
}

// Move the cursor and report it to Unity as the mouse position.
static void SetCursor(CGPoint p)
{
    UIView* gl = UnityGetGLView();
    CGSize size = gl.bounds.size;
    p.x = MIN(MAX(p.x, 0), size.width - 1);
    p.y = MIN(MAX(p.y, 0), size.height - 1);
    g_cursorPos = p;
    [CATransaction begin]; [CATransaction setDisableActions: YES];
    g_cursor.position = p;
    [CATransaction commit];
    CGFloat s = gl.contentScaleFactor;
    InputShimSetMousePosition((float)(p.x * s), (float)((size.height - p.y) * s));
}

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
    SetCursor(CGPointMake(g_cursorPos.x + d.x * gain, g_cursorPos.y + d.y * gain));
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

// Menus (cursor free): trackpad + cursor. Play (cursor locked): the touch controls (touch_controls.mm).
static void UpdateMode()
{
    bool menu = !InputShimCursorLocked();
    g_trackpad.hidden = !menu;
    g_cursor.hidden = !menu;
    if (!menu && g_trackpad.dragging) { g_trackpad.dragging = NO; InputShimSetKey(kMouse0, false); }
}

// ------------------------------------------------------------------ connect / disconnect

// Hosts the text-input view for the software keyboard (trampoline Keyboard.mm): the keyboard must be
// on the iPhone, not on the non-interactive external screen.
extern "C" UIView* ShimKeyboardHostView()
{
    return g_phoneBackdrop ?: UnityGetGLView();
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
    g_cursor = GameCursor() ?: DrawnCursor();
    [ext.layer addSublayer: g_cursor];
    g_extWindow.hidden = NO;
    SetCursor(CGPointMake(ext.bounds.size.width / 2, ext.bounds.size.height / 2));

    UpdateMode();
    g_modeTimer = [NSTimer scheduledTimerWithTimeInterval: 0.1 repeats: YES block: ^(NSTimer*) { UpdateMode(); }];
    TouchControlsSetExternalDisplay(true);
}

static void Detach()
{
    if (!g_extWindow) return;
    [g_modeTimer invalidate]; g_modeTimer = nil;
    if (g_trackpad.dragging) InputShimSetKey(kMouse0, false);
    UIView* home = g_home;
    [g_phoneBackdrop removeFromSuperview];
    if (home) MoveGameTo(home, g_homeIndex, g_homeScale);
    g_phoneBackdrop = nil; g_trackpad = nil; g_cursor = nil;
    g_extWindow.hidden = YES;
    g_extWindow = nil;
    TouchControlsSetExternalDisplay(false);
}

@interface BWExternalDisplayScene : UIResponder <UIWindowSceneDelegate>
@end

@implementation BWExternalDisplayScene
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options
{
    if (![scene isKindOfClass: UIWindowScene.class]) return;
    UIWindowScene* ws = (UIWindowScene*)scene;
    // the display may already be connected at launch, before Unity's view exists
    NSTimer* wait = [NSTimer scheduledTimerWithTimeInterval: 0.25 repeats: YES block: ^(NSTimer* t) {
        if (ws.activationState == UISceneActivationStateUnattached) { [t invalidate]; return; }
        if (!UnityGetGLView().superview) return;
        [t invalidate];
        Attach(ws);
    }];
    [wait fire];
}
- (void)sceneDidDisconnect:(UIScene*)scene { Detach(); }
@end
