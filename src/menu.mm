#import "cheat.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// ---------------------------------------------------------------------------
// danyaIOS menu: a dark panel with a violet accent, section captions and a
// resizable monogram button. Only the button and the panel take touches;
// everything else goes to the game.
// ---------------------------------------------------------------------------

static const CGFloat kPanelW = 258.0f;
static const CGFloat kPadX   = 16.0f;
static const CGFloat kRowH   = 36.0f;

static UIColor* fmAccent(void)  { return [UIColor colorWithRed:0.49f green:0.36f blue:1.00f alpha:1.0f]; }
static UIColor* fmPanelBg(void) { return [UIColor colorWithRed:0.045f green:0.050f blue:0.065f alpha:0.96f]; }
static UIColor* fmText(void)    { return [UIColor colorWithWhite:0.94f alpha:1.0f]; }
static UIColor* fmDim(void)     { return [UIColor colorWithWhite:0.52f alpha:1.0f]; }
static UIColor* fmLine(void)    { return [UIColor colorWithWhite:1.0f alpha:0.07f]; }

@interface FMMenuView : UIView
@property (nonatomic, strong) UIButton* button;
@property (nonatomic, strong) UIView* panel;
@property (nonatomic, strong) UILabel* distValue;
@property (nonatomic, strong) UILabel* fovValue;
@property (nonatomic, strong) UILabel* smoothValue;
@property (nonatomic, strong) UILabel* sizeValue;
@property (nonatomic, strong) UILabel* statusLabel;
@end

@implementation FMMenuView {
    CGFloat _panelH;
    CFAbsoluteTime _statusHoldUntil;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        [self buildButton];
        [self buildPanel];
        [self layoutDefault];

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
    for (UIView* v in self.subviews) {
        if (v.hidden) continue;
        CGPoint p = [v convertPoint:point fromView:self];
        UIView* hit = [v hitTest:p withEvent:event];
        if (hit) return hit;
    }
    return nil;
}

#pragma mark - Button

- (void)buildButton {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.backgroundColor = [UIColor colorWithRed:0.06f green:0.065f blue:0.085f alpha:0.94f];
    b.layer.borderWidth = 1.2f;
    b.layer.borderColor = [fmAccent() colorWithAlphaComponent:0.75f].CGColor;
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
}

- (void)applyButtonSize {
    const CGFloat s = MAX(32.0f, MIN(96.0f, gCfg.buttonSize));
    self.button.bounds = CGRectMake(0.0f, 0.0f, s, s);
    self.button.layer.cornerRadius = s * 0.30f;
    self.button.layer.cornerCurve = kCACornerCurveContinuous;
    self.button.titleLabel.font = [UIFont systemFontOfSize:s * 0.36f weight:UIFontWeightHeavy];
}

#pragma mark - Panel

- (UILabel*)rowLabel:(NSString*)text y:(CGFloat)y {
    UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(kPadX, y, 140.0f, kRowH)];
    l.text = text;
    l.font = [UIFont systemFontOfSize:13.0f weight:UIFontWeightMedium];
    l.textColor = fmText();
    l.backgroundColor = [UIColor clearColor];
    return l;
}

- (void)addSection:(NSString*)title y:(CGFloat*)yp {
    CGFloat y = *yp;
    UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(kPadX, y, kPanelW - kPadX * 2, 14.0f)];
    l.text = title;
    l.font = [UIFont systemFontOfSize:9.5f weight:UIFontWeightHeavy];
    l.textColor = fmDim();
    l.backgroundColor = [UIColor clearColor];
    [self.panel addSubview:l];
    *yp = y + 18.0f;
}

- (void)addSeparator:(CGFloat)y {
    UIView* line = [[UIView alloc] initWithFrame:CGRectMake(kPadX, y, kPanelW - kPadX * 2, 1.0f / [UIScreen mainScreen].scale)];
    line.backgroundColor = fmLine();
    [self.panel addSubview:line];
}

- (void)addSwitch:(NSString*)title y:(CGFloat)y on:(BOOL)on sel:(SEL)sel {
    [self.panel addSubview:[self rowLabel:title y:y]];

    UISwitch* s = [[UISwitch alloc] initWithFrame:CGRectZero];
    s.onTintColor = fmAccent();
    s.transform = CGAffineTransformMakeScale(0.72f, 0.72f);
    s.on = on;
    s.center = CGPointMake(kPanelW - kPadX - 17.0f, y + kRowH * 0.5f);
    [s addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:s];
}

