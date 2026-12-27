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
    bool  esp           = false;
    float espDistance   = 275.0f;   // metres, the whole point of the request
    bool  espBox        = true;
    bool  espHealth     = true;
    bool  espDistanceTx = true;
    bool  espSnapline   = false;
    bool  espHeadDot    = true;

    bool  aimbot        = false;
    bool  silentAim     = false;
    bool  aimHead       = true;
    float aimFov        = 140.0f;   // radius around the crosshair, in points
    float aimSmooth     = 7.0f;     // higher = snaps faster
    bool  aimOnFire     = true;     // aim only while a finger is on the screen
    bool  humanize      = true;     // reaction delay, micro jitter, easing
    float missChance    = 0.0f;     // 0..1 chance to deliberately miss a target

    bool  antiBan       = true;

    float buttonSize    = 48.0f;  // size of the floating DI button, points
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
    int    team       = 0;
    bool   alive      = true;
    bool   onScreen   = false;
};

namespace game {
    void  resolve();                 // resolve metadata, safe to call repeatedly
    bool  ready();
    void  tick();                    // refresh camera + entity list
    bool  worldToScreen(const Vec3& w, Vec2& out);
    float screenScale();
    const Vec3& cameraPosition();
    void  currentRotation(Quat& out);
    void  setRotation(const Quat& q);
    Quat  rotationTo(const Vec3& from, const Vec3& to);
    const char* resolverLabel();     // "sig", "names", "sig+names", "none"
    const char* resolvedSummary();   // one-line dump of what was resolved
}

namespace aim      { void tick(float dt); }
namespace antiban  { void install(); }
namespace menu     { void install(); }
namespace dump     { std::string collect(); }
namespace esp {
    void   install();
    UIView* rootView();
    UIWindow* window();
}
