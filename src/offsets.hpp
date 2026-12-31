#pragma once
// ---------------------------------------------------------------------------
// Metadata names for Standoff 2 iOS 1.2.0 (Unity IL2CPP).
// Everything below is resolved at runtime through the IL2CPP reflection API,
// so when Axlebolt renames a class or a field only this file needs updating.
// The "Copy class dump" button in the menu produces the exact class/field
// list of the running build if a name stops matching.
// ---------------------------------------------------------------------------

namespace offsets {

// Namespaces searched for gameplay classes (Standoff 2 1.2.0).
inline const char* kClassNamespaces[] = {
    "Axlebolt.Standoff.Gameplay.Player",
    "Axlebolt.Standoff.Gameplay.Features.PlayerAnimation",
    "Axlebolt.Standoff.Gameplay.Features",
    "Axlebolt.Standoff.Gameplay",
    "Axlebolt.Standoff.UI.HUD.MVP.GameStatistics",
    "Axlebolt.Standoff.UI.HUD",
    "Axlebolt.Standoff.Player",
    "Axlebolt.Standoff.Inventory",
    "Axlebolt.Standoff.Inventory.Gun",
    "Axlebolt.Standoff.Inventory.Weapon",
    "Axlebolt.Standoff.Controls",
    "Axlebolt.Standoff.Game.UI",
    "Axlebolt.Standoff.Game",
    "Axlebolt.Standoff.Common",
    "Axlebolt.Standoff",
    "Axlebolt.Utilities",
    "Axlebolt.Cam",
    "Axlebolt.Ballistics.Simulation",
    "",
    nullptr
};

// Gameplay classes (names from Standoff 2 1.2.0 runtime metadata).
inline const char* kPlayerClasses[]        = { "PlayerBindings", "PlayerController", nullptr };
inline const char* kPlayerClass             = "PlayerController";
inline const char* kBipedClass              = "BipedMap";
inline const char* kCharacterViewClass      = "PlayerAnimationData";
inline const char* kPlayerManagerClass      = "PlayerStatisticData";
inline const char* kRecoilClass             = "RecoilControl";
inline const char* kWeaponControllerClass   = "WeaponController";
inline const char* kCameraZoomerClass       = "CameraScopeZoomer";

// Per-player fields (first match wins; each list is nullptr-terminated).
inline const char* kHealthFields[]    = { "_hp", "_health", "health", "Health", "_currentHp", "hp", nullptr };
inline const char* kMaxHealthFields[] = { "_maxHp", "_maxHealth", "maxHealth", "MaxHealth", nullptr };
inline const char* kTeamFields[]      = { "_team", "team", "Team", "playerTeam", "_teamId", "TeamId", nullptr };
inline const char* kAliveFields[]     = { "_alive", "isAlive", "IsAlive", "_isAlive", "alive", nullptr };
inline const char* kDeadFields[]      = { "_dead", "isDead", "IsDead", "_isDead", "dead", nullptr };
inline const char* kLocalFields[]     = { "_isLocal", "isLocal", "_isLocalPlayer", "isLocalPlayer",
                                          "_localPlayer", "isLocal", nullptr };

// BipedMap head world position (Vector3 field or Transform fallback).
inline const char* kHeadFields[] = {
    "headPosition", "HeadPosition", "_headWorldPosition", "headWorldPosition",
    "_headPos", "_head", nullptr
};

// RecoilControl float fields zeroed by "No Recoil".
inline const char* kRecoilFields[] = {
    "_multiplier", "multiplier", "RecoilMultiplier",
    "_recoilMultiplier", "recoilMultiplier", nullptr
};

// Unity built-ins (stable across versions).
inline const char* kUnityCamera     = "Camera";
inline const char* kUnityObject     = "Object";
inline const char* kUnityComponent  = "Component";
inline const char* kUnityTransform  = "Transform";
inline const char* kUnityGameObject = "GameObject";

// Fallback body heights (metres) when no BipedMap head position is available.
inline constexpr float kHeadHeight  = 1.68f;
inline constexpr float kChestHeight = 1.15f;

inline constexpr int   kMaxEntities       = 64;
inline constexpr float kMaxCollectDist    = 420.0f; // metres, hard cap for entity collection
inline constexpr float kCollectInterval   = 0.08f;  // seconds
inline constexpr float kRecoilInterval    = 0.50f;  // seconds

} // namespace offsets
