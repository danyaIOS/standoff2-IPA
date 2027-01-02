#import "cheat.hpp"
#import "obf.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#include <time.h>
#include <string>
#include <string.h>

// ---------------------------------------------------------------------------
// dclient menu: draggable 4:3 liquid-glass panel in a black / grey scheme.
// Tabs: ESP, AIM, RAGE, DEVICE. Opened by a double tap with three fingers,
// closed by the X button, moved freely by dragging the header (it can go
// anywhere, even past the screen edges). The liquid blobs react to dragging,
// tabs and cards animate in, and the DEVICE tab holds the battery / key
// information and the key generator.
// ---------------------------------------------------------------------------

static const CGFloat kAspect = 4.0f / 3.0f;

static UIColor* dcAccent(void)  { return [UIColor colorWithWhite:0.70f alpha:1.0f]; }
static UIColor* dcAccent2(void) { return [UIColor colorWithWhite:0.97f alpha:1.0f]; }
static UIColor* dcText(void)    { return [UIColor colorWithWhite:0.95f alpha:1.0f]; }
static UIColor* dcDim(void)     { return [UIColor colorWithWhite:0.55f alpha:1.0f]; }
static UIColor* dcBorder(void)  { return [UIColor colorWithRed:0.36f green:0.55f blue:1.0f alpha:0.20f]; }
static UIColor* dcBlue(void)    { return [UIColor colorWithRed:0.36f green:0.55f blue:1.0f alpha:1.0f]; }
static UIColor* dcSlate(void)   { return [UIColor colorWithRed:0.26f green:0.30f blue:0.38f alpha:1.0f]; }
static UIColor* dcCardBg(void)  { return [UIColor colorWithRed:0.078f green:0.094f blue:0.125f alpha:0.94f]; }
static UIColor* dcNavy(void)    { return [UIColor colorWithRed:0.040f green:0.055f blue:0.090f alpha:0.96f]; }
static UIColor* dcNavy2(void)   { return [UIColor colorWithRed:0.070f green:0.100f blue:0.160f alpha:0.96f]; }

static NSString* dcFmtVal(float v, int dec) {
    if (dec > 0) return [NSString stringWithFormat:@"%.*f", dec, v];
    return [NSString stringWithFormat:@"%.0f", v];
}

// Writes the text to the clipboard and opens the system share sheet on top of
// the overlay, so the value can also be copied or sent from there.
static void dcShareText(NSString* text, UIView* source) {
    if (text.length == 0) return;
    [UIPasteboard generalPasteboard].string = text;
    UIWindow* ow = esp::window();
    UIViewController* host = ow ? ow.rootViewController : nil;
    if (!host || host.presentedViewController) return;
    UIActivityViewController* av =
        [[UIActivityViewController alloc] initWithActivityItems:@[text] applicationActivities:nil];
    if (av.popoverPresentationController && source) {
        av.popoverPresentationController.sourceView = source;
        av.popoverPresentationController.sourceRect = source.bounds;
    }
    [host presentViewController:av animated:YES completion:nil];
}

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
        self.layer.cornerRadius = 16.0f;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.8f;
        self.layer.borderColor = dcBorder().CGColor;
        self.clipsToBounds = YES;

        _fill = [CAGradientLayer layer];
        _fill.colors = @[
            (__bridge id)dcNavy2().CGColor,
            (__bridge id)dcNavy().CGColor,
        ];
        _fill.startPoint = CGPointMake(0.0, 0.0);
        _fill.endPoint = CGPointMake(1.0, 1.0);
        [self.layer addSublayer:_fill];

        _topLine = [CAGradientLayer layer];
        _topLine.colors = @[
            (__bridge id)[dcBlue() colorWithAlphaComponent:0.0f].CGColor,
            (__bridge id)[dcBlue() colorWithAlphaComponent:0.55f].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.22f].CGColor,
            (__bridge id)[dcBlue() colorWithAlphaComponent:0.0f].CGColor,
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
        UIScrollView* sv = [[UIScrollView alloc] init];
        sv.backgroundColor = [UIColor clearColor];
        sv.showsVerticalScrollIndicator = YES;
        sv.showsHorizontalScrollIndicator = NO;
        sv.alwaysBounceVertical = YES;
        sv.delaysContentTouches = NO;
        sv.canCancelContentTouches = YES;
        _view  = sv;
        _left  = [NSMutableArray array];
        _leftH = [NSMutableArray array];
        _right = [NSMutableArray array];
        _rightH = [NSMutableArray array];
    }
    return self;
}
@end

#pragma mark - Lock / activation screen

@interface DCLockView : UIView <UITextFieldDelegate>
@property (nonatomic, strong) UIView* card;
@property (nonatomic, strong) UITextField* keyField;
@property (nonatomic, strong) UILabel* statusLabel;
@property (nonatomic, strong) UILabel* deviceLabel;
@end

@implementation DCLockView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.55f];
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        UIView* card = [[UIView alloc] init];
        card.backgroundColor = [UIColor clearColor];
        card.layer.cornerRadius = 22.0f;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.layer.borderWidth = 0.9f;
        card.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.18f].CGColor;
        card.clipsToBounds = YES;
        [self addSubview:card];
        self.card = card;

        UIVisualEffectView* blur = [[UIVisualEffectView alloc] initWithEffect:
            dcSystemGlassEffect() ?: [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
        blur.userInteractionEnabled = NO;
        [card addSubview:blur];
        blur.tag = 90;

        UIView* tint = [[UIView alloc] init];
        tint.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.62f];
        tint.userInteractionEnabled = NO;
        [card addSubview:tint];
        tint.tag = 91;

        UILabel* title = [[UILabel alloc] init];
        title.tag = 1;
        title.text = OBFNS("dclient");
        title.textAlignment = NSTextAlignmentCenter;
        title.textColor = dcText();
        [card addSubview:title];

        UILabel* sub = [[UILabel alloc] init];
        sub.tag = 2;
        sub.text = OBFNS("DEVICE KEY");
        sub.textAlignment = NSTextAlignmentCenter;
        sub.textColor = dcAccent();
        [card addSubview:sub];

        UILabel* dev = [[UILabel alloc] init];
        dev.tag = 3;
        dev.text = [NSString stringWithUTF8String:key::deviceId().c_str()];
        dev.textAlignment = NSTextAlignmentCenter;
        dev.textColor = dcDim();
        dev.adjustsFontSizeToFitWidth = YES;
        dev.minimumScaleFactor = 0.6f;
        [card addSubview:dev];
        self.deviceLabel = dev;

        UITextField* tf = [[UITextField alloc] init];
        tf.tag = 4;
        tf.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.45f];
        tf.layer.cornerRadius = 10.0f;
        tf.layer.borderWidth = 0.8f;
        tf.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.22f].CGColor;
        tf.textColor = dcText();
        tf.tintColor = dcAccent2();
        tf.font = [UIFont monospacedSystemFontOfSize:12.0f weight:UIFontWeightSemibold];
        tf.attributedPlaceholder = [[NSAttributedString alloc]
            initWithString:OBFNS("DCL-XXXXXXXX-XXXXXXXXXXXXXXXX")
                attributes:@{ NSForegroundColorAttributeName: dcDim() }];
        tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.spellCheckingType = UITextSpellCheckingTypeNo;
        tf.returnKeyType = UIReturnKeyDone;
        tf.delegate = self;
        tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
        tf.leftViewMode = UITextFieldViewModeAlways;
        [card addSubview:tf];
        self.keyField = tf;

        UIButton* act = [UIButton buttonWithType:UIButtonTypeCustom];
        act.tag = 5;
        act.backgroundColor = [UIColor colorWithWhite:0.92f alpha:0.92f];
        act.layer.cornerRadius = 10.0f;
        [act setTitle:OBFNS("Activate") forState:UIControlStateNormal];
        [act setTitleColor:[UIColor colorWithWhite:0.08f alpha:1.0f] forState:UIControlStateNormal];
        act.titleLabel.font = [UIFont systemFontOfSize:13.0f weight:UIFontWeightBold];
        [act addTarget:self action:@selector(onActivate) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:act];

        UIButton* gen = [UIButton buttonWithType:UIButtonTypeCustom];
        gen.tag = 6;
        gen.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.10f];
        gen.layer.cornerRadius = 10.0f;
        gen.layer.borderWidth = 0.7f;
        gen.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.20f].CGColor;
        [gen setTitle:OBFNS("Create key for this device (30 days)")
             forState:UIControlStateNormal];
        [gen setTitleColor:dcText() forState:UIControlStateNormal];
        gen.titleLabel.font = [UIFont systemFontOfSize:11.0f weight:UIFontWeightSemibold];
        [gen addTarget:self action:@selector(onSelfKey) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:gen];

        UIButton* copy = [UIButton buttonWithType:UIButtonTypeCustom];
        copy.tag = 7;
        copy.backgroundColor = [UIColor clearColor];
        [copy setTitle:OBFNS("Copy device id") forState:UIControlStateNormal];
        [copy setTitleColor:dcAccent() forState:UIControlStateNormal];
        copy.titleLabel.font = [UIFont systemFontOfSize:10.0f weight:UIFontWeightSemibold];
        [copy addTarget:self action:@selector(onCopyId:) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:copy];

        UILabel* status = [[UILabel alloc] init];
        status.tag = 8;
        status.text = @"";
        status.textAlignment = NSTextAlignmentCenter;
        status.textColor = dcDim();
        status.numberOfLines = 2;
        [card addSubview:status];
        self.statusLabel = status;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGRect b = self.bounds;
    const CGFloat w = MIN(b.size.width - 28.0f, 380.0f);
    const CGFloat h = 288.0f;
    const CGFloat x = (b.size.width - w) * 0.5f;
    const CGFloat y = MAX(self.safeAreaInsets.top + 18.0f, b.size.height * 0.12f);
    self.card.frame = CGRectMake(x, y, w, h);
    [self.card viewWithTag:90].frame = self.card.bounds;
    [self.card viewWithTag:91].frame = self.card.bounds;

    [self.card viewWithTag:1].frame = CGRectMake(0, 16, w, 34);
    [(UILabel*)[self.card viewWithTag:1] setFont:[UIFont systemFontOfSize:27.0f weight:UIFontWeightBlack]];
    [self.card viewWithTag:2].frame = CGRectMake(0, 50, w, 14);
    [(UILabel*)[self.card viewWithTag:2] setFont:[UIFont systemFontOfSize:9.0f weight:UIFontWeightHeavy]];
    [self.card viewWithTag:3].frame = CGRectMake(20, 70, w - 40, 16);
    [(UILabel*)[self.card viewWithTag:3] setFont:[UIFont monospacedSystemFontOfSize:9.5f weight:UIFontWeightMedium]];
    [self.card viewWithTag:7].frame = CGRectMake(20, 88, w - 40, 18);
    self.keyField.frame = CGRectMake(18, 112, w - 36, 38);
    [self.card viewWithTag:5].frame = CGRectMake(18, 158, w - 36, 38);
    [self.card viewWithTag:6].frame = CGRectMake(18, 204, w - 36, 34);
    self.statusLabel.frame = CGRectMake(18, 244, w - 36, 30);
}

- (void)refresh {
    self.deviceLabel.text = [NSString stringWithUTF8String:key::deviceId().c_str()];
}

- (void)onCopyId:(UIButton*)sender {
    NSString* dev = [NSString stringWithUTF8String:key::deviceId().c_str()];
    self.statusLabel.text = OBFNS("Device id copied");
    dcShareText(dev, sender);
}

- (void)onActivate {
    NSString* s = self.keyField.text ?: @"";
    if (key::activate(s.UTF8String)) {
        [self.keyField resignFirstResponder];
        menu::hideLock();
    } else {
        self.statusLabel.text = OBFNS("Invalid or expired key for this device");
    }
}

- (void)onSelfKey {
    std::string k = key::makeKey(key::deviceId(), 30);
    if (k.empty()) return;
    NSString* ks = [NSString stringWithUTF8String:k.c_str()];
    self.keyField.text = ks;
    if (key::activate(k)) {
        [self.keyField resignFirstResponder];
        menu::hideLock();
    } else {
        self.statusLabel.text = ks;
    }
}

- (BOOL)textFieldShouldReturn:(UITextField*)textField {
    [textField resignFirstResponder];
    return YES;
}

@end

#pragma mark - Menu view

@interface DCGlassPanelView : UIView <UITextFieldDelegate>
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
@property (nonatomic, strong) UIView* tabIndicator;
@property (nonatomic, strong) NSArray<DCPanelPage*>* pages;
@property (nonatomic, strong) NSArray<UIView*>* tabViews;
@property (nonatomic, strong) NSArray<UIView*>* tabIcons;
@property (nonatomic, strong) NSMutableArray<void (^)(void)>* syncs;
@property (nonatomic, strong) UILabel* statusLabel;
@property (nonatomic, strong) UILabel* summaryLabel;
@property (nonatomic, strong) UILabel* antiBanLabel;
@property (nonatomic, strong) UILabel* batteryValue;
@property (nonatomic, strong) UILabel* keyValue;
@property (nonatomic, strong) UILabel* deviceIdValue;
@property (nonatomic, strong) UILabel* fovValue;
@property (nonatomic, strong) UILabel* speedValue;
@property (nonatomic, strong) UILabel* missValue;
@property (nonatomic, strong) UILabel* distValue;
@property (nonatomic, strong) UILabel* rageFovValue;
@property (nonatomic, strong) UILabel* genDaysValue;
@property (nonatomic, strong) UISlider* genDaysSlider;
@property (nonatomic, strong) UILabel* genKeyLabel;
@property (nonatomic, strong) UITextField* genDeviceField;
@property (nonatomic, copy) NSString* generatedKey;
@property (nonatomic, assign) NSInteger activeTab;
@property (nonatomic, assign) BOOL visible;
@property (nonatomic, assign) BOOL liquidStarted;
@property (nonatomic, assign) BOOL hasCustomCenter;
@property (nonatomic, assign) CGPoint customCenter;
@property (nonatomic, assign) CGSize lastSize;
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, assign) NSInteger segIndex;
@property (nonatomic, strong) UIView* segControl;
@property (nonatomic, strong) UITextField* lockKeyField;
@property (nonatomic, strong) UILabel* lockStatusLabel;
@property (nonatomic, strong) NSMutableArray<UISwitch*>* boundSwitches;
@property (nonatomic, strong) NSMutableArray<NSValue*>* boundSwitchPtrs;
@property (nonatomic, strong) NSMutableArray<UISlider*>* boundSliders;
@property (nonatomic, strong) NSMutableArray<NSValue*>* boundSliderPtrs;
@property (nonatomic, strong) NSMutableArray<NSNumber*>* boundSliderDec;
@property (nonatomic, strong) NSMutableArray<UIButton*>* boundChoices;
@property (nonatomic, strong) NSMutableArray<NSValue*>* boundChoicePtrs;
@property (nonatomic, strong) NSMutableArray<NSArray<NSString*>*>* boundChoiceOptions;
- (instancetype)initWithFrame:(CGRect)frame locked:(BOOL)locked;
@end

static DCGlassPanelView* gMenuView = nil;
static UIAlertController* gLockAlert = nil;
// Where the player last put the panel, as a fraction of the screen, so it is
// restored in the same corner after closing, a rotation or a new launch.
static CGPoint gMenuCenterRel = {0.5f, 0.5f};
static bool    gMenuCenterSet = false;

