// Touch controls for playing on a phone/tablet, drawn in the game's style.
//
// Input reaches the game as a real controller: a GCVirtualController in hidden mode (iOS 17+, the
// system draws nothing and we feed it with setValue/setPosition), so Rewired sees a normal gamepad.
// Actions the game binds to L3 / R3 / Menu (sprint / sit / start), which Apple's virtual controller
// can't carry, and text chat (keyboard only) are sent as the keys from the game's keyboard map.
// Looking around = dragging on the right half, delivered like mouse movement (mouse-look binding).
// Menu / chat / mute use glyphs from the game's own icon font (HouseHouseIcons, extracted from its
// data by tools/extract_icon_font.py; SF Symbols when it isn't bundled); the mute glyph follows the
// voice-chat state.
//
// Shown only while the player is on touch, has no physical controller, and the game has the
// cursor locked (gameplay, not menus).   BW_TOUCH_CONTROLS=always | off overrides.
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <GameController/GameController.h>
#include <math.h>
#import <CoreText/CoreText.h>
#include "il2cpp_helpers.h"

extern "C" UIView* UnityGetGLView();
extern "C" bool InputShimCursorLocked();
extern "C" void InputShimSetKey(int code, bool down);
extern "C" void InputShimAddMouseDelta(float dx, float dy);
extern "C" void InputShimSetTouchMouseSimulation(bool on);

// ------------------------------------------------------------------ input mode tracking
enum InputKind { kNone = 0, kTouch, kKeyboardMouse, kController };
static InputKind g_lastInput = kNone;
extern "C" void TouchControlsNoteInput(int kind)
{
    if ((InputKind)kind == g_lastInput) return;
    g_lastInput = (InputKind)kind;
}

// ------------------------------------------------------------------ look (the game's palette)
static UIColor* Hex(uint32_t rgb, CGFloat a = 1) { return [UIColor colorWithRed: ((rgb >> 16) & 255) / 255.0 green: ((rgb >> 8) & 255) / 255.0 blue: (rgb & 255) / 255.0 alpha: a]; }
static UIColor* kInk()    { return Hex(0x1C2347); }   // outline / glyphs (dark navy)
static UIColor* kPaper()  { return Hex(0xF7F4EC); }   // off-white
static UIColor* kYellow() { return Hex(0xEEC548); }
static UIColor* kRed()    { return Hex(0xB8341A); }
static UIColor* kBlue()   { return Hex(0x2F55A4); }

// Slightly irregular, hand-drawn looking blob (like the game's icon), deterministic per seed.
static UIBezierPath* Blob(CGRect r, unsigned seed, CGFloat wobble = 0.045)
{
    const int N = 40;
    CGPoint c = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    CGFloat rx = r.size.width / 2, ry = r.size.height / 2;
    CGFloat p1 = (seed % 97) * 0.13, p2 = (seed % 31) * 0.41, p3 = (seed % 13) * 0.77;
    CGPoint pts[N];
    for (int i = 0; i < N; ++i)
    {
        CGFloat t = 2 * M_PI * i / N;
        CGFloat k = 1 + wobble * (sin(3 * t + p1) * 0.6 + sin(5 * t + p2) * 0.3 + sin(11 * t + p3) * 0.25);
        pts[i] = CGPointMake(c.x + cos(t) * rx * k, c.y + sin(t) * ry * k);
    }
    UIBezierPath* p = [UIBezierPath bezierPath];
    CGPoint m0 = CGPointMake((pts[N - 1].x + pts[0].x) / 2, (pts[N - 1].y + pts[0].y) / 2);
    [p moveToPoint: m0];
    for (int i = 0; i < N; ++i)
    {
        CGPoint a = pts[i], b = pts[(i + 1) % N];
        [p addQuadCurveToPoint: CGPointMake((a.x + b.x) / 2, (a.y + b.y) / 2) controlPoint: a];
    }
    [p closePath];
    return p;
}

