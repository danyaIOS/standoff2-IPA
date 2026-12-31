#import "cheat.hpp"
#import "offsets.hpp"
#import <UIKit/UIKit.h>
#include <mach/mach_time.h>
#include <cmath>
#include <cstdlib>

namespace {

double nowSecAim() {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * (double)tb.numer / (double)tb.denom / 1e9;
}

Quat qnorm(Quat q) {
    float n = sqrtf(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (n < 1e-6f) return Quat{0, 0, 0, 1};
    q.x /= n; q.y /= n; q.z /= n; q.w /= n;
    return q;
}

Quat slerp(const Quat& a, Quat b, float t) {
    float d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    if (d < 0.0f) {
        b.x = -b.x; b.y = -b.y; b.z = -b.z; b.w = -b.w;
        d = -d;
    }
    if (d > 0.9995f) {
        Quat r{a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
               a.z + (b.z - a.z) * t, a.w + (b.w - a.w) * t};
        return qnorm(r);
    }
    float th = acosf(d);
    float s = sinf(th);
    float wa = sinf((1.0f - t) * th) / s;
    float wb = sinf(t * th) / s;
    return qnorm(Quat{a.x * wa + b.x * wb, a.y * wa + b.y * wb,
                      a.z * wa + b.z * wb, a.w * wa + b.w * wb});
}

struct AimState {
    void*  target        = nullptr;
    double acquiredAt    = 0.0;
    double reactionDelay = 0.0;
    double suppressUntil = 0.0;
};

AimState A;

float rnd01() {
    return (float)arc4random_uniform(10000) / 10000.0f;
}

} // namespace

namespace aim {

void tick(float dt) {
    const bool rage = gCfg.rage;
    const bool anyAim = gCfg.aimbot || gCfg.silentAim || rage;
    if (!anyAim || !game::ready() || menu::isOpen() || !key::active()) {
        A.target = nullptr;
        return;
    }
    // "Fire only" trigger: the player has a finger on the screen.
    if (gCfg.aimOnFire && !rage && !gFiring.load()) {
        A.target = nullptr;
        return;
    }

    // Screen-space FOV around the crosshair. Use the overlay's own bounds so
    // the centre is right in landscape as well.
    UIView* root = esp::rootView();
    CGSize screen = root ? root.bounds.size : [UIScreen mainScreen].bounds.size;
    const float cx = (float)screen.width * 0.5f;
    const float cy = (float)screen.height * 0.5f;
    const float fov = rage ? gCfg.rageFov : gCfg.aimFov;

    const bool head = rage ? true : gCfg.aimHead;
    const bool teamFilter = gCfg.teamCheck && game::teamKnown();
    const int myTeam = game::localTeam();

    Entity* best = nullptr;
    float bestD = fov;

    for (Entity& e : gEntities) {
        if (!e.onScreen || !e.alive) continue;
        if (e.dist > offsets::kMaxCollectDist) continue;
        if (teamFilter && e.team == myTeam) continue;
        const Vec2& p = head ? e.headScreen : e.chestScreen;
        float dx = p.x - cx;
        float dy = p.y - cy;
        float d = sqrtf(dx * dx + dy * dy);
        if (d < bestD) {
            bestD = d;
            best = &e;
        }
    }

    if (!best) {
        A.target = nullptr;
        return;
    }

    const double now = nowSecAim();
    const bool human = gCfg.humanize && !rage;
    const bool instant = gCfg.silentAim || rage || !gCfg.aimbot;

    if (best->obj != A.target) {
        A.target = best->obj;
        A.acquiredAt = now;
        // Human reaction time: 70..160 ms, random per acquisition.
        A.reactionDelay = human ? (0.070 + 0.090 * rnd01()) : 0.0;
        A.suppressUntil = 0.0;
        // Optional deliberate miss so hit patterns are not 100% consistent.
        if (human && gCfg.missChance > 0.0f && rnd01() < gCfg.missChance) {
            A.suppressUntil = now + 0.35 + 0.45 * rnd01();
        }
    }

    if (now - A.acquiredAt < A.reactionDelay) return;
    if (now < A.suppressUntil) return;

    Vec3 point = head ? best->head : best->chest;
    if (human) {
        // Sub-degree jitter: the hand is never perfectly still.
        const float amp = 0.015f;
        point.x += (rnd01() - 0.5f) * 2.0f * amp;
        point.y += (rnd01() - 0.5f) * 2.0f * amp;
    }

    Quat want = game::rotationTo(game::cameraPosition(), point);

    if (instant) {
        // Silent / rage mode: instant snap without any easing, so there is no
        // visible "pull" of the crosshair while spraying.
        game::setRotation(want);
        return;
    }

    // Visible aim bot: exponential easing with a slightly randomised speed.
    Quat cur;
    game::currentRotation(cur);

    float speed = gCfg.aimSmooth;
    if (speed < 0.5f) speed = 0.5f;
    if (human) speed *= 0.82f + 0.36f * rnd01();

    float t = 1.0f - expf(-speed * dt);
    if (t > 1.0f) t = 1.0f;
    game::setRotation(slerp(cur, want, t));
}

} // namespace aim