@implementation DCGlassPanelView {
    CFAbsoluteTime _statusHoldUntil;
    NSTimer* _timer;
    BOOL _observedKeyboard;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame locked:NO];
}

- (instancetype)initWithFrame:(CGRect)frame locked:(BOOL)locked {
    self = [super initWithFrame:frame];
    if (self) {
        self.locked = locked;
        self.backgroundColor = [UIColor clearColor];
        self.syncs = [NSMutableArray array];
        self.boundSwitches = [NSMutableArray array];
        self.boundSwitchPtrs = [NSMutableArray array];
        self.boundSliders = [NSMutableArray array];
        self.boundSliderPtrs = [NSMutableArray array];
        self.boundSliderDec = [NSMutableArray array];
        self.boundChoices = [NSMutableArray array];
        self.boundChoicePtrs = [NSMutableArray array];
        self.boundChoiceOptions = [NSMutableArray array];
        [self buildPanel];

        __weak DCGlassPanelView* weakSelf = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                  repeats:YES
                                                    block:^(NSTimer* t) {
                                                        [weakSelf refreshStatus];
                                                    }];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onKeyboard:)
                                                     name:UIKeyboardWillChangeFrameNotification
                                                   object:nil];
        _observedKeyboard = YES;
    }
    return self;
}

- (void)dealloc {
    [_timer invalidate];
    _timer = nil;
    if (_observedKeyboard) {
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

- (void)onKeyboard:(NSNotification*)note {
    if (!self.visible || !self.window) return;
    NSDictionary* info = note.userInfo;
    CGRect kb = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    kb = [self convertRect:kb fromView:nil];
    const CGFloat overlap = MAX(0.0f, self.bounds.size.height - kb.origin.y);
    const CGFloat shift = (overlap > 20.0f) ? MIN(overlap * 0.55f, 150.0f) : 0.0f;
    const NSTimeInterval dur = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [UIView animateWithDuration:(dur > 0 ? dur : 0.25)
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionCurveEaseOut
                     animations:^{
                         self.transform = CGAffineTransformMakeTranslation(0.0f, -shift);
                     }
                     completion:nil];
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    if (!self.visible || !self.panel || self.panel.hidden) return nil;
    CGPoint p = [self.panel convertPoint:point fromView:self];
    return [self.panel hitTest:p withEvent:event];
}

- (BOOL)textFieldShouldReturn:(UITextField*)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidBeginEditing:(UITextField*)textField {
    // Our overlay window only needs to be key while the keyboard is up.
    UIWindow* w = esp::window();
    if (w && !w.isKeyWindow) [w makeKeyWindow];
}

- (void)textFieldDidEndEditing:(UITextField*)textField {
    UIWindow* gw = esp::gameWindow();
    if (gw) [gw makeKeyWindow];
}

#pragma mark - Building blocks

- (UIView*)card {
    return [[DCGlassCard alloc] init];
}

- (UIView*)switchCard:(NSString*)title icon:(NSString*)symbol on:(BOOL)on action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 101;

    UIView* box = [[UIView alloc] init];
    box.tag = 9;
    box.backgroundColor = [dcBlue() colorWithAlphaComponent:0.16f];
    box.layer.cornerRadius = 8.0f;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.layer.borderWidth = 0.6f;
    box.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.30f].CGColor;
    [c addSubview:box];

    UIImageView* iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    iv.tag = 1;
    iv.tintColor = dcAccent2();
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [box addSubview:iv];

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
    s.onTintColor = dcBlue();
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
    sl.continuous = YES;
    sl.minimumTrackTintColor = dcBlue();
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

- (UIView*)valueCard:(NSString*)title value:(NSString*)value {
    UIView* c = [self card];
    c.tag = 106;

    UIView* bar = [[UIView alloc] init];
    bar.tag = 9;
    bar.backgroundColor = dcBlue();
    bar.layer.cornerRadius = 1.5f;
    [c addSubview:bar];

    UILabel* t = [[UILabel alloc] init];
    t.tag = 5;
    t.text = title;
    t.textColor = dcAccent();
    [c addSubview:t];

    UILabel* v = [[UILabel alloc] init];
    v.tag = 6;
    v.text = value;
    v.textColor = dcText();
    v.adjustsFontSizeToFitWidth = YES;
    v.minimumScaleFactor = 0.6f;
    [c addSubview:v];
    return c;
}

- (UIView*)actionCard:(NSString*)title action:(SEL)sel {
    UIView* c = [self card];
    c.tag = 104;

    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = 3;
    b.backgroundColor = [UIColor colorWithRed:0.20f green:0.32f blue:0.62f alpha:0.95f];
    b.layer.cornerRadius = 9.0f;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.borderWidth = 0.8f;
    b.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.55f].CGColor;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:dcAccent2() forState:UIControlStateNormal];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:b];
    return c;
}

- (UIView*)infoCard:(NSString*)text {
    UIView* c = [self card];
    c.tag = 105;

    UIView* bar = [[UIView alloc] init];
    bar.tag = 9;
    bar.backgroundColor = [dcBlue() colorWithAlphaComponent:0.85f];
    bar.layer.cornerRadius = 1.5f;
    [c addSubview:bar];

    UILabel* l = [[UILabel alloc] init];
    l.tag = 8;
    l.text = text;
    l.numberOfLines = 0;
    l.textColor = dcDim();
    [c addSubview:l];
    return c;
}

- (UIView*)sectionCard:(NSString*)title {
    UIView* v = [[UIView alloc] init];
    v.tag = 110;
    v.backgroundColor = [UIColor clearColor];
    UIView* bar = [[UIView alloc] init];
    bar.tag = 9;
    bar.backgroundColor = dcBlue();
    bar.layer.cornerRadius = 1.5f;
    [v addSubview:bar];
    UILabel* l = [[UILabel alloc] init];
    l.tag = 5;
    l.text = title;
    l.textColor = dcAccent2();
    [v addSubview:l];
    return v;
}

- (UIView*)inputCard:(NSString*)title placeholder:(NSString*)ph text:(NSString*)text {
    UIView* c = [self card];
    c.tag = 108;

    UILabel* t = [[UILabel alloc] init];
    t.tag = 5;
    t.text = title;
    t.textColor = dcAccent();
    [c addSubview:t];

    UITextField* tf = [[UITextField alloc] init];
    tf.tag = 6;
    tf.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.40f];
    tf.layer.cornerRadius = 6.0f;
    tf.layer.borderWidth = 0.6f;
    tf.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.18f].CGColor;
    tf.textColor = dcText();
    tf.tintColor = dcAccent2();
    tf.font = [UIFont monospacedSystemFontOfSize:9.0f weight:UIFontWeightMedium];
    tf.text = text;
    tf.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:ph attributes:@{ NSForegroundColorAttributeName: dcDim() }];
    tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.returnKeyType = UIReturnKeyDone;
    tf.delegate = self;
    tf.adjustsFontSizeToFitWidth = YES;
    tf.minimumFontSize = 6.0f;
    [c addSubview:tf];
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

- (void)syncSlider:(UIView*)card block:(void (^)(UISlider* sl))block {
    UISlider* sl = (UISlider*)[card viewWithTag:3];
    if (!sl || !block) return;
    [self.syncs addObject:^{ block(sl); }];
}

#pragma mark - Bound feature rows

- (void)onBoundSwitch:(UISwitch*)s {
    NSInteger i = [s.accessibilityIdentifier integerValue];
    if (i < 0 || i >= (NSInteger)self.boundSwitchPtrs.count) return;
    bool* p = (bool*)self.boundSwitchPtrs[(NSUInteger)i].pointerValue;
    if (p) *p = s.isOn;
}

- (void)onBoundSlider:(UISlider*)s {
    NSInteger i = [s.accessibilityIdentifier integerValue];
    if (i < 0 || i >= (NSInteger)self.boundSliderPtrs.count) return;
    float* p = (float*)self.boundSliderPtrs[(NSUInteger)i].pointerValue;
    if (p) *p = s.value;
    int dec = [self.boundSliderDec[(NSUInteger)i] intValue];
    UILabel* val = (UILabel*)[s.superview viewWithTag:4];
    if (val) val.text = dcFmtVal(s.value, dec);
}

- (void)onBoundChoice:(UIButton*)b {
    NSInteger i = [b.accessibilityIdentifier integerValue];
    if (i < 0 || i >= (NSInteger)self.boundChoicePtrs.count) return;
    int* p = (int*)self.boundChoicePtrs[(NSUInteger)i].pointerValue;
    NSArray<NSString*>* opts = self.boundChoiceOptions[(NSUInteger)i];
    if (!p || opts.count == 0) return;
    int v = *p;
    v = (v + 1) % (int)opts.count;
    if (v < 0) v = 0;
    *p = v;
    [b setTitle:opts[(NSUInteger)v] forState:UIControlStateNormal];
}

- (void)syncBoundControls {
    const NSUInteger ns = MIN(self.boundSwitches.count, self.boundSwitchPtrs.count);
    for (NSUInteger i = 0; i < ns; i++) {
        bool* p = (bool*)self.boundSwitchPtrs[i].pointerValue;
        if (p) self.boundSwitches[i].on = *p;
    }
    const NSUInteger nsl = MIN(self.boundSliders.count, self.boundSliderPtrs.count);
    for (NSUInteger i = 0; i < nsl; i++) {
        float* p = (float*)self.boundSliderPtrs[i].pointerValue;
        if (!p) continue;
        UISlider* sl = self.boundSliders[i];
        sl.value = *p;
        UILabel* val = (UILabel*)[sl.superview viewWithTag:4];
        if (val) val.text = dcFmtVal(*p, [self.boundSliderDec[i] intValue]);
    }
    const NSUInteger nc = MIN(self.boundChoices.count, self.boundChoicePtrs.count);
    for (NSUInteger i = 0; i < nc; i++) {
        int* p = (int*)self.boundChoicePtrs[i].pointerValue;
        NSArray<NSString*>* opts = self.boundChoiceOptions[i];
        if (!p || opts.count == 0) continue;
        int v = *p;
        if (v < 0) v = 0;
        if (v >= (int)opts.count) v = (int)opts.count - 1;
        [self.boundChoices[i] setTitle:opts[(NSUInteger)v] forState:UIControlStateNormal];
    }
}

- (void)addToggleRow:(DCPanelPage*)pg title:(NSString*)title icon:(NSString*)icon ptr:(bool*)ptr {
    UIView* c = [self switchCard:title icon:icon on:(ptr ? *ptr : false)
                         action:@selector(onBoundSwitch:)];
    UISwitch* sw = (UISwitch*)[c viewWithTag:3];
    NSInteger idx = (NSInteger)self.boundSwitches.count;
    sw.accessibilityIdentifier = [NSString stringWithFormat:@"%ld", (long)idx];
    [self.boundSwitches addObject:sw];
    [self.boundSwitchPtrs addObject:[NSValue valueWithPointer:ptr]];
    [self addCard:c to:pg right:NO h:38.0f];
}

- (void)addSliderRow:(DCPanelPage*)pg title:(NSString*)title ptr:(float*)ptr
                 min:(float)mn max:(float)mx dec:(int)dec {
    float val = ptr ? *ptr : mn;
    if (val < mn) val = mn;
    if (val > mx) val = mx;
    UIView* c = [self sliderCard:title min:mn max:mx value:val action:@selector(onBoundSlider:)];
    UISlider* sl = (UISlider*)[c viewWithTag:3];
    UILabel* lbl = (UILabel*)[c viewWithTag:4];
    if (lbl) lbl.text = dcFmtVal(val, dec);
    NSInteger idx = (NSInteger)self.boundSliders.count;
    sl.accessibilityIdentifier = [NSString stringWithFormat:@"%ld", (long)idx];
    [self.boundSliders addObject:sl];
    [self.boundSliderPtrs addObject:[NSValue valueWithPointer:ptr]];
    [self.boundSliderDec addObject:@(dec)];
    [self addCard:c to:pg right:NO h:50.0f];
}

- (void)addChoiceRow:(DCPanelPage*)pg title:(NSString*)title icon:(NSString*)icon
                 ptr:(int*)ptr options:(NSArray<NSString*>*)options {
    UIView* c = [self card];
    c.tag = 111;

    UIView* box = [[UIView alloc] init];
    box.tag = 9;
    box.backgroundColor = [dcBlue() colorWithAlphaComponent:0.16f];
    box.layer.cornerRadius = 9.0f;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    box.layer.borderWidth = 0.6f;
    box.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.30f].CGColor;
    [c addSubview:box];

    UIImageView* iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:icon]];
    iv.tag = 1;
    iv.tintColor = dcAccent2();
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [box addSubview:iv];

    UILabel* l = [[UILabel alloc] init];
    l.tag = 2;
    l.text = title;
    l.textColor = dcText();
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.7f;
    [c addSubview:l];

    int v = ptr ? *ptr : 0;
    if (options.count == 0) v = 0;
    if (v < 0) v = 0;
    if (v >= (int)options.count) v = (int)MAX((NSInteger)0, (NSInteger)options.count - 1);
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = 3;
    b.backgroundColor = [dcBlue() colorWithAlphaComponent:0.16f];
    b.layer.cornerRadius = 9.0f;
    b.layer.borderWidth = 0.7f;
    b.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.38f].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightBold];
    [b setTitleColor:dcAccent2() forState:UIControlStateNormal];
    if (options.count > 0) [b setTitle:options[(NSUInteger)v] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onBoundChoice:) forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:b];

    NSInteger idx = (NSInteger)self.boundChoices.count;
    b.accessibilityIdentifier = [NSString stringWithFormat:@"%ld", (long)idx];
    [self.boundChoices addObject:b];
    [self.boundChoicePtrs addObject:[NSValue valueWithPointer:ptr]];
    [self.boundChoiceOptions addObject:options ?: @[]];
    [self addCard:c to:pg right:NO h:38.0f];
}

- (void)addSectionRow:(DCPanelPage*)pg title:(NSString*)title {
    [self addCard:[self sectionCard:title] to:pg right:NO h:16.0f];
}

- (void)addInfoRow:(DCPanelPage*)pg text:(NSString*)text {
    [self addCard:[self infoCard:text] to:pg right:NO h:44.0f];
}

#pragma mark - Pages