static CAShapeLayer* BlobLayer(CGRect r, unsigned seed, UIColor* fill, CGFloat line)
{
    CAShapeLayer* l = [CAShapeLayer layer];
    l.path = Blob(r, seed).CGPath;
    l.fillColor = fill.CGColor;
    l.strokeColor = kInk().CGColor;
    l.lineWidth = line;
    l.lineJoin = kCALineJoinRound;
    return l;
}

// ------------------------------------------------------------------ controller plumbing
static GCVirtualController* g_pad API_AVAILABLE(ios(17.0));
static bool g_padConnected = false;
static void PadButton(NSString* element, bool down) API_AVAILABLE(ios(17.0)) { if (g_padConnected) [g_pad setValue: down ? 1 : 0 forButtonElement: element]; }
static void PadStick(NSString* element, CGPoint p) API_AVAILABLE(ios(17.0)) { if (g_padConnected) [g_pad setPosition: p forDirectionPadElement: element]; }

// ------------------------------------------------------------------ views
@interface BWControlsView : UIView   // full-screen container; only its controls take touches
@end
@implementation BWControlsView
- (UIView*)hitTest:(CGPoint)p withEvent:(UIEvent*)e { UIView* v = [super hitTest: p withEvent: e]; return v == self ? nil : v; }
@end

// A press-and-hold button. Either a pad element (A, B, ...) or a key from the keyboard map.
@interface BWButton : UIView
@property (nonatomic, copy) NSString* element;   // GCInputButtonA etc., or nil
@property (nonatomic) int key;                   // Unity KeyCode when element == nil
@property (nonatomic, strong) CAShapeLayer* face;
@property (nonatomic) BOOL pressed;
@property (nonatomic, strong) UILabel* glyph;    // when drawn with the game's icon font
@property (nonatomic, strong) UIImageView* icon; // SF Symbol (also the fallback for game glyphs)
@property (nonatomic) CGFloat iconSize;
@end
@implementation BWButton
- (void)setPressed:(BOOL)pressed
{
    if (pressed == _pressed) return;
    _pressed = pressed;
    if (@available(iOS 17.0, *)) { if (self.element) PadButton(self.element, pressed); }
    if (!self.element) InputShimSetKey(self.key, pressed);
    [CATransaction begin]; [CATransaction setAnimationDuration: 0.06];
    self.layer.transform = pressed ? CATransform3DMakeScale(0.9, 0.9, 1) : CATransform3DIdentity;
    self.alpha = pressed ? 1.0 : 0.82;
    [CATransaction commit];
}
- (void)touchesBegan:(NSSet*)t withEvent:(UIEvent*)e { self.pressed = YES; }
- (void)touchesEnded:(NSSet*)t withEvent:(UIEvent*)e { self.pressed = NO; }
- (void)touchesCancelled:(NSSet*)t withEvent:(UIEvent*)e { self.pressed = NO; }
@end

// SF Symbols standing in for the game's icon font when HouseHouseIcons.ttf isn't bundled
static NSString* GlyphFallback(unsigned cp)
{
    switch (cp)
    {
        case 0xE317: return @"line.3.horizontal";   // menu
        case 0xE019: return @"bubble.left.fill";    // chat
        case 0xE017: return @"mic.fill";            // voice on
        case 0xE018: return @"mic.slash.fill";      // voice muted
        default:     return @"questionmark";
    }
}

static void SetSymbol(BWButton* b, NSString* name)
{
    UIImageSymbolConfiguration* cfg = [UIImageSymbolConfiguration configurationWithPointSize: b.iconSize weight: UIImageSymbolWeightHeavy];
    b.icon.image = [UIImage systemImageNamed: name withConfiguration: cfg];
    [b.icon sizeToFit];
    b.icon.center = CGPointMake(b.bounds.size.width / 2, b.bounds.size.height / 2);
}

static NSString* GlyphString(unsigned cp)
{
    return [[NSString alloc] initWithBytes: &cp length: 4 encoding: NSUTF32LittleEndianStringEncoding];
}

// Show a game-font glyph, or its SF Symbol stand-in.
static void SetGlyph(BWButton* b, unsigned cp)
{
    if (b.glyph) { NSString* t = GlyphString(cp); if (![b.glyph.text isEqualToString: t]) b.glyph.text = t; }
    else if (b.icon) SetSymbol(b, GlyphFallback(cp));
}

