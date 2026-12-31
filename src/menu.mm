#import "cheat.hpp"
#import "obf.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

// ---------------------------------------------------------------------------
// dclient menu: a draggable 4:3 liquid-glass panel in a black / grey scheme.
// Opened by a triple tap anywhere on the screen, closed by the X button,
// moved by dragging the header. Pages: RAGE / ESP / MISC.
// Only the panel itself catches touches — everything around it goes to game.
// ---------------------------------------------------------------------------

static const CGFloat kAspect = 4.0f / 3.0f;

static UIColor* dcAccent(void)  { return [UIColor colorWithWhite:0.72f alpha:1.0f]; }
static UIColor* dcAccent2(void) { return [UIColor colorWithWhite:0.92f alpha:1.0f]; }
static UIColor* dcText(void)    { return [UIColor colorWithWhite:0.96f alpha:1.0f]; }
static UIColor* dcDim(void)     { return [UIColor colorWithWhite:0.52f alpha:1.0f]; }
static UIColor* dcBorder(void)  { return [UIColor colorWithWhite:1.0f alpha:0.14f]; }

#pragma mark - System Liquid Glass (iOS 26+)

static UIVisualEffect* dcSystemGlassEffect(void) {
    static BOOL checked = NO;
    static UIVisualEffect* effect = nil;
    if (checked) return effect;
    checked = YES;
    @try {
        Class cls = NSClassFromString(@"UIGlassEffect");
        if (cls) {
            id obj = [[cls alloc] init];
            if ([obj isKindOfClass:[UIVisualEffect class]]) {
                effect = (UIVisualEffect*)obj;
            }
        }
    } @catch (NSException* e) {
        effect = nil;
    }
    return effect;
}

#pragma mark - Glass card

@interface DCGlassCard : UIView
@end

@implementation DCGlassCard {
    CAGradientLayer* _fill;
    CAGradientLayer* _topLine;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = 10.0f;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.7f;
        self.layer.borderColor = dcBorder().CGColor;
        self.clipsToBounds = YES;

        _fill = [CAGradientLayer layer];
        _fill.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.11].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.025].CGColor,
        ];
        _fill.startPoint = CGPointMake(0.0, 0.0);
        _fill.endPoint = CGPointMake(0.9, 1.0);
        [self.layer addSublayer:_fill];

        _topLine = [CAGradientLayer layer];
        _topLine.colors = @[
            (__bridge id)[UIColor clearColor].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.40].CGColor,
            (__bridge id)[UIColor clearColor].CGColor,
        ];
        _topLine.startPoint = CGPointMake(0.0, 0.5);
        _topLine.endPoint = CGPointMake(1.0, 0.5);
        [self.layer addSublayer:_topLine];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _fill.frame = self.bounds;
    _topLine.frame = CGRectMake(0.0f, 0.0f, self.bounds.size.width, 1.0f);
}

@end

#pragma mark - Page container

@interface DCPanelPage : NSObject
@property (nonatomic, strong) UIView* view;
@property (nonatomic, strong) NSMutableArray<UIView*>* left;
@property (nonatomic, strong) NSMutableArray<NSNumber*>* leftH;
@property (nonatomic, strong) NSMutableArray<UIView*>* right;
@property (nonatomic, strong) NSMutableArray<NSNumber*>* rightH;
@end

@implementation DCPanelPage
- (instancetype)init {
    self = [super init];
    if (self) {
        _view  = [[UIView alloc] init];
        _left  = [NSMutableArray array];
        _leftH = [NSMutableArray array];
        _right = [NSMutableArray array];
        _rightH = [NSMutableArray array];
    }
    return self;
}
@end

#pragma mark - Menu view

@interface DCGlassPanelView : UIView
@property (nonatomic, strong) UIView* panel;
@property (nonatomic, strong) UIVisualEffectView* blur;
@property (nonatomic, strong) UIView* liquidBack;
@property (nonatomic, strong) CAGradientLayer* glowA;
@property (nonatomic, strong) CAGradientLayer* glowB;
@property (nonatomic, strong) CAGradientLayer* gloss;
@property (nonatomic, strong) CAGradientLayer* sheen;
@property (nonatomic, strong) CAGradientLayer* rim;
@property (nonatomic, strong) CAShapeLayer* rimMask;
@property (nonatomic, strong) UIView* dragHandle;
@property (nonatomic, strong) UIView* content;
@property (nonatomic, strong) NSArray<DCPanelPage*>* pages;
@property (nonatomic, strong) NSArray<UIView*>* tabViews;
@property (nonatomic, strong) NSArray<UIView*>* tabIcons;
@property (nonatomic, strong) NSMutableArray<void (^)(void)>* syncs;
@property (nonatomic, strong) UILabel* statusLabel;
@property (nonatomic, strong) UILabel* summaryLabel;
@property (nonatomic, strong) UILabel* distValue;
@property (nonatomic, strong) UILabel* fovValue;
@property (nonatomic, strong) UILabel* smoothValue;
@property (nonatomic, strong) UILabel* missValue;
@property (nonatomic, assign) NSInteger activeTab;
@property (nonatomic, assign) BOOL visible;
@property (nonatomic, assign) BOOL liquidStarted;
@property (nonatomic, assign) BOOL hasCustomCenter;
@property (nonatomic, assign) CGPoint customCenter;
@end

@implementation DCGlassPanelView {
    CFAbsoluteTime _statusHoldUntil;
    NSTimer* _timer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.syncs = [NSMutableArray array];
        [self buildPanel];

        __weak DCGlassPanelView* weakSelf = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                  repeats:YES
                                                    block:^(NSTimer* t) {
                                                        [weakSelf refreshStatus];
                                                    }];
    }
    return self;
}