- (DCPanelPage*)buildESP {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    [self addCard:[self sectionCard:OBFNS("Visuals")] to:pg right:NO h:16.0f];

    UIView* c1 = [self switchCard:OBFNS("ESP") icon:@"eye.fill" on:gCfg.esp action:@selector(onESP:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.esp; }];

    UIView* c2 = [self switchCard:OBFNS("Box") icon:@"rectangle" on:gCfg.espBox action:@selector(onBox:)];
    [self addCard:c2 to:pg right:NO h:38.0f];
    [self syncSwitch:c2 block:^(UISwitch* s) { s.on = gCfg.espBox; }];

    UIView* c3 = [self switchCard:OBFNS("Corners") icon:@"viewfinder" on:gCfg.espCorners action:@selector(onCorners:)];
    [self addCard:c3 to:pg right:NO h:38.0f];
    [self syncSwitch:c3 block:^(UISwitch* s) { s.on = gCfg.espCorners; }];

    UIView* c4 = [self switchCard:OBFNS("Skeleton") icon:@"figure.stand" on:gCfg.espSkeleton action:@selector(onSkeleton:)];
    [self addCard:c4 to:pg right:NO h:38.0f];
    [self syncSwitch:c4 block:^(UISwitch* s) { s.on = gCfg.espSkeleton; }];

    UIView* c5 = [self switchCard:OBFNS("Health") icon:@"heart.fill" on:gCfg.espHealth action:@selector(onHealth:)];
    [self addCard:c5 to:pg right:YES h:38.0f];
    [self syncSwitch:c5 block:^(UISwitch* s) { s.on = gCfg.espHealth; }];

    UIView* c6 = [self switchCard:OBFNS("Head Dot") icon:@"circle.fill" on:gCfg.espHeadDot action:@selector(onHeadDot:)];
    [self addCard:c6 to:pg right:YES h:38.0f];
    [self syncSwitch:c6 block:^(UISwitch* s) { s.on = gCfg.espHeadDot; }];

    UIView* c7 = [self switchCard:OBFNS("Snapline") icon:@"line.diagonal" on:gCfg.espSnapline action:@selector(onSnapline:)];
    [self addCard:c7 to:pg right:YES h:38.0f];
    [self syncSwitch:c7 block:^(UISwitch* s) { s.on = gCfg.espSnapline; }];

    UIView* c8 = [self switchCard:OBFNS("FOV Circle") icon:@"circle.dashed" on:gCfg.showFov action:@selector(onFovCircle:)];
    [self addCard:c8 to:pg right:YES h:38.0f];
    [self syncSwitch:c8 block:^(UISwitch* s) { s.on = gCfg.showFov; }];

    UIView* c9 = [self switchCard:OBFNS("Distance Text") icon:@"textformat.123" on:gCfg.espDistance action:@selector(onDistText:)];
    [self addCard:c9 to:pg right:YES h:38.0f];
    [self syncSwitch:c9 block:^(UISwitch* s) { s.on = gCfg.espDistance; }];

    return pg;
}

- (DCPanelPage*)buildAIM {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    [self addCard:[self sectionCard:OBFNS("Aim Bot")] to:pg right:NO h:16.0f];

    UIView* c1 = [self switchCard:OBFNS("Aim Bot") icon:@"scope" on:gCfg.aimbot action:@selector(onAimbot:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.aimbot; }];

    UIView* c2 = [self switchCard:OBFNS("Silent Aim") icon:@"bolt.fill" on:gCfg.silentAim action:@selector(onSilent:)];
    [self addCard:c2 to:pg right:NO h:38.0f];
    [self syncSwitch:c2 block:^(UISwitch* s) { s.on = gCfg.silentAim; }];

    UIView* c3 = [self switchCard:OBFNS("Aim Head") icon:@"person.fill" on:gCfg.aimHead action:@selector(onHead:)];
    [self addCard:c3 to:pg right:NO h:38.0f];
    [self syncSwitch:c3 block:^(UISwitch* s) { s.on = gCfg.aimHead; }];

    UIView* c4 = [self switchCard:OBFNS("Fire Only") icon:@"hand.tap.fill" on:gCfg.aimOnFire action:@selector(onFireOnly:)];
    [self addCard:c4 to:pg right:NO h:38.0f];
    [self syncSwitch:c4 block:^(UISwitch* s) { s.on = gCfg.aimOnFire; }];

    UIView* c5 = [self switchCard:OBFNS("Humanize") icon:@"hand.raised.fill" on:gCfg.humanize action:@selector(onHumanize:)];
    [self addCard:c5 to:pg right:NO h:38.0f];
    [self syncSwitch:c5 block:^(UISwitch* s) { s.on = gCfg.humanize; }];

    UIView* c6 = [self switchCard:OBFNS("Team Check") icon:@"person.2.fill" on:gCfg.teamCheck action:@selector(onTeamCheck:)];
    [self addCard:c6 to:pg right:YES h:38.0f];
    [self syncSwitch:c6 block:^(UISwitch* s) { s.on = gCfg.teamCheck; }];

    UIView* c7 = [self switchCard:OBFNS("No Recoil") icon:@"arrow.up.arrow.down" on:gCfg.noRecoil action:@selector(onNoRecoil:)];
    [self addCard:c7 to:pg right:YES h:38.0f];
    [self syncSwitch:c7 block:^(UISwitch* s) { s.on = gCfg.noRecoil; }];

    UIView* fov = [self sliderCard:OBFNS("FOV") min:20 max:420 value:gCfg.aimFov action:@selector(onFov:)];
    self.fovValue = (UILabel*)[fov viewWithTag:4];
    self.fovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimFov];
    [self syncSlider:fov block:^(UISlider* s) {
        if (fabsf(s.value - gCfg.aimFov) > 0.6f) s.value = gCfg.aimFov;
    }];
    [self addCard:fov to:pg right:YES h:50.0f];

    UIView* smooth = [self sliderCard:OBFNS("Aim Speed") min:1 max:16 value:gCfg.aimSmooth action:@selector(onSmooth:)];
    self.speedValue = (UILabel*)[smooth viewWithTag:4];
    self.speedValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimSmooth];
    [self syncSlider:smooth block:^(UISlider* s) {
        if (fabsf(s.value - gCfg.aimSmooth) > 0.2f) s.value = gCfg.aimSmooth;
    }];
    [self addCard:smooth to:pg right:YES h:50.0f];

    UIView* miss = [self sliderCard:OBFNS("Miss Chance") min:0 max:30 value:gCfg.missChance * 100.0f action:@selector(onMiss:)];
    self.missValue = (UILabel*)[miss viewWithTag:4];
    self.missValue.text = [NSString stringWithFormat:@"%.0f%%", gCfg.missChance * 100.0f];
    [self syncSlider:miss block:^(UISlider* s) {
        if (fabsf(s.value - gCfg.missChance * 100.0f) > 0.6f) s.value = gCfg.missChance * 100.0f;
    }];
    [self addCard:miss to:pg right:YES h:50.0f];

    return pg;
}

- (DCPanelPage*)buildRAGE {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    [self addCard:[self sectionCard:OBFNS("Rage")] to:pg right:NO h:16.0f];

    UIView* c1 = [self switchCard:OBFNS("Rage Mode") icon:@"flame.fill" on:gCfg.rage action:@selector(onRage:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.rage; }];

    UIView* rf = [self sliderCard:OBFNS("Rage FOV") min:40 max:620 value:gCfg.rageFov action:@selector(onRageFov:)];
    self.rageFovValue = (UILabel*)[rf viewWithTag:4];
    self.rageFovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.rageFov];
    [self syncSlider:rf block:^(UISlider* s) {
        if (fabsf(s.value - gCfg.rageFov) > 0.6f) s.value = gCfg.rageFov;
    }];
    [self addCard:rf to:pg right:NO h:50.0f];

    [self addCard:[self infoCard:OBFNS("Rage Mode snaps instantly inside Rage FOV and ignores Humanize / reaction delay.")]
                to:pg right:NO h:96.0f];

    [self addCard:[self infoCard:OBFNS("Current status and resolver diagnostics are on the Info tab.")]
                to:pg right:YES h:96.0f];

    return pg;
}

- (DCPanelPage*)buildINFO {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    [self addCard:[self sectionCard:OBFNS("Status")] to:pg right:NO h:16.0f];
    [self addCard:[self statusCard] to:pg right:NO h:126.0f];

    UIView* ab = [self valueCard:OBFNS("Anti-Ban diagnostics") value:OBFNS("...")];
    self.antiBanLabel = (UILabel*)[ab viewWithTag:6];
    self.antiBanLabel.numberOfLines = 4;
    self.antiBanLabel.lineBreakMode = NSLineBreakByWordWrapping;
    self.antiBanLabel.adjustsFontSizeToFitWidth = NO;
    [self addCard:ab to:pg right:NO h:88.0f];

    [self addCard:[self sectionCard:OBFNS("About")] to:pg right:YES h:16.0f];
    [self addCard:[self infoCard:OBFNS("dclient · Standoff 2 1.2.0\n\nMenu: double tap with three fingers\nClose: X in the header\nMove: drag the header anywhere")]
                to:pg right:YES h:114.0f];

    return pg;
}

- (DCPanelPage*)buildDEVICE {
    DCPanelPage* pg = [[DCPanelPage alloc] init];

    [self addCard:[self sectionCard:OBFNS("Device")] to:pg right:NO h:16.0f];

    UIView* battery = [self valueCard:OBFNS("Battery") value:OBFNS("--")];
    self.batteryValue = (UILabel*)[battery viewWithTag:6];
    [self addCard:battery to:pg right:NO h:46.0f];

    UIView* keyCard = [self valueCard:OBFNS("Key") value:OBFNS("--")];
    self.keyValue = (UILabel*)[keyCard viewWithTag:6];
    [self addCard:keyCard to:pg right:NO h:46.0f];

    UIView* c1 = [self switchCard:OBFNS("Anti-Ban") icon:@"lock.shield.fill" on:gCfg.antiBan action:@selector(onAntiBan:)];
    [self addCard:c1 to:pg right:NO h:38.0f];
    [self syncSwitch:c1 block:^(UISwitch* s) { s.on = gCfg.antiBan; }];

    // Device id with a copy button
    UIView* idCard = [self card];
    idCard.tag = 107;
    UILabel* idTitle = [[UILabel alloc] init];
    idTitle.tag = 5;
    idTitle.text = OBFNS("Device ID");
    idTitle.textColor = dcAccent();
    [idCard addSubview:idTitle];
    UILabel* idVal = [[UILabel alloc] init];
    idVal.tag = 6;
    idVal.text = [NSString stringWithUTF8String:key::deviceId().c_str()];
    idVal.textColor = dcText();
    idVal.adjustsFontSizeToFitWidth = YES;
    idVal.minimumScaleFactor = 0.55f;
    [idCard addSubview:idVal];
    self.deviceIdValue = idVal;
    UIButton* idBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    idBtn.tag = 7;
    idBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.10f];
    idBtn.layer.cornerRadius = 6.0f;
    [idBtn setTitle:OBFNS("Copy") forState:UIControlStateNormal];
    [idBtn setTitleColor:dcText() forState:UIControlStateNormal];
    idBtn.titleLabel.font = [UIFont systemFontOfSize:8.0f weight:UIFontWeightBold];
    [idBtn addTarget:self action:@selector(onCopyDeviceId:) forControlEvents:UIControlEventTouchUpInside];
    [idCard addSubview:idBtn];
    [self addCard:idCard to:pg right:NO h:50.0f];

    // Key generator (for the owner: make a key for any device id)
    UIView* genInput = [self inputCard:OBFNS("Device ID for key")
                           placeholder:OBFNS("XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX")
                                  text:[NSString stringWithUTF8String:key::deviceId().c_str()]];
    self.genDeviceField = (UITextField*)[genInput viewWithTag:6];
    [self addCard:genInput to:pg right:YES h:50.0f];

    UIView* days = [self sliderCard:OBFNS("Days") min:1 max:365 value:30 action:@selector(onGenDays:)];
    self.genDaysValue = (UILabel*)[days viewWithTag:4];
    self.genDaysValue.text = @"30 d";
    self.genDaysSlider = (UISlider*)[days viewWithTag:3];
    [self addCard:days to:pg right:YES h:50.0f];

    [self addCard:[self actionCard:OBFNS("Generate Key") action:@selector(onGenerateKey)]
                to:pg right:YES h:34.0f];

    UIView* keyOut = [self valueCard:OBFNS("Key for device") value:@""];
    self.genKeyLabel = (UILabel*)[keyOut viewWithTag:6];
    [self addCard:keyOut to:pg right:YES h:50.0f];

    [self addCard:[self actionCard:OBFNS("Copy Key") action:@selector(onCopyGeneratedKey)]
                to:pg right:YES h:34.0f];

    return pg;
}

#pragma mark - Feature pages

- (DCPanelPage*)buildRagePage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("RAGE")];
    [self addToggleRow:pg title:OBFNS("Rage Mode") icon:@"flame.fill" ptr:&gCfg.rage];
    [self addToggleRow:pg title:OBFNS("Vector Aim") icon:@"scope" ptr:&gCfg.vectorAim];
    [self addToggleRow:pg title:OBFNS("Silent Aim") icon:@"bolt.fill" ptr:&gCfg.silentAim];
    [self addSliderRow:pg title:OBFNS("Rage FOV") ptr:&gCfg.rageFov min:40 max:620 dec:0];
    [self addSliderRow:pg title:OBFNS("Aim FOV") ptr:&gCfg.aimFov min:20 max:420 dec:0];
    [self addSectionRow:pg title:OBFNS("Abuse")];
    [self addToggleRow:pg title:OBFNS("Automatic Fire") icon:@"flame" ptr:&gCfg.automaticFire];
    [self addToggleRow:pg title:OBFNS("Quick Scope") icon:@"camera.viewfinder" ptr:&gCfg.quickScope];
    [self addToggleRow:pg title:OBFNS("Aim Through Walls") icon:@"square.stack.3d.up" ptr:&gCfg.aimThroughWalls];
    [self addToggleRow:pg title:OBFNS("AutoWall") icon:@"arrow.up.right.square" ptr:&gCfg.autoWall];
    [self addToggleRow:pg title:OBFNS("Visible Check") icon:@"eye" ptr:&gCfg.visibleCheck];
    [self addToggleRow:pg title:OBFNS("Resolver") icon:@"arrow.triangle.2.circlepath" ptr:&gCfg.resolver];
    [self addToggleRow:pg title:OBFNS("Movement Prediction") icon:@"figure.walk" ptr:&gCfg.prediction];
    [self addToggleRow:pg title:OBFNS("Extrapolation") icon:@"arrow.right.to.line" ptr:&gCfg.extrapolation];
    [self addSliderRow:pg title:OBFNS("Extrapolation Time") ptr:&gCfg.extrapolationTime min:0 max:0.3f dec:2];
    [self addToggleRow:pg title:OBFNS("Multipoint") icon:@"dot.scope" ptr:&gCfg.multipoint];
    [self addSliderRow:pg title:OBFNS("Point Scale") ptr:&gCfg.pointScale min:0 max:1 dec:2];
    [self addChoiceRow:pg title:OBFNS("Hitbox Selection") icon:@"target" ptr:&gCfg.hitbox
               options:@[OBFNS("Head"), OBFNS("Neck"), OBFNS("Chest"), OBFNS("Pelvis")]];
    [self addSliderRow:pg title:OBFNS("Minimum Hit Chance") ptr:&gCfg.minHitChance min:0 max:100 dec:0];
    [self addToggleRow:pg title:OBFNS("Minimum Damage / HP+") icon:@"heart" ptr:&gCfg.hpPlus];
    [self addSliderRow:pg title:OBFNS("Minimum Damage") ptr:&gCfg.minDamage min:0 max:100 dec:0];
    [self addToggleRow:pg title:OBFNS("Remove Recoil") icon:@"arrow.up.arrow.down" ptr:&gCfg.removeRecoil];
    [self addToggleRow:pg title:OBFNS("Remove Spread") icon:@"arrow.left.and.right" ptr:&gCfg.removeSpread];
    [self addToggleRow:pg title:OBFNS("Knifebot") icon:@"scissors" ptr:&gCfg.knifebot];
    [self addSectionRow:pg title:OBFNS("Weapon profiles")];
    [self addSliderRow:pg title:OBFNS("Weapon Profile (0=Global)") ptr:&gCfg.weaponProfile min:0 max:28 dec:0];
    [self addChoiceRow:pg title:OBFNS("Weapon Category") icon:@"square.grid.2x2" ptr:&gCfg.weaponCategory
               options:@[OBFNS("Global"), OBFNS("Rifles"), OBFNS("Pistols"), OBFNS("Shotguns"), OBFNS("Snipers")]];
    [self addInfoRow:pg text:OBFNS("28 individual weapon profiles + Global: profile 0 applies to every weapon, 1..28 override per weapon slot.")];
    return pg;
}

