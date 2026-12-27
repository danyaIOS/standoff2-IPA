#import "cheat.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// ---------------------------------------------------------------------------
// danyaIOS menu: a black landscape panel with a top bar, icon tab strip
// (HOME / ESP / AIM / SET) and two-column cards: toggle rows, slider blocks
// and status. White text, one violet accent. Only the panel and the floating
// DI button take touches - everything else goes to the game.
// ---------------------------------------------------------------------------

static const CGFloat kCardRadius = 12.0f;
static const CGFloat kSwitchH    = 44.0f;
static const CGFloat kSliderH    = 72.0f;
static const CGFloat kCardGap    = 8.0f;

static UIColor* fmBG(void)     { return [UIColor colorWithRed:0.018f green:0.018f blue:0.026f alpha:0.975f]; }
static UIColor* fmCard(void)   { return [UIColor colorWithRed:0.055f green:0.055f blue:0.075f alpha:1.0f]; }
static UIColor* fmBorder(void) { return [UIColor colorWithWhite:1.0f alpha:0.07f]; }
static UIColor* fmText(void)   { return [UIColor colorWithWhite:0.96f alpha:1.0f]; }
static UIColor* fmDim(void)    { return [UIColor colorWithWhite:0.50f alpha:1.0f]; }
static UIColor* fmAccent(void) { return [UIColor colorWithRed:0.47f green:0.35f blue:0.98f alpha:1.0f]; }

#pragma mark - Page container

@interface FMPage : NSObject
@property (nonatomic, strong) UIView* view;
@property (nonatomic, strong) NSMutableArray<UIView*>* left;
@property (nonatomic, strong) NSMutableArray<NSNumber*>* leftH;
@property (nonatomic, strong) NSMutableArray<UIView*>* right;
@property (nonatomic, strong) NSMutableArray<NSNumber*>* rightH;
@end

@implementation FMPage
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

@interface FMMenuView : UIView
@property (nonatomic, strong) UIButton* button;
@property (nonatomic, strong) UIView* panel;
@property (nonatomic, strong) UIView* content;
@property (nonatomic, strong) NSArray<FMPage*>* pages;
@property (nonatomic, strong) NSArray<UIView*>* tabViews;
@property (nonatomic, strong) NSArray<UIView*>* tabIcons;
@property (nonatomic, strong) NSMutableArray<void (^)(void)>* syncs;
@property (nonatomic, strong) UILabel* statusLabel;
@property (nonatomic, strong) UILabel* summaryLabel;
@property (nonatomic, strong) UILabel* distValue;
@property (nonatomic, strong) UILabel* fovValue;
@property (nonatomic, strong) UILabel* smoothValue;
@property (nonatomic, strong) UILabel* sizeValue;
@property (nonatomic, assign) NSInteger activeTab;
@end

@implementation FMMenuView {
    CFAbsoluteTime _statusHoldUntil;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.syncs = [NSMutableArray array];
        [self buildButton];
        [self buildPanel];

        __weak FMMenuView* weakSelf = self;
        [NSTimer scheduledTimerWithTimeInterval:0.5
                                        repeats:YES
                                          block:^(NSTimer* t) {
                                              [weakSelf refreshStatus];
                                          }];
    }
    return self;
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    if (!self.panel.hidden) {
        UIView* hit = [self.panel hitTest:[self.panel convertPoint:point fromView:self] withEvent:event];
        if (hit) return hit;
        return nil;
    }
    if (!self.button.hidden) {
        UIView* hit = [self.button hitTest:[self.button convertPoint:point fromView:self] withEvent:event];
        if (hit) return hit;
    }
    return nil;
}

#pragma mark - Floating DI button