- (void)dealloc {
    [_timer invalidate];
    _timer = nil;
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    if (!self.visible || !self.panel || self.panel.hidden) return nil;
    CGPoint p = [self.panel convertPoint:point fromView:self];
    return [self.panel hitTest:p withEvent:event];
}

#pragma mark - Building blocks

- (UIView*)card {
    return [[DCGlassCard alloc] init];
}

- (UIView*)switchCard:(NSString*)title icon:(NSString*)symbol on:(BOOL)on action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 101;

    UIImageView* iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    iv.tag = 1;
    iv.tintColor = dcDim();
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [c addSubview:iv];

    UILabel* l = [[UILabel alloc] init];
    l.tag = 2;
    l.text = title;
    l.textColor = dcText();
    l.backgroundColor = [UIColor clearColor];
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.7f;
    [c addSubview:l];

    UISwitch* s = [[UISwitch alloc] init];
    s.tag = 3;
    s.onTintColor = [UIColor colorWithWhite:0.56f alpha:1.0f];
    s.on = on;
    [s addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [c addSubview:s];
    return c;
}

- (UIView*)sliderCard:(NSString*)title
                  min:(float)mn
                  max:(float)mx
                value:(float)v
                action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 102;

    UILabel* l = [[UILabel alloc] init];
    l.tag = 2;
    l.text = title;
    l.textColor = dcText();
    [c addSubview:l];

    UILabel* val = [[UILabel alloc] init];
    val.tag = 4;
    val.textAlignment = NSTextAlignmentRight;
    val.textColor = dcAccent2();
    [c addSubview:val];

    UISlider* sl = [[UISlider alloc] init];
    sl.tag = 3;
    sl.minimumValue = mn;
    sl.maximumValue = mx;
    sl.value = v;
    sl.minimumTrackTintColor = [UIColor colorWithWhite:0.72f alpha:1.0f];
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0f alpha:0.16f];
    [sl addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [c addSubview:sl];
    return c;
}

- (UIView*)statusCard {
    UIView* c = [self card];
    c.tag = 103;

    UILabel* t = [[UILabel alloc] init];
    t.tag = 5;
    t.text = OBFNS("STATUS");
    t.textColor = dcAccent();
    [c addSubview:t];

    UILabel* s = [[UILabel alloc] init];
    s.tag = 6;
    s.text = OBFNS("entities: 0 · waiting");
    s.textColor = dcText();
    s.adjustsFontSizeToFitWidth = YES;
    s.minimumScaleFactor = 0.7f;
    [c addSubview:s];
    self.statusLabel = s;

    UILabel* m = [[UILabel alloc] init];
    m.tag = 7;
    m.text = OBFNS("waiting for game classes");
    m.numberOfLines = 4;
    m.textColor = dcDim();
    [c addSubview:m];
    self.summaryLabel = m;
    return c;
}

- (UIView*)actionCard:(NSString*)title action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 104;

    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = 3;
    b.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.10f];
    b.layer.cornerRadius = 8.0f;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.borderWidth = 0.7f;
    b.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.24f].CGColor;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:dcText() forState:UIControlStateNormal];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:b];
    return c;
}

- (UIView*)infoCard:(NSString*)text {
    UIView* c = [self card];
    c.tag = 105;

    UILabel* l = [[UILabel alloc] init];
    l.tag = 8;
    l.text = text;
    l.numberOfLines = 0;
    l.textColor = dcDim();
    [c addSubview:l];
    return c;
}

- (void)addCard:(UIView*)c to:(DCPanelPage*)pg right:(BOOL)right h:(CGFloat)h {
    if (right) {
        [pg.right addObject:c];
        [pg.rightH addObject:@(h)];
    } else {
        [pg.left addObject:c];
        [pg.leftH addObject:@(h)];
    }
    [pg.view addSubview:c];
}

- (void)syncSwitch:(UIView*)card block:(void (^)(UISwitch* sw))block {
    UISwitch* sw = (UISwitch*)[card viewWithTag:3];
    if (!sw || !block) return;
    [self.syncs addObject:^{ block(sw); }];
}

#pragma mark - Pages