- (DCPanelPage*)buildLegitPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("LEGIT AIM")];
    [self addToggleRow:pg title:OBFNS("Aim Assist") icon:@"scope" ptr:&gCfg.aimAssist];
    [self addToggleRow:pg title:OBFNS("Aim Bot") icon:@"scope" ptr:&gCfg.aimbot];
    [self addSliderRow:pg title:OBFNS("Aim FOV") ptr:&gCfg.aimFov min:20 max:420 dec:0];
    [self addToggleRow:pg title:OBFNS("Draw FOV") icon:@"circle.dashed" ptr:&gCfg.showFov];
    [self addToggleRow:pg title:OBFNS("Target Marker") icon:@"target" ptr:&gCfg.targetMarker];
    [self addSliderRow:pg title:OBFNS("Smooth / Response Time") ptr:&gCfg.aimSmooth min:1 max:16 dec:0];
    [self addSliderRow:pg title:OBFNS("Aim Strength") ptr:&gCfg.aimStrength min:0.1f max:1.5f dec:2];
    [self addChoiceRow:pg title:OBFNS("Smoothing") icon:@"chart.line.uptrend.xyaxis" ptr:&gCfg.smoothingMode
               options:@[OBFNS("Exponential"), OBFNS("Linear")]];
    [self addSliderRow:pg title:OBFNS("Deadzone") ptr:&gCfg.deadzone min:0 max:80 dec:0];
    [self addToggleRow:pg title:OBFNS("Target Lock") icon:@"lock.fill" ptr:&gCfg.targetLock];
    [self addChoiceRow:pg title:OBFNS("Target Priority") icon:@"list.number" ptr:&gCfg.targetPriority
               options:@[OBFNS("Crosshair"), OBFNS("Distance"), OBFNS("Health")]];
    [self addChoiceRow:pg title:OBFNS("Hitbox Priority") icon:@"target" ptr:&gCfg.hitboxPriority
               options:@[OBFNS("Head"), OBFNS("Chest"), OBFNS("Nearest")]];
    [self addSliderRow:pg title:OBFNS("Reaction Delay") ptr:&gCfg.reactionDelay min:0 max:0.5f dec:2];
    [self addSliderRow:pg title:OBFNS("Max Distance") ptr:&gCfg.maxDistance min:10 max:420 dec:0];
    [self addToggleRow:pg title:OBFNS("RCS") icon:@"arrow.down.right" ptr:&gCfg.rcs];
    [self addToggleRow:pg title:OBFNS("Standalone RCS") icon:@"arrow.up.left" ptr:&gCfg.standaloneRcs];
    [self addToggleRow:pg title:OBFNS("Triggerbot") icon:@"hand.tap.fill" ptr:&gCfg.triggerbot];
    [self addSliderRow:pg title:OBFNS("Trigger Delay") ptr:&gCfg.triggerDelay min:0 max:0.5f dec:2];
    [self addSliderRow:pg title:OBFNS("Shot Interval") ptr:&gCfg.shotInterval min:0 max:0.5f dec:2];
    [self addToggleRow:pg title:OBFNS("Scoped Only") icon:@"scope" ptr:&gCfg.scopedOnly];
    [self addToggleRow:pg title:OBFNS("Visible / Smoke / Flash Check") icon:@"eye" ptr:&gCfg.smokeFlashCheck];
    [self addToggleRow:pg title:OBFNS("On Ground Only") icon:@"arrow.down.to.line" ptr:&gCfg.onGroundOnly];
    [self addToggleRow:pg title:OBFNS("Backtrack") icon:@"clock.arrow.circlepath" ptr:&gCfg.backtrack];
    [self addSliderRow:pg title:OBFNS("Backtrack Ms") ptr:&gCfg.backtrackMs min:0 max:300 dec:0];
    [self addToggleRow:pg title:OBFNS("Knifebot") icon:@"scissors" ptr:&gCfg.knifebot];
    [self addChoiceRow:pg title:OBFNS("Weapon Category Profile") icon:@"square.grid.2x2" ptr:&gCfg.weaponCategory
               options:@[OBFNS("Global"), OBFNS("Rifles"), OBFNS("Pistols"), OBFNS("Shotguns"), OBFNS("Snipers")]];
    return pg;
}

- (DCPanelPage*)buildAntiAimPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("ANTI-AIM")];
    [self addToggleRow:pg title:OBFNS("Pitch") icon:@"arrow.up.and.down" ptr:&gCfg.aaPitch];
    [self addToggleRow:pg title:OBFNS("Yaw") icon:@"arrow.left.and.right" ptr:&gCfg.aaYaw];
    [self addToggleRow:pg title:OBFNS("Static Yaw") icon:@"lock" ptr:&gCfg.aaStaticYaw];
    [self addToggleRow:pg title:OBFNS("Freestanding") icon:@"figure.stand" ptr:&gCfg.aaFreestanding];
    [self addToggleRow:pg title:OBFNS("Defensive Anti-Aim") icon:@"shield.fill" ptr:&gCfg.aaDefensive];
    [self addSliderRow:pg title:OBFNS("Defensive Window") ptr:&gCfg.aaDefensiveWindow min:0 max:1 dec:2];
    [self addToggleRow:pg title:OBFNS("Desync Yaw") icon:@"arrow.triangle.swap" ptr:&gCfg.aaSpin];
    [self addSliderRow:pg title:OBFNS("Desync Yaw Value") ptr:&gCfg.aaDesyncYaw min:-90 max:90 dec:0];
    [self addSliderRow:pg title:OBFNS("Desync Distance") ptr:&gCfg.aaDesyncDistance min:0 max:100 dec:0];
    [self addToggleRow:pg title:OBFNS("Spin") icon:@"arrow.clockwise" ptr:&gCfg.aaSpin];
    [self addSliderRow:pg title:OBFNS("Spin Speed") ptr:&gCfg.aaSpinSpeed min:1 max:30 dec:0];
    [self addToggleRow:pg title:OBFNS("Jitter") icon:@"waveform.path" ptr:&gCfg.aaJitter];
    [self addToggleRow:pg title:OBFNS("Yaw Modifier") icon:@"slider.horizontal.3" ptr:&gCfg.aaYawModifier];
    [self addToggleRow:pg title:OBFNS("Adaptive Fakelag") icon:@"timer" ptr:&gCfg.aaFakeLag];
    [self addToggleRow:pg title:OBFNS("Hide Shot Angles") icon:@"eye.slash" ptr:&gCfg.aaHideShot];
    [self addSectionRow:pg title:OBFNS("Angles")];
    [self addSliderRow:pg title:OBFNS("Pitch") ptr:&gCfg.aaPitchValue min:-89 max:89 dec:0];
    [self addSliderRow:pg title:OBFNS("Yaw") ptr:&gCfg.aaYawValue min:-180 max:180 dec:0];
    [self addSliderRow:pg title:OBFNS("Yaw Base") ptr:&gCfg.aaYawBase min:-180 max:180 dec:0];
    [self addSliderRow:pg title:OBFNS("Yaw Offset") ptr:&gCfg.aaYawOffset min:-180 max:180 dec:0];
    return pg;
}

- (DCPanelPage*)buildVisualsPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("PLAYER VISUALS")];
    [self addToggleRow:pg title:OBFNS("Enable ESP") icon:@"eye.fill" ptr:&gCfg.esp];
    [self addToggleRow:pg title:OBFNS("Box ESP") icon:@"rectangle" ptr:&gCfg.espBox];
    [self addToggleRow:pg title:OBFNS("Corner Box") icon:@"viewfinder" ptr:&gCfg.espCorners];
    [self addToggleRow:pg title:OBFNS("Name ESP") icon:@"character.textbox" ptr:&gCfg.espName];
    [self addToggleRow:pg title:OBFNS("Health ESP") icon:@"heart.fill" ptr:&gCfg.espHealth];
    [self addToggleRow:pg title:OBFNS("Armor ESP") icon:@"shield.lefthalf.filled" ptr:&gCfg.espArmor];
    [self addToggleRow:pg title:OBFNS("Skeleton ESP") icon:@"figure.stand" ptr:&gCfg.espSkeleton];
    [self addToggleRow:pg title:OBFNS("Weapon Name / Icon") icon:@"gun" ptr:&gCfg.espWeapon];
    [self addToggleRow:pg title:OBFNS("Head Dot") icon:@"circle.fill" ptr:&gCfg.espHeadDot];
    [self addToggleRow:pg title:OBFNS("Snapline") icon:@"line.diagonal" ptr:&gCfg.espSnapline];
    [self addToggleRow:pg title:OBFNS("Distance Text") icon:@"textformat.123" ptr:&gCfg.espDistance];
    [self addToggleRow:pg title:OBFNS("Offscreen Indicators") icon:@"arrow.up.left.circle" ptr:&gCfg.espOffscreen];
    [self addToggleRow:pg title:OBFNS("Sound ESP") icon:@"waveform" ptr:&gCfg.espSound];
    [self addToggleRow:pg title:OBFNS("Radar Hack") icon:@"map" ptr:&gCfg.espRadar];
    [self addToggleRow:pg title:OBFNS("FOV Circle") icon:@"circle.dashed" ptr:&gCfg.showFov];
    [self addToggleRow:pg title:OBFNS("Team Check") icon:@"person.2.fill" ptr:&gCfg.teamCheck];
    [self addInfoRow:pg text:OBFNS("ESP works through walls. Name and Armor are read from the live player metadata when the game exposes them.")];
    return pg;
}

- (DCPanelPage*)buildChamsPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("CHAMS")];
    [self addToggleRow:pg title:OBFNS("Enemy Chams") icon:@"person.fill" ptr:&gCfg.chamsEnemy];
    [self addToggleRow:pg title:OBFNS("Local Model Chams") icon:@"person.crop.circle" ptr:&gCfg.chamsLocal];
    [self addToggleRow:pg title:OBFNS("Hands Chams") icon:@"hand.raised.fill" ptr:&gCfg.chamsHands];
    [self addToggleRow:pg title:OBFNS("Gloves Chams") icon:@"hand.raised" ptr:&gCfg.chamsGloves];
    [self addToggleRow:pg title:OBFNS("Weapon Chams") icon:@"gun" ptr:&gCfg.chamsWeapon];
    [self addToggleRow:pg title:OBFNS("Visible Only") icon:@"eye" ptr:&gCfg.chamsVisible];
    [self addToggleRow:pg title:OBFNS("Invisible Only") icon:@"eye.slash" ptr:&gCfg.chamsInvisible];
    [self addToggleRow:pg title:OBFNS("Overlay") icon:@"square.stack" ptr:&gCfg.chamsOverlay];
    [self addToggleRow:pg title:OBFNS("History Chams") icon:@"clock.arrow.circlepath" ptr:&gCfg.chamsHistory];
    [self addSliderRow:pg title:OBFNS("Intensity") ptr:&gCfg.chamsIntensity min:0 max:1 dec:2];
    [self addChoiceRow:pg title:OBFNS("Material") icon:@"paintpalette.fill" ptr:&gCfg.chamsStyle
               options:@[OBFNS("Flat"), OBFNS("Material"), OBFNS("Glow"), OBFNS("Aurora"), OBFNS("Crystal")]];
    [self addSliderRow:pg title:OBFNS("Color R") ptr:&gCfg.chamsR min:0 max:1 dec:2];
    [self addSliderRow:pg title:OBFNS("Color G") ptr:&gCfg.chamsG min:0 max:1 dec:2];
    [self addSliderRow:pg title:OBFNS("Color B") ptr:&gCfg.chamsB min:0 max:1 dec:2];
    [self addInfoRow:pg text:OBFNS("Flat / Material / Glow / Aurora / Crystal presets tint the character renderers. History chams keeps previous positions.")];
    return pg;
}

- (DCPanelPage*)buildWorldPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("WORLD VISUALS")];
    [self addToggleRow:pg title:OBFNS("Night Mode") icon:@"moon.stars.fill" ptr:&gCfg.nightMode];
    [self addSliderRow:pg title:OBFNS("World Brightness") ptr:&gCfg.worldBrightness min:0.4f max:1.6f dec:2];
    [self addToggleRow:pg title:OBFNS("Sky Color") icon:@"cloud.sun.fill" ptr:&gCfg.skyColor];
    [self addSliderRow:pg title:OBFNS("Sky R") ptr:&gCfg.skyR min:0 max:1 dec:2];
    [self addSliderRow:pg title:OBFNS("Sky G") ptr:&gCfg.skyG min:0 max:1 dec:2];
    [self addSliderRow:pg title:OBFNS("Sky B") ptr:&gCfg.skyB min:0 max:1 dec:2];
    [self addToggleRow:pg title:OBFNS("Fog Changer") icon:@"cloud.fog.fill" ptr:&gCfg.fogChanger];
    [self addSliderRow:pg title:OBFNS("Fog Density") ptr:&gCfg.fogDensity min:0 max:0.1f dec:3];
    [self addToggleRow:pg title:OBFNS("Color Grading") icon:@"camera.filters" ptr:&gCfg.colorGrading];
    [self addToggleRow:pg title:OBFNS("Bloom") icon:@"sun.max.fill" ptr:&gCfg.bloom];
    [self addToggleRow:pg title:OBFNS("Vignette") icon:@"circle.circle" ptr:&gCfg.vignette];
    [self addChoiceRow:pg title:OBFNS("Snowflakes / Rain / Embers") icon:@"cloud.snow.fill" ptr:&gCfg.weather
               options:@[OBFNS("Off"), OBFNS("Snow"), OBFNS("Rain"), OBFNS("Embers")]];
    [self addToggleRow:pg title:OBFNS("Bullet Tracers") icon:@"scribble" ptr:&gCfg.bulletTracers];
    [self addChoiceRow:pg title:OBFNS("Death Effect") icon:@"burst.fill" ptr:&gCfg.deathEffect
               options:@[OBFNS("Off"), OBFNS("Particles"), OBFNS("Ring"), OBFNS("Soul")]];
    [self addToggleRow:pg title:OBFNS("Grenade Prediction") icon:@"scope" ptr:&gCfg.grenadePrediction];
    [self addToggleRow:pg title:OBFNS("Grenade Warning") icon:@"exclamationmark.triangle.fill" ptr:&gCfg.grenadeWarning];
    [self addToggleRow:pg title:OBFNS("Grenade Damage Estimate") icon:@"heart.text.square" ptr:&gCfg.grenadeDamage];
    [self addChoiceRow:pg title:OBFNS("Environment Preset") icon:@"wand.and.stars" ptr:&gCfg.worldPreset
               options:@[OBFNS("Default"), OBFNS("Night"), OBFNS("Snow"), OBFNS("Cinematic")]];
    return pg;
}