static BWButton* MakeButton(CGFloat size, unsigned seed, UIColor* fill, NSString* symbol, NSString* label, NSString* element, int key)
{
    BWButton* b = [[BWButton alloc] initWithFrame: CGRectMake(0, 0, size, size)];
    b.element = element; b.key = key; b.alpha = 0.82;
    b.face = BlobLayer(CGRectInset(b.bounds, 3, 3), seed, fill, 3.5);
    b.face.shadowColor = UIColor.blackColor.CGColor; b.face.shadowOpacity = 0.25; b.face.shadowRadius = 3; b.face.shadowOffset = CGSizeMake(0, 2);
    [b.layer addSublayer: b.face];
    // icon only (no text), centred. "glyph:XXXX" = codepoint in the game's own icon font, otherwise an
    // SF Symbol name. The label is for accessibility only.
    UIColor* ink = [fill isEqual: kInk()] ? kPaper() : kInk();
    UIFont* gameFont = [UIFont fontWithName: @"HouseHouseIcons-Regular" size: size * 0.52];
    bool isGlyph = [symbol hasPrefix: @"glyph:"];
    unsigned cp = isGlyph ? (unsigned)strtoul([symbol substringFromIndex: 6].UTF8String, nullptr, 16) : 0;
    if (isGlyph && gameFont)
    {
        UILabel* g = [UILabel new];
        g.text = GlyphString(cp);
        g.font = gameFont;
        g.textColor = ink; [g sizeToFit];
        g.center = CGPointMake(size / 2, size / 2);
        [b addSubview: g];
        b.glyph = g;
    }
    else
    {
        b.icon = [UIImageView new];
        b.icon.tintColor = ink;
        b.iconSize = size * 0.38;
        [b addSubview: b.icon];
        SetSymbol(b, isGlyph ? GlyphFallback(cp) : symbol);
    }
    b.accessibilityLabel = label;
    return b;
}

// Analog stick: base appears where the thumb lands inside its zone (left side of the screen).
@interface BWStick : UIView
@property (nonatomic, strong) CAShapeLayer* base;
@property (nonatomic, strong) CAShapeLayer* knob;
@property (nonatomic) CGPoint origin;
@property (nonatomic) CGPoint rest;   // where the base sits when idle
@property (nonatomic, weak) UITouch* touch;
@end
@implementation BWStick
- (instancetype)initWithFrame:(CGRect)f
{
    if ((self = [super initWithFrame: f]))
    {
        _base = BlobLayer(CGRectMake(-70, -70, 140, 140), 7, [kPaper() colorWithAlphaComponent: 0.35], 4);
        _knob = BlobLayer(CGRectMake(-32, -32, 64, 64), 3, kYellow(), 3.5);
        _knob.shadowOpacity = 0.25; _knob.shadowRadius = 3; _knob.shadowOffset = CGSizeMake(0, 2);
        [self.layer addSublayer: _base]; [self.layer addSublayer: _knob];
        self.alpha = 0.85;
    }
    return self;
}
- (void)placeAt:(CGPoint)p knob:(CGPoint)k
{
    [CATransaction begin]; [CATransaction setDisableActions: YES];
    _base.position = p; _knob.position = k;
    [CATransaction commit];
}
- (void)resetToRest { [self placeAt: _rest knob: _rest]; if (@available(iOS 17.0, *)) PadStick(GCInputLeftThumbstick, CGPointZero); }
- (void)touchesBegan:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e
{
    if (_touch) return;
    _touch = t.anyObject; _origin = [_touch locationInView: self];
    [self placeAt: _origin knob: _origin];
}
- (void)touchesMoved:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e
{
    if (!_touch || ![t containsObject: _touch]) return;
    CGPoint p = [_touch locationInView: self];
    CGFloat dx = p.x - _origin.x, dy = p.y - _origin.y, R = 60, d = hypot(dx, dy);
    if (d > R) { dx *= R / d; dy *= R / d; }
    [self placeAt: _origin knob: CGPointMake(_origin.x + dx, _origin.y + dy)];
    if (@available(iOS 17.0, *)) PadStick(GCInputLeftThumbstick, CGPointMake(dx / R, -dy / R));   // up = +y for the pad
}
- (void)touchesEnded:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { if ([t containsObject: _touch]) { _touch = nil; [self resetToRest]; } }
- (void)touchesCancelled:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self touchesEnded: t withEvent: e]; }
@end