- (DCPanelPage*)buildRAGE {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    UIView* c1 = [self switchCard:OBFNS("Rage Mode") icon:@"flame.fill" on:gCfg.rage action:@selector(onRage:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.rage; }];

    UIView* c2 = [self switchCard:OBFNS("Aim Bot") icon:@"scope" on:gCfg.aimbot action:@selector(onAimbot:)];
    [self addCard:c2 to:pg right:NO h:38.0f];
    [self syncSwitch:c2 block:^(UISwitch* s) { s.on = gCfg.aimbot; }];

    UIView* c3 = [self switchCard:OBFNS("Silent Aim") icon:@"bolt.fill" on:gCfg.silentAim action:@selector(onSilent:)];
    [self addCard:c3 to:pg right:NO h:38.0f];
    [self syncSwitch:c3 block:^(UISwitch* s) { s.on = gCfg.silentAim; }];

    UIView* c4 = [self switchCard:OBFNS("Aim Head") icon:@"person.fill" on:gCfg.aimHead action:@selector(onHead:)];
    [self addCard:c4 to:pg right:NO h:38.0f];
    [self syncSwitch:c4 block:^(UISwitch* s) { s.on = gCfg.aimHead; }];

    UIView* c5 = [self switchCard:OBFNS("Fire Only") icon:@"hand.tap.fill" on:gCfg.aimOnFire action:@selector(onFireOnly:)];
    [self addCard:c5 to:pg right:NO h:38.0f];
    [self syncSwitch:c5 block:^(UISwitch* s) { s.on = gCfg.aimOnFire; }];

    UIView* c6 = [self switchCard:OBFNS("Humanize") icon:@"hand.raised.fill" on:gCfg.humanize action:@selector(onHumanize:)];
    [self addCard:c6 to:pg right:YES h:38.0f];
    [self syncSwitch:c6 block:^(UISwitch* s) { s.on = gCfg.humanize; }];

    UIView* c7 = [self switchCard:OBFNS("Team Check") icon:@"person.2.fill" on:gCfg.teamCheck action:@selector(onTeamCheck:)];
    [self addCard:c7 to:pg right:YES h:38.0f];
    [self syncSwitch:c7 block:^(UISwitch* s) { s.on = gCfg.teamCheck; }];

    UIView* fov = [self sliderCard:OBFNS("FOV size") min:30 max:420 value:gCfg.aimFov action:@selector(onFov:)];
    self.fovValue = (UILabel*)[fov viewWithTag:4];
    self.fovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimFov];
    [self addCard:fov to:pg right:YES h:56.0f];

    UIView* smooth = [self sliderCard:OBFNS("Aim speed") min:1 max:16 value:gCfg.aimSmooth action:@selector(onSmooth:)];
    self.smoothValue = (UILabel*)[smooth viewWithTag:4];
    self.smoothValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimSmooth];
    [self addCard:smooth to:pg right:YES h:56.0f];

    return pg;
}

- (DCPanelPage*)buildESP {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    UIView* c1 = [self switchCard:OBFNS("ESP") icon:@"eye.fill" on:gCfg.esp action:@selector(onESP:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.esp; }];

    UIView* c2 = [self switchCard:OBFNS("Box") icon:@"rectangle" on:gCfg.espBox action:@selector(onBox:)];
    [self addCard:c2 to:pg right:NO h:38.0f];
    [self syncSwitch:c2 block:^(UISwitch* s) { s.on = gCfg.espBox; }];

    UIView* c3 = [self switchCard:OBFNS("Health") icon:@"heart.fill" on:gCfg.espHealth action:@selector(onHealth:)];
    [self addCard:c3 to:pg right:NO h:38.0f];
    [self syncSwitch:c3 block:^(UISwitch* s) { s.on = gCfg.espHealth; }];

    UIView* c4 = [self switchCard:OBFNS("Head Dot") icon:@"circle.fill" on:gCfg.espHeadDot action:@selector(onHeadDot:)];
    [self addCard:c4 to:pg right:NO h:38.0f];
    [self syncSwitch:c4 block:^(UISwitch* s) { s.on = gCfg.espHeadDot; }];

    UIView* c5 = [self switchCard:OBFNS("Snapline") icon:@"line.diagonal" on:gCfg.espSnapline action:@selector(onSnapline:)];
    [self addCard:c5 to:pg right:NO h:38.0f];
    [self syncSwitch:c5 block:^(UISwitch* s) { s.on = gCfg.espSnapline; }];

    UIView* c6 = [self switchCard:OBFNS("FOV Circle") icon:@"circle.dashed" on:gCfg.showFov action:@selector(onFovCircle:)];
    [self addCard:c6 to:pg right:YES h:38.0f];
    [self syncSwitch:c6 block:^(UISwitch* s) { s.on = gCfg.showFov; }];

    UIView* dist = [self sliderCard:OBFNS("Distance") min:50 max:350 value:gCfg.espDistanceLimit action:@selector(onDistance:)];
    self.distValue = (UILabel*)[dist viewWithTag:4];
    self.distValue.text = [NSString stringWithFormat:@"%.0f m", gCfg.espDistanceLimit];
    [self addCard:dist to:pg right:YES h:56.0f];

    return pg;
}

- (DCPanelPage*)buildMISC {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    UIView* c1 = [self switchCard:OBFNS("No Recoil") icon:@"arrow.up.arrow.down" on:gCfg.noRecoil action:@selector(onNoRecoil:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.noRecoil; }];

    UIView* c2 = [self switchCard:OBFNS("Anti-Ban") icon:@"lock.shield.fill" on:gCfg.antiBan action:@selector(onAntiBan:)];
    [self addCard:c2 to:pg right:NO h:38.0f];
    [self syncSwitch:c2 block:^(UISwitch* s) { s.on = gCfg.antiBan; }];

    [self addCard:[self statusCard] to:pg right:NO h:120.0f];

    [self addCard:[self actionCard:OBFNS("Copy class dump") action:@selector(onDump)] to:pg right:YES h:38.0f];

    UIView* miss = [self sliderCard:OBFNS("Miss chance") min:0 max:30 value:gCfg.missChance * 100.0f action:@selector(onMiss:)];
    self.missValue = (UILabel*)[miss viewWithTag:4];
    self.missValue.text = [NSString stringWithFormat:@"%.0f%%", gCfg.missChance * 100.0f];
    [self addCard:miss to:pg right:YES h:56.0f];

    [self addCard:[self infoCard:OBFNS("Open: triple tap on the screen\nClose: X in the corner\nMove: drag the header\nTeam Check needs team data")]
                to:pg right:YES h:120.0f];

    return pg;
}

#pragma mark - Panel

