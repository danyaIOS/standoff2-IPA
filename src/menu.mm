#import "cheat.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static const CGFloat kPanelWidth = 252.0f;
static const CGFloat kPad        = 14.0f;
static const CGFloat kRowH       = 34.0f;

@interface FMMenuView : UIView
@property (nonatomic, strong) UIButton* button;
@property (nonatomic, strong) UIVisualEffectView* panel;
@property (nonatomic, strong) UILabel* distValue;
@property (nonatomic, strong) UILabel* fovValue;
@property (nonatomic, strong) UILabel* smoothValue;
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

// Only the button and the panel are touchable; everything else is passed
// through to the game.
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    for (UIView* v in self.subviews) {
        if (v.hidden) continue;
        CGPoint p = [v convertPoint:point fromView:self];
        UIView* hit = [v hitTest:p withEvent:event];
        if (hit) return hit;
    }
    return nil;
}

#pragma mark - Build

- (void)buildButton {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(0, 0, 46, 46);
    b.backgroundColor = [UIColor colorWithWhite:0.07f alpha:0.88f];
    b.layer.cornerRadius = 23.0f;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.borderWidth = 1.0f;
    b.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.16f].CGColor;

    UIImageSymbolConfiguration* sym =
        [UIImageSymbolConfiguration configurationWithPointSize:18.0f
                                                        weight:UIImageSymbolWeightMedium];
    UIImage* img = [UIImage systemImageNamed:@"eye.fill" withConfiguration:sym];
    [b setImage:img forState:UIControlStateNormal];
    b.tintColor = [UIColor colorWithWhite:0.94f alpha:1.0f];

    [b addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer* pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
    [b addGestureRecognizer:pan];

    [self addSubview:b];
    self.button = b;
}

- (UILabel*)label:(NSString*)text y:(CGFloat)y x:(CGFloat)x w:(CGFloat)w {
    UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(x, y, w, kRowH)];
    l.text = text;
    l.font = [UIFont systemFontOfSize:13.0f weight:UIFontWeightMedium];
    l.textColor = [UIColor colorWithWhite:0.95f alpha:1.0f];
    l.backgroundColor = [UIColor clearColor];
    return l;
}