// Right side: drag to look (sent like mouse movement).
@interface BWLookArea : UIView
@property (nonatomic, weak) UITouch* touch;
@property (nonatomic) CGPoint last;
@end
@implementation BWLookArea
- (void)touchesBegan:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { if (!_touch) { _touch = t.anyObject; _last = [_touch locationInView: self]; } }
- (void)touchesMoved:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e
{
    if (!_touch || ![t containsObject: _touch]) return;
    static float scale = getenv("BW_LOOK_SCALE") ? atof(getenv("BW_LOOK_SCALE")) : 1.6f;
    CGPoint p = [_touch locationInView: self];
    InputShimAddMouseDelta((p.x - _last.x) * scale, -(p.y - _last.y) * scale);
    _last = p;
}
- (void)touchesEnded:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { if ([t containsObject: _touch]) _touch = nil; }
- (void)touchesCancelled:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e { [self touchesEnded: t withEvent: e]; }
@end

// ------------------------------------------------------------------ layout & visibility
static BWControlsView* g_root;
static BWStick* g_stick;
static BWLookArea* g_look;
static NSArray<BWButton*>* g_buttons;
enum { bJump, bUse, bDrop, bCrouch, bSit, bSprint, bWaveL, bWaveR, bMenu, bChat, bMute, bCount };

static void Layout()
{
    if (!g_root) return;
    // only when the size / safe area actually changed - and never under an active thumb
    static CGRect lastBounds; static UIEdgeInsets lastSafe;
    if (CGRectEqualToRect(lastBounds, g_root.bounds) && UIEdgeInsetsEqualToEdgeInsets(lastSafe, g_root.safeAreaInsets)) return;
    if (g_stick.touch) return;
    lastBounds = g_root.bounds; lastSafe = g_root.safeAreaInsets;
    CGRect r = g_root.bounds; UIEdgeInsets s = g_root.safeAreaInsets;
    CGFloat W = r.size.width, H = r.size.height, L = s.left + 18, R = W - s.right - 18, B = H - MAX(s.bottom, 12) - 10, T = s.top + 12;
    g_stick.frame = CGRectMake(0, H * 0.35, W * 0.42, H * 0.65);
    g_stick.rest = CGPointMake(L + 90 - g_stick.frame.origin.x, B - 90 - g_stick.frame.origin.y);
    [g_stick resetToRest];
    g_look.frame = CGRectMake(W * 0.42, 0, W * 0.58, H);
    auto place = [&](int i, CGFloat x, CGFloat y) { g_buttons[i].center = CGPointMake(x, y); };
    // right thumb cluster: jump big, use / drop / crouch around it
    place(bJump, R - 62, B - 60);
    place(bUse, R - 160, B - 40);
    place(bCrouch, R - 40, B - 158);
    place(bDrop, R - 148, B - 140);
    place(bSit, R - 250, B - 38);
    // left: sprint above the stick, waves at the top corners' inner side
    place(bSprint, L + 40, B - 225);
    place(bWaveL, L + 40, T + 40);
    place(bWaveR, R - 40, T + 40);
    // top centre: menu / chat
    place(bMenu, W / 2 + 40, T + 30);
    place(bChat, W / 2 - 40, T + 30);
    place(bMute, W / 2 - 120, T + 30);
}

static void RegisterGameIconFont()
{
    NSURL* url = [NSBundle.mainBundle URLForResource: @"HouseHouseIcons" withExtension: @"ttf"];
    if (url) CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, nullptr);
}