- (void)buildPanel {
    UIView* p = [[UIView alloc] init];
    p.backgroundColor = [UIColor clearColor];
    p.layer.cornerRadius = 22.0f;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    p.layer.borderWidth = 0.9f;
    p.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.18f].CGColor;
    p.clipsToBounds = YES;
    p.userInteractionEnabled = YES;
    p.hidden = YES;
    [self addSubview:p];
    self.panel = p;

    // 1. monochrome liquid colour blobs behind the glass
    UIView* liquid = [[UIView alloc] init];
    liquid.userInteractionEnabled = NO;
    liquid.backgroundColor = [UIColor clearColor];
    liquid.clipsToBounds = YES;
    [p addSubview:liquid];
    self.liquidBack = liquid;

    CAGradientLayer* ga = [CAGradientLayer layer];
    ga.type = kCAGradientLayerRadial;
    ga.colors = @[
        (__bridge id)[UIColor colorWithWhite:0.55f alpha:0.55f].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.55f alpha:0.0f].CGColor,
    ];
    ga.startPoint = CGPointMake(0.5, 0.5);
    ga.endPoint = CGPointMake(1.0, 1.0);
    [liquid.layer addSublayer:ga];
    self.glowA = ga;

    CAGradientLayer* gb = [CAGradientLayer layer];
    gb.type = kCAGradientLayerRadial;
    gb.colors = @[
        (__bridge id)[UIColor colorWithWhite:0.30f alpha:0.55f].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.30f alpha:0.0f].CGColor,
    ];
    gb.startPoint = CGPointMake(0.5, 0.5);
    gb.endPoint = CGPointMake(1.0, 1.0);
    [liquid.layer addSublayer:gb];
    self.glowB = gb;

    // 2. glass itself: native UIGlassEffect on iOS 26+, dark blur otherwise
    UIVisualEffect* glass = dcSystemGlassEffect();
    UIVisualEffectView* blur = [[UIVisualEffectView alloc] initWithEffect:
        glass ?: [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    blur.userInteractionEnabled = YES;
    [p addSubview:blur];
    self.blur = blur;

    UIView* tint = [[UIView alloc] init];
    tint.tag = 29;
    tint.backgroundColor = [UIColor colorWithWhite:0.0f alpha:(glass ? 0.42f : 0.62f)];
    tint.userInteractionEnabled = NO;
    [p addSubview:tint];

    // 3. glossy top highlight
    CAGradientLayer* gloss = [CAGradientLayer layer];
    gloss.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.11].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.0].CGColor,
    ];
    gloss.startPoint = CGPointMake(0.0, 0.0);
    gloss.endPoint = CGPointMake(0.0, 1.0);
    [p.layer addSublayer:gloss];
    self.gloss = gloss;

    // 4. slow sweeping sheen
    CAGradientLayer* sheen = [CAGradientLayer layer];
    sheen.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.0].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.09].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.0].CGColor,
    ];
    sheen.locations = @[@0.42, @0.5, @0.58];
    sheen.startPoint = CGPointMake(0.0, 0.0);
    sheen.endPoint = CGPointMake(1.0, 1.0);
    [p.layer addSublayer:sheen];
    self.sheen = sheen;

    // 5. specular rim (gradient stroke)
    CAGradientLayer* rim = [CAGradientLayer layer];
    rim.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.65].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.07].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.60f alpha:0.45f].CGColor,
    ];
    rim.startPoint = CGPointMake(0.0, 0.0);
    rim.endPoint = CGPointMake(1.0, 1.0);
    CAShapeLayer* mask = [CAShapeLayer layer];
    mask.fillColor = [UIColor clearColor].CGColor;
    mask.strokeColor = [UIColor whiteColor].CGColor;
    mask.lineWidth = 1.2f;
    rim.mask = mask;
    [p.layer addSublayer:rim];
    self.rim = rim;
    self.rimMask = mask;

    // --- header ----------------------------------------------------------
    UIImageView* logo = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"drop.fill"]];
    logo.tag = 30;
    logo.tintColor = dcAccent2();
    logo.contentMode = UIViewContentModeScaleAspectFit;
    [p addSubview:logo];

    UILabel* title = [[UILabel alloc] init];
    title.tag = 31;
    title.text = OBFNS("dclient");
    title.textColor = dcText();
    [p addSubview:title];

    UILabel* ver = [[UILabel alloc] init];
    ver.tag = 33;
    ver.text = OBFNS("STANDOFF 2 · 1.2.0");
    ver.textAlignment = NSTextAlignmentRight;
    ver.textColor = dcDim();
    [p addSubview:ver];

    // Drag handle: the whole header except the close button.
    UIView* handle = [[UIView alloc] init];
    handle.tag = 36;
    handle.backgroundColor = [UIColor clearColor];
    handle.userInteractionEnabled = YES;
    UIPanGestureRecognizer* pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onHeaderPan:)];
    [handle addGestureRecognizer:pan];
    [p addSubview:handle];
    self.dragHandle = handle;

    UIButton* close = [UIButton buttonWithType:UIButtonTypeCustom];
    close.tag = 32;
    close.backgroundColor = [UIColor colorWithWhite:0.20f alpha:1.0f];
    close.layer.borderWidth = 0.8f;
    close.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.30f].CGColor;
    [close setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    close.tintColor = [UIColor whiteColor];
    [close addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:close];

    // --- tab strip -------------------------------------------------------
    UIView* tabs = [[UIView alloc] init];
    tabs.tag = 34;
    tabs.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.32f];
    tabs.layer.cornerRadius = 10.0f;
    tabs.layer.cornerCurve = kCACornerCurveContinuous;
    tabs.layer.borderWidth = 0.6f;
    tabs.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.09f].CGColor;
    [p addSubview:tabs];

    NSArray<NSArray<NSString*>*>* defs = @[
        @[OBFNS("RAGE"), @"flame.fill"],
        @[OBFNS("ESP"),  @"eye.fill"],
        @[OBFNS("MISC"), @"gearshape.fill"],
    ];
    NSMutableArray<UIView*>* tvs = [NSMutableArray array];
    NSMutableArray<UIView*>* icons = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)defs.count; i++) {
        UIView* tv = [[UIView alloc] init];
        UIImageView* ti = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:defs[i][1]]];
        ti.tag = 20;
        ti.contentMode = UIViewContentModeScaleAspectFit;
        [tv addSubview:ti];
        [icons addObject:ti];

        UILabel* tl = [[UILabel alloc] init];
        tl.tag = 21;
        tl.text = defs[i][0];
        tl.textAlignment = NSTextAlignmentCenter;
        [tv addSubview:tl];

        UIButton* tb = [UIButton buttonWithType:UIButtonTypeCustom];
        tb.tag = 100 + i;
        [tb addTarget:self action:@selector(onTab:) forControlEvents:UIControlEventTouchUpInside];
        [tv addSubview:tb];

        [tabs addSubview:tv];
        [tvs addObject:tv];
    }
    self.tabViews = tvs;
    self.tabIcons = icons;

    // --- content ---------------------------------------------------------
    UIView* content = [[UIView alloc] init];
    content.tag = 35;
    [p addSubview:content];
    self.content = content;

    self.pages = @[[self buildRAGE], [self buildESP], [self buildMISC]];
    for (DCPanelPage* page in self.pages) [content addSubview:page.view];

    self.activeTab = 0;
    [self showTab:0];
    self.panel.bounds = CGRectMake(0.0f, 0.0f, 480.0f, 360.0f);
    [self layoutContents];
}