- (DCPanelPage*)buildCameraPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("CAMERA")];
    [self addToggleRow:pg title:OBFNS("Thirdperson") icon:@"person.crop.square" ptr:&gCfg.thirdperson];
    [self addSliderRow:pg title:OBFNS("Thirdperson Distance") ptr:&gCfg.thirdpersonDistance min:1 max:8 dec:1];
    [self addToggleRow:pg title:OBFNS("Aspect Ratio") icon:@"rectangle.arrowtriangle.2.inward" ptr:&gCfg.aspectOverride];
    [self addSliderRow:pg title:OBFNS("Aspect Ratio") ptr:&gCfg.aspectRatio min:1.0f max:3.0f dec:2];
    [self addSliderRow:pg title:OBFNS("Camera FOV (0 = Game)") ptr:&gCfg.cameraFov min:0 max:120 dec:0];
    [self addSliderRow:pg title:OBFNS("Viewmodel FOV") ptr:&gCfg.viewmodelFov min:0 max:120 dec:0];
    [self addSliderRow:pg title:OBFNS("Viewmodel X") ptr:&gCfg.viewmodelX min:-5 max:5 dec:2];
    [self addSliderRow:pg title:OBFNS("Viewmodel Y") ptr:&gCfg.viewmodelY min:-5 max:5 dec:2];
    [self addSliderRow:pg title:OBFNS("Viewmodel Z") ptr:&gCfg.viewmodelZ min:-5 max:5 dec:2];
    [self addToggleRow:pg title:OBFNS("Custom Scope") icon:@"scope" ptr:&gCfg.customScope];
    [self addToggleRow:pg title:OBFNS("Override Zoom") icon:@"plus.magnifyingglass" ptr:&gCfg.overrideZoom];
    [self addToggleRow:pg title:OBFNS("Remove Smoke") icon:@"smoke.fill" ptr:&gCfg.removeSmoke];
    [self addToggleRow:pg title:OBFNS("Remove Flash") icon:@"bolt.fill" ptr:&gCfg.removeFlash];
    [self addToggleRow:pg title:OBFNS("Remove Scope Overlay") icon:@"scope" ptr:&gCfg.removeScopeOverlay];
    [self addToggleRow:pg title:OBFNS("Remove Recoil Overlay") icon:@"arrow.up.arrow.down" ptr:&gCfg.removeRecoilOverlay];
    return pg;
}

- (DCPanelPage*)buildMiscPage {
    DCPanelPage* pg = [[DCPanelPage alloc] init];
    [self addSectionRow:pg title:OBFNS("MISC")];
    [self addToggleRow:pg title:OBFNS("Strafe Assist") icon:@"arrow.left.arrow.right" ptr:&gCfg.strafeAssist];
    [self addToggleRow:pg title:OBFNS("Auto Accept") icon:@"checkmark.circle.fill" ptr:&gCfg.autoAccept];
    [self addToggleRow:pg title:OBFNS("Dodge Match") icon:@"arrow.uturn.backward.circle" ptr:&gCfg.dodgeMatch];
    [self addToggleRow:pg title:OBFNS("Bomb Info") icon:@"bomb.fill" ptr:&gCfg.bombInfo];
    [self addChoiceRow:pg title:OBFNS("Hit Sounds") icon:@"speaker.wave.2.fill" ptr:&gCfg.hitSound
               options:@[OBFNS("Off"), OBFNS("Sound 1"), OBFNS("Sound 2"), OBFNS("Sound 3"), OBFNS("Sound 4"), OBFNS("Sound 5")]];
    [self addToggleRow:pg title:OBFNS("Hit Logs") icon:@"list.bullet.rectangle" ptr:&gCfg.hitLogs];
    [self addToggleRow:pg title:OBFNS("Miss Logs") icon:@"list.bullet" ptr:&gCfg.missLogs];
    [self addToggleRow:pg title:OBFNS("Enemy Chat Revealer") icon:@"bubble.left.and.bubble.right.fill" ptr:&gCfg.enemyChat];
    [self addToggleRow:pg title:OBFNS("Trashtalk / Custom Messages") icon:@"text.bubble.fill" ptr:&gCfg.trashtalk];
    [self addToggleRow:pg title:OBFNS("Player List") icon:@"person.3.fill" ptr:&gCfg.playerList];
    [self addToggleRow:pg title:OBFNS("Ignore ESP / Aim") icon:@"eye.slash.fill" ptr:&gCfg.ignoreEspAim];
    [self addChoiceRow:pg title:OBFNS("Priority") icon:@"flag.fill" ptr:&gCfg.priority
               options:@[OBFNS("Normal"), OBFNS("High Priority"), OBFNS("Body Priority")]];
    [self addToggleRow:pg title:OBFNS("Hide from Screen (Overlay)") icon:@"eye.slash" ptr:&gCfg.hideFromCapture];
    [self addInfoRow:pg text:OBFNS("Player List, hit logs and chat utilities use the live player names/health discovered at runtime.")];
    return pg;
}

#pragma mark - Panel

- (void)buildPanel {
    UIView* p = [[UIView alloc] init];
    p.backgroundColor = [UIColor clearColor];
    p.layer.cornerRadius = 32.0f;
    p.layer.cornerCurve = kCACornerCurveContinuous;
    p.layer.borderWidth = 0.9f;
    p.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.32f].CGColor;
    p.clipsToBounds = YES;
    p.userInteractionEnabled = YES;
    p.hidden = YES;
    [self addSubview:p];
    self.panel = p;

    // 1. deep navy liquid colour blobs behind the glass
    UIView* liquid = [[UIView alloc] init];
    liquid.userInteractionEnabled = NO;
    liquid.backgroundColor = [UIColor clearColor];
    liquid.clipsToBounds = YES;
    [p addSubview:liquid];
    self.liquidBack = liquid;

    CAGradientLayer* ga = [CAGradientLayer layer];
    ga.type = kCAGradientLayerRadial;
    ga.colors = @[
        (__bridge id)[dcBlue() colorWithAlphaComponent:0.52f].CGColor,
        (__bridge id)[dcBlue() colorWithAlphaComponent:0.0f].CGColor,
    ];
    ga.startPoint = CGPointMake(0.5, 0.5);
    ga.endPoint = CGPointMake(1.0, 1.0);
    [liquid.layer addSublayer:ga];
    self.glowA = ga;

    CAGradientLayer* gb = [CAGradientLayer layer];
    gb.type = kCAGradientLayerRadial;
    gb.colors = @[
        (__bridge id)[UIColor colorWithRed:0.20f green:0.32f blue:0.62f alpha:0.60f].CGColor,
        (__bridge id)[UIColor colorWithRed:0.20f green:0.32f blue:0.62f alpha:0.0f].CGColor,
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
    tint.backgroundColor = [UIColor colorWithRed:0.028f green:0.040f blue:0.072f alpha:(glass ? 0.78f : 0.92f)];
    tint.userInteractionEnabled = NO;
    [p addSubview:tint];

    // 3. glossy top highlight
    CAGradientLayer* gloss = [CAGradientLayer layer];
    gloss.colors = @[
        (__bridge id)[dcBlue() colorWithAlphaComponent:0.16f].CGColor,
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
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.08].CGColor,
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
        (__bridge id)[dcBlue() colorWithAlphaComponent:0.75f].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0f alpha:0.14f].CGColor,
        (__bridge id)[UIColor colorWithRed:0.30f green:0.42f blue:0.72f alpha:0.55f].CGColor,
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
    UIView* logo = [[UIView alloc] init];
    logo.tag = 30;
    logo.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.14f];
    logo.layer.borderWidth = 0.8f;
    logo.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.28f].CGColor;
    logo.layer.cornerCurve = kCACornerCurveContinuous;
    [p addSubview:logo];

    UILabel* logoText = [[UILabel alloc] init];
    logoText.tag = 37;
    logoText.text = OBFNS("dc");
    logoText.textAlignment = NSTextAlignmentCenter;
    logoText.textColor = dcAccent2();
    [logo addSubview:logoText];

    UILabel* title = [[UILabel alloc] init];
    title.tag = 31;
    title.text = OBFNS("dclient");
    title.textColor = dcText();
    [p addSubview:title];

    UILabel* ver = [[UILabel alloc] init];
    ver.tag = 33;
    ver.text = OBFNS("STANDOFF 2");
    ver.textAlignment = NSTextAlignmentLeft;
    ver.textColor = dcDim();
    [p addSubview:ver];

    UIImageView* snow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"snowflake"]];
    snow.tag = 38;
    snow.tintColor = dcDim();
    snow.contentMode = UIViewContentModeScaleAspectFit;
    [p addSubview:snow];

    // Drag handle: the whole header except the close button.
    UIView* handle = [[UIView alloc] init];
    handle.tag = 36;
    handle.backgroundColor = [UIColor clearColor];
    handle.userInteractionEnabled = YES;
    UIPanGestureRecognizer* pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onHeaderPan:)];
    [handle addGestureRecognizer:pan];
    // Double tap on the header puts the panel back in the middle of the screen.
    UITapGestureRecognizer* dbl =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onHeaderDoubleTap:)];
    dbl.numberOfTapsRequired = 2;
    [handle addGestureRecognizer:dbl];
    [p addSubview:handle];
    self.dragHandle = handle;

    UIButton* close = [UIButton buttonWithType:UIButtonTypeCustom];
    close.tag = 32;
    close.backgroundColor = [UIColor clearColor];
    [close setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    close.tintColor = dcAccent();
    [close addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:close];

    if (self.locked) {
        UIView* content = [[UIView alloc] init];
        content.tag = 35;
        [p addSubview:content];
        self.content = content;

        DCPanelPage* pg = [[DCPanelPage alloc] init];

        UIView* idCard = [self card];
        idCard.tag = 107;
        UILabel* idTitle = [[UILabel alloc] init];
        idTitle.tag = 5;
        idTitle.text = OBFNS("Device ID");
        idTitle.textColor = dcAccent();
        [idCard addSubview:idTitle];
        UILabel* idVal = [[UILabel alloc] init];
        idVal.tag = 6;
        idVal.text = [NSString stringWithUTF8String:key::deviceId().c_str()];
        idVal.textColor = dcText();
        idVal.adjustsFontSizeToFitWidth = YES;
        idVal.minimumScaleFactor = 0.55f;
        [idCard addSubview:idVal];
        self.deviceIdValue = idVal;
        UIButton* idBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        idBtn.tag = 7;
        idBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.10f];
        idBtn.layer.cornerRadius = 6.0f;
        [idBtn setTitle:OBFNS("Copy") forState:UIControlStateNormal];
        [idBtn setTitleColor:dcText() forState:UIControlStateNormal];
        idBtn.titleLabel.font = [UIFont systemFontOfSize:8.0f weight:UIFontWeightBold];
        [idBtn addTarget:self action:@selector(onCopyDeviceId:) forControlEvents:UIControlEventTouchUpInside];
        [idCard addSubview:idBtn];
        [self addCard:idCard to:pg right:NO h:46.0f];

        UIView* keyIn = [self inputCard:OBFNS("Key")
                            placeholder:OBFNS("DCL-... / DCLU-...")
                                   text:@""];
        self.lockKeyField = (UITextField*)[keyIn viewWithTag:6];
        [self addCard:keyIn to:pg right:NO h:46.0f];

        [self addCard:[self actionCard:OBFNS("Activate") action:@selector(onLockActivate)]
                    to:pg right:NO h:34.0f];
        [self addCard:[self actionCard:OBFNS("Create key (30 days)") action:@selector(onLockCreate)]
                    to:pg right:NO h:34.0f];

        UIView* statusCard = [self card];
        statusCard.tag = 105;
        UILabel* sl = [[UILabel alloc] init];
        sl.tag = 8;
        sl.text = OBFNS("Enter a key or create one for this device");
        sl.textColor = dcDim();
        sl.numberOfLines = 2;
        [statusCard addSubview:sl];
        self.lockStatusLabel = sl;
        [self addCard:statusCard to:pg right:NO h:32.0f];

        self.pages = @[pg];
        pg.view.hidden = NO;
        [content addSubview:pg.view];
        self.activeTab = 0;
        self.tabViews = @[];
        self.tabIcons = @[];
        self.panel.bounds = CGRectMake(0.0f, 0.0f, 300.0f, 274.0f);
        [self layoutContents];
        return;
    }

    // --- left sidebar ----------------------------------------------------
    UIView* sidebar = [[UIView alloc] init];
    sidebar.tag = 42;
    sidebar.backgroundColor = [UIColor colorWithRed:0.050f green:0.070f blue:0.112f alpha:0.88f];
    sidebar.userInteractionEnabled = YES;
    [p addSubview:sidebar];

    UIView* sbLine = [[UIView alloc] init];
    sbLine.tag = 46;
    sbLine.backgroundColor = [dcBlue() colorWithAlphaComponent:0.24f];
    [sidebar addSubview:sbLine];

    UIView* brandMark = [[UIView alloc] init];
    brandMark.tag = 44;
    brandMark.backgroundColor = dcBlue();
    brandMark.layer.cornerRadius = 7.0f;
    brandMark.layer.cornerCurve = kCACornerCurveContinuous;
    [sidebar addSubview:brandMark];

    UILabel* brandMarkText = [[UILabel alloc] init];
    brandMarkText.tag = 45;
    brandMarkText.text = OBFNS("d");
    brandMarkText.textAlignment = NSTextAlignmentCenter;
    brandMarkText.textColor = [UIColor whiteColor];
    [brandMark addSubview:brandMarkText];

    UILabel* brandLabel = [[UILabel alloc] init];
    brandLabel.tag = 43;
    brandLabel.text = OBFNS("dclient");
    brandLabel.textColor = dcText();
    brandLabel.adjustsFontSizeToFitWidth = YES;
    brandLabel.minimumScaleFactor = 0.7f;
    [sidebar addSubview:brandLabel];

    // --- tab strip (vertical, scrollable) --------------------------------
    UIScrollView* tabs = [[UIScrollView alloc] init];
    tabs.tag = 34;
    tabs.backgroundColor = [UIColor clearColor];
    tabs.showsVerticalScrollIndicator = NO;
    tabs.showsHorizontalScrollIndicator = NO;
    tabs.alwaysBounceVertical = YES;
    tabs.delaysContentTouches = NO;
    tabs.canCancelContentTouches = YES;
    [sidebar addSubview:tabs];

    UIView* indicator = [[UIView alloc] init];
    indicator.backgroundColor = dcBlue();
    indicator.layer.cornerRadius = 1.0f;
    indicator.userInteractionEnabled = NO;
    indicator.hidden = YES;
    [tabs addSubview:indicator];
    self.tabIndicator = indicator;

    NSArray<NSArray<NSString*>*>* defs = @[
        @[OBFNS("RAGE"),     @"flame.fill"],
        @[OBFNS("LEGIT"),    @"scope"],
        @[OBFNS("ANTI-AIM"), @"shield.lefthalf.filled"],
        @[OBFNS("VISUALS"),  @"eye.fill"],
        @[OBFNS("CHAMS"),    @"paintpalette.fill"],
        @[OBFNS("WORLD"),    @"globe"],
        @[OBFNS("CAMERA"),   @"camera.fill"],
        @[OBFNS("MISC"),     @"ellipsis.circle.fill"],
        @[OBFNS("DEVICE"),   @"iphone"],
    ];
    NSMutableArray<UIView*>* tvs = [NSMutableArray array];
    NSMutableArray<UIView*>* icons = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)defs.count; i++) {
        UIView* tv = [[UIView alloc] init];
        tv.layer.cornerRadius = 11.0f;
        tv.layer.cornerCurve = kCACornerCurveContinuous;
        tv.layer.borderWidth = 0.8f;
        tv.layer.borderColor = [UIColor clearColor].CGColor;

        UIView* bar = [[UIView alloc] init];
        bar.tag = 25;
        bar.backgroundColor = dcBlue();
        bar.layer.cornerRadius = 1.25f;
        bar.hidden = YES;
        [tv addSubview:bar];

        UIImageView* ti = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:defs[i][1]]];
        ti.tag = 20;
        ti.contentMode = UIViewContentModeScaleAspectFit;
        ti.hidden = NO;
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

    // --- segmented control (Menu / Info) at the sidebar bottom -----------
    UIView* seg = [[UIView alloc] init];
    seg.tag = 39;
    seg.backgroundColor = [UIColor colorWithRed:0.075f green:0.100f blue:0.155f alpha:0.95f];
    seg.layer.cornerRadius = 10.0f;
    seg.layer.cornerCurve = kCACornerCurveContinuous;
    seg.layer.borderWidth = 0.7f;
    seg.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.20f].CGColor;
    [sidebar addSubview:seg];
    self.segControl = seg;

    NSArray<NSString*>* segTitles = @[OBFNS("Menu"), OBFNS("Info")];
    for (NSInteger i = 0; i < 2; i++) {
        UIButton* sb = [UIButton buttonWithType:UIButtonTypeCustom];
        sb.tag = 300 + i;
        sb.layer.cornerRadius = 8.0f;
        sb.layer.cornerCurve = kCACornerCurveContinuous;
        [sb setTitle:segTitles[i] forState:UIControlStateNormal];
        sb.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightHeavy];
        [sb setTitleColor:dcText() forState:UIControlStateNormal];
        [sb addTarget:self action:@selector(onSegment:) forControlEvents:UIControlEventTouchUpInside];
        [seg addSubview:sb];
    }
    self.segIndex = 0;

    // --- content header (page title + subtitle) ---------------------------
    UILabel* pageTitle = [[UILabel alloc] init];
    pageTitle.tag = 40;
    pageTitle.text = OBFNS("RAGE");
    pageTitle.textColor = dcText();
    [p addSubview:pageTitle];

    UILabel* pageSub = [[UILabel alloc] init];
    pageSub.tag = 41;
    pageSub.text = OBFNS("RAGE & ABUSE");
    pageSub.textColor = dcBlue();
    [p addSubview:pageSub];

    // --- content ---------------------------------------------------------
    UIView* content = [[UIView alloc] init];
    content.tag = 35;
    [p addSubview:content];
    self.content = content;

    self.pages = @[[self buildRagePage], [self buildLegitPage], [self buildAntiAimPage],
                   [self buildVisualsPage], [self buildChamsPage], [self buildWorldPage],
                   [self buildCameraPage], [self buildMiscPage], [self buildDEVICE],
                   [self buildINFO]];
    for (DCPanelPage* page in self.pages) {
        page.view.hidden = YES;
        [content addSubview:page.view];
    }

    self.activeTab = -1;
    [self showTab:0 animated:NO];
    self.panel.bounds = CGRectMake(0.0f, 0.0f, 480.0f, 360.0f);
    [self layoutContents];
    [p bringSubviewToFront:handle];
    [p bringSubviewToFront:close];
}

