#import "cheat.hpp"
#import "offsets.hpp"
#import "obf.hpp"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#pragma mark - Watermark

// Shimmering grey/black "dclient" watermark at the bottom of the screen.
// Heavy expanded font, smaller size, wide letter spacing.
@interface DCWatermarkView : UIView
- (void)startShimmer;
@end

static UIFont* dcWatermarkFont(CGFloat size) {
    UIFont* f = [UIFont fontWithName:@"AvenirNext-Heavy" size:size];
    if (f) return f;
    return [UIFont systemFontOfSize:size weight:UIFontWeightBlack];
}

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

        _fontSize = 17.0f;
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
        UIFont* font = dcWatermarkFont(_fontSize);
        _text.font = (__bridge CFTypeRef)font.fontName;
        _text.fontSize = _fontSize;
        _text.foregroundColor = [UIColor whiteColor].CGColor;
        _text.alignmentMode = kCAAlignmentCenter;
        _text.wrapped = NO;
        _text.truncationMode = kCATruncationNone;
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
    UIFont* font = dcWatermarkFont(_fontSize);
    CGFloat lineH = ceil(font.ascender - font.descender + font.leading) + 2.0f;
    _text.fontSize = _fontSize;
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

- (void)drawLine:(CGContextRef)ctx a:(const Vec2&)a b:(const Vec2&)b width:(CGFloat)w color:(UIColor*)c {
    CGContextSetLineWidth(ctx, w);
    CGContextSetStrokeColorWithColor(ctx, c.CGColor);
    CGContextMoveToPoint(ctx, a.x, a.y);
    CGContextAddLineToPoint(ctx, b.x, b.y);
    CGContextStrokePath(ctx);
}