- (void)showTab:(NSInteger)idx {
    for (NSInteger i = 0; i < (NSInteger)self.pages.count; i++) {
        self.pages[i].view.hidden = (i != idx);
    }
    for (NSInteger i = 0; i < (NSInteger)self.tabViews.count; i++) {
        const BOOL sel = (i == idx);
        UIView* tv = self.tabViews[i];
        UIImageView* ti = (UIImageView*)self.tabIcons[i];
        UILabel* tl = (UILabel*)[tv viewWithTag:21];
        tv.backgroundColor = sel ? [UIColor colorWithWhite:1.0f alpha:0.15f] : [UIColor clearColor];
        tv.layer.cornerRadius = 8.0f;
        tv.layer.cornerCurve = kCACornerCurveContinuous;
        ti.tintColor = sel ? dcAccent2() : dcDim();
        tl.textColor = sel ? dcText() : dcDim();
    }
}

- (void)onTab:(UIButton*)b {
    const NSInteger idx = b.tag - 100;
    if (idx < 0 || idx >= (NSInteger)self.pages.count) return;
    self.activeTab = idx;
    [self showTab:idx];
}

#pragma mark - Layout

- (CGPoint)clampCenter:(CGPoint)c {
    const CGRect b = self.bounds;
    const UIEdgeInsets sa = self.safeAreaInsets;
    const CGFloat halfW = self.panel.bounds.size.width * 0.5f;
    const CGFloat halfH = self.panel.bounds.size.height * 0.5f;
    CGFloat minX = sa.left + halfW;
    CGFloat maxX = b.size.width - sa.right - halfW;
    CGFloat minY = sa.top + halfH;
    CGFloat maxY = b.size.height - sa.bottom - halfH;
    if (minX > maxX) { minX = maxX = b.size.width * 0.5f; }
    if (minY > maxY) { minY = maxY = b.size.height * 0.5f; }
    c.x = MAX(minX, MIN(maxX, c.x));
    c.y = MAX(minY, MIN(maxY, c.y));
    return c;
}

- (void)placePanel {
    const CGRect b = self.bounds;
    if (b.size.width < 100.0f || b.size.height < 100.0f) return;

    const UIEdgeInsets sa = self.safeAreaInsets;
    const CGFloat availW = b.size.width - sa.left - sa.right - 16.0f;
    const CGFloat availH = b.size.height - sa.top - sa.bottom - 16.0f;

    CGFloat w = availW;
    CGFloat h = w / kAspect;
    if (h > availH) {
        h = availH;
        w = h * kAspect;
    }
    if (w > 900.0f) { w = 900.0f; h = w / kAspect; }
    if (w < 240.0f) { w = 240.0f; h = w / kAspect; }

    self.panel.bounds = CGRectMake(0.0f, 0.0f, roundf(w), roundf(h));

    CGPoint center = CGPointMake(sa.left + (b.size.width - sa.left - sa.right) * 0.5f,
                                 sa.top + (b.size.height - sa.top - sa.bottom) * 0.5f);
    if (self.hasCustomCenter) {
        center = [self clampCenter:self.customCenter];
        self.customCenter = center;
    }
    self.panel.center = center;
    [self layoutContents];
}