- (void)styleChrome {
    for (NSInteger i = 0; i < (NSInteger)self.tabViews.count; i++) {
        const BOOL sel = (i == self.activeTab) && (self.segIndex == 0);
        UIView* tv = self.tabViews[i];
        UILabel* tl = (UILabel*)[tv viewWithTag:21];
        UIImageView* ti = (UIImageView*)self.tabIcons[i];
        UIView* bar = [tv viewWithTag:25];
        ti.hidden = NO;
        ti.tintColor = sel ? dcAccent2() : dcDim();
        tv.backgroundColor = sel ? [dcBlue() colorWithAlphaComponent:0.18f]
                                 : [UIColor colorWithWhite:1.0f alpha:0.025f];
        tv.layer.borderColor = sel ? [dcBlue() colorWithAlphaComponent:0.55f].CGColor
                                   : [UIColor clearColor].CGColor;
        tl.textColor = sel ? dcText() : dcDim();
        bar.hidden = !sel;
    }
    for (NSInteger i = 0; i < 2; i++) {
        UIButton* sb = (UIButton*)[self.segControl viewWithTag:300 + i];
        if (!sb) continue;
        const BOOL sel = (i == self.segIndex);
        sb.backgroundColor = sel ? dcBlue() : [UIColor clearColor];
        [sb setTitleColor:sel ? dcAccent2() : dcDim() forState:UIControlStateNormal];
    }
}

- (void)updateHeader {
    UILabel* t = (UILabel*)[self.panel viewWithTag:40];
    UILabel* sub = (UILabel*)[self.panel viewWithTag:41];
    if (!t || !sub) return;
    NSString* title = OBFNS("dclient");
    NSString* subtitle = OBFNS("STANDOFF 2");
    if (self.segIndex == 1) {
        title = OBFNS("Info");
        subtitle = OBFNS("STATUS & ANTI-BAN");
    } else {
        switch (self.activeTab) {
            case 0: title = OBFNS("RAGE"); subtitle = OBFNS("RAGE & ABILITY"); break;
            case 1: title = OBFNS("LEGIT"); subtitle = OBFNS("AIM ASSIST & TRIGGER"); break;
            case 2: title = OBFNS("ANTI-AIM"); subtitle = OBFNS("ANGLES & DESYNC"); break;
            case 3: title = OBFNS("VISUALS"); subtitle = OBFNS("PLAYER ESP"); break;
            case 4: title = OBFNS("CHAMS"); subtitle = OBFNS("MODEL MATERIALS"); break;
            case 5: title = OBFNS("WORLD"); subtitle = OBFNS("ENVIRONMENT & EFFECTS"); break;
            case 6: title = OBFNS("CAMERA"); subtitle = OBFNS("VIEW & ZOOM"); break;
            case 7: title = OBFNS("MISC"); subtitle = OBFNS("UTILITIES & MESSAGES"); break;
            case 8: title = OBFNS("Device"); subtitle = OBFNS("LICENSE & DIAGNOSTICS"); break;
            default: break;
        }
    }
    t.text = title;
    sub.text = subtitle;
}

- (void)updateVisiblePageAnimated:(BOOL)animated direction:(CGFloat)dir {
    const NSInteger infoIdx = (NSInteger)self.pages.count - 1;
    const NSInteger showIdx = (self.segIndex == 0) ? self.activeTab : infoIdx;
    if (showIdx < 0 || showIdx >= (NSInteger)self.pages.count) return;
    for (NSInteger i = 0; i < (NSInteger)self.pages.count; i++) {
        if (i != showIdx) self.pages[i].view.hidden = YES;
    }
    UIView* nv = self.pages[showIdx].view;
    nv.hidden = NO;
    if (animated) {
        nv.alpha = 0.0f;
        if (dir == 0.0f) dir = 1.0f;
        nv.transform = CGAffineTransformMakeTranslation(18.0f * dir, 0.0f);
        [UIView animateWithDuration:0.32
                              delay:0.0
             usingSpringWithDamping:0.88
              initialSpringVelocity:0.25
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                             nv.alpha = 1.0f;
                             nv.transform = CGAffineTransformIdentity;
                         }
                         completion:nil];
    } else {
        nv.alpha = 1.0f;
        nv.transform = CGAffineTransformIdentity;
    }
    [self styleChrome];
    [self updateHeader];
    if (animated && self.visible) [self refreshStatus];
}

- (void)showTab:(NSInteger)idx animated:(BOOL)animated {
    if (idx == self.activeTab) return;
    const NSInteger old = self.activeTab;
    self.activeTab = idx;
    const CGFloat dir = (old >= 0 && idx < old) ? -1.0f : 1.0f;
    [self updateVisiblePageAnimated:animated direction:dir];
}

- (void)onSegment:(UIButton*)b {
    const NSInteger idx = b.tag - 300;
    if (idx == self.segIndex || idx < 0 || idx > 1) return;
    self.segIndex = idx;
    [self updateVisiblePageAnimated:YES direction:(idx == 0 ? -1.0f : 1.0f)];
}

- (void)onTab:(UIButton*)b {
    const NSInteger idx = b.tag - 100;
    if (idx < 0 || idx >= (NSInteger)self.tabViews.count) return;
    if (self.segIndex != 0) {
        self.segIndex = 0;
        self.activeTab = idx;
        [self updateVisiblePageAnimated:YES direction:1.0f];
    } else {
        [self showTab:idx animated:YES];
    }

    // little press bounce on the tab
    UIView* tv = self.tabViews[idx];
    [UIView animateWithDuration:0.12
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ tv.transform = CGAffineTransformMakeScale(1.06f, 1.06f); }
                     completion:^(BOOL f) {
                         [UIView animateWithDuration:0.18 animations:^{
                             tv.transform = CGAffineTransformIdentity;
                         }];
                     }];
}

#pragma mark - Layout

- (void)placePanel {
    const CGRect b = self.bounds;
    if (b.size.width < 100.0f || b.size.height < 100.0f) return;

    const UIEdgeInsets sa = self.safeAreaInsets;
    const CGFloat availW = b.size.width - sa.left - sa.right - 16.0f;
    const CGFloat availH = b.size.height - sa.top - sa.bottom - 16.0f;

    if (self.locked) {
        CGFloat w = MIN(availW, 320.0f);
        CGFloat h = roundf(w * 274.0f / 300.0f);
        if (h > availH) {
            h = availH;
            w = roundf(h * 300.0f / 274.0f);
        }
        self.panel.bounds = CGRectMake(0.0f, 0.0f, roundf(w), roundf(h));
    } else {
        CGFloat w = availW;
        CGFloat h = w / kAspect;
        if (h > availH) {
            h = availH;
            w = h * kAspect;
        }
        if (w > 900.0f) { w = 900.0f; h = w / kAspect; }
        if (w < 240.0f) { w = 240.0f; h = w / kAspect; }
        self.panel.bounds = CGRectMake(0.0f, 0.0f, roundf(w), roundf(h));
    }

    CGPoint center = CGPointMake(sa.left + (b.size.width - sa.left - sa.right) * 0.5f,
                                 sa.top + (b.size.height - sa.top - sa.bottom) * 0.5f);
    if (self.hasCustomCenter) center = self.customCenter;
    self.panel.center = center;
    [self layoutContents];
}

- (void)layoutContents {
    const CGRect pb = self.panel.bounds;
    if (pb.size.width < 10.0f || pb.size.height < 10.0f) return;

    const CGFloat s = self.locked ? pb.size.width / 300.0f : pb.size.width / 480.0f;
    const CGFloat W = pb.size.width;
    const CGFloat H = pb.size.height;
    const CGFloat pad = 10.0f * s;
    const CGFloat headerH = (self.locked ? 34.0f : 40.0f) * s;
    const CGFloat tabsH = 30.0f * s;
    const CGFloat gap = 8.0f * s;
    const CGFloat corner = 32.0f * s;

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

    if (self.locked) {
        logo.hidden = YES;
        ver.hidden = YES;
        title.font = [UIFont systemFontOfSize:17.0f * s weight:UIFontWeightHeavy];
        title.frame = CGRectMake(pad + 2.0f * s, pad, 200.0f * s, headerH);
        close.frame = CGRectMake(W - pad - 24.0f * s, pad + (headerH - 24.0f * s) * 0.5f, 24.0f * s, 24.0f * s);
        close.layer.cornerRadius = 12.0f * s;
        close.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.06f];
        close.layer.borderWidth = 0.7f;
        close.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.14f].CGColor;
        handle.frame = CGRectMake(0.0f, 0.0f, W, pad + headerH + 2.0f * s);

        const CGFloat contentY = pad + headerH + 4.0f * s;
        content.frame = CGRectMake(pad, contentY, W - pad * 2.0f, H - contentY - pad);
        DCPanelPage* pg = self.pages.firstObject;
        UIScrollView* sv = (UIScrollView*)pg.view;
        sv.frame = content.bounds;
        const CGFloat cardGap = 5.0f * s;
        CGFloat y = 0.0f;
        for (NSUInteger i = 0; i < pg.left.count; i++) {
            UIView* c = pg.left[i];
            const CGFloat h = pg.leftH[i].floatValue * s;
            c.frame = CGRectMake(0.0f, y, content.bounds.size.width, h);
            [self arrangeCard:c h:h s:s];
            y += h + cardGap;
        }
        sv.contentSize = CGSizeMake(content.bounds.size.width, MAX(y, content.bounds.size.height));
        sv.contentInset = UIEdgeInsetsMake(0, 0, 4.0f * s, 0);
        sv.scrollEnabled = (y > content.bounds.size.height);
        return;
    }

    logo.hidden = YES;
    ver.hidden = YES;
    title.hidden = YES;
    UIImageView* snow = (UIImageView*)[self.panel viewWithTag:38];
    if (snow) snow.hidden = YES;

    // --- sidebar ----------------------------------------------------------
    UIView* sidebar = [self.panel viewWithTag:42];
    const CGFloat sidebarW = 92.0f * s;
    sidebar.frame = CGRectMake(0.0f, 0.0f, sidebarW, H);
    UIView* sbLine = [self.panel viewWithTag:46];
    if (sbLine) sbLine.frame = CGRectMake(sidebarW - 1.0f, 0.0f, 1.0f, H);

    UIView* brandMark = [sidebar viewWithTag:44];
    brandMark.frame = CGRectMake(10.0f * s, 10.0f * s, 24.0f * s, 24.0f * s);
    brandMark.layer.cornerRadius = 9.0f * s;
    UILabel* brandMarkText = (UILabel*)[brandMark viewWithTag:45];
    brandMarkText.font = [UIFont systemFontOfSize:15.0f * s weight:UIFontWeightBlack];
    brandMarkText.frame = brandMark.bounds;

    UILabel* brandLabel = (UILabel*)[sidebar viewWithTag:43];
    brandLabel.font = [UIFont systemFontOfSize:14.0f * s weight:UIFontWeightHeavy];
    brandLabel.frame = CGRectMake(38.0f * s, 8.0f * s, sidebarW - 42.0f * s, 28.0f * s);

    const CGFloat tabY = 46.0f * s;
    const CGFloat tabH = 36.0f * s;
    const CGFloat tabGap = 3.0f * s;
    const NSInteger n = (NSInteger)self.tabViews.count;
    const CGFloat tabsW = sidebarW - 12.0f * s;
    UIScrollView* tabScroll = (UIScrollView*)tabs;
    const CGFloat segHBase = 28.0f * s;
    const CGFloat tabsMaxH = MAX(40.0f * s, H - tabY - segHBase - 16.0f * s);
    tabs.frame = CGRectMake(6.0f * s, tabY, tabsW, tabsMaxH);
    tabScroll.contentSize = CGSizeMake(tabsW, (tabH + tabGap) * (CGFloat)n);
    tabScroll.showsVerticalScrollIndicator = NO;
    for (NSInteger i = 0; i < n; i++) {
        UIView* tv = self.tabViews[i];
        tv.frame = CGRectMake(0.0f, (tabH + tabGap) * (CGFloat)i, tabsW, tabH);
        tv.layer.cornerRadius = 11.0f * s;
        tv.layer.borderWidth = 0.8f * s;
        UIView* bar = [tv viewWithTag:25];
        bar.frame = CGRectMake(0.0f, 8.0f * s, 2.5f * s, tabH - 16.0f * s);
        bar.layer.cornerRadius = 1.25f * s;
        UIImageView* ti = (UIImageView*)self.tabIcons[i];
        ti.frame = CGRectMake((tabsW - 13.0f * s) * 0.5f, 4.0f * s, 13.0f * s, 13.0f * s);
        UILabel* tl = (UILabel*)[tv viewWithTag:21];
        tl.font = [UIFont systemFontOfSize:6.8f * s weight:UIFontWeightHeavy];
        tl.frame = CGRectMake(0.0f, 17.0f * s, tabsW, 12.0f * s);
        UIButton* tb = (UIButton*)[tv viewWithTag:100 + i];
        tb.frame = tv.bounds;
    }

    UIView* seg = self.segControl;
    const CGFloat segH = 28.0f * s;
    seg.frame = CGRectMake(6.0f * s, H - segH - 10.0f * s, sidebarW - 12.0f * s, segH);
    seg.layer.cornerRadius = 12.0f * s;
    const CGFloat segW = (seg.bounds.size.width - 4.0f * s) * 0.5f;
    for (NSInteger i = 0; i < 2; i++) {
        UIButton* sb = (UIButton*)[seg viewWithTag:300 + i];
        sb.frame = CGRectMake(2.0f * s + i * segW, 2.0f * s, segW, segH - 4.0f * s);
        sb.layer.cornerRadius = 9.0f * s;
        sb.titleLabel.font = [UIFont systemFontOfSize:8.5f * s weight:UIFontWeightHeavy];
    }

    // --- content header ---------------------------------------------------
    const CGFloat contentX = sidebarW + 8.0f * s;
    UILabel* pageTitle = (UILabel*)[self.panel viewWithTag:40];
    UILabel* pageSub = (UILabel*)[self.panel viewWithTag:41];
    pageTitle.font = [UIFont systemFontOfSize:19.0f * s weight:UIFontWeightHeavy];
    pageTitle.frame = CGRectMake(contentX + 4.0f * s, 7.0f * s, W - contentX - 50.0f * s, 24.0f * s);
    pageSub.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightHeavy];
    pageSub.frame = CGRectMake(contentX + 5.0f * s, 30.0f * s, W - contentX - 50.0f * s, 11.0f * s);

    close.frame = CGRectMake(W - 12.0f * s - 28.0f * s, 8.0f * s, 28.0f * s, 28.0f * s);
    close.layer.cornerRadius = 15.0f * s;
    close.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.06f];
    close.layer.borderWidth = 0.7f;
    close.layer.borderColor = [dcBlue() colorWithAlphaComponent:0.28f].CGColor;

    handle.frame = CGRectMake(0.0f, 0.0f, W - 46.0f * s, 45.0f * s);

    const CGFloat contentY = 46.0f * s;
    content.frame = CGRectMake(contentX, contentY, W - contentX - 10.0f * s, H - contentY - 8.0f * s);
    const CGFloat contentW = content.bounds.size.width;
    const CGFloat cardGap = 5.0f * s;

    for (DCPanelPage* pg in self.pages) {
        UIScrollView* sv = (UIScrollView*)pg.view;
        sv.frame = content.bounds;
        const BOOL twoCol = (pg.right.count > 0);
        const CGFloat colW = twoCol ? (contentW - gap) * 0.5f : contentW;
        CGFloat yLeft = 0.0f;
        for (NSUInteger i = 0; i < pg.left.count; i++) {
            UIView* c = pg.left[i];
            const CGFloat h = pg.leftH[i].floatValue * s;
            c.frame = CGRectMake(0.0f, yLeft, colW, h);
            [self arrangeCard:c h:h s:s];
            yLeft += h + cardGap;
        }
        CGFloat yRight = 0.0f;
        for (NSUInteger i = 0; i < pg.right.count; i++) {
            UIView* c = pg.right[i];
            const CGFloat h = pg.rightH[i].floatValue * s;
            c.frame = CGRectMake(colW + gap, yRight, colW, h);
            [self arrangeCard:c h:h s:s];
            yRight += h + cardGap;
        }
        const CGFloat totalH = MAX(yLeft, yRight);
        sv.contentSize = CGSizeMake(contentW, MAX(totalH, content.bounds.size.height));
        sv.contentInset = UIEdgeInsetsMake(0, 0, twoCol ? 0 : 4.0f * s, 0);
        sv.scrollEnabled = (totalH > content.bounds.size.height + 1.0f);
        sv.showsVerticalScrollIndicator = !twoCol;
    }
    [self styleChrome];
    [self updateHeader];
}

