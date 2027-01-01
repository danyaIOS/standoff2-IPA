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

Vec3 hitboxPoint(const Entity& e, int hitbox) {
    switch (hitbox) {
        case 0: return e.head;
        case 1: {
            if (e.bonesMask[BoneId::kBoneNeck]) return e.bones[BoneId::kBoneNeck];
            return Vec3(e.head.x, e.head.y - 0.18f, e.head.z);
        }
        case 2: return e.chest;
        default: {
            if (e.bonesMask[BoneId::kBonePelvis]) return e.bones[BoneId::kBonePelvis];
            return e.feet + (e.head - e.feet) * 0.55f;
        }
    }
}

bool findTarget(void* obj, Entity*& out) {
    for (Entity& e : gEntities) {
        if (e.obj == obj) { out = &e; return true; }
    }
    return false;
}

} // namespace

namespace aim {

void tick(float dt) {
    const bool rage = gCfg.rage;
    const bool anyAim = gCfg.aimbot || gCfg.aimAssist || gCfg.silentAim ||
                        gCfg.vectorAim || rage;
    if (!anyAim || !game::ready() || menu::isOpen() || !key::active()) {
        A.target = nullptr;
        return;
    }
    // "Fire only" trigger: the player has a finger on the screen.
    if (gCfg.aimOnFire && !rage && !gFiring.load()) {
        A.target = nullptr;
        return;
    }

    UIView* root = esp::rootView();
    CGSize screen = root ? root.bounds.size : [UIScreen mainScreen].bounds.size;
    const float cx = (float)screen.width * 0.5f;
    const float cy = (float)screen.height * 0.5f;
    const float fov = rage ? gCfg.rageFov : gCfg.aimFov;

    const bool teamFilter = gCfg.teamCheck && game::teamKnown();
    const int myTeam = game::localTeam();
    const int hitbox = rage ? 0 : gCfg.hitbox;
    const float maxDist = gCfg.maxDistance > 1.0f ? gCfg.maxDistance : offsets::kMaxCollectDist;

    Entity* best = nullptr;
    float bestScore = 1e9f;

    // Target lock: keep the already selected entity while it is still valid.
    if (gCfg.targetLock && A.target) {
        Entity* locked = nullptr;
        if (findTarget(A.target, locked) && locked->alive && locked->onScreen &&
            locked->dist <= maxDist) {
            best = locked;
        }
    }

    if (!best) {
        for (Entity& e : gEntities) {
            if (!e.onScreen || !e.alive) continue;
            if (e.dist > maxDist) continue;
            if (teamFilter && e.team == myTeam) continue;
            const Vec3 wp = hitboxPoint(e, hitbox);
            Vec2 p = e.headScreen;
            if (hitbox == 2) p = e.chestScreen;
            else if (hitbox != 0) p = e.chestScreen;
            if (hitbox >= 2) {
                // Project the approximated point through the entity screen box.
                const float t = (p.y - e.headScreen.y) /
                                fmaxf(1.0f, e.feetScreen.y - e.headScreen.y);
                (void)t;
            }
            if (gCfg.hitboxPriority == 1) p = e.chestScreen;
            float dx = p.x - cx;
            float dy = p.y - cy;
            float d = sqrtf(dx * dx + dy * dy);
            if (d > fov) continue;
            if (gCfg.deadzone > 0.0f && d < gCfg.deadzone) continue;

            float score = d;
            if (gCfg.targetPriority == 1) score = e.dist;
            else if (gCfg.targetPriority == 2) score = e.hp;
            if (score < bestScore) {
                bestScore = score;
                best = &e;
            }
        }
    }

    if (!best) {
        A.target = nullptr;
        return;
    }

    const double now = nowSecAim();
    const bool human = gCfg.humanize && !rage;
    const bool instant = gCfg.silentAim || gCfg.vectorAim || rage || !(gCfg.aimbot || gCfg.aimAssist);

    if (best->obj != A.target) {
        A.target = best->obj;
        A.acquiredAt = now;
        // Human reaction time: 70..160 ms plus configured reaction delay.
        A.reactionDelay = (human ? (0.070 + 0.090 * rnd01()) : 0.0) +
                          (gCfg.reactionDelay > 0.0f ? gCfg.reactionDelay : 0.0f);
        A.suppressUntil = 0.0;
        if (human && gCfg.missChance > 0.0f && rnd01() < gCfg.missChance) {
            A.suppressUntil = now + 0.35 + 0.45 * rnd01();
        }
    }

    if (now - A.acquiredAt < A.reactionDelay) return;
    if (now < A.suppressUntil) return;

    Vec3 point = hitboxPoint(*best, hitbox);
    if (gCfg.prediction || gCfg.extrapolation) {
        const float t = gCfg.extrapolationTime > 0.0f ? gCfg.extrapolationTime : 0.06f;
        point = point + best->velocity * t;
    }
    if (gCfg.multipoint && gCfg.pointScale > 0.01f) {
        const float s = gCfg.pointScale * 0.12f;
        point.x += (rnd01() - 0.5f) * s;
        point.y += (rnd01() - 0.5f) * s;
        point.z += (rnd01() - 0.5f) * s;
    }
    if (human) {
        const float amp = 0.015f;
        point.x += (rnd01() - 0.5f) * 2.0f * amp;
        point.y += (rnd01() - 0.5f) * 2.0f * amp;
    }

    Quat want = game::rotationTo(game::cameraPosition(), point);

    if (instant) {
        game::setRotation(want);
        return;
    }

    Quat cur;
    game::currentRotation(cur);

    float speed = gCfg.aimSmooth;
    if (speed < 0.5f) speed = 0.5f;
    const float strength = gCfg.aimStrength > 0.05f ? gCfg.aimStrength : 1.0f;
    speed *= strength;
    if (human) speed *= 0.82f + 0.36f * rnd01();

    float t = 1.0f - expf(-speed * dt);
    if (gCfg.smoothingMode == 1) t = fminf(1.0f, speed * dt);
    if (t > 1.0f) t = 1.0f;
    game::setRotation(slerp(cur, want, t));
}

void* targetEntity() {
    return A.target;
}

} // namespace aim