- (void)drawSkeleton:(CGContextRef)ctx entity:(const Entity&)e width:(CGFloat)w color:(UIColor*)col {
    const CGFloat lineW = MAX(1.0f, w * 0.028f);

    bool hasReal = e.bonesOnScreen[BoneId::kBoneHead];
    for (int i = 0; i < BoneId::kBoneCount && !hasReal; i++) {
        if (e.bonesOnScreen[i] && i != BoneId::kBoneHead) hasReal = true;
    }

    if (hasReal) {
        static const int kPairs[][2] = {
            {BoneId::kBoneHead, BoneId::kBoneNeck},
            {BoneId::kBoneNeck, BoneId::kBoneChest},
            {BoneId::kBoneChest, BoneId::kBoneSpine},
            {BoneId::kBoneSpine, BoneId::kBonePelvis},
            {BoneId::kBoneChest, BoneId::kBoneLShoulder},
            {BoneId::kBoneLShoulder, BoneId::kBoneLElbow},
            {BoneId::kBoneLElbow, BoneId::kBoneLHand},
            {BoneId::kBoneChest, BoneId::kBoneRShoulder},
            {BoneId::kBoneRShoulder, BoneId::kBoneRElbow},
            {BoneId::kBoneRElbow, BoneId::kBoneRHand},
            {BoneId::kBonePelvis, BoneId::kBoneLHip},
            {BoneId::kBoneLHip, BoneId::kBoneLKnee},
            {BoneId::kBoneLKnee, BoneId::kBoneLFoot},
            {BoneId::kBonePelvis, BoneId::kBoneRHip},
            {BoneId::kBoneRHip, BoneId::kBoneRKnee},
            {BoneId::kBoneRKnee, BoneId::kBoneRFoot},
        };
        for (const auto& p : kPairs) {
            if (!e.bonesOnScreen[p[0]] || !e.bonesOnScreen[p[1]]) continue;
            [self drawLine:ctx a:e.bonesScreen[p[0]] b:e.bonesScreen[p[1]] width:lineW color:col];
        }
        return;
    }

    // Fallback stick figure built from the head / chest / feet points.
    const float hx = e.headScreen.x, hy = e.headScreen.y;
    const float cx = (hx + e.feetScreen.x) * 0.5f;
    const float top = hy;
    const float bottom = e.feetScreen.y;
    const float height = bottom - top;
    if (height < 6.0f) return;
    const float halfW = fmaxf(w * 0.22f, 6.0f);
    const float chestY = e.chestScreen.y;
    const float pelvisY = chestY + (bottom - chestY) * 0.42f;
    const float handsY = chestY + (bottom - chestY) * 0.20f;

    Vec2 h = Vec2{hx, hy};
    Vec2 neck = Vec2{cx, top + height * 0.12f};
    Vec2 chest = Vec2{cx, chestY};
    Vec2 pelvis = Vec2{cx, pelvisY};
    Vec2 ls = Vec2{cx - halfW, chestY + height * 0.03f};
    Vec2 rs = Vec2{cx + halfW, chestY + height * 0.03f};
    Vec2 lh = Vec2{cx - halfW * 1.35f, handsY};
    Vec2 rh = Vec2{cx + halfW * 1.35f, handsY};
    Vec2 lf = Vec2{cx - halfW * 0.62f, bottom};
    Vec2 rf = Vec2{cx + halfW * 0.62f, bottom};

    [self drawLine:ctx a:h b:neck width:lineW color:col];
    [self drawLine:ctx a:neck b:chest width:lineW color:col];
    [self drawLine:ctx a:chest b:pelvis width:lineW color:col];
    [self drawLine:ctx a:ls b:lh width:lineW color:col];
    [self drawLine:ctx a:rs b:rh width:lineW color:col];
    [self drawLine:ctx a:chest b:ls width:lineW color:col];
    [self drawLine:ctx a:chest b:rs width:lineW color:col];
    [self drawLine:ctx a:pelvis b:lf width:lineW color:col];
    [self drawLine:ctx a:pelvis b:rf width:lineW color:col];

    CGContextSetFillColorWithColor(ctx, col.CGColor);
    const CGFloat hr = MAX(2.0f, height * 0.055f);
    CGContextFillEllipseInRect(ctx, CGRectMake(h.x - hr, h.y - hr, hr * 2.0f, hr * 2.0f));
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    const CGSize size = self.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    if (!key::active()) return;

    // Aim area (FOV) circle. Always follows the FOV slider of the active mode.
    if (gCfg.showFov) {
        CGFloat r = gCfg.rage ? gCfg.rageFov : gCfg.aimFov;
        r = MAX(4.0f, r);
        CGContextSetLineWidth(ctx, 1.2f);
        CGContextSetStrokeColorWithColor(ctx,
            [UIColor colorWithWhite:0.78f alpha:0.55f].CGColor);
        CGContextStrokeEllipseInRect(ctx,
            CGRectMake(size.width * 0.5f - r, size.height * 0.5f - r, r * 2.0f, r * 2.0f));
    }

    // World tint / night mode / brightness (drawn under the ESP layer).
    if (gCfg.nightMode || fabsf(gCfg.worldBrightness - 1.0f) > 0.01f) {
        float b = gCfg.worldBrightness;
        if (gCfg.nightMode) b *= 0.45f;
        if (b < 1.0f) {
            CGFloat a = MAX(0.0f, MIN(0.92f, (1.0f - b) * 0.9f));
            CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.01f alpha:a].CGColor);
        } else {
            CGFloat a = MAX(0.0f, MIN(0.5f, (b - 1.0f) * 0.6f));
            CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0f alpha:a].CGColor);
        }
        CGContextFillRect(ctx, CGRectMake(0, 0, size.width, size.height));
    }

    const bool anyEspVisual = gCfg.esp || gCfg.espBox || gCfg.espCorners ||
        gCfg.espSkeleton || gCfg.espHealth || gCfg.espArmor || gCfg.espName ||
        gCfg.espWeapon || gCfg.espDistance || gCfg.espHeadDot || gCfg.espSnapline;
    if (!anyEspVisual) return;

    const float maxDist = 250.0f;

    CGContextSetShouldAntialias(ctx, YES);

    for (const Entity& e : gEntities) {
        if (!e.alive || !e.onScreen) continue;
        if (e.dist > maxDist) continue;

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
            CGContextSetLineWidth(ctx, 1.1f);
            CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.45f].CGColor);
            CGContextMoveToPoint(ctx, size.width * 0.5f, size.height);
            CGContextAddLineToPoint(ctx, e.feetScreen.x, e.feetScreen.y);
            CGContextStrokePath(ctx);
        }

        if (gCfg.espBox) {
            CGContextSetLineWidth(ctx, 1.2f);
            CGContextSetStrokeColorWithColor(ctx, col.CGColor);
            CGContextStrokeRect(ctx, CGRectMake(x, y, w, h));
        }

        if (gCfg.espCorners) {
            const CGFloat cl = MIN(w * 0.28f, h * 0.18f);
            const CGFloat lw = 1.8f;
            CGContextSetLineWidth(ctx, lw);
            CGContextSetStrokeColorWithColor(ctx, col.CGColor);
            const CGFloat l = x, r = x + w, tp = y, bt = y + h;
            CGContextMoveToPoint(ctx, l, tp + cl); CGContextAddLineToPoint(ctx, l, tp);
            CGContextAddLineToPoint(ctx, l + cl, tp);
            CGContextMoveToPoint(ctx, r - cl, tp); CGContextAddLineToPoint(ctx, r, tp);
            CGContextAddLineToPoint(ctx, r, tp + cl);
            CGContextMoveToPoint(ctx, l, bt - cl); CGContextAddLineToPoint(ctx, l, bt);
            CGContextAddLineToPoint(ctx, l + cl, bt);
            CGContextMoveToPoint(ctx, r - cl, bt); CGContextAddLineToPoint(ctx, r, bt);
            CGContextAddLineToPoint(ctx, r, bt - cl);
            CGContextStrokePath(ctx);
        }

        if (gCfg.espSkeleton) {
            [self drawSkeleton:ctx entity:e width:w color:[col colorWithAlphaComponent:0.9f]];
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

        if (gCfg.espArmor && e.armor > 0.0f) {
            float frac = e.armor > 100.0f ? 1.0f : e.armor / 100.0f;
            if (frac > 1.0f) frac = 1.0f;
            const CGFloat bw = 3.0f;
            const CGRect bg = CGRectMake(x - 12.0f, y, bw, h);
            CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0f alpha:0.55f].CGColor);
            CGContextFillRect(ctx, bg);
            const CGFloat bh = h * frac;
            UIColor* ac = [UIColor colorWithRed:0.36f green:0.55f blue:1.0f alpha:0.95f];
            CGContextSetFillColorWithColor(ctx, ac.CGColor);
            CGContextFillRect(ctx, CGRectMake(x - 12.0f, y + (h - bh), bw, bh));
        }

        if (gCfg.espName && e.name[0]) {
            NSString* nm = [NSString stringWithUTF8String:e.name];
            const CGFloat nfs = MIN(10.0f, MAX(6.5f, w * 0.22f));
            NSDictionary* nattrs = @{
                NSFontAttributeName: [UIFont systemFontOfSize:nfs weight:UIFontWeightBold],
                NSForegroundColorAttributeName: col,
            };
            CGSize ns = [nm sizeWithAttributes:nattrs];
            CGFloat nx = x + (w - ns.width) * 0.5f;
            if (nx < 2.0f) nx = 2.0f;
            [nm drawAtPoint:CGPointMake(nx, y - ns.height - 1.0f) withAttributes:nattrs];
        }

        if (gCfg.targetMarker && aim::targetEntity() == e.obj) {
            const CGFloat r = MAX(5.0f, w * 0.16f);
            CGContextSetLineWidth(ctx, 1.6f);
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.36f green:0.55f blue:1.0f alpha:0.95f].CGColor);
            CGContextStrokeEllipseInRect(ctx, CGRectMake(e.headScreen.x - r, e.headScreen.y - r, r * 2.0f, r * 2.0f));
        }

        // Texts are drawn clipped to the entity's own box, so they always stay
        // inside it, even when the box is only a few points wide.
        const CGFloat fs = MIN(11.0f, MAX(7.0f, w * 0.26f));
        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, CGRectMake(x, y, w, h));

        if (gCfg.espDistance) {
            NSString* txt = [NSString stringWithFormat:@"%.0fm", e.dist];
            NSDictionary* attrs = @{
                NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:fs weight:UIFontWeightBold],
                NSForegroundColorAttributeName: col,
            };
            [txt drawAtPoint:CGPointMake(x + 3.0f, y + 2.0f) withAttributes:attrs];
        }

        if (gCfg.espHealth) {
            NSString* hpTxt = [NSString stringWithFormat:@"%.0f", e.hp];
            NSDictionary* attrs = @{
                NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:fs weight:UIFontWeightSemibold],
                NSForegroundColorAttributeName: [col colorWithAlphaComponent:0.85f],
            };
            CGSize ts = [hpTxt sizeWithAttributes:attrs];
            [hpTxt drawAtPoint:CGPointMake(x + 3.0f, y + h - ts.height - 2.0f) withAttributes:attrs];
        }
        CGContextRestoreGState(ctx);
    }
}