- (void)addSwitch:(NSString*)title y:(CGFloat)y on:(BOOL)on sel:(SEL)sel {
    UIView* content = self.panel.contentView;
    [content addSubview:[self label:title y:y x:kPad w:150.0f]];

    UISwitch* s = [[UISwitch alloc] initWithFrame:CGRectZero];
    s.onTintColor = [UIColor colorWithRed:0.20f green:0.80f blue:0.62f alpha:1.0f];
    s.transform = CGAffineTransformMakeScale(0.78f, 0.78f);
    s.on = on;
    s.center = CGPointMake(kPanelWidth - kPad - 20.0f, y + kRowH * 0.5f);
    [s addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [content addSubview:s];
}

- (UILabel*)addSlider:(NSString*)title
                    y:(CGFloat)y
                  min:(float)mn
                  max:(float)mx
                value:(float)v
                  sel:(SEL)sel {
    UIView* content = self.panel.contentView;
    [content addSubview:[self label:title y:y x:kPad w:110.0f]];

    UISlider* sl = [[UISlider alloc] initWithFrame:CGRectMake(kPanelWidth - kPad - 118.0f,
                                                              y + 4.0f, 78.0f, kRowH - 8.0f)];
    sl.minimumValue = mn;
    sl.maximumValue = mx;
    sl.value = v;
    sl.minimumTrackTintColor = [UIColor colorWithRed:0.20f green:0.80f blue:0.62f alpha:1.0f];
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0f alpha:0.18f];
    [sl addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [content addSubview:sl];

    UILabel* val = [[UILabel alloc] initWithFrame:CGRectMake(kPanelWidth - kPad - 36.0f, y, 36.0f, kRowH)];
    val.textAlignment = NSTextAlignmentRight;
    val.font = [UIFont monospacedDigitSystemFontOfSize:11.0f weight:UIFontWeightSemibold];
    val.textColor = [UIColor colorWithWhite:0.90f alpha:1.0f];
    val.text = [NSString stringWithFormat:@"%.0f", v];
    [content addSubview:val];
    return val;
}

- (void)buildPanel {
    UIVisualEffectView* p =
        [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    p.layer.cornerRadius = 16.0f;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    p.layer.borderWidth = 0.5f;
    p.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.14f].CGColor;
    p.clipsToBounds = YES;
    p.hidden = YES;
    [self addSubview:p];
    self.panel = p;

    UIView* content = p.contentView;
    CGFloat y = 12.0f;

    UILabel* title = [[UILabel alloc] initWithFrame:CGRectMake(kPad, y, kPanelWidth - kPad * 2, 16.0f)];
    title.text = @"SILENT EYE";
    title.font = [UIFont systemFontOfSize:12.0f weight:UIFontWeightHeavy];
    title.textColor = [UIColor colorWithWhite:0.98f alpha:1.0f];
    [content addSubview:title];
    y += 17.0f;

    UILabel* sub = [[UILabel alloc] initWithFrame:CGRectMake(kPad, y, kPanelWidth - kPad * 2, 13.0f)];
    sub.text = @"pubg mobile";
    sub.font = [UIFont systemFontOfSize:10.0f weight:UIFontWeightMedium];
    sub.textColor = [UIColor colorWithWhite:0.68f alpha:1.0f];
    [content addSubview:sub];
    y += 24.0f;

    [self addSwitch:@"ESP" y:y on:gCfg.esp sel:@selector(onESP:)];                     y += kRowH;
    self.distValue = [self addSlider:@"Distance" y:y min:50 max:275 value:gCfg.espDistance
                                 sel:@selector(onDistance:)];                          y += kRowH;
    [self addSwitch:@"Box" y:y on:gCfg.espBox sel:@selector(onBox:)];                   y += kRowH;
    [self addSwitch:@"Health" y:y on:gCfg.espHealth sel:@selector(onHealth:)];          y += kRowH;
    [self addSwitch:@"Line" y:y on:gCfg.espSnapline sel:@selector(onLine:)];            y += kRowH;

    [self addSwitch:@"Aim Bot" y:y on:gCfg.aimbot sel:@selector(onAimbot:)];            y += kRowH;
    [self addSwitch:@"Silent Aim" y:y on:gCfg.silentAim sel:@selector(onSilent:)];      y += kRowH;
    [self addSwitch:@"Head" y:y on:gCfg.aimHead sel:@selector(onHead:)];                y += kRowH;
    self.fovValue = [self addSlider:@"FOV" y:y min:30 max:300 value:gCfg.aimFov
                                sel:@selector(onFov:)];                                y += kRowH;
    self.smoothValue = [self addSlider:@"Smooth" y:y min:1 max:16 value:gCfg.aimSmooth
                                   sel:@selector(onSmooth:)];                          y += kRowH;
    [self addSwitch:@"Fire only" y:y on:gCfg.aimOnFire sel:@selector(onFireOnly:)];     y += kRowH;
    [self addSwitch:@"Humanize" y:y on:gCfg.humanize sel:@selector(onHumanize:)];       y += kRowH;

    [self addSwitch:@"Anti-Ban" y:y on:gCfg.antiBan sel:@selector(onAntiBan:)];         y += kRowH;

    // Status row: how many entities are visible and how the offsets were found.
    UILabel* status = [[UILabel alloc] initWithFrame:CGRectMake(kPad, y + 2.0f,
                                                                kPanelWidth - kPad * 2, 14.0f)];
    status.text = @"entities: 0 · none";
    status.font = [UIFont monospacedDigitSystemFontOfSize:10.0f weight:UIFontWeightMedium];
    status.textColor = [UIColor colorWithWhite:0.62f alpha:1.0f];
    [content addSubview:status];
    self.statusLabel = status;
    y += 20.0f;

    // Metadata dump: copies candidate classes and their fields to the clipboard.
    UIButton* dumpBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    dumpBtn.frame = CGRectMake(kPad, y, kPanelWidth - kPad * 2, 30.0f);
    dumpBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.09f];
    dumpBtn.layer.cornerRadius = 8.0f;
    dumpBtn.layer.cornerCurve = kCACornerCurveContinuous;
    dumpBtn.titleLabel.font = [UIFont systemFontOfSize:12.0f weight:UIFontWeightSemibold];
    [dumpBtn setTitle:@"Copy class dump" forState:UIControlStateNormal];
    [dumpBtn setTitleColor:[UIColor colorWithWhite:0.95f alpha:1.0f] forState:UIControlStateNormal];
    [dumpBtn addTarget:self action:@selector(onDump) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:dumpBtn];
    y += 36.0f;

    _panelH = y + 10.0f;
    p.frame = CGRectMake(0.0f, 0.0f, kPanelWidth, _panelH);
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
    CGFloat x = CGRectGetMidX(self.button.frame) - kPanelWidth - 28.0f;
    if (x < 8.0f) x = 8.0f;
    if (x + kPanelWidth > sw - 8.0f) x = sw - 8.0f - kPanelWidth;
    if (x < 8.0f) x = 8.0f;

    CGFloat y = CGRectGetMidY(self.button.frame) - _panelH * 0.5f;
    const CGFloat top = 8.0f + self.safeAreaInsets.top;
    CGFloat bottom = sh - _panelH - 8.0f - self.safeAreaInsets.bottom;
    if (bottom < top) bottom = top;
    if (y < top) y = top;
    if (y > bottom) y = bottom;

    self.panel.frame = CGRectMake(x, y, kPanelWidth, _panelH);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    if (s.width < 10.0f) return;
    CGPoint c = self.button.center;
    if (c.x < 10.0f || c.y < 10.0f) {
        c = CGPointMake(s.width - 44.0f, s.height * 0.40f);
    }
    c.x = MAX(31.0f, MIN(s.width - 31.0f, c.x));
    c.y = MAX(31.0f, MIN(s.height - 31.0f, c.y));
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
    }
    [UIView animateWithDuration:0.16
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.panel.alpha = show ? 1.0f : 0.0f;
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
        c.x = MAX(27.0f, MIN(self.bounds.size.width - 27.0f, c.x));
        c.y = MAX(27.0f + self.safeAreaInsets.top,
                  MIN(self.bounds.size.height - 27.0f - self.safeAreaInsets.bottom, c.y));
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