- (void)arrangeCard:(UIView*)c h:(CGFloat)h s:(CGFloat)s {
    const CGFloat w = c.bounds.size.width;
    UIView* icon = [c viewWithTag:1];
    UILabel* lbl = (UILabel*)[c viewWithTag:2];
    UIView* ctl  = [c viewWithTag:3];
    UILabel* val = (UILabel*)[c viewWithTag:4];
    UILabel* title = (UILabel*)[c viewWithTag:5];
    UILabel* value = (UILabel*)[c viewWithTag:6];
    UIButton* btn7 = (UIButton*)[c viewWithTag:7];
    UILabel* info = (UILabel*)[c viewWithTag:8];

    if (c.tag == 101) { // switch
        c.layer.cornerRadius = 16.0f * s;
        UIView* box = [c viewWithTag:9];
        box.frame = CGRectMake(8.0f * s, (h - 24.0f * s) * 0.5f, 24.0f * s, 24.0f * s);
        box.layer.cornerRadius = 9.0f * s;
        icon.frame = CGRectMake(5.5f * s, 5.5f * s, 13.0f * s, 13.0f * s);
        lbl.font = [UIFont systemFontOfSize:11.0f * s weight:UIFontWeightSemibold];
        lbl.frame = CGRectMake(38.0f * s, 0.0f, w - 38.0f * s - 54.0f * s, h);
        const CGFloat f = 0.60f * s;
        ctl.transform = CGAffineTransformMakeScale(f, f);
        ctl.center = CGPointMake(w - 9.0f * s - 51.0f * f * 0.5f, h * 0.5f);
    } else if (c.tag == 102) { // slider
        c.layer.cornerRadius = 16.0f * s;
        lbl.font = [UIFont systemFontOfSize:10.0f * s weight:UIFontWeightSemibold];
        lbl.frame = CGRectMake(11.0f * s, 4.0f * s, w - 22.0f * s - 58.0f * s, 16.0f * s);
        val.font = [UIFont monospacedDigitSystemFontOfSize:10.0f * s weight:UIFontWeightBold];
        val.frame = CGRectMake(w - 11.0f * s - 58.0f * s, 4.0f * s, 58.0f * s, 16.0f * s);
        ctl.frame = CGRectMake(11.0f * s, 20.0f * s, w - 22.0f * s, 24.0f * s);
    } else if (c.tag == 110) { // section header
        UIView* bar = [c viewWithTag:9];
        bar.frame = CGRectMake(2.0f * s, (h - 10.0f * s) * 0.5f, 3.0f * s, 10.0f * s);
        bar.layer.cornerRadius = 1.5f * s;
        title.font = [UIFont systemFontOfSize:9.5f * s weight:UIFontWeightHeavy];
        title.frame = CGRectMake(11.0f * s, 0.0f, w - 13.0f * s, h);
    } else if (c.tag == 103) { // status
        c.layer.cornerRadius = 16.0f * s;
        UILabel* st = (UILabel*)[c viewWithTag:6];
        UILabel* m = (UILabel*)[c viewWithTag:7];
        title.font = [UIFont systemFontOfSize:8.0f * s weight:UIFontWeightHeavy];
        title.textColor = dcBlue();
        title.frame = CGRectMake(10.0f * s, 7.0f * s, w - 20.0f * s, 12.0f * s);
        st.font = [UIFont monospacedDigitSystemFontOfSize:10.5f * s weight:UIFontWeightBold];
        st.frame = CGRectMake(10.0f * s, 19.0f * s, w - 20.0f * s, 16.0f * s);
        m.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightMedium];
        m.frame = CGRectMake(10.0f * s, 37.0f * s, w - 20.0f * s, MAX(20.0f * s, h - 42.0f * s));
    } else if (c.tag == 104) { // action button
        c.layer.cornerRadius = 16.0f * s;
        UIButton* b = (UIButton*)ctl;
        b.titleLabel.font = [UIFont systemFontOfSize:10.0f * s weight:UIFontWeightBold];
        b.layer.cornerRadius = 11.0f * s;
        b.frame = CGRectMake(5.0f * s, 4.0f * s, w - 10.0f * s, h - 8.0f * s);
    } else if (c.tag == 105) { // info text
        c.layer.cornerRadius = 16.0f * s;
        UIView* bar = [c viewWithTag:9];
        bar.frame = CGRectMake(8.0f * s, 8.0f * s, 2.5f * s, MAX(8.0f * s, h - 16.0f * s));
        bar.layer.cornerRadius = 1.25f * s;
        info.font = [UIFont systemFontOfSize:8.0f * s weight:UIFontWeightMedium];
        info.frame = CGRectMake(16.0f * s, 8.0f * s, w - 26.0f * s, h - 16.0f * s);
    } else if (c.tag == 106) { // value card
        c.layer.cornerRadius = 16.0f * s;
        UIView* bar = [c viewWithTag:9];
        bar.frame = CGRectMake(8.0f * s, 7.0f * s, 2.5f * s, MAX(8.0f * s, h - 14.0f * s));
        bar.layer.cornerRadius = 1.25f * s;
        title.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightHeavy];
        title.frame = CGRectMake(16.0f * s, 5.0f * s, w - 24.0f * s, 11.0f * s);
        if (value.numberOfLines > 1) {
            value.font = [UIFont systemFontOfSize:8.5f * s weight:UIFontWeightSemibold];
            value.frame = CGRectMake(16.0f * s, 17.0f * s, w - 24.0f * s, h - 21.0f * s);
        } else {
            value.font = [UIFont systemFontOfSize:10.5f * s weight:UIFontWeightBold];
            value.frame = CGRectMake(16.0f * s, 17.0f * s, w - 24.0f * s, h - 21.0f * s);
        }
    } else if (c.tag == 111) { // choice card
        c.layer.cornerRadius = 16.0f * s;
        UIView* box = [c viewWithTag:9];
        box.frame = CGRectMake(8.0f * s, (h - 24.0f * s) * 0.5f, 24.0f * s, 24.0f * s);
        box.layer.cornerRadius = 9.0f * s;
        icon.frame = CGRectMake(5.5f * s, 5.5f * s, 13.0f * s, 13.0f * s);
        lbl.font = [UIFont systemFontOfSize:10.5f * s weight:UIFontWeightSemibold];
        lbl.frame = CGRectMake(38.0f * s, 0.0f, w - 38.0f * s - 104.0f * s, h);
        UIButton* b = (UIButton*)ctl;
        b.frame = CGRectMake(w - 100.0f * s, 5.0f * s, 92.0f * s, h - 10.0f * s);
        b.layer.cornerRadius = 9.0f * s;
        b.titleLabel.font = [UIFont systemFontOfSize:9.0f * s weight:UIFontWeightBold];
    } else if (c.tag == 107) { // device id card
        c.layer.cornerRadius = 16.0f * s;
        title.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightHeavy];
        title.frame = CGRectMake(10.0f * s, 5.0f * s, w - 20.0f * s, 11.0f * s);
        value.font = [UIFont monospacedDigitSystemFontOfSize:8.5f * s weight:UIFontWeightSemibold];
        value.frame = CGRectMake(10.0f * s, 18.0f * s, w - 20.0f * s - 44.0f * s, h - 22.0f * s);
        if (btn7) {
            btn7.frame = CGRectMake(w - 10.0f * s - 40.0f * s, 18.0f * s, 40.0f * s, h - 24.0f * s);
            btn7.titleLabel.font = [UIFont systemFontOfSize:8.0f * s weight:UIFontWeightBold];
        }
    } else if (c.tag == 108) { // input card
        c.layer.cornerRadius = 16.0f * s;
        title.font = [UIFont systemFontOfSize:7.5f * s weight:UIFontWeightHeavy];
        title.frame = CGRectMake(10.0f * s, 4.0f * s, w - 20.0f * s, 10.0f * s);
        value.font = [UIFont monospacedSystemFontOfSize:8.5f * s weight:UIFontWeightMedium];
        value.frame = CGRectMake(8.0f * s, 16.0f * s, w - 16.0f * s, h - 21.0f * s);
        if ([value isKindOfClass:[UITextField class]]) {
            UITextField* tf = (UITextField*)value;
            tf.layer.cornerRadius = 6.0f * s;
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGSize sz = self.bounds.size;
    // Rotation (login screen -> lobby) changes the bounds: keep a dragged panel
    // where the player put it instead of leaving it outside the new screen.
    if (self.hasCustomCenter && self.lastSize.width > 1.0f && self.lastSize.height > 1.0f &&
        (fabs(sz.width - self.lastSize.width) > 1.0f || fabs(sz.height - self.lastSize.height) > 1.0f)) {
        self.customCenter = CGPointMake(self.customCenter.x * (sz.width / self.lastSize.width),
                                        self.customCenter.y * (sz.height / self.lastSize.height));
    }
    self.lastSize = sz;
    if (self.visible && !self.panel.hidden) {
        [self placePanel];
    }
}

- (void)onHeaderDoubleTap:(UITapGestureRecognizer*)g {
    if (g.state != UIGestureRecognizerStateEnded) return;
    self.hasCustomCenter = NO;
    gMenuCenterSet = false;
    [UIView animateWithDuration:0.35
                          delay:0.0
         usingSpringWithDamping:0.86
          initialSpringVelocity:0.2
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                         [self placePanel];
                     }
                     completion:nil];
}