- (void)layoutContents {
    const CGRect pb = self.panel.bounds;
    if (pb.size.width < 10.0f || pb.size.height < 10.0f) return;

    const CGFloat s = pb.size.width / 480.0f;
    const CGFloat W = pb.size.width;
    const CGFloat H = pb.size.height;
    const CGFloat pad = 10.0f * s;
    const CGFloat headerH = 34.0f * s;
    const CGFloat tabsH = 30.0f * s;
    const CGFloat gap = 8.0f * s;
    const CGFloat corner = 22.0f * s;

    self.panel.layer.cornerRadius = corner;

    // liquid glass layers
    self.liquidBack.frame = pb;
    const CGFloat bw = MAX(160.0f * s, W * 0.78f);
    self.glowA.frame = CGRectMake(-bw * 0.35f, -bw * 0.5f, bw, bw);
    self.glowB.frame = CGRectMake(W - bw * 0.65f, H - bw * 0.55f, bw, bw);
    self.blur.frame = pb;
    UIView* tint = [self.panel viewWithTag:29];
    tint.frame = pb;
    self.gloss.frame = CGRectMake(0.0f, 0.0f, W, H * 0.52f);
    self.sheen.frame = CGRectMake(-W * 0.35f, -H * 0.25f, MAX(140.0f * s, W * 0.55f), H * 1.5f);
    self.rim.frame = pb;
    self.rimMask.frame = pb;
    self.rimMask.lineWidth = MAX(1.0f, 1.2f * s);
    self.rimMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(pb, 0.6f, 0.6f)
                                                  cornerRadius:corner - 0.6f].CGPath;

    UIView* logo = [self.panel viewWithTag:30];
    UILabel* title = (UILabel*)[self.panel viewWithTag:31];
    UIButton* close = (UIButton*)[self.panel viewWithTag:32];
    UILabel* ver = (UILabel*)[self.panel viewWithTag:33];
    UIView* tabs = [self.panel viewWithTag:34];
    UIView* content = [self.panel viewWithTag:35];
    UIView* handle = self.dragHandle;

    logo.frame = CGRectMake(pad + 2.0f * s, pad + (headerH - 18.0f * s) * 0.5f, 18.0f * s, 18.0f * s);
    title.font = [UIFont systemFontOfSize:15.5f * s weight:UIFontWeightHeavy];
    title.frame = CGRectMake(pad + 25.0f * s, pad, 240.0f * s, headerH);
    close.frame = CGRectMake(W - pad - 28.0f * s, pad + (headerH - 28.0f * s) * 0.5f, 28.0f * s, 28.0f * s);
    close.layer.cornerRadius = 14.0f * s;
    ver.font = [UIFont systemFontOfSize:8.0f * s weight:UIFontWeightSemibold];
    ver.frame = CGRectMake(CGRectGetMinX(close.frame) - 8.0f * s - 90.0f * s, pad, 90.0f * s, headerH);

    const CGFloat tabsY = pad + headerH + 2.0f * s;
    handle.frame = CGRectMake(0.0f, 0.0f, CGRectGetMinX(close.frame) - 4.0f * s, tabsY);
    tabs.frame = CGRectMake(pad, tabsY, W - pad * 2.0f, tabsH);

    const NSInteger n = (NSInteger)self.tabViews.count;
    if (n > 0) {
        const CGFloat tw = tabs.bounds.size.width / (CGFloat)n;
        for (NSInteger i = 0; i < n; i++) {
            UIView* tv = self.tabViews[i];
            tv.frame = CGRectMake(tw * (CGFloat)i + 3.0f * s, 3.0f * s,
                                  tw - 6.0f * s, tabsH - 6.0f * s);
            UIImageView* ti = (UIImageView*)self.tabIcons[i];
            UILabel* tl = (UILabel*)[tv viewWithTag:21];
            UIButton* tb = (UIButton*)[tv viewWithTag:100 + i];
            ti.frame = CGRectMake((tv.bounds.size.width - 13.0f * s) * 0.5f,
                                  3.0f * s, 13.0f * s, 13.0f * s);
            tl.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightBold];
            tl.frame = CGRectMake(0.0f, 16.5f * s, tv.bounds.size.width, 10.0f * s);
            tb.frame = tv.bounds;
        }
    }

    const CGFloat contentY = tabsY + tabsH + 6.0f * s;
    content.frame = CGRectMake(pad, contentY, W - pad * 2.0f, H - contentY - pad);
    const CGFloat contentW = content.bounds.size.width;
    const CGFloat colW = (contentW - gap) * 0.5f;
    const CGFloat cardGap = 6.0f * s;

    for (DCPanelPage* pg in self.pages) {
        pg.view.frame = content.bounds;
        CGFloat y = 0.0f;
        for (NSUInteger i = 0; i < pg.left.count; i++) {
            UIView* c = pg.left[i];
            const CGFloat h = pg.leftH[i].floatValue * s;
            c.frame = CGRectMake(0.0f, y, colW, h);
            [self arrangeCard:c h:h s:s];
            y += h + cardGap;
        }
        y = 0.0f;
        for (NSUInteger i = 0; i < pg.right.count; i++) {
            UIView* c = pg.right[i];
            const CGFloat h = pg.rightH[i].floatValue * s;
            c.frame = CGRectMake(colW + gap, y, colW, h);
            [self arrangeCard:c h:h s:s];
            y += h + cardGap;
        }
    }
}