static void Build()
{
    RegisterGameIconFont();
    UIView* host = UnityGetGLView().superview ?: UnityGetGLView();
    g_root = [[BWControlsView alloc] initWithFrame: host.bounds];
    g_root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    g_root.multipleTouchEnabled = YES; g_root.hidden = YES;
    g_look = [BWLookArea new]; g_look.multipleTouchEnabled = NO;
    g_stick = [BWStick new];
    [g_root addSubview: g_look]; [g_root addSubview: g_stick];
    NSMutableArray* bs = [NSMutableArray array];
    bs[bJump]   = MakeButton(92, 11, kYellow(), @"arrow.up", @"Jump", GCInputButtonA, 0);
    bs[bUse]    = MakeButton(72, 23, kRed(), @"hand.raised.fill", @"Use", GCInputLeftShoulder, 0);
    bs[bDrop]   = MakeButton(64, 37, kBlue(), @"arrow.down.to.line", @"Drop", GCInputRightShoulder, 0);
    bs[bCrouch] = MakeButton(64, 41, kPaper(), @"arrow.down", @"Crouch", GCInputButtonB, 0);
    bs[bSit]    = MakeButton(64, 53, kPaper(), @"chair.fill", @"Sit", nil, 'z');
    bs[bSprint] = MakeButton(70, 59, kRed(), @"figure.run", @"Sprint", nil, 304);
    bs[bWaveL]  = MakeButton(58, 61, kPaper(), @"hand.wave.fill", @"Wave left", GCInputLeftTrigger, 0);
    bs[bWaveR]  = MakeButton(58, 67, kPaper(), @"hand.wave.fill", @"Wave right", GCInputRightTrigger, 0);
    bs[bMenu]   = MakeButton(50, 71, kInk(), @"glyph:E317", @"Menu", nil, 27);        // game icon: menu
    bs[bChat]   = MakeButton(50, 73, kInk(), @"glyph:E019", @"Chat", nil, 13);        // game icon: chat bubble
    bs[bMute]   = MakeButton(50, 79, kInk(), @"glyph:E017", @"Mute", GCInputButtonY, 0);   // pad Y = mute; icon follows the voice state
    ((BWButton*)bs[bWaveR]).icon.transform = CGAffineTransformMakeScale(-1, 1);   // mirrored hand
    g_buttons = bs;
    for (BWButton* b in g_buttons) [g_root addSubview: b];
    [host addSubview: g_root];
    Layout();
}

// Voice mute state from the game's voice chat (Dissonance) -> mic / muted-mic icon
// The voice chat component: WorldManager.instance.dissonanceComms (only while in a world). Read through
// two fields: a scene-wide search for it took over a second.
static void* VoiceComms()
{
    static void* wmK = il2::KlassAnywhere("", "WorldManager");
    static void* instanceField = wmK ? il2cpp_class_get_field_from_name(wmK, "instance") : nullptr;
    static void* commsField = wmK ? il2cpp_class_get_field_from_name(wmK, "dissonanceComms") : nullptr;
    if (!instanceField || !commsField) return nullptr;
    void* world = nullptr;
    il2cpp_field_static_get_value(instanceField, &world);
    return world ? *(void**)((char*)world + il2cpp_field_get_offset(commsField)) : nullptr;
}

static void UpdateMuteIcon()
{
    static void* commsK = il2::KlassAnywhere("Dissonance", "DissonanceComms");
    static void* isMuted = commsK ? il2::MethodSig(commsK, "get_IsMuted", 0, nullptr) : nullptr;
    void* comms = isMuted ? VoiceComms() : nullptr;
    if (!comms) return;
    bool threw = false;
    bool muted = il2::Unbox<bool>(il2::Invoke(isMuted, comms, nullptr, &threw));
    if (!threw) SetGlyph(g_buttons[bMute], muted ? 0xE018 : 0xE017);
}

static bool HasPhysicalController()
{
    for (GCController* c in GCController.controllers)
    {
        if (@available(iOS 17.0, *)) if (g_pad && c == g_pad.controller) continue;
        if ([c.productCategory isEqualToString: @"Touch Controller"]) continue;
        if (c.extendedGamepad) return true;
    }
    return false;
}

static bool g_externalDisplay = false;   // external_display.mm: the game is on another screen