@end

// The overlay window forwards touches to the game unless the menu caught
// them, so the game keeps receiving input as if nothing were on top.
@interface DCSurfaceWindow : UIWindow
@end

@implementation DCSurfaceWindow

- (BOOL)canBecomeKeyWindow {
    return YES;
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

// Touch monitors attached to the game's own window (gesture recognizers, no
// method swizzling): a double tap with three fingers opens the menu, and a
// finger held anywhere marks "firing" for Fire Only aim.
@interface DCTouchMonitor : NSObject <UIGestureRecognizerDelegate>
@end

@implementation DCTouchMonitor

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer*)other {
    return NO;
}

- (void)onThreeTap:(UITapGestureRecognizer*)g {
    if (g.state == UIGestureRecognizerStateEnded) {
        menu::openFromTripleTap();
    }
}

- (void)onPress:(UILongPressGestureRecognizer*)g {
    switch (g.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            gFiring.store(true);
            break;
        default:
            gFiring.store(false);
            break;
    }
}

@end

static DCTouchMonitor* gTouch = nil;
static __weak UIWindow* gTouchWindow = nil;

static void dc_attachTouchMonitors(void) {
    UIWindow* gw = esp::gameWindow();
    if (!gw) return;
    if (gTouch && gTouchWindow == gw) return;
    if (!gTouch) gTouch = [[DCTouchMonitor alloc] init];
    if (gTouchWindow && gTouchWindow != gw) {
        NSMutableArray<UIGestureRecognizer*>* toRemove = [NSMutableArray array];
        for (UIGestureRecognizer* r in gTouchWindow.gestureRecognizers) {
            if (r.delegate == (id<UIGestureRecognizerDelegate>)gTouch) [toRemove addObject:r];
        }
        for (UIGestureRecognizer* r in toRemove) [gTouchWindow removeGestureRecognizer:r];
    }

    UITapGestureRecognizer* tap =
        [[UITapGestureRecognizer alloc] initWithTarget:gTouch action:@selector(onThreeTap:)];
    tap.numberOfTouchesRequired = 3;
    tap.numberOfTapsRequired = 2;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = gTouch;
    [gw addGestureRecognizer:tap];

    UILongPressGestureRecognizer* press =
        [[UILongPressGestureRecognizer alloc] initWithTarget:gTouch action:@selector(onPress:)];
    press.minimumPressDuration = 0.0;
    press.allowableMovement = 10000.0;
    press.numberOfTouchesRequired = 1;
    press.cancelsTouchesInView = NO;
    press.delaysTouchesBegan = NO;
    press.delaysTouchesEnded = NO;
    press.delegate = gTouch;
    [gw addGestureRecognizer:press];

    gTouchWindow = gw;
}

