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
    // ---- RAGE / AIM ------------------------------------------------------
    bool  rage          = false;   // blatant mode: instant, big FOV, no humanize
    bool  aimbot        = false;   // smooth aim assist
    bool  silentAim     = false;   // instant snap (no smoothing) at the shot
    bool  vectorAim     = false;   // instant vector aim
    bool  aimAssist     = false;   // legit aim assist
    bool  aimHead       = false;   // head instead of chest (legacy)
    bool  aimOnFire     = false;   // only while a finger is on the screen
    bool  humanize      = false;   // reaction delay, micro jitter, easing
    bool  teamCheck     = false;   // ignore teammates when the game exposes teams
    bool  automaticFire = false;
    bool  quickScope    = false;
    bool  aimThroughWalls = false;
    bool  autoWall      = false;
    bool  visibleCheck  = false;
    bool  resolver      = false;
    bool  prediction    = false;
    bool  extrapolation = false;
    bool  multipoint    = false;
    bool  removeRecoil  = false;
    bool  removeSpread  = false;
    bool  knifebot      = false;
    float aimFov        = 140.0f;  // aim radius around the crosshair, points
    float rageFov       = 420.0f;  // aim radius in Rage Mode, points
    float aimSmooth     = 7.0f;    // higher = faster pull
    float aimStrength   = 1.0f;    // 0..1 pull strength
    float missChance    = 0.0f;    // 0..1 deliberate miss chance (humanize)
    float minHitChance  = 0.0f;    // 0..100
    float minDamage     = 0.0f;
    float pointScale    = 0.5f;    // multipoint scale
    float extrapolationTime = 0.06f;
    float deadzone      = 0.0f;
    float reactionDelay = 0.0f;
    float maxDistance   = 420.0f;
    float triggerDelay  = 0.0f;
    float shotInterval  = 0.0f;
    float backtrackMs   = 0.0f;
    int   hitbox        = 0;       // 0 head, 1 neck, 2 chest, 3 pelvis
    int   targetPriority = 0;      // 0 crosshair, 1 distance, 2 health
    int   hitboxPriority = 0;      // 0 head, 1 chest, 2 nearest
    int   smoothingMode = 0;       // 0 exponential, 1 linear
    float weaponProfile = 0.0f;    // 0 global, 1..28 weapon profiles
    int   weaponCategory = 0;
    bool  targetLock    = false;
    bool  targetMarker  = false;
    bool  rcs           = false;
    bool  standaloneRcs = false;
    bool  triggerbot    = false;
    bool  scopedOnly    = false;
    bool  smokeFlashCheck = false;
    bool  onGroundOnly  = false;
    bool  backtrack     = false;
    bool  hpPlus        = false;

    // ---- ANTI-AIM --------------------------------------------------------
    bool  aaPitch       = false;
    bool  aaYaw         = false;
    bool  aaStaticYaw   = false;
    bool  aaFreestanding = false;
    bool  aaDefensive   = false;
    bool  aaSpin        = false;
    bool  aaJitter      = false;
    bool  aaYawModifier = false;
    bool  aaFakeLag     = false;
    bool  aaHideShot    = false;
    float aaPitchValue  = 0.0f;
    float aaYawValue    = 0.0f;
    float aaYawBase     = 0.0f;
    float aaYawOffset   = 0.0f;
    float aaDefensiveWindow = 0.2f;
    float aaDesyncYaw   = 0.0f;
    float aaDesyncDistance = 0.0f;
    float aaSpinSpeed   = 10.0f;

    // ---- PLAYER VISUALS / ESP --------------------------------------------
    bool  esp           = false;
    bool  espBox        = false;   // full 2D box
    bool  espCorners    = false;   // corner brackets
    bool  espSkeleton   = false;   // bones
    bool  espHealth     = false;
    bool  espArmor      = false;
    bool  espName       = false;
    bool  espWeapon     = false;
    bool  espDistance   = false;
    bool  espHeadDot    = false;
    bool  espSnapline   = false;
    bool  espOffscreen  = false;
    bool  espSound      = false;
    bool  espRadar      = false;
    bool  showFov       = false;
    float espDistanceLimit = 250.0f;

    // ---- CHAMS -----------------------------------------------------------
    bool  chamsEnemy    = false;
    bool  chamsLocal    = false;
    bool  chamsHands    = false;
    bool  chamsGloves   = false;
    bool  chamsWeapon   = false;
    bool  chamsVisible  = false;
    bool  chamsInvisible = false;
    bool  chamsOverlay  = false;
    bool  chamsHistory  = false;
    float chamsIntensity = 0.85f;
    int   chamsStyle    = 0;       // 0 flat, 1 material, 2 glow, 3 aurora, 4 crystal
    float chamsR        = 1.0f;
    float chamsG        = 0.25f;
    float chamsB        = 0.35f;

    // ---- WORLD VISUALS ---------------------------------------------------
    bool  nightMode     = false;
    float worldBrightness = 1.0f;  // 0.4 .. 1.6
    bool  skyColor      = false;
    float skyR          = 0.04f;
    float skyG          = 0.06f;
    float skyB          = 0.12f;
    bool  fogChanger    = false;
    float fogDensity    = 0.01f;
    bool  colorGrading  = false;
    bool  bloom         = false;
    bool  vignette      = false;
    int   weather       = 0;       // 0 off, 1 snow, 2 rain, 3 embers
    bool  bulletTracers = false;
    int   deathEffect   = 0;       // 0 off, 1 particles, 2 ring, 3 soul
    bool  grenadePrediction = false;
    bool  grenadeWarning = false;
    bool  grenadeDamage = false;
    int   worldPreset   = 0;

    // ---- CAMERA ----------------------------------------------------------
    bool  thirdperson   = false;
    float thirdpersonDistance = 2.5f;
    bool  aspectOverride = false;
    float aspectRatio   = 1.6f;
    float cameraFov     = 0.0f;    // 0 = game default
    float viewmodelFov  = 0.0f;
    float viewmodelX    = 0.0f;
    float viewmodelY    = 0.0f;
    float viewmodelZ    = 0.0f;
    bool  customScope   = false;
    bool  overrideZoom  = false;
    bool  removeSmoke   = false;
    bool  removeFlash   = false;
    bool  removeScopeOverlay = false;
    bool  removeRecoilOverlay = false;

    // ---- MISC ------------------------------------------------------------
    bool  noRecoil      = false;
    bool  strafeAssist  = false;
    bool  autoAccept    = false;
    bool  dodgeMatch    = false;
    bool  bombInfo      = false;
    int   hitSound      = 0;
    bool  hitLogs       = false;
    bool  missLogs      = false;
    bool  enemyChat     = false;
    bool  trashtalk     = false;
    bool  playerList    = false;
    bool  ignoreEspAim  = false;
    int   priority      = 0;
    bool  hideFromCapture = false;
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
    float  armor      = 0.0f;
    char   name[32]   = {};
    int    team       = 0;
    bool   alive      = true;
    bool   onScreen   = false;
    Vec3   velocity;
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

namespace aim {
    void tick(float dt);
    void* targetEntity();
}
namespace antiban  { void install(); void setEnabled(bool on); void tick(); const char* status(); const char* debugLine(); }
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
    void   ensureOverlay();
    UIView* rootView();
    UIWindow* window();
    UIWindow* gameWindow();
}