static void SetShown(bool show) API_AVAILABLE(ios(17.0))
{
    if (!g_root) Build();
    if (g_root.hidden == !show) return;
    if (show)
    {
        if (!g_pad)
        {
            GCVirtualControllerConfiguration* cfg = [GCVirtualControllerConfiguration new];
            cfg.hidden = YES;   // we draw the controls; the system draws nothing
            cfg.elements = [NSSet setWithObjects: GCInputLeftThumbstick, GCInputRightThumbstick, GCInputButtonA, GCInputButtonB,
                            GCInputButtonY, GCInputLeftShoulder, GCInputRightShoulder, GCInputLeftTrigger, GCInputRightTrigger, nil];
            g_pad = [[GCVirtualController alloc] initWithConfiguration: cfg];
        }
        [g_pad connectWithReplyHandler:^(NSError* err) { g_padConnected = err == nil; }];
        InputShimSetTouchMouseSimulation(false);
        [g_root.superview bringSubviewToFront: g_root];
        Layout();
    }
    else
    {
        for (BWButton* b in g_buttons) b.pressed = NO;   // no stuck keys/buttons
        [g_stick resetToRest];
        g_padConnected = false;
        [g_pad disconnect];
        InputShimSetTouchMouseSimulation(!g_externalDisplay);   // with the game on an external display the iPhone's touches never reach it
    }
    g_root.hidden = !show;
}

static void Evaluate()
{
    if (@available(iOS 17.0, *))
    {
        const char* mode = getenv("BW_TOUCH_CONTROLS");
        bool want;
        if (mode && !strcmp(mode, "off")) want = false;
        else if (mode && !strcmp(mode, "always")) want = true;
        else if (g_externalDisplay) want = !HasPhysicalController() && InputShimCursorLocked();   // menus: trackpad (external_display.mm)
        else want = g_lastInput == kTouch && !HasPhysicalController() && InputShimCursorLocked();
        SetShown(want);
        if (want) { Layout(); UpdateMuteIcon(); }   // layout follows rotation / safe area changes
    }
}

// Passive recognizer on the Unity view: notes finger touches without interfering with Unity.
@interface BWTouchObserver : UIGestureRecognizer
@end
@implementation BWTouchObserver
- (void)touchesBegan:(NSSet<UITouch*>*)t withEvent:(UIEvent*)e
{
    for (UITouch* touch in t) if (touch.type == UITouchTypeDirect) { TouchControlsNoteInput(kTouch); break; }
    self.state = UIGestureRecognizerStateFailed;
}
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer*)g { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer*)g { return NO; }
@end

static void WatchController(GCController* c)
{
    if (@available(iOS 17.0, *)) if (g_pad && c == g_pad.controller) return;
    if ([c.productCategory isEqualToString: @"Touch Controller"] || !c.extendedGamepad) return;
    c.extendedGamepad.valueChangedHandler = ^(GCExtendedGamepad*, GCControllerElement*) { TouchControlsNoteInput(kController); };
    TouchControlsNoteInput(kController);
}

extern "C" void TouchControlsAttach(UIView* unityView)
{
    if (NSProcessInfo.processInfo.isiOSAppOnMac) return;   // Mac: keyboard/mouse
    BWTouchObserver* obs = [[BWTouchObserver alloc] initWithTarget: nil action: nil];
    obs.cancelsTouchesInView = NO; obs.delaysTouchesBegan = NO; obs.delaysTouchesEnded = NO;
    [unityView addGestureRecognizer: obs];
    for (GCController* c in GCController.controllers) WatchController(c);
    [NSNotificationCenter.defaultCenter addObserverForName: GCControllerDidConnectNotification object: nil queue: NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification* n) { WatchController(n.object); }];
    Evaluate();
    [NSTimer scheduledTimerWithTimeInterval: 0.2 repeats: YES block: ^(NSTimer*) { Evaluate(); }];
}

extern "C" void TouchControlsSetExternalDisplay(bool on)
{
    g_externalDisplay = on;
    if (!g_root || g_root.hidden) InputShimSetTouchMouseSimulation(!on);   // controls hidden (menus)
    if (g_root) { [g_root.superview bringSubviewToFront: g_root]; Evaluate(); }
}
