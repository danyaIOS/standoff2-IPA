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
inline const char* kHealthFields[]    = {
    "_health", "health", "_hp", "hp", "Health", "HP", "_currentHp", "currentHealth", nullptr
};
inline const char* kMaxHealthFields[] = {
    "_maxHealth", "maxHealth", "_maxHp", "maxHp", "MaxHealth", "MaxHp", nullptr
};
inline const char* kArmorFields[] = {
    "_armor", "armor", "_armour", "armour", "Armor", "Armour", "_armorValue", "armorValue", nullptr
};
inline const char* kNameFields[] = {
    "_nickname", "nickname", "nickName", "_nickName", "_playerName", "playerName",
    "_displayName", "displayName", "name", "_name", nullptr
};
inline const char* kTeamFields[]      = {
    "playerTeam", "teamId", "teamID", "_teamId", "_team", "team", "Team", nullptr
};
inline const char* kAliveFields[]     = {
    "_alive", "isAlive", "IsAlive", "_isAlive", "alive", nullptr
};
inline const char* kDeadFields[]      = {
    "isDead", "_isDead", "IsDead", "dead", "_dead", nullptr
};
inline const char* kLocalFields[]     = {
    "_isLocal", "isLocal", "_isLocalPlayer", "isLocalPlayer",
    "_localPlayer", "isLocal", "isMyPlayer", nullptr
};
inline const char* kActorFields[]     = {
    "actorId", "_actorId", "actorID", "_actorID", nullptr
};

// Getter methods (lansense / runtime metadata names), called through
// il2cpp_runtime_invoke and accepted only when their return value is a
// primitive (int / float / bool).
inline const char* kHealthGetters[]    = {
    "get_Health", "get_health", "get_Hp", "get_HP", "get_hp", "get_CurrentHealth", nullptr
};
inline const char* kMaxHealthGetters[] = {
    "get_MaxHealth", "get_MaxHp", "get_MaxHP", "get_maxHealth", "get_maxHp", nullptr
};
inline const char* kArmorGetters[] = {
    "get_Armor", "get_armor", "get_Armour", "get_armour", "get_ArmorValue", nullptr
};
inline const char* kNameGetters[] = {
    "get_Nickname", "get_nickname", "get_PlayerName", "get_playerName",
    "get_DisplayName", "get_Name", "get_name", nullptr
};
inline const char* kTeamGetters[]      = {
    "get_Team", "get_team", "get_TeamId", "get_teamId", "get_TeamID", nullptr
};
inline const char* kDeadGetters[]      = {
    "get_IsDead", "get_isDead", "get_Dead", "get_dead", nullptr
};
inline const char* kAliveGetters[]     = {
    "get_IsAlive", "get_isAlive", "get_Alive", "get_alive", nullptr
};
inline const char* kLocalGetters[]     = {
    "get_IsLocalPlayer", "get_isLocalPlayer", "get_IsLocal", "get_isLocal",
    "get_IsMyPlayer", "get_isMyPlayer", nullptr
};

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
inline const char* kUnityResources  = "Resources";

// Body proportions (metres) used when a bone is missing.
inline constexpr float kHeadHeight  = 1.68f; // head aim point above the feet
inline constexpr float kBodyHeight  = 1.78f; // total height (head bone to feet)
inline constexpr float kChestHeight = 1.15f; // chest above the feet

inline constexpr int   kMaxEntities       = 64;
inline constexpr float kMaxCollectDist    = 420.0f; // metres, hard cap for entity collection
inline constexpr float kCollectInterval   = 0.08f;  // seconds
inline constexpr float kRecoilInterval    = 0.50f;  // seconds

} // namespace offsets