- (UILabel*)addSlider:(NSString*)title
                    y:(CGFloat)y
                  min:(float)mn
                  max:(float)mx
                value:(float)v
                  sel:(SEL)sel {
    [self.panel addSubview:[self rowLabel:title y:y]];

    UISlider* sl = [[UISlider alloc] initWithFrame:CGRectMake(kPanelW - kPadX - 124.0f,
                                                              y + 4.0f, 82.0f, kRowH - 8.0f)];
    sl.minimumValue = mn;
    sl.maximumValue = mx;
    sl.value = v;
    sl.minimumTrackTintColor = fmAccent();
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0f alpha:0.14f];
    [sl addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [self.panel addSubview:sl];

    UILabel* val = [[UILabel alloc] initWithFrame:CGRectMake(kPanelW - kPadX - 38.0f, y, 38.0f, kRowH)];
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:11.5f weight:UIFontWeightBold];
    val.textColor = fmAccent();
    val.text = [NSString stringWithFormat:@"%.0f", v];
    [self.panel addSubview:val];
    return val;
}

- (void)buildPanel {
    UIView* p = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, kPanelW, 100.0f)];
    p.backgroundColor = fmPanelBg();
    p.layer.cornerRadius = 20.0f;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    p.layer.borderWidth = 0.8f;
    p.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.10f].CGColor;
    p.layer.shadowColor = [UIColor blackColor].CGColor;
    p.layer.shadowOpacity = 0.55f;
    p.layer.shadowRadius = 18.0f;
    p.layer.shadowOffset = CGSizeMake(0.0f, 8.0f);
    p.hidden = YES;
    [self addSubview:p];
    self.panel = p;

    CGFloat y = 14.0f;

    // Header: accent dot + brand name, small monogram badge on the right.
    UIView* dot = [[UIView alloc] initWithFrame:CGRectMake(kPadX, y + 5.0f, 7.0f, 7.0f)];
    dot.backgroundColor = fmAccent();
    dot.layer.cornerRadius = 3.5f;
    [p addSubview:dot];

    UILabel* brand = [[UILabel alloc] initWithFrame:CGRectMake(kPadX + 13.0f, y, 170.0f, 18.0f)];
    brand.text = @"danyaIOS";
    brand.font = [UIFont systemFontOfSize:15.0f weight:UIFontWeightHeavy];
    brand.textColor = fmText();
    [p addSubview:brand];

    UILabel* badge = [[UILabel alloc] initWithFrame:CGRectMake(kPanelW - kPadX - 44.0f, y + 1.0f, 44.0f, 16.0f)];
    badge.text = @"PUBGM";
    badge.textAlignment = NSTextAlignmentRight;
    badge.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightBold];
    badge.textColor = fmDim();
    [p addSubview:badge];
    y += 26.0f;

    [self addSeparator:y];
    y += 6.0f;

    // --- ESP -------------------------------------------------------------
    [self addSection:@"ESP" y:&y];
    [self addSwitch:@"Enabled" y:y on:gCfg.esp sel:@selector(onESP:)];                y += kRowH;
    self.distValue = [self addSlider:@"Distance" y:y min:50 max:275 value:gCfg.espDistance
                                 sel:@selector(onDistance:)];                         y += kRowH;
    [self addSwitch:@"Box" y:y on:gCfg.espBox sel:@selector(onBox:)];                  y += kRowH;
    [self addSwitch:@"Health" y:y on:gCfg.espHealth sel:@selector(onHealth:)];         y += kRowH;
    [self addSwitch:@"Line" y:y on:gCfg.espSnapline sel:@selector(onLine:)];           y += kRowH;

    [self addSeparator:y];
    y += 6.0f;

    // --- AIM -------------------------------------------------------------
    [self addSection:@"AIM" y:&y];
    [self addSwitch:@"Aim Bot" y:y on:gCfg.aimbot sel:@selector(onAimbot:)];           y += kRowH;
    [self addSwitch:@"Silent Aim" y:y on:gCfg.silentAim sel:@selector(onSilent:)];     y += kRowH;
    [self addSwitch:@"Head" y:y on:gCfg.aimHead sel:@selector(onHead:)];               y += kRowH;
    self.fovValue = [self addSlider:@"FOV" y:y min:30 max:300 value:gCfg.aimFov
                                sel:@selector(onFov:)];                                y += kRowH;
    self.smoothValue = [self addSlider:@"Smooth" y:y min:1 max:16 value:gCfg.aimSmooth
                                   sel:@selector(onSmooth:)];                          y += kRowH;
    [self addSwitch:@"Fire only" y:y on:gCfg.aimOnFire sel:@selector(onFireOnly:)];    y += kRowH;
    [self addSwitch:@"Humanize" y:y on:gCfg.humanize sel:@selector(onHumanize:)];      y += kRowH;

    [self addSeparator:y];
    y += 6.0f;

    // --- SYSTEM ----------------------------------------------------------
    [self addSection:@"SYSTEM" y:&y];
    [self addSwitch:@"Anti-Ban" y:y on:gCfg.antiBan sel:@selector(onAntiBan:)];        y += kRowH;
    self.sizeValue = [self addSlider:@"Button size" y:y min:32 max:96 value:gCfg.buttonSize
                                 sel:@selector(onSize:)];                              y += kRowH;

    UIButton* dumpBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    dumpBtn.frame = CGRectMake(kPadX, y + 2.0f, kPanelW - kPadX * 2, 32.0f);
    dumpBtn.backgroundColor = [fmAccent() colorWithAlphaComponent:0.14f];
    dumpBtn.layer.cornerRadius = 10.0f;
    dumpBtn.layer.cornerCurve = kCACornerCurveContinuous;
    dumpBtn.layer.borderWidth = 0.8f;
    dumpBtn.layer.borderColor = [fmAccent() colorWithAlphaComponent:0.45f].CGColor;
    dumpBtn.titleLabel.font = [UIFont systemFontOfSize:12.0f weight:UIFontWeightBold];
    [dumpBtn setTitle:@"Copy class dump" forState:UIControlStateNormal];
    [dumpBtn setTitleColor:fmText() forState:UIControlStateNormal];
    [dumpBtn addTarget:self action:@selector(onDump) forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:dumpBtn];
    y += 40.0f;

    // Status footer: dot + entity count + resolver mode.
    UIView* sdot = [[UIView alloc] initWithFrame:CGRectMake(kPadX, y + 5.0f, 6.0f, 6.0f)];
    sdot.backgroundColor = fmDim();
    sdot.layer.cornerRadius = 3.0f;
    [p addSubview:sdot];

    UILabel* status = [[UILabel alloc] initWithFrame:CGRectMake(kPadX + 12.0f, y + 1.0f,
                                                                kPanelW - kPadX * 2 - 12.0f, 14.0f)];
    status.text = @"entities: 0 · none";
    status.font = [UIFont monospacedDigitSystemFontOfSize:10.0f weight:UIFontWeightSemibold];
    status.textColor = fmDim();
    [p addSubview:status];
    self.statusLabel = status;
    y += 20.0f;

    _panelH = y + 4.0f;
    p.frame = CGRectMake(0.0f, 0.0f, kPanelW, _panelH);
}