- (void)buildButton {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.backgroundColor = [UIColor colorWithRed:0.05f green:0.05f blue:0.07f alpha:0.95f];
    b.layer.borderWidth = 1.2f;
    b.layer.borderColor = [fmAccent() colorWithAlphaComponent:0.8f].CGColor;
    b.layer.shadowColor = [UIColor blackColor].CGColor;
    b.layer.shadowOpacity = 0.5f;
    b.layer.shadowRadius = 8.0f;
    b.layer.shadowOffset = CGSizeMake(0.0f, 3.0f);

    [b setTitle:@"DI" forState:UIControlStateNormal];
    [b setTitleColor:fmText() forState:UIControlStateNormal];
    [b setTitleColor:[fmAccent() colorWithAlphaComponent:0.85f] forState:UIControlStateHighlighted];
    [b addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer* pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
    [b addGestureRecognizer:pan];

    [self addSubview:b];
    self.button = b;
    [self applyButtonSize];
    [self layoutDefault];
}

- (void)applyButtonSize {
    const CGFloat s = MAX(32.0f, MIN(96.0f, gCfg.buttonSize));
    self.button.bounds = CGRectMake(0.0f, 0.0f, s, s);
    self.button.layer.cornerRadius = s * 0.30f;
    self.button.layer.cornerCurve = kCACornerCurveContinuous;
    self.button.titleLabel.font = [UIFont systemFontOfSize:s * 0.36f weight:UIFontWeightHeavy];
}

#pragma mark - Cards

- (UIView*)card {
    UIView* c = [[UIView alloc] init];
    c.backgroundColor = fmCard();
    c.layer.cornerRadius = kCardRadius;
    c.layer.cornerCurve = kCACornerCurveContinuous;
    c.layer.borderWidth = 0.6f;
    c.layer.borderColor = fmBorder().CGColor;
    return c;
}

- (UILabel*)cardLabel:(NSString*)title {
    UILabel* l = [[UILabel alloc] init];
    l.text = title;
    l.font = [UIFont systemFontOfSize:15.0f weight:UIFontWeightSemibold];
    l.textColor = fmText();
    l.backgroundColor = [UIColor clearColor];
    return l;
}

- (UIView*)switchCard:(NSString*)title icon:(NSString*)symbol on:(BOOL)on action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 101;

    UIImageView* iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    iv.tag = 1;
    iv.tintColor = fmDim();
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [c addSubview:iv];

    UILabel* l = [self cardLabel:title];
    l.tag = 2;
    [c addSubview:l];

    UISwitch* s = [[UISwitch alloc] init];
    s.tag = 3;
    s.onTintColor = fmAccent();
    s.transform = CGAffineTransformMakeScale(0.70f, 0.70f);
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

    UILabel* l = [self cardLabel:title];
    l.tag = 2;
    [c addSubview:l];

    UILabel* val = [[UILabel alloc] init];
    val.tag = 4;
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:13.0f weight:UIFontWeightBold];
    val.textColor = fmAccent();
    val.text = [NSString stringWithFormat:@"%.0f", v];
    [c addSubview:val];

    UISlider* sl = [[UISlider alloc] init];
    sl.tag = 3;
    sl.minimumValue = mn;
    sl.maximumValue = mx;
    sl.value = v;
    sl.minimumTrackTintColor = fmAccent();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0f alpha:0.14f];
    [sl addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [c addSubview:sl];
    return c;
}

- (UIView*)statusCard {
    UIView* c = [self card];
    c.tag = 103;

    UILabel* t = [[UILabel alloc] init];
    t.tag = 5;
    t.text = @"STATUS";
    t.font = [UIFont systemFontOfSize:9.5f weight:UIFontWeightHeavy];
    t.textColor = fmAccent();
    [c addSubview:t];

    UILabel* s = [[UILabel alloc] init];
    s.tag = 6;
    s.text = @"entities: 0 · none";
    s.font = [UIFont monospacedDigitSystemFontOfSize:14.0f weight:UIFontWeightBold];
    s.textColor = fmText();
    [c addSubview:s];
    self.statusLabel = s;

    UILabel* m = [[UILabel alloc] init];
    m.tag = 7;
    m.text = @"waiting for match data";
    m.numberOfLines = 3;
    m.font = [UIFont systemFontOfSize:9.5f weight:UIFontWeightMedium];
    m.textColor = fmDim();
    [c addSubview:m];
    self.summaryLabel = m;
    return c;
}