- (void)onHeaderPan:(UIPanGestureRecognizer*)g {
    const CGPoint tr = [g translationInView:self];
    if (g.state == UIGestureRecognizerStateBegan) {
        [g setTranslation:CGPointZero inView:self];
        [UIView animateWithDuration:0.22
                              delay:0.0
             usingSpringWithDamping:0.80
              initialSpringVelocity:0.4
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                             self.panel.transform = CGAffineTransformMakeScale(1.015f, 1.015f);
                             self.sheen.opacity = 1.5f;
                         }
                         completion:nil];
        return;
    }
    if (g.state == UIGestureRecognizerStateChanged) {
        [g setTranslation:CGPointZero inView:self];
        // Free dragging: no clamping to the screen edges.
        CGPoint c = CGPointMake(self.panel.center.x + tr.x, self.panel.center.y + tr.y);
        self.hasCustomCenter = YES;
        self.customCenter = c;
        self.panel.center = c;

        // Smooth liquid trail: the blobs follow the gesture velocity and ease
        // behind the panel instead of jumping with every touch event.
        const CGPoint v = [g velocityInView:self];
        const CGFloat bx = MAX(-18.0f, MIN(18.0f, -v.x * 0.016f));
        const CGFloat by = MAX(-18.0f, MIN(18.0f, -v.y * 0.016f));
        [UIView animateWithDuration:0.12
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction |
                                    UIViewAnimationOptionCurveEaseOut
                         animations:^{
                             self.liquidBack.transform = CGAffineTransformMakeTranslation(bx, by);
                         }
                         completion:nil];
        return;
    }
    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        const CGPoint v = [g velocityInView:self];
        const CGFloat vx = MAX(-2600.0f, MIN(2600.0f, v.x));
        const CGFloat vy = MAX(-1600.0f, MIN(1600.0f, v.y));
        // Gentle inertia: the panel glides on after release and settles with
        // a soft spring.
        CGPoint target = CGPointMake(self.panel.center.x + vx * 0.15f,
                                     self.panel.center.y + vy * 0.15f);
        const BOOL glide = (g.state == UIGestureRecognizerStateEnded);
        if (glide) {
            self.hasCustomCenter = YES;
            self.customCenter = target;
        }
        [UIView animateWithDuration:glide ? 0.55 : 0.35
                              delay:0.0
             usingSpringWithDamping:glide ? 0.86 : 0.78
              initialSpringVelocity:0.15
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                             if (glide) self.panel.center = target;
                             self.liquidBack.transform = CGAffineTransformIdentity;
                             self.panel.transform = CGAffineTransformIdentity;
                             self.sheen.opacity = 1.0f;
                         }
                         completion:nil];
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
    self.panel.transform = CGAffineTransformMakeScale(0.92f, 0.92f);
    [UIView animateWithDuration:0.55
                          delay:0.0
         usingSpringWithDamping:0.84
          initialSpringVelocity:0.35
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionAllowUserInteraction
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
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionCurveEaseIn
                     animations:^{
                         self.panel.alpha = 0.0f;
                         self.panel.transform = CGAffineTransformMakeScale(0.94f, 0.94f);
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
    [self syncBoundControls];
    for (void (^sync)(void) in self.syncs) sync();
    [self refreshDevice];

    if (CFAbsoluteTimeGetCurrent() < _statusHoldUntil) return;
    if (self.statusLabel) {
        self.statusLabel.text = [NSString stringWithFormat:@"entities: %lu · %s",
                                 (unsigned long)gEntities.size(), game::resolverLabel()];
    }

    if (self.summaryLabel) {
        NSString* sum = [NSString stringWithUTF8String:game::resolvedSummary()];
        if (!sum) sum = @"";
        if (sum.length > 240) sum = [[sum substringToIndex:240] stringByAppendingString:@"..."];
        self.summaryLabel.text = sum;
    }
}

- (void)refreshDevice {
    if (self.antiBanLabel) {
        const char* st = antiban::status();
        const uint32_t imgs = _dyld_image_count();
        NSString* reason;
        if (strncmp(st, "hidden", 6) == 0) {
            reason = OBFNS("dyld clean — Warden sees no extra dylib");
        } else if (strcmp(st, "off") == 0) {
            reason = OBFNS("anti-ban switched off");
        } else if (strcmp(st, "clean") == 0) {
            reason = OBFNS("ZENIN-style stealth names, no runtime patches");
        } else if (strcmp(st, "scrub") == 0) {
            reason = OBFNS("path & image name masked from Warden");
        } else {
            reason = OBFNS("Warden may see the dclient dylib");
        }
        self.antiBanLabel.text = [NSString stringWithFormat:@"dyld: %s · images: %u\n%@\n%s",
                                  st, imgs, reason, strncmp(st, "hidden", 6) == 0 ? "" : antiban::debugLine()];
    }
    // Battery
    UIDevice* dev = [UIDevice currentDevice];
    if (!dev.batteryMonitoringEnabled) dev.batteryMonitoringEnabled = YES;
    const float lvl = dev.batteryLevel;
    if (self.batteryValue) {
        if (lvl < 0.0f) {
            self.batteryValue.text = OBFNS("unknown");
        } else {
            NSString* st = @"";
            if (dev.batteryState == UIDeviceBatteryStateCharging) st = OBFNS(" · charging");
            else if (dev.batteryState == UIDeviceBatteryStateFull) st = OBFNS(" · full");
            self.batteryValue.text = [NSString stringWithFormat:@"%.0f%%%@",
                                      lvl * 100.0f, st];
        }
    }

    // Key remaining
    if (self.keyValue) {
        const double exp = key::expiry();
        const double now = (double)time(nullptr);
        if (exp <= now || !key::active()) {
            self.keyValue.text = OBFNS("expired");
        } else {
            long long left = (long long)(exp - now);
            const long long days = left / 86400;
            left %= 86400;
            const long long hrs = left / 3600;
            left %= 3600;
            const long long mins = left / 60;
            if (days > 0) {
                self.keyValue.text = [NSString stringWithFormat:@"%lldd %02lld:%02lld", days, hrs, mins];
            } else {
                self.keyValue.text = [NSString stringWithFormat:@"%02lld:%02lld:%02lld",
                                      hrs, mins, (left % 60)];
            }
        }
    }

    if (self.deviceIdValue) {
        self.deviceIdValue.text = [NSString stringWithUTF8String:key::deviceId().c_str()];
        if (self.genDeviceField && self.genDeviceField.text.length == 0) {
            self.genDeviceField.text = self.deviceIdValue.text;
        }
    }
}

- (void)onDump {
    self.statusLabel.text = OBFNS("collecting...");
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
        gCfg.humanize = true;
    }
}
- (void)onAimbot:(UISwitch*)s     { gCfg.aimbot = s.isOn; }
- (void)onSilent:(UISwitch*)s     { gCfg.silentAim = s.isOn; }
- (void)onHead:(UISwitch*)s       { gCfg.aimHead = s.isOn; }
- (void)onFireOnly:(UISwitch*)s   { gCfg.aimOnFire = s.isOn; }
- (void)onHumanize:(UISwitch*)s   { gCfg.humanize = s.isOn; }
- (void)onTeamCheck:(UISwitch*)s  { gCfg.teamCheck = s.isOn; }
- (void)onESP:(UISwitch*)s        {
    gCfg.esp = s.isOn;
    // First time ESP is switched on, turn on the basic visuals so the test
    // shows something immediately instead of an empty screen.
    if (s.isOn && !gCfg.espBox && !gCfg.espCorners && !gCfg.espSkeleton &&
        !gCfg.espHealth && !gCfg.espDistance && !gCfg.espHeadDot && !gCfg.espSnapline) {
        gCfg.espBox = true;
        gCfg.espCorners = true;
        gCfg.espSkeleton = true;
        gCfg.espHealth = true;
        gCfg.espDistance = true;
    }
    [self refreshStatus];
}
- (void)onBox:(UISwitch*)s        { gCfg.espBox = s.isOn; }
- (void)onCorners:(UISwitch*)s    { gCfg.espCorners = s.isOn; }
- (void)onSkeleton:(UISwitch*)s   { gCfg.espSkeleton = s.isOn; }
- (void)onHealth:(UISwitch*)s     { gCfg.espHealth = s.isOn; }
- (void)onHeadDot:(UISwitch*)s    { gCfg.espHeadDot = s.isOn; }
- (void)onSnapline:(UISwitch*)s   { gCfg.espSnapline = s.isOn; }
- (void)onFovCircle:(UISwitch*)s  { gCfg.showFov = s.isOn; }
- (void)onDistText:(UISwitch*)s   { gCfg.espDistance = s.isOn; }
- (void)onNoRecoil:(UISwitch*)s   { gCfg.noRecoil = s.isOn; }
- (void)onAntiBan:(UISwitch*)s    {
    gCfg.antiBan = s.isOn;
    antiban::setEnabled(s.isOn);
    [[NSUserDefaults standardUserDefaults] setBool:s.isOn forKey:OBFNS("dc.antiBanEnabled")];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self refreshDevice];
}

- (void)onDistance:(UISlider*)s {
    gCfg.espDistanceLimit = roundf(s.value);
    self.distValue.text = [NSString stringWithFormat:@"%.0f m", gCfg.espDistanceLimit];
}

- (void)onFov:(UISlider*)s {
    gCfg.aimFov = roundf(s.value);
    self.fovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimFov];
}

- (void)onRageFov:(UISlider*)s {
    gCfg.rageFov = roundf(s.value);
    self.rageFovValue.text = [NSString stringWithFormat:@"%.0f", gCfg.rageFov];
}

- (void)onSmooth:(UISlider*)s {
    gCfg.aimSmooth = roundf(s.value);
    self.speedValue.text = [NSString stringWithFormat:@"%.0f", gCfg.aimSmooth];
}

- (void)onMiss:(UISlider*)s {
    gCfg.missChance = roundf(s.value) / 100.0f;
    self.missValue.text = [NSString stringWithFormat:@"%.0f%%", roundf(s.value)];
}

- (void)onCopyDeviceId:(UIButton*)sender {
    NSString* dev = [NSString stringWithUTF8String:key::deviceId().c_str()];
    self.statusLabel.text = OBFNS("device id copied");
    _statusHoldUntil = CFAbsoluteTimeGetCurrent() + 2.0;
    dcShareText(dev, sender);
}

- (void)onGenDays:(UISlider*)s {
    self.genDaysValue.text = [NSString stringWithFormat:@"%.0f d", roundf(s.value)];
}

- (void)onGenerateKey {
    NSString* dev = self.genDeviceField.text ?: @"";
    int d = self.genDaysSlider ? (int)roundf(self.genDaysSlider.value) : 30;
    if (d < 1) d = 1;
    std::string k = key::makeKey(dev.UTF8String ?: "", d);
    if (k.empty()) {
        self.genKeyLabel.text = OBFNS("enter a device id");
        return;
    }
    NSString* ks = [NSString stringWithUTF8String:k.c_str()];
    self.generatedKey = ks;
    self.genKeyLabel.text = ks;
}

- (void)onCopyGeneratedKey:(UIButton*)sender {
    if (self.generatedKey.length == 0) return;
    self.statusLabel.text = OBFNS("key copied");
    _statusHoldUntil = CFAbsoluteTimeGetCurrent() + 2.0;
    dcShareText(self.generatedKey, sender);
}

- (void)onLockActivate {
    NSString* s = self.lockKeyField.text ?: @"";
    if (key::activate(s.UTF8String)) {
        [self.lockKeyField resignFirstResponder];
        menu::reopenAfterUnlock();
    } else {
        self.lockStatusLabel.text = OBFNS("Invalid or expired key for this device");
    }
}

- (void)onLockCreate {
    std::string k = key::makeKey(key::deviceId(), 30);
    if (!k.empty() && key::activate(k)) {
        [self.lockKeyField resignFirstResponder];
        menu::reopenAfterUnlock();
    } else {
        self.lockStatusLabel.text = OBFNS("Could not create a key");
    }
}

@end

namespace menu {

namespace {

UIViewController* topGameController() {
    UIWindow* gw = esp::gameWindow();
    UIViewController* vc = gw ? gw.rootViewController : nil;
    if (!vc) {
        for (UIWindow* w in [UIApplication sharedApplication].windows) {
            if (w != esp::window() && w.rootViewController) {
                vc = w.rootViewController;
                break;
            }
        }
    }
    int guard = 0;
    while (vc.presentedViewController && guard++ < 8) {
        vc = vc.presentedViewController;
    }
    return vc;
}

} // namespace

void install() {
    // The panel is built lazily on the first open and torn down when closed.
}

bool isOpen() {
    return gMenuView ? gMenuView.visible : false;
}

bool lockVisible() {
    return gLockAlert != nil;
}

// Activation is done with a system alert presented on the game's own window:
// it always receives touches and the keyboard, whatever happens to our overlay.
void showLock(const char* message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gLockAlert) return;
        UIViewController* host = topGameController();
        if (!host || !host.view.window) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                               if (!key::active() && !gLockAlert) menu::showLock(message);
                           });
            return;
        }

        NSString* dev = [NSString stringWithUTF8String:key::deviceId().c_str()];
        NSString* msg = [NSString stringWithFormat:
            OBFNS("Device ID:\n%@\n\nВставь ключ (DCL-… для устройства или DCLU-… общий) и нажми «Войти». Либо нажми «Создать ключ»."),
            dev ?: @"?"];
        if (message && *message) {
            msg = [NSString stringWithFormat:@"%@\n\n%s", msg, message];
        }

        UIAlertController* a =
            [UIAlertController alertControllerWithTitle:OBFNS("dclient — ключ")
                                                message:msg
                                         preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
            tf.placeholder = OBFNS("DCL-XXXXXXXX-XXXXXXXXXXXXXXXX");
            tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
            tf.spellCheckingType = UITextSpellCheckingTypeNo;
            tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];

        __weak UIAlertController* weakAlert = a;
        [a addAction:[UIAlertAction actionWithTitle:OBFNS("Войти")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction* act) {
            NSString* text = weakAlert.textFields.firstObject.text ?: @"";
            gLockAlert = nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (key::activate(text.UTF8String)) {
                    menu::hideLock();
                } else {
                    menu::showLock("Неверный или просроченный ключ");
                }
            });
        }]];
        [a addAction:[UIAlertAction actionWithTitle:OBFNS("Создать ключ")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction* act) {
            gLockAlert = nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                std::string k = key::makeKey(key::deviceId(), 30);
                if (!k.empty() && key::activate(k)) {
                    menu::hideLock();
                } else {
                    menu::showLock("Не удалось создать ключ");
                }
            });
        }]];
        [a addAction:[UIAlertAction actionWithTitle:OBFNS("Копировать ID")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction* act) {
            gLockAlert = nil;
            [UIPasteboard generalPasteboard].string = dev ?: @"";
            dispatch_async(dispatch_get_main_queue(), ^{
                menu::showLock("Device ID скопирован");
            });
        }]];

        gLockAlert = a;
        [host presentViewController:a animated:YES completion:nil];
    });
}

void hideLock() {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController* a = gLockAlert;
        gLockAlert = nil;
        if (a) {
            UIViewController* p = a.presentingViewController;
            if (p) [p dismissViewControllerAnimated:YES completion:nil];
        }
    });
}

void openFromTripleTap() {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gMenuView) {
            esp::ensureOverlay();
            UIView* root = esp::rootView();
            if (!root) return;
            gMenuView = [[DCGlassPanelView alloc] initWithFrame:root.bounds
                                                         locked:!key::active()];
            gMenuView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            if (gMenuCenterSet && !gMenuView.locked) {
                gMenuView.hasCustomCenter = YES;
                gMenuView.customCenter = CGPointMake(gMenuCenterRel.x * root.bounds.size.width,
                                                     gMenuCenterRel.y * root.bounds.size.height);
            }
            [root addSubview:gMenuView];
        }
        [gMenuView showPanel];
    });
}

void reopenAfterUnlock() {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gMenuView) {
            [gMenuView removeFromSuperview];
            gMenuView = nil;
        }
        openFromTripleTap();
    });
}

void destroyIfClosed() {
    if (!gMenuView || gMenuView.visible) return;
    if (!gMenuView.locked && gMenuView.hasCustomCenter) {
        const CGSize sz = gMenuView.bounds.size;
        if (sz.width > 1.0f && sz.height > 1.0f) {
            // Remembered as a fraction of the screen, so the panel stays in the
            // same corner after a rotation.
            gMenuCenterRel = CGPointMake(gMenuView.customCenter.x / sz.width,
                                         gMenuView.customCenter.y / sz.height);
            gMenuCenterSet = true;
        }
    }
    [gMenuView removeFromSuperview];
    gMenuView = nil;
}

} // namespace menu