- (void)refreshStatus {
    if (CFAbsoluteTimeGetCurrent() < _statusHoldUntil) return;
    self.statusLabel.text = [NSString stringWithFormat:@"entities: %lu · %s",
                             (unsigned long)gEntities.size(), game::resolverLabel()];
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

#pragma mark - Layout

- (void)layoutDefault {
    CGSize s = self.bounds.size;
    if (s.width < 10.0f) return;
    self.button.center = CGPointMake(s.width - 44.0f, s.height * 0.40f);
}

- (void)placePanel {
    const CGFloat sw = self.bounds.size.width;
    const CGFloat sh = self.bounds.size.height;
    CGFloat x = CGRectGetMidX(self.button.frame) - kPanelW - 26.0f;
    if (x < 8.0f) x = 8.0f;
    if (x + kPanelW > sw - 8.0f) x = sw - 8.0f - kPanelW;
    if (x < 8.0f) x = 8.0f;

    CGFloat y = CGRectGetMidY(self.button.frame) - _panelH * 0.5f;
    const CGFloat top = 8.0f + self.safeAreaInsets.top;
    CGFloat bottom = sh - _panelH - 8.0f - self.safeAreaInsets.bottom;
    if (bottom < top) bottom = top;
    if (y < top) y = top;
    if (y > bottom) y = bottom;

    self.panel.frame = CGRectMake(x, y, kPanelW, _panelH);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    if (s.width < 10.0f) return;
    CGPoint c = self.button.center;
    if (c.x < 10.0f || c.y < 10.0f) {
        c = CGPointMake(s.width - 44.0f, s.height * 0.40f);
    }
    const CGFloat half = MAX(31.0f, gCfg.buttonSize * 0.5f + 4.0f);
    c.x = MAX(half, MIN(s.width - half, c.x));
    c.y = MAX(half, MIN(s.height - half, c.y));
    self.button.center = c;
    if (!self.panel.hidden) [self placePanel];
}

#pragma mark - Actions

- (void)togglePanel {
    const BOOL show = self.panel.hidden;
    if (show) {
        [self placePanel];
        self.panel.hidden = NO;
        self.panel.alpha = 0.0f;
        self.panel.transform = CGAffineTransformMakeScale(0.96f, 0.96f);
    }
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.panel.alpha = show ? 1.0f : 0.0f;
                         self.panel.transform = CGAffineTransformIdentity;
                     }
                     completion:^(BOOL finished) {
                         if (!show) self.panel.hidden = YES;
                     }];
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
        if (!self.panel.hidden) [self placePanel];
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
    const CGFloat half = MAX(31.0f, gCfg.buttonSize * 0.5f + 4.0f);
    CGPoint c = self.button.center;
    c.x = MAX(half, MIN(self.bounds.size.width - half, c.x));
    c.y = MAX(half, MIN(self.bounds.size.height - half, c.y));
    self.button.center = c;
    if (!self.panel.hidden) [self placePanel];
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