- (void)arrangeCard:(UIView*)c h:(CGFloat)h s:(CGFloat)s {
    const CGFloat w = c.bounds.size.width;
    UIView* icon = [c viewWithTag:1];
    UILabel* lbl = (UILabel*)[c viewWithTag:2];
    UIView* ctl  = [c viewWithTag:3];
    UILabel* val = (UILabel*)[c viewWithTag:4];

    if (c.tag == 101) { // switch
        c.layer.cornerRadius = 10.0f * s;
        icon.frame = CGRectMake(10.0f * s, (h - 16.0f * s) * 0.5f, 16.0f * s, 16.0f * s);
        lbl.font = [UIFont systemFontOfSize:11.5f * s weight:UIFontWeightSemibold];
        lbl.frame = CGRectMake(32.0f * s, 0.0f, w - 32.0f * s - 52.0f * s, h);
        const CGFloat f = 0.60f * s;
        ctl.transform = CGAffineTransformMakeScale(f, f);
        ctl.center = CGPointMake(w - 9.0f * s - 51.0f * f * 0.5f, h * 0.5f);
    } else if (c.tag == 102) { // slider
        c.layer.cornerRadius = 10.0f * s;
        lbl.font = [UIFont systemFontOfSize:10.5f * s weight:UIFontWeightSemibold];
        lbl.frame = CGRectMake(10.0f * s, 5.0f * s, w - 20.0f * s - 58.0f * s, 18.0f * s);
        val.font = [UIFont monospacedDigitSystemFontOfSize:10.5f * s weight:UIFontWeightBold];
        val.frame = CGRectMake(w - 10.0f * s - 58.0f * s, 5.0f * s, 58.0f * s, 18.0f * s);
        ctl.frame = CGRectMake(10.0f * s, 24.0f * s, w - 20.0f * s, 26.0f * s);
    } else if (c.tag == 103) { // status
        c.layer.cornerRadius = 10.0f * s;
        UILabel* t = (UILabel*)[c viewWithTag:5];
        UILabel* st = (UILabel*)[c viewWithTag:6];
        UILabel* m = (UILabel*)[c viewWithTag:7];
        t.font = [UIFont systemFontOfSize:8.0f * s weight:UIFontWeightHeavy];
        t.frame = CGRectMake(10.0f * s, 7.0f * s, w - 20.0f * s, 12.0f * s);
        st.font = [UIFont monospacedDigitSystemFontOfSize:10.5f * s weight:UIFontWeightBold];
        st.frame = CGRectMake(10.0f * s, 19.0f * s, w - 20.0f * s, 16.0f * s);
        m.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightMedium];
        m.frame = CGRectMake(10.0f * s, 37.0f * s, w - 20.0f * s, MAX(20.0f * s, h - 42.0f * s));
    } else if (c.tag == 104) { // action button
        c.layer.cornerRadius = 10.0f * s;
        UIButton* b = (UIButton*)ctl;
        b.titleLabel.font = [UIFont systemFontOfSize:11.0f * s weight:UIFontWeightBold];
        b.layer.cornerRadius = 8.0f * s;
        b.frame = CGRectMake(6.0f * s, 5.0f * s, w - 12.0f * s, h - 10.0f * s);
    } else if (c.tag == 105) { // info text
        c.layer.cornerRadius = 10.0f * s;
        UILabel* l = (UILabel*)[c viewWithTag:8];
        l.font = [UIFont systemFontOfSize:8.0f * s weight:UIFontWeightMedium];
        l.frame = CGRectMake(10.0f * s, 8.0f * s, w - 20.0f * s, h - 16.0f * s);
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.visible && !self.panel.hidden) {
        [self placePanel];
    }
}

- (void)onHeaderPan:(UIPanGestureRecognizer*)g {
    if (g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:self];
        [g setTranslation:CGPointZero inView:self];
        CGPoint c = CGPointMake(self.panel.center.x + t.x, self.panel.center.y + t.y);
        c = [self clampCenter:c];
        self.hasCustomCenter = YES;
        self.customCenter = c;
        self.panel.center = c;
    }
}

#pragma mark - Liquid animation

- (void)startLiquidAnimations {
    if (self.liquidStarted) return;
    self.liquidStarted = YES;

    const CGRect pb = self.panel.bounds;
    const CGFloat W = pb.size.width;
    const CGFloat H = pb.size.height;
    if (W < 10.0f || H < 10.0f) return;

    CAMediaTimingFunction* ease =
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];

    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"position"];
    a.fromValue = [NSValue valueWithCGPoint:CGPointMake(W * 0.12f, H * 0.10f)];
    a.toValue = [NSValue valueWithCGPoint:CGPointMake(W * 0.88f, H * 0.92f)];
    a.duration = 9.0;
    a.autoreverses = YES;
    a.repeatCount = HUGE_VALF;
    a.timingFunction = ease;
    [self.glowA addAnimation:a forKey:@"driftA"];

    CABasicAnimation* b = [CABasicAnimation animationWithKeyPath:@"position"];
    b.fromValue = [NSValue valueWithCGPoint:CGPointMake(W * 0.90f, H * 0.16f)];
    b.toValue = [NSValue valueWithCGPoint:CGPointMake(W * 0.10f, H * 0.86f)];
    b.duration = 12.0;
    b.autoreverses = YES;
    b.repeatCount = HUGE_VALF;
    b.timingFunction = ease;
    [self.glowB addAnimation:b forKey:@"driftB"];

    CABasicAnimation* s = [CABasicAnimation animationWithKeyPath:@"position.x"];
    s.fromValue = @(-W * 0.30f);
    s.toValue = @(W * 1.30f);
    s.duration = 6.0;
    s.repeatCount = HUGE_VALF;
    s.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [self.sheen addAnimation:s forKey:@"sheen"];
}

#pragma mark - Open / close

- (void)showPanel {
    if (self.visible) return;
    [self placePanel];
    [self startLiquidAnimations];
    self.visible = YES;
    self.panel.hidden = NO;
    self.panel.alpha = 0.0f;
    self.panel.transform = CGAffineTransformMakeScale(0.96f, 0.96f);
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.panel.alpha = 1.0f;
                         self.panel.transform = CGAffineTransformIdentity;
                     }
                     completion:nil];
    [self refreshStatus];
}