// True when the overlay has something to paint. With every feature switched
// off the overlay is left untouched and no repaint is scheduled.
static bool dc_wantsDraw(void) {
    if (!gCfg.esp && !gCfg.espBox && !gCfg.espCorners && !gCfg.espSkeleton &&
        !gCfg.espHealth && !gCfg.espArmor && !gCfg.espName && !gCfg.espWeapon &&
        !gCfg.espDistance && !gCfg.espHeadDot && !gCfg.espSnapline &&
        !gCfg.showFov && !gCfg.targetMarker && !gCfg.nightMode &&
        fabsf(gCfg.worldBrightness - 1.0f) <= 0.01f) return false;
    return key::active();
}

@interface DCFrameTicker : NSObject
@end

@implementation DCFrameTicker

- (void)tick:(CADisplayLink*)link {
    double now = link.timestamp;
    float dt = (float)(now - gLast);
    if (gLast <= 0.0 || dt <= 0.0f) dt = 1.0f / 60.0f;
    if (dt > 0.1f) dt = 0.1f;
    gLast = now;

    // Touch monitors, the dyld list recheck and the license expiry run from the
    // low-frequency idle timer started in esp::install().
    game::tick();
    aim::tick(dt);

    // A full-screen transparent repaint every frame costs CPU and memory that
    // the game needs while it loads, so only repaint while something is drawn.
    static bool wasDrawing = false;
    const bool draw = dc_wantsDraw();
    if (draw || wasDrawing) [gESP setNeedsDisplay];
    wasDrawing = draw;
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
    const CGFloat wmW = 220.0f, wmH = 30.0f;
    DCWatermarkView* wm = [[DCWatermarkView alloc] initWithFrame:
        CGRectMake((vc.view.bounds.size.width - wmW) * 0.5f,
                   vc.view.bounds.size.height - wmH - 16.0f, wmW, wmH)];
    wm.autoresizingMask = UIViewAutoresizingFlexibleTopMargin |
                          UIViewAutoresizingFlexibleLeftMargin |
                          UIViewAutoresizingFlexibleRightMargin;
    [vc.view addSubview:wm];
    [wm startShimmer];
    gMark = wm;

    w.hidden = NO;
    gWindow = w;

    dc_attachTouchMonitors();
    dc_startDisplayLink();

    key::tick();
}

