#pragma once
// ---------------------------------------------------------------------------
// Metadata names that change between PUBG Mobile versions.
// Everything below is resolved by name at runtime through il2cpp, so when
// the game renames a class or a field only this file needs updating.
// ---------------------------------------------------------------------------

namespace offsets {

// Assemblies scanned for gameplay classes.
inline const char* kAssemblies[] = {
    "Assembly-CSharp.dll",
    "Assembly-CSharp-firstpass.dll",
};

// Root object that owns the match state / player list.
inline const char* kRootClasses[] = {
    "GameFacade", "GameProxy", "GameState", "GameWorld", "World", "BattleManager",
};
inline const char* kRootSingletonFields[] = {
    "Instance", "s_Instance", "m_Instance", "instance",
};

// Field of the root object that holds the container of players
// (either Player[] or List<Player>).
inline const char* kListFields[] = {
    "m_PlayerList", "PlayerList", "m_AllPlayers", "allPlayers", "players", "m_Players",
};

// Candidate player class names.
inline const char* kPlayerClasses[] = {
    "Player", "UAEPlayer", "GamePlayer", "PlayerCharacter", "BattlePlayer",
};

// Per-player fields. A value of true in the "dead" field means the player is
// dead (the check is done on a single byte / bool).
inline const char* kHealthFields[]    = { "m_Health", "Health", "hp", "HP", "m_Hp", "m_HP" };
inline const char* kTeamFields[]      = { "m_TeamID", "TeamID", "team", "m_Team", "m_iTeam" };
inline const char* kDeadFields[]      = { "m_IsDead", "IsDead", "isDead", "bDead", "m_bDead", "dead" };
inline const char* kTransformFields[] = { "m_Transform", "Transform", "transform", "m_CachedTransform" };

// Unity built-ins (stable across versions).
inline const char* kUnityCamera     = "UnityEngine.Camera";
inline const char* kUnityComponent  = "UnityEngine.Component";
inline const char* kUnityTransform  = "UnityEngine.Transform";

// Height of a standing character, used to rebuild the head / chest points
// from the feet (transform position).
inline constexpr float kHeadHeight  = 1.72f;
inline constexpr float kChestHeight = 1.20f;

// Hard cap on entities processed per frame (keeps the render loop cheap).
inline constexpr int kMaxEntities = 120;

} // namespace offsets