- (void)closePanel {
    if (!self.visible) return;
    self.visible = NO;
    [UIView animateWithDuration:0.15
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.panel.alpha = 0.0f;
                         self.panel.transform = CGAffineTransformMakeScale(0.96f, 0.96f);
                     }
                     completion:^(BOOL finished) {
                         if (self.visible) return;
                         self.panel.hidden = YES;
                         self.panel.transform = CGAffineTransformIdentity;
                         menu::destroyIfClosed();
                     }];
}

#pragma mark - Status / actions

- (void)refreshStatus {
    if (!self.visible) return;
    for (void (^sync)(void) in self.syncs) sync();

    if (CFAbsoluteTimeGetCurrent() < _statusHoldUntil) return;
    self.statusLabel.text = [NSString stringWithFormat:@"entities: %lu · %s",
                             (unsigned long)gEntities.size(), game::resolverLabel()];

    NSString* sum = [NSString stringWithUTF8String:game::resolvedSummary()];
    if (!sum) sum = @"";
    if (sum.length > 200) sum = [[sum substringToIndex:200] stringByAppendingString:@"..."];
    self.summaryLabel.text = sum;
}

- (void)onDump {
    self.statusLabel.text = @"collecting...";
    _statusHoldUntil = CFAbsoluteTimeGetCurrent() + 5.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        std::string report = dump::collect();
        NSString* text = [NSString stringWithUTF8String:report.c_str()];
        if (!text) text = @"";
        [UIPasteboard generalPasteboard].string = text;
        self.statusLabel.text = [NSString stringWithFormat:@"copied: %lu chars",
                                 (unsigned long)text.length];
        _statusHoldUntil = CFAbsoluteTimeGetCurrent() + 5.0;
    });
}

- (void)onRage:(UISwitch*)s {
    gCfg.rage = s.isOn;
    if (s.isOn) {
        gCfg.aimbot = true;
        gCfg.silentAim = true;
        gCfg.aimHead = true;
        gCfg.humanize = false;
    } else {
        gCfg.aimbot = false;
        gCfg.silentAim = false;
        gCfg.humanize = true;
    }
}

- (void)onAimbot:(UISwitch*)s     { gCfg.aimbot = s.isOn; }
- (void)onSilent:(UISwitch*)s     { gCfg.silentAim = s.isOn; }
- (void)onHead:(UISwitch*)s       { gCfg.aimHead = s.isOn; }
- (void)onFireOnly:(UISwitch*)s   { gCfg.aimOnFire = s.isOn; }
- (void)onHumanize:(UISwitch*)s   { gCfg.humanize = s.isOn; }
- (void)onTeamCheck:(UISwitch*)s  { gCfg.teamCheck = s.isOn; }
- (void)onESP:(UISwitch*)s        { gCfg.esp = s.isOn; }
- (void)onBox:(UISwitch*)s        { gCfg.espBox = s.isOn; }
- (void)onHealth:(UISwitch*)s     { gCfg.espHealth = s.isOn; }
- (void)onHeadDot:(UISwitch*)s    { gCfg.espHeadDot = s.isOn; }
- (void)onSnapline:(UISwitch*)s   { gCfg.espSnapline = s.isOn; }
- (void)onFovCircle:(UISwitch*)s  { gCfg.showFov = s.isOn; }
- (void)onNoRecoil:(UISwitch*)s   { gCfg.noRecoil = s.isOn; }
- (void)onAntiBan:(UISwitch*)s    { gCfg.antiBan = s.isOn; }

- (void)onDistance:(UISlider*)s {
    gCfg.espDistanceLimit = roundf(s.value);
    self.distValue.text = [NSString stringWithFormat:@"%.0f m", gCfg.espDistanceLimit];
}

- (void)onFov:(UISlider*)s {
    gCfg.aimFov = roundf(s.value);
    self.fovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimFov];
}

- (void)onSmooth:(UISlider*)s {
    gCfg.aimSmooth = roundf(s.value);
    self.smoothValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimSmooth];
}

- (void)onMiss:(UISlider*)s {
    gCfg.missChance = roundf(s.value) / 100.0f;
    self.missValue.text = [NSString stringWithFormat:@"%.0f%%", roundf(s.value)];
}

@end

static DCGlassPanelView* gMenuView = nil;
static CGPoint gMenuCenter = {0, 0};
static bool    gMenuCenterSet = false;

namespace menu {

void install() {
    // The panel itself is built lazily on the first triple tap and torn down
    // when closed, so its labels ("Rage Mode", "Silent Aim", ...) are not
    // sitting in memory while the anti-cheat fingerprints the session.
}

bool isOpen() {
    return gMenuView ? gMenuView.visible : false;
}

void openFromTripleTap() {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gMenuView) {
            UIView* root = esp::rootView();
            if (!root) return;
            gMenuView = [[DCGlassPanelView alloc] initWithFrame:root.bounds];
            gMenuView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            if (gMenuCenterSet) {
                gMenuView.hasCustomCenter = YES;
                gMenuView.customCenter = gMenuCenter;
            }
            [root addSubview:gMenuView];
        }
        [gMenuView showPanel];
    });
}

void destroyIfClosed() {
    if (!gMenuView || gMenuView.visible) return;
    if (gMenuView.hasCustomCenter) {
        gMenuCenter = gMenuView.customCenter;
        gMenuCenterSet = true;
    }
    [gMenuView removeFromSuperview];
    gMenuView = nil;
}

} // namespace menu