namespace esp {

namespace {

// Low-frequency housekeeping: keeps the menu gesture attached to whatever
// window the game shows, re-checks the license and dyld's image list. It never
// calls into the game, so it is safe to run while the game starts up.
void dc_idleTick(void) {
    dc_attachTouchMonitors();
    antiban::tick();
    key::tick();
}

} // namespace

void install() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // The overlay window is created lazily (first menu open, or as soon as
        // something is switched on): while the game starts and logs in the
        // dylib adds no window, no render loop and no il2cpp calls.
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification* note) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{ dc_attachTouchMonitors(); });
                    }];
        static NSTimer* idle = nil;
        if (!idle) {
            idle = [NSTimer timerWithTimeInterval:0.5
                                          repeats:YES
                                            block:^(NSTimer* t) { dc_idleTick(); }];
            [[NSRunLoop mainRunLoop] addTimer:idle forMode:NSRunLoopCommonModes];
        }
    });
}

void ensureOverlay() {
    if (!gWindow) dc_createOverlay();
}

UIView* rootView() {
    return gWindow ? gWindow.rootViewController.view : nil;
}

UIWindow* window() {
    return gWindow;
}

UIWindow* gameWindow() {
    for (UIWindow* w in [UIApplication sharedApplication].windows) {
        if (w != gWindow) return w;
    }
    return nil;
}

} // namespace esp
