#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <string>
#include <vector>

@class UIView;
@class UIWindow;

struct Vec2 { float x = 0, y = 0; };

struct Vec3 {
    float x = 0, y = 0, z = 0;
    Vec3() = default;
    Vec3(float X, float Y, float Z) : x(X), y(Y), z(Z) {}
    Vec3 operator+(const Vec3& o) const { return Vec3(x + o.x, y + o.y, z + o.z); }
    Vec3 operator-(const Vec3& o) const { return Vec3(x - o.x, y - o.y, z - o.z); }
    Vec3 operator*(float s) const { return Vec3(x * s, y * s, z * s); }
    float length() const { return sqrtf(x * x + y * y + z * z); }
};

struct Quat { float x = 0, y = 0, z = 0, w = 1; };

struct CheatConfig {
    // ---- AIM -------------------------------------------------------------
    bool  rage          = false;   // blatant mode: instant, big FOV, no humanize
    bool  aimbot        = false;   // smooth aim assist
    bool  silentAim     = false;   // instant snap (no smoothing) at the shot
    bool  aimHead       = false;   // head instead of chest
    bool  aimOnFire     = false;   // only while a finger is on the screen
    bool  humanize      = false;   // reaction delay, micro jitter, easing
    bool  teamCheck     = false;   // ignore teammates when the game exposes teams
    float aimFov        = 140.0f;  // aim radius around the crosshair, points
    float rageFov       = 420.0f;  // aim radius in Rage Mode, points
    float aimSmooth     = 7.0f;    // higher = faster pull
    float missChance    = 0.0f;    // 0..1 deliberate miss chance (humanize)

    // ---- ESP -------------------------------------------------------------
    bool  esp           = false;
    bool  espBox        = false;   // full 2D box
    bool  espCorners    = false;   // corner brackets
    bool  espSkeleton   = false;   // bones
    bool  espHealth     = false;
    bool  espDistance   = false;
    bool  espHeadDot    = false;
    bool  espSnapline   = false;
    bool  showFov       = false;
    float espDistanceLimit = 250.0f;

    // ---- MISC ------------------------------------------------------------
    bool  noRecoil      = false;
    bool  antiBan       = true;
};

enum BoneId : int {
    kBoneHead = 0,
    kBoneNeck,
    kBoneChest,
    kBoneSpine,
    kBonePelvis,
    kBoneLShoulder,
    kBoneLElbow,
    kBoneLHand,
    kBoneRShoulder,
    kBoneRElbow,
    kBoneRHand,
    kBoneLHip,
    kBoneLKnee,
    kBoneLFoot,
    kBoneRHip,
    kBoneRKnee,
    kBoneRFoot,
    kBoneCount
};

extern CheatConfig gCfg;
extern std::atomic<bool> gFiring;
extern std::vector<struct Entity> gEntities;

struct Entity {
    void*  obj        = nullptr;
    Vec3   head, chest, feet;
    Vec2   headScreen, chestScreen, feetScreen;
    float  dist       = 0.0f;
    float  hp         = 100.0f;
    float  maxHp      = 100.0f;
    int    team       = 0;
    bool   alive      = true;
    bool   onScreen   = false;
    Vec3   bones[kBoneCount];
    Vec2   bonesScreen[kBoneCount];
    bool   bonesOnScreen[kBoneCount] = {};
    bool   bonesMask[kBoneCount] = {};
};

namespace game {
    void  resolve();                 // resolve metadata, safe to call repeatedly
    bool  ready();
    void  tick();                    // refresh camera + entity list (main thread)
    float screenScale();
    const Vec3& cameraPosition();
    void  currentRotation(Quat& out);
    void  setRotation(const Quat& q);
    Quat  rotationTo(const Vec3& from, const Vec3& to);
    bool  teamKnown();
    int   localTeam();
    const char* resolverLabel();     // "no il2cpp", "waiting", "ok"
    const char* resolvedSummary();   // one-line diagnostic for the menu
}

namespace aim      { void tick(float dt); }
namespace antiban  { void install(); void tick(); const char* status(); const char* debugLine(); }
namespace key {
    void        init();                       // load/validate stored key (main thread)
    void        tick();                       // re-check expiry (called from the frame ticker)
    bool        active();                     // true while a valid, unexpired key is present
    double      expiry();                     // unix seconds, 0 when none
    std::string deviceId();                   // stable per-device id (keychain)
    std::string makeKey(const std::string& device, int days);
    std::string makeUniversalKey(int days);   // works on any device
    bool        activate(const std::string& keyString);
    void        clear();
}
namespace menu {
    void install();
    bool isOpen();
    void openFromTripleTap();
    void destroyIfClosed();
    void reopenAfterUnlock();
    void showLock(const char* message);
    void hideLock();
    bool lockVisible();
}
namespace dump     { std::string collect(); }
namespace esp {
    void   install();
    UIView* rootView();
    UIWindow* window();
	UIWindow* gameWindow();
}