- (UIView*)actionCard:(NSString*)title action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 104;

    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = 3;
    b.backgroundColor = [fmAccent() colorWithAlphaComponent:0.22f];
    b.layer.cornerRadius = 10.0f;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.borderWidth = 0.7f;
    b.layer.borderColor = [fmAccent() colorWithAlphaComponent:0.5f].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:14.0f weight:UIFontWeightBold];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:fmText() forState:UIControlStateNormal];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:b];
    return c;
}

- (void)addCard:(UIView*)c to:(FMPage*)pg right:(BOOL)right h:(CGFloat)h {
    if (right) {
        [pg.right addObject:c];
        [pg.rightH addObject:@(h)];
    } else {
        [pg.left addObject:c];
        [pg.leftH addObject:@(h)];
    }
    [pg.view addSubview:c];
}

#pragma mark - Pages

- (void)syncSwitch:(UIView*)card block:(void (^)(UISwitch* sw))block {
    UISwitch* sw = (UISwitch*)[card viewWithTag:3];
    if (!sw || !block) return;
    [self.syncs addObject:^{ block(sw); }];
}

- (FMPage*)buildHome {
    FMPage* pg = [[FMPage alloc] init];

    [self addCard:[self statusCard] to:pg right:NO h:104.0f];

    UIView* c1 = [self switchCard:@"ESP" icon:@"eye.fill" on:gCfg.esp action:@selector(onESP:)];
    [self addCard:c1 to:pg right:NO h:kSwitchH];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.esp; }];

    UIView* c2 = [self switchCard:@"Aim Bot" icon:@"scope" on:gCfg.aimbot action:@selector(onAimbot:)];
    [self addCard:c2 to:pg right:NO h:kSwitchH];
    [self syncSwitch:c2 block:^(UISwitch* s) { s.on = gCfg.aimbot; }];

    UIView* c3 = [self switchCard:@"Silent Aim" icon:@"bolt.fill" on:gCfg.silentAim action:@selector(onSilent:)];
    [self addCard:c3 to:pg right:NO h:kSwitchH];
    [self syncSwitch:c3 block:^(UISwitch* s) { s.on = gCfg.silentAim; }];

    [self addCard:[self actionCard:@"Copy class dump" action:@selector(onDump)] to:pg right:YES h:kSwitchH];

    return pg;
}

