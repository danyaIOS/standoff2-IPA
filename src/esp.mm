#import "cheat.hpp"
#import "offsets.hpp"
#import "obf.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#pragma mark - Watermark

// Shimmering grey/black "dclient" watermark at the bottom of the screen.
@interface DCWatermarkView : UIView
- (void)startShimmer;
@end

@implementation DCWatermarkView {
    CAGradientLayer* _grad;
    CATextLayer* _text;
    CGFloat _fontSize;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.clipsToBounds = NO;

        _fontSize = 26.0f;
        _grad = [CAGradientLayer layer];
        _grad.colors = @[
            (__bridge id)[UIColor colorWithWhite:0.16f alpha:0.95].CGColor,
            (__bridge id)[UIColor colorWithWhite:0.93f alpha:0.98].CGColor,
            (__bridge id)[UIColor colorWithWhite:0.22f alpha:0.95f].CGColor,
        ];
        _grad.locations = @[@0.0, @0.5, @1.0];
        _grad.startPoint = CGPointMake(0.0, 0.5);
        _grad.endPoint = CGPointMake(1.0, 0.5);
        _grad.frame = self.bounds;
        [self.layer addSublayer:_grad];

        _text = [CATextLayer layer];
        _text.string = OBFNS("dclient");
        UIFont* font = [UIFont systemFontOfSize:_fontSize weight:UIFontWeightHeavy];
        _text.font = (__bridge CFTypeRef)font.fontName;
        _text.fontSize = _fontSize;
        _text.foregroundColor = [UIColor whiteColor].CGColor;
        _text.alignmentMode = kCAAlignmentCenter;
        _text.contentsScale = [UIScreen mainScreen].scale;
        _text.frame = self.bounds;
        _grad.mask = _text;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _grad.frame = self.bounds;
    UIFont* font = [UIFont systemFontOfSize:_fontSize weight:UIFontWeightHeavy];
    CGFloat lineH = font.lineHeight + 2.0f;
    _text.frame = CGRectMake(0.0f, roundf((self.bounds.size.height - lineH) * 0.5f),
                             self.bounds.size.width, lineH);
    _text.contentsScale = [UIScreen mainScreen].scale;
    [CATransaction commit];
}

- (void)startShimmer {
    if ([_grad animationForKey:@"wmShim"]) return;
    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"locations"];
    a.fromValue = @[@(-1.0), @(-0.5), @(0.0)];
    a.toValue = @[@(1.0), @(1.5), @(2.0)];
    a.duration = 3.2;
    a.repeatCount = HUGE_VALF;
    a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [_grad addAnimation:a forKey:@"wmShim"];
}

@end

#pragma mark - ESP renderer

@interface DCRenderView : UIView
@end

@implementation DCRenderView

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    const CGSize size = self.bounds.size;
    if (size.width < 1 || size.height < 1) return;

    // FOV circle (visible even when ESP is off).
    if (gCfg.showFov && (gCfg.aimbot || gCfg.silentAim || gCfg.rage)) {
        CGFloat r = gCfg.rage ? MIN(size.width, size.height) * 0.5f : gCfg.aimFov;
        if (r > 2.0f) {
            CGContextSetLineWidth(ctx, 1.2f);
            CGContextSetStrokeColorWithColor(ctx,
                [UIColor colorWithWhite:0.78f alpha:0.55f].CGColor);
            CGContextStrokeEllipseInRect(ctx,
                CGRectMake(size.width * 0.5f - r, size.height * 0.5f - r, r * 2.0f, r * 2.0f));
        }
    }

    if (!gCfg.esp) return;

    const float maxDist = gCfg.espDistanceLimit > 1.0f ? gCfg.espDistanceLimit : 1.0f;

    CGContextSetLineWidth(ctx, 1.2f);
    CGContextSetShouldAntialias(ctx, YES);

    for (const Entity& e : gEntities) {
        if (!e.alive || !e.onScreen) continue;
        if (e.dist > gCfg.espDistanceLimit) continue;

        const float h = e.feetScreen.y - e.headScreen.y;
        if (h < 5.0f) continue;

        const float w = h * 0.42f;
        const float x = (e.headScreen.x + e.feetScreen.x) * 0.5f - w * 0.5f;
        const float y = e.headScreen.y;

        float t = e.dist / maxDist;
        if (t < 0.0f) t = 0.0f;
        if (t > 1.0f) t = 1.0f;

        UIColor* col = [UIColor colorWithWhite:0.95f - 0.35f * t alpha:0.95f];

        if (gCfg.espSnapline) {
            CGContextMoveToPoint(ctx, size.width * 0.5f, size.height);
            CGContextAddLineToPoint(ctx, e.feetScreen.x, e.feetScreen.y);
            CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.45f].CGColor);
            CGContextStrokePath(ctx);
        }

        if (gCfg.espBox) {
            CGContextSetStrokeColorWithColor(ctx, col.CGColor);
            CGContextStrokeRect(ctx, CGRectMake(x, y, w, h));
        }

        if (gCfg.espHeadDot) {
            CGFloat r = fmaxf(w * 0.11f, 1.8f);
            CGContextSetFillColorWithColor(ctx, col.CGColor);
            CGContextFillEllipseInRect(ctx,
                CGRectMake(e.headScreen.x - r, e.headScreen.y - r, r * 2.0f, r * 2.0f));
        }

        if (gCfg.espHealth) {
            float frac = e.maxHp > 0.0f ? e.hp / e.maxHp : 0.0f;
            if (frac < 0.0f) frac = 0.0f;
            if (frac > 1.0f) frac = 1.0f;

            const CGFloat bw = 3.0f;
            const CGRect bg = CGRectMake(x - 7.0f, y, bw, h);
            CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0f alpha:0.55f].CGColor);
            CGContextFillRect(ctx, bg);

            const CGFloat bh = h * frac;
            UIColor* hc = [UIColor colorWithWhite:0.35f + 0.6f * frac alpha:0.95f];
            CGContextSetFillColorWithColor(ctx, hc.CGColor);
            CGContextFillRect(ctx, CGRectMake(x - 7.0f, y + (h - bh), bw, bh));
        }

        if (gCfg.espDistance) {
            NSString* txt = [NSString stringWithFormat:@"%.0f m", e.dist];
            NSDictionary* attrs = @{
                NSFontAttributeName: [UIFont systemFontOfSize:10.0f weight:UIFontWeightSemibold],
                NSForegroundColorAttributeName: col,
            };
            CGSize ts = [txt sizeWithAttributes:attrs];
            [txt drawAtPoint:CGPointMake(e.headScreen.x - ts.width * 0.5f, y - ts.height - 2.0f)
              withAttributes:attrs];
        }
    }
}

@end

// The overlay window forwards touches to the game unless the menu caught
// them, so the game keeps receiving input as if nothing were on top.
@interface DCSurfaceWindow : UIWindow
@end

@implementation DCSurfaceWindow

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* v = [super hitTest:point withEvent:event];
    if (v == self || v == self.rootViewController.view) return nil;
    return v;
}

@end

static UIWindow*        gWindow = nil;
static DCRenderView*    gESP    = nil;
static DCWatermarkView* gMark   = nil;
static CADisplayLink*   gLink   = nil;
static double           gLast   = 0.0;

@interface DCFrameTicker : NSObject
@end

@implementation DCFrameTicker

- (void)tick:(CADisplayLink*)link {
    double now = link.timestamp;
    float dt = (float)(now - gLast);
    if (gLast <= 0.0 || dt <= 0.0f) dt = 1.0f / 60.0f;
    if (dt > 0.1f) dt = 0.1f;
    gLast = now;

    static unsigned frame = 0;
    if ((++frame % 90u) == 0u) antiban::tick();

    game::tick();
    aim::tick(dt);
    [gESP setNeedsDisplay];
}

@end

static void dc_startDisplayLink(void) {
    if (gLink) return;
    DCFrameTicker* ticker = [[DCFrameTicker alloc] init];
    gLink = [CADisplayLink displayLinkWithTarget:ticker selector:@selector(tick:)];
    if (@available(iOS 15.0, *)) {
        gLink.preferredFrameRateRange = CAFrameRateRangeMake(20.0f, 60.0f, 60.0f);
    }
    [gLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

static void dc_createOverlay(void) {
    if (gWindow) return;
    if (![NSThread isMainThread]) return;

    UIApplication* app = [UIApplication sharedApplication];
    if (!app) return;
    if (app.applicationState != UIApplicationStateActive) return;

    UIWindowScene* scene = nil;
    for (UIScene* s in app.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene*)s;
            break;
        }
        if (!scene) scene = (UIWindowScene*)s;
    }
    if (!scene) return;

    DCSurfaceWindow* w = [[DCSurfaceWindow alloc] initWithWindowScene:scene];
    CGRect sb = scene.coordinateSpace.bounds;
    if (sb.size.width < 1 || sb.size.height < 1) sb = [UIScreen mainScreen].bounds;
    w.frame = sb;
    w.windowLevel = UIWindowLevelAlert + 10.0f;
    w.backgroundColor = [UIColor clearColor];
    w.opaque = NO;

    UIViewController* vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    vc.view.userInteractionEnabled = YES;
    w.rootViewController = vc;

    DCRenderView* esp = [[DCRenderView alloc] initWithFrame:vc.view.bounds];
    esp.backgroundColor = [UIColor clearColor];
    esp.opaque = NO;
    esp.userInteractionEnabled = NO;
    esp.contentMode = UIViewContentModeRedraw;
    esp.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [vc.view addSubview:esp];
    gESP = esp;

    // Shimmering "dclient" watermark at the bottom of the screen.
    const CGFloat wmW = 220.0f, wmH = 34.0f;
    DCWatermarkView* wm = [[DCWatermarkView alloc] initWithFrame:
        CGRectMake((vc.view.bounds.size.width - wmW) * 0.5f,
                   vc.view.bounds.size.height - wmH - 18.0f, wmW, wmH)];
    wm.autoresizingMask = UIViewAutoresizingFlexibleTopMargin |
                          UIViewAutoresizingFlexibleLeftMargin |
                          UIViewAutoresizingFlexibleRightMargin;
    [vc.view addSubview:wm];
    [wm startShimmer];
    gMark = wm;

    w.hidden = NO;
    gWindow = w;

    menu::install();
    dc_startDisplayLink();
}

namespace esp {

void install() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification* note) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{ dc_createOverlay(); });
                    }];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification* note) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{ dc_createOverlay(); });
                    }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ dc_createOverlay(); });
    });
}

UIView* rootView() {
    return gWindow ? gWindow.rootViewController.view : nil;
}

UIWindow* window() {
    return gWindow;
}

} // namespace esp