- (FMPage*)buildESP {
    FMPage* pg = [[FMPage alloc] init];

    [self addCard:[self switchCard:@"Enabled" icon:@"eye.fill" on:gCfg.esp action:@selector(onESP:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Box" icon:@"rectangle" on:gCfg.espBox action:@selector(onBox:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Health" icon:@"heart.fill" on:gCfg.espHealth action:@selector(onHealth:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Line" icon:@"line.diagonal" on:gCfg.espSnapline action:@selector(onLine:)]
               to:pg right:NO h:kSwitchH];

    UIView* dist = [self sliderCard:@"Distance" min:50 max:275 value:gCfg.espDistance
                             action:@selector(onDistance:)];
    self.distValue = (UILabel*)[dist viewWithTag:4];
    [self addCard:dist to:pg right:YES h:kSliderH];

    return pg;
}

- (FMPage*)buildAIM {
    FMPage* pg = [[FMPage alloc] init];

    [self addCard:[self switchCard:@"Aim Bot" icon:@"scope" on:gCfg.aimbot action:@selector(onAimbot:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Silent Aim" icon:@"bolt.fill" on:gCfg.silentAim action:@selector(onSilent:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Head" icon:@"person.fill" on:gCfg.aimHead action:@selector(onHead:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Fire only" icon:@"flame.fill" on:gCfg.aimOnFire action:@selector(onFireOnly:)]
               to:pg right:NO h:kSwitchH];
    [self addCard:[self switchCard:@"Humanize" icon:@"hand.raised.fill" on:gCfg.humanize action:@selector(onHumanize:)]
               to:pg right:NO h:kSwitchH];

    UIView* fov = [self sliderCard:@"FOV size" min:30 max:300 value:gCfg.aimFov action:@selector(onFov:)];
    self.fovValue = (UILabel*)[fov viewWithTag:4];
    [self addCard:fov to:pg right:YES h:kSliderH];

    UIView* smooth = [self sliderCard:@"Aim speed" min:1 max:16 value:gCfg.aimSmooth action:@selector(onSmooth:)];
    self.smoothValue = (UILabel*)[smooth viewWithTag:4];
    [self addCard:smooth to:pg right:YES h:kSliderH];

    return pg;
}

- (FMPage*)buildSET {
    FMPage* pg = [[FMPage alloc] init];

    [self addCard:[self switchCard:@"Anti-Ban" icon:@"lock.shield.fill" on:gCfg.antiBan action:@selector(onAntiBan:)]
               to:pg right:NO h:kSwitchH];

    UIView* size = [self sliderCard:@"Button size" min:32 max:96 value:gCfg.buttonSize action:@selector(onSize:)];
    self.sizeValue = (UILabel*)[size viewWithTag:4];
    [self addCard:size to:pg right:NO h:kSliderH];

    [self addCard:[self actionCard:@"Copy class dump" action:@selector(onDump)] to:pg right:YES h:kSwitchH];

    return pg;
}

#pragma mark - Panel

- (void)buildPanel {
    UIView* p = [[UIView alloc] init];
    p.backgroundColor = fmBG();
    p.layer.cornerRadius = 18.0f;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    p.layer.borderWidth = 0.8f;
    p.layer.borderColor = fmBorder().CGColor;
    p.hidden = YES;
    [self addSubview:p];
    self.panel = p;

    // --- top bar ---------------------------------------------------------
    UIImageView* logo = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"flame.fill"]];
    logo.tag = 30;
    logo.tintColor = fmAccent();
    logo.contentMode = UIViewContentModeScaleAspectFit;
    [p addSubview:logo];

    UILabel* title = [[UILabel alloc] init];
    title.tag = 31;
    title.text = @"danyaIOS";
    title.font = [UIFont systemFontOfSize:18.0f weight:UIFontWeightHeavy];
    title.textColor = fmText();
    [p addSubview:title];

    UILabel* badge = [[UILabel alloc] init];
    badge.tag = 33;
    badge.text = @"DI";
    badge.textAlignment = NSTextAlignmentCenter;
    badge.font = [UIFont systemFontOfSize:13.0f weight:UIFontWeightHeavy];
    badge.textColor = [UIColor blackColor];
    badge.backgroundColor = [UIColor whiteColor];
    badge.layer.cornerRadius = 15.0f;
    badge.clipsToBounds = YES;
    [p addSubview:badge];

    UIButton* close = [UIButton buttonWithType:UIButtonTypeCustom];
    close.tag = 32;
    close.backgroundColor = fmAccent();
    close.layer.cornerRadius = 16.0f;
    [close setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    close.tintColor = [UIColor whiteColor];
    [close addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:close];

    // --- tab strip -------------------------------------------------------
    UIView* tabs = [[UIView alloc] init];
    tabs.tag = 34;
    tabs.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.35f];
    tabs.layer.cornerRadius = 12.0f;
    [p addSubview:tabs];

    NSArray<NSArray<NSString*>*>* defs = @[
        @[@"HOME", @"house.fill"],
        @[@"ESP",  @"eye.fill"],
        @[@"AIM",  @"scope"],
        @[@"SET",  @"gearshape.fill"],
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
        tl.font = [UIFont systemFontOfSize:9.5f weight:UIFontWeightBold];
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

    self.pages = @[[self buildHome], [self buildESP], [self buildAIM], [self buildSET]];
    for (FMPage* page in self.pages) [content addSubview:page.view];

    self.activeTab = 0;
    [self showTab:0];
    self.panel.frame = CGRectMake(0.0f, 0.0f, 600.0f, 320.0f);
    [self layoutPanelContents];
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
        tv.backgroundColor = sel ? [fmAccent() colorWithAlphaComponent:0.22f] : [UIColor clearColor];
        tv.layer.cornerRadius = 10.0f;
        tv.layer.cornerCurve = kCACornerCurveContinuous;
        ti.tintColor = sel ? fmAccent() : fmDim();
        tl.textColor = sel ? fmText() : fmDim();
    }
}

- (void)onTab:(UIButton*)b {
    const NSInteger idx = b.tag - 100;
    if (idx < 0 || idx >= (NSInteger)self.pages.count) return;
    self.activeTab = idx;
    [self showTab:idx];
}

#pragma mark - Layout

- (void)layoutDefault {
    CGSize s = self.bounds.size;
    if (s.width < 10.0f) return;
    self.button.center = CGPointMake(s.width - 44.0f, s.height * 0.40f);
}

- (void)placePanel {
    const CGRect b = self.bounds;
    const CGFloat inset = 8.0f;
    CGFloat w = b.size.width - inset * 2.0f - self.safeAreaInsets.left - self.safeAreaInsets.right;
    CGFloat h = b.size.height - inset * 2.0f - self.safeAreaInsets.top - self.safeAreaInsets.bottom;
    if (w > 900.0f) w = 900.0f;
    if (h > 520.0f) h = 520.0f;
    if (w < 200.0f) w = 200.0f;
    if (h < 160.0f) h = 160.0f;
    const CGFloat x = self.safeAreaInsets.left + (b.size.width - self.safeAreaInsets.left - self.safeAreaInsets.right - w) * 0.5f;
    const CGFloat y = self.safeAreaInsets.top + (b.size.height - self.safeAreaInsets.top - self.safeAreaInsets.bottom - h) * 0.5f;
    self.panel.frame = CGRectMake(roundf(x), roundf(y), roundf(w), roundf(h));
    [self layoutPanelContents];
}

- (void)layoutPanelContents {
    const CGRect pb = self.panel.bounds;
    if (pb.size.width < 10.0f || pb.size.height < 10.0f) return;

    const CGFloat pad = 10.0f;
    const CGFloat hh = 44.0f;
    const CGFloat tabsH = 52.0f;
    const CGFloat gap = 10.0f;

    UIView* logo = [self.panel viewWithTag:30];
    UILabel* title = (UILabel*)[self.panel viewWithTag:31];
    UIButton* close = (UIButton*)[self.panel viewWithTag:32];
    UILabel* badge = (UILabel*)[self.panel viewWithTag:33];
    UIView* tabs = [self.panel viewWithTag:34];
    UIView* content = [self.panel viewWithTag:35];

    logo.frame = CGRectMake(pad + 4.0f, (hh - 20.0f) * 0.5f, 20.0f, 20.0f);
    title.frame = CGRectMake(pad + 32.0f, 0.0f, 220.0f, hh);
    close.frame = CGRectMake(pb.size.width - pad - 32.0f, (hh - 32.0f) * 0.5f, 32.0f, 32.0f);
    badge.frame = CGRectMake(CGRectGetMinX(close.frame) - 8.0f - 30.0f, (hh - 30.0f) * 0.5f, 30.0f, 30.0f);
    tabs.frame = CGRectMake(pad, hh, pb.size.width - pad * 2.0f, tabsH);
    content.frame = CGRectMake(pad, hh + tabsH + 4.0f,
                               pb.size.width - pad * 2.0f,
                               pb.size.height - hh - tabsH - 4.0f - pad);

    // tab strip geometry
    const NSInteger n = (NSInteger)self.tabViews.count;
    if (n > 0) {
        const CGFloat tw = tabs.bounds.size.width / (CGFloat)n;
        for (NSInteger i = 0; i < n; i++) {
            UIView* tv = self.tabViews[i];
            tv.frame = CGRectMake(tw * (CGFloat)i + 3.0f, 4.0f, tw - 6.0f, tabsH - 8.0f);
            UIImageView* ti = (UIImageView*)self.tabIcons[i];
            UILabel* tl = (UILabel*)[tv viewWithTag:21];
            UIButton* tb = (UIButton*)[tv viewWithTag:100 + i];
            ti.frame = CGRectMake((tv.bounds.size.width - 20.0f) * 0.5f, 6.0f, 20.0f, 20.0f);
            tl.frame = CGRectMake(0.0f, 26.0f, tv.bounds.size.width, 12.0f);
            tb.frame = tv.bounds;
        }
    }

    // pages
    for (FMPage* pg in self.pages) {
        pg.view.frame = content.bounds;
        const CGFloat colW = (content.bounds.size.width - gap) * 0.5f;
        CGFloat y = 0.0f;
        for (NSUInteger i = 0; i < pg.left.count; i++) {
            UIView* c = pg.left[i];
            const CGFloat h = pg.leftH[i].floatValue;
            c.frame = CGRectMake(0.0f, y, colW, h);
            [self arrangeCard:c h:h];
            y += h + kCardGap;
        }
        y = 0.0f;
        for (NSUInteger i = 0; i < pg.right.count; i++) {
            UIView* c = pg.right[i];
            const CGFloat h = pg.rightH[i].floatValue;
            c.frame = CGRectMake(colW + gap, y, colW, h);
            [self arrangeCard:c h:h];
            y += h + kCardGap;
        }
    }
}

- (void)arrangeCard:(UIView*)c h:(CGFloat)h {
    const CGFloat w = c.bounds.size.width;
    UIView* icon = [c viewWithTag:1];
    UILabel* lbl = (UILabel*)[c viewWithTag:2];
    UIView* ctl  = [c viewWithTag:3];
    UILabel* val = (UILabel*)[c viewWithTag:4];

    if (c.tag == 101) { // switch
        icon.frame = CGRectMake(14.0f, (h - 20.0f) * 0.5f, 20.0f, 20.0f);
        lbl.frame = CGRectMake(44.0f, 0.0f, w - 44.0f - 74.0f, h);
        ctl.center = CGPointMake(w - 14.0f - ctl.bounds.size.width * 0.5f, h * 0.5f);
    } else if (c.tag == 102) { // slider
        lbl.frame = CGRectMake(14.0f, 6.0f, w - 14.0f - 62.0f, 24.0f);
        val.frame = CGRectMake(w - 14.0f - 54.0f, 6.0f, 54.0f, 24.0f);
        ctl.frame = CGRectMake(14.0f, 36.0f, w - 28.0f, 28.0f);
    } else if (c.tag == 103) { // status
        UILabel* t = (UILabel*)[c viewWithTag:5];
        UILabel* s = (UILabel*)[c viewWithTag:6];
        UILabel* m = (UILabel*)[c viewWithTag:7];
        t.frame = CGRectMake(14.0f, 8.0f, w - 28.0f, 13.0f);
        s.frame = CGRectMake(14.0f, 21.0f, w - 28.0f, 22.0f);
        m.frame = CGRectMake(14.0f, 44.0f, w - 28.0f, MAX(18.0f, h - 48.0f));
    } else if (c.tag == 104) { // action button
        ctl.frame = CGRectMake(8.0f, 6.0f, w - 16.0f, MAX(24.0f, h - 12.0f));
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    if (s.width < 10.0f) return;

    if (!self.panel.hidden) {
        [self placePanel];
    }

    CGPoint c = self.button.center;
    if (c.x < 10.0f || c.y < 10.0f) {
        c = CGPointMake(s.width - 44.0f, s.height * 0.40f);
    }
    const CGFloat half = MAX(31.0f, gCfg.buttonSize * 0.5f + 10.0f);
    c.x = MAX(half, MIN(s.width - half, c.x));
    c.y = MAX(half + self.safeAreaInsets.top,
              MIN(s.height - half - self.safeAreaInsets.bottom, c.y));
    self.button.center = c;
}

#pragma mark - Actions

- (void)togglePanel {
    [self placePanel];
    self.panel.hidden = NO;
    self.panel.alpha = 0.0f;
    self.panel.transform = CGAffineTransformMakeScale(0.97f, 0.97f);
    self.button.hidden = YES;
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.panel.alpha = 1.0f;
                         self.panel.transform = CGAffineTransformIdentity;
                     }
                     completion:nil];
}

- (void)closePanel {
    [UIView animateWithDuration:0.15
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.panel.alpha = 0.0f;
                         self.panel.transform = CGAffineTransformMakeScale(0.97f, 0.97f);
                     }
                     completion:^(BOOL finished) {
                         self.panel.hidden = YES;
                         self.panel.transform = CGAffineTransformIdentity;
                         self.button.hidden = NO;
                     }];
}

- (void)refreshStatus {
    for (void (^sync)(void) in self.syncs) sync();

    if (CFAbsoluteTimeGetCurrent() < _statusHoldUntil) return;
    self.statusLabel.text = [NSString stringWithFormat:@"entities: %lu · %s",
                             (unsigned long)gEntities.size(), game::resolverLabel()];

    NSString* sum = [NSString stringWithUTF8String:game::resolvedSummary()];
    if (!sum) sum = @"";
    if (sum.length > 150) sum = [[sum substringToIndex:150] stringByAppendingString:@"..."];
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

- (void)onPan:(UIPanGestureRecognizer*)g {
    UIView* v = g.view;
    if (g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:self];
        [g setTranslation:CGPointZero inView:self];
        CGPoint c = CGPointMake(v.center.x + t.x, v.center.y + t.y);
        const CGFloat half = gCfg.buttonSize * 0.5f;
        c.x = MAX(half, MIN(self.bounds.size.width - half, c.x));
        c.y = MAX(half + self.safeAreaInsets.top,
                  MIN(self.bounds.size.height - half - self.safeAreaInsets.bottom, c.y));
        v.center = c;
    }
}

- (void)onESP:(UISwitch*)s       { gCfg.esp = s.isOn; }
- (void)onBox:(UISwitch*)s       { gCfg.espBox = s.isOn; }
- (void)onHealth:(UISwitch*)s    { gCfg.espHealth = s.isOn; }
- (void)onLine:(UISwitch*)s      { gCfg.espSnapline = s.isOn; }
- (void)onAimbot:(UISwitch*)s    { gCfg.aimbot = s.isOn; }
- (void)onSilent:(UISwitch*)s    { gCfg.silentAim = s.isOn; }
- (void)onHead:(UISwitch*)s      { gCfg.aimHead = s.isOn; }
- (void)onFireOnly:(UISwitch*)s  { gCfg.aimOnFire = s.isOn; }
- (void)onHumanize:(UISwitch*)s  { gCfg.humanize = s.isOn; }
- (void)onAntiBan:(UISwitch*)s   { gCfg.antiBan = s.isOn; }

- (void)onDistance:(UISlider*)s {
    gCfg.espDistance = roundf(s.value);
    self.distValue.text = [NSString stringWithFormat:@"%.0f", gCfg.espDistance];
}

- (void)onFov:(UISlider*)s {
    gCfg.aimFov = roundf(s.value);
    self.fovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimFov];
}

- (void)onSmooth:(UISlider*)s {
    gCfg.aimSmooth = roundf(s.value);
    self.smoothValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimSmooth];
}

- (void)onSize:(UISlider*)s {
    gCfg.buttonSize = roundf(s.value);
    self.sizeValue.text = [NSString stringWithFormat:@"%.0f", gCfg.buttonSize];
    [self applyButtonSize];
}

@end

namespace menu {

void install() {
    static FMMenuView* menuView = nil;
    if (menuView) return;
    UIView* root = esp::rootView();
    if (!root) return;
    menuView = [[FMMenuView alloc] initWithFrame:root.bounds];
    menuView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [root addSubview:menuView];
}

} // namespace menu
