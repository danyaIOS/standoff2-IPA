#import "cheat.hpp"
#import "memory.hpp"
#import "il2cpp.hpp"
#import "offsets.hpp"
#import <UIKit/UIKit.h>
#include <stdio.h>
#include <string.h>
#include <ctype.h>
#include <string>
#include <vector>

CheatConfig gCfg;
std::atomic<bool> gFiring{false};
std::vector<Entity> gEntities;

namespace {

using namespace il2;

double nowSec() { return CFAbsoluteTimeGetCurrent(); }

struct Runtime {
    bool resolved = false;
    double lastResolveTry = 0.0;
    double lastCollect = 0.0;
    double lastRecoil = 0.0;
    std::vector<void*> images;

    // classes
    void* kPlayer = nullptr;
    void* kBiped = nullptr;
    void* kCharView = nullptr;
    void* kPlayerManager = nullptr;
    void* kRecoil = nullptr;
    void* kWeaponController = nullptr;
    void* kCameraZoomer = nullptr;
    void* kCamera = nullptr;
    void* kObject = nullptr;
    void* kComponent = nullptr;
    void* kTransform = nullptr;

    // System.Type objects for managed calls
    void* typePlayer = nullptr;
    void* typeBiped = nullptr;
    void* typeRecoil = nullptr;

    // MethodInfo* (all calls go through il2cpp_runtime_invoke)
    void* miCamMain = nullptr;
    void* miW2S = nullptr;
    void* miPixW = nullptr;
    void* miPixH = nullptr;
    void* miGetComponent = nullptr;
    void* miGetTransform = nullptr;
    void* miGetPos = nullptr;
    void* miGetRot = nullptr;
    void* miSetRot = nullptr;
    void* miFindObjects = nullptr;
    void* miFindByType = nullptr;

    // FieldInfo caches
    void* fHealth[8] = {};    int nHealth = 0;
    void* fMaxHealth[4] = {}; int nMaxHealth = 0;
    void* fHead[8] = {};      int nHead = 0;
    void* fRecoil[8] = {};    int nRecoil = 0;
    void* fTeam = nullptr;
    void* fAlive = nullptr;
    void* fDead = nullptr;
    void* fLocal = nullptr;
    void* fBones[BoneId::kBoneCount] = {};
    int   nBones = 0;

    // camera / view
    void* cam = nullptr;
    void* camTransform = nullptr;
    Vec3 camPos;
    float viewW = 0.0f, viewH = 0.0f;
    float scale = 1.0f;

    // local player / team
    int localTeamValue = 0;
    bool localTeamKnown = false;

    std::string summary;
};

Runtime R;

std::vector<void*>& images() {
    if (R.images.empty() && api.domain_get && api.domain_get_assemblies) {
        void* domain = api.domain_get();
        if (domain) {
            size_t count = 0;
            void** asms = api.domain_get_assemblies(domain, &count);
            if (asms) {
                std::vector<void*> found;
                for (size_t i = 0; i < count; i++) {
                    void* img = api.assembly_get_image(asms[i]);
                    if (img) found.push_back(img);
                }
                if (!found.empty()) R.images = found;
            }
        }
    }
    return R.images;
}

void* findGameClass(const char* name) {
    if (!name) return nullptr;
    for (void* img : images()) {
        for (int i = 0; offsets::kClassNamespaces[i]; i++) {
            void* k = api.class_from_name(img, offsets::kClassNamespaces[i], name);
            if (k) return k;
        }
    }
    return nullptr;
}

void* findUnityClass(const char* name) {
    if (!name) return nullptr;
    for (void* img : images()) {
        void* k = api.class_from_name(img, "UnityEngine", name);
        if (k) return k;
    }
    return nullptr;
}

void* findMethod(void* klass, const char* name, int argc) {
    if (!klass || !api.class_get_method_from_name) return nullptr;
    return api.class_get_method_from_name(klass, name, argc);
}

void* findFieldSingle(void* klass, const char* name) {
    if (!klass || !name) return nullptr;
    for (void* k = klass; k; k = api.class_get_parent ? api.class_get_parent(k) : nullptr) {
        void* f = api.class_get_field_from_name(k, name);
        if (f) return f;
        if (!api.class_get_parent) break;
    }
    return nullptr;
}

void* findField(void* klass, const char* const* names) {
    if (!klass || !names) return nullptr;
    for (int i = 0; names[i]; i++) {
        void* f = findFieldSingle(klass, names[i]);
        if (f) return f;
    }
    return nullptr;
}

void* typeObjectFor(void* klass) {
    if (!klass || !api.class_get_type || !api.type_get_object) return nullptr;
    void* t = api.class_get_type(klass);
    if (!t) return nullptr;
    return api.type_get_object(t);
}

// ---- managed calls through il2cpp_runtime_invoke --------------------------

void* invokeM(void* mi, void* obj, void** params) {
    if (!mi || !api.runtime_invoke) return nullptr;
    void* exc = nullptr;
    void* res = api.runtime_invoke(mi, obj, params, &exc);
    if (exc) return nullptr;
    return res;
}

bool unboxVec3(void* boxed, Vec3& out) {
    if (!boxed || !api.object_unbox) return false;
    void* p = api.object_unbox(boxed);
    if (!p) return false;
    memcpy(&out, p, sizeof(Vec3));
    return true;
}

bool invokeVec3(void* mi, void* obj, void** params, Vec3& out) {
    return unboxVec3(invokeM(mi, obj, params), out);
}

bool unboxQuat(void* boxed, Quat& out) {
    if (!boxed || !api.object_unbox) return false;
    void* p = api.object_unbox(boxed);
    if (!p) return false;
    memcpy(&out, p, sizeof(Quat));
    return true;
}

bool unboxInt(void* boxed, int& out) {
    if (!boxed || !api.object_unbox) return false;
    void* p = api.object_unbox(boxed);
    if (!p) return false;
    int32_t v = 0;
    memcpy(&v, p, sizeof(int32_t));
    out = (int)v;
    return true;
}

void* findObjectsOfType(void* typeObj, void* miFind, void* miByType) {
    if (!typeObj) return nullptr;
    void* typeArg = typeObj;
    if (miFind) {
        void* params[1] = { &typeArg };
        return invokeM(miFind, nullptr, params);
    }
    if (miByType) {
        int mode = 0;
        void* params[2] = { &typeArg, &mode };
        return invokeM(miByType, nullptr, params);
    }
    return nullptr;
}

// ---- typed field access (il2cpp_field_get_value when exported) ------------

bool fieldFloat(void* obj, void* field, float& out) {
    if (!obj || !field) return false;
    if (api.field_get_value) {
        float v = 0.0f;
        api.field_get_value(obj, field, &v);
        out = v;
        return true;
    }
    if (!api.field_get_offset) return false;
    size_t off = api.field_get_offset(field);
    return mem::read((uintptr_t)obj + off, out);
}

bool fieldInt(void* obj, void* field, int& out) {
    if (!obj || !field) return false;
    if (api.field_get_value) {
        int32_t v = 0;
        api.field_get_value(obj, field, &v);
        out = (int)v;
        return true;
    }
    if (!api.field_get_offset) return false;
    size_t off = api.field_get_offset(field);
    int32_t v = 0;
    if (!mem::read((uintptr_t)obj + off, v)) return false;
    out = (int)v;
    return true;
}

bool fieldBool(void* obj, void* field, bool& out) {
    if (!obj || !field) return false;
    if (api.field_get_value) {
        uint8_t v = 0;
        api.field_get_value(obj, field, &v);
        out = v != 0;
        return true;
    }
    if (!api.field_get_offset) return false;
    size_t off = api.field_get_offset(field);
    uint8_t v = 0;
    if (!mem::read((uintptr_t)obj + off, v)) return false;
    out = v != 0;
    return true;
}

bool fieldVec3(void* obj, void* field, Vec3& out) {
    if (!obj || !field) return false;
    if (api.field_get_value) {
        Vec3 v;
        api.field_get_value(obj, field, &v);
        out = v;
        return true;
    }
    if (!api.field_get_offset) return false;
    size_t off = api.field_get_offset(field);
    return mem::read((uintptr_t)obj + off, out);
}

const char* className(void* klass) {
    if (!klass || !api.class_get_name) return "-";
    const char* n = api.class_get_name(klass);
    return n ? n : "?";
}

// ---- bone field discovery (Transform fields on BipedMap / PlayerController) --

std::string normName(const char* s) {
    std::string out;
    if (!s) return out;
    for (const char* p = s; *p; p++) {
        const char c = (char)tolower((unsigned char)*p);
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) out.push_back(c);
    }
    return out;
}

bool has(const std::string& s, const char* sub) {
    return s.find(sub) != std::string::npos;
}

int boneIdForName(const char* raw) {
    const std::string n = normName(raw);
    if (n.empty()) return -1;
    if (has(n, "head")) return BoneId::kBoneHead;
    if (has(n, "neck")) return BoneId::kBoneNeck;

    bool left = has(n, "left") || has(n, "larm") || has(n, "lhand") ||
                has(n, "lshoulder") || has(n, "lupperarm") || has(n, "lforearm") ||
                has(n, "lelbow") || has(n, "lupleg") || has(n, "lthigh") ||
                has(n, "lleg") || has(n, "lcalf") || has(n, "lfoot") || has(n, "lknee") ||
                has(n, "shoulder") || has(n, "arm") || has(n, "hand") ||
                has(n, "leg") || has(n, "foot") || has(n, "thigh") || has(n, "calf") ||
                has(n, "knee") || has(n, "elbow") ? true : false;
    bool right = has(n, "right") || has(n, "rarm") || has(n, "rhand") ||
                 has(n, "rshoulder") || has(n, "rupperarm") || has(n, "rforearm") ||
                 has(n, "relbow") || has(n, "rupleg") || has(n, "rthigh") ||
                 has(n, "rleg") || has(n, "rcalf") || has(n, "rfoot") || has(n, "rknee");
    bool isLeft = false, isRight = false;
    if (has(n, "left") || has(n, "larm") || has(n, "lhand") || has(n, "lshoulder") ||
        has(n, "lupperarm") || has(n, "lforearm") || has(n, "lelbow") ||
        has(n, "lupleg") || has(n, "lthigh") || has(n, "lleg") || has(n, "lcalf") ||
        has(n, "lfoot") || has(n, "lknee")) isLeft = true;
    if (has(n, "right") || has(n, "rarm") || has(n, "rhand") || has(n, "rshoulder") ||
        has(n, "rupperarm") || has(n, "rforearm") || has(n, "relbow") ||
        has(n, "rupleg") || has(n, "rthigh") || has(n, "rleg") || has(n, "rcalf") ||
        has(n, "rfoot") || has(n, "rknee")) isRight = true;
    if (!isLeft && has(n, "l") && n[0] == 'l') isLeft = true;
    if (!isRight && n[0] == 'r' && (has(n, "arm") || has(n, "hand") || has(n, "leg") ||
                                    has(n, "foot") || has(n, "thigh") || has(n, "calf") ||
                                    has(n, "knee") || has(n, "shoulder") || has(n, "elbow")))
        isRight = true;
    (void)left; (void)right;

    if (has(n, "spine") || has(n, "chest")) {
        if (has(n, "chest")) return BoneId::kBoneChest;
        if (has(n, "spine4") || has(n, "spine3") || has(n, "spine2") || has(n, "upper")) {
            return BoneId::kBoneChest;
        }
        return BoneId::kBoneSpine;
    }
    if (has(n, "pelvis") || has(n, "hips") || n == "hip" || has(n, "root")) {
        if (has(n, "foot") || has(n, "leg") || has(n, "thigh")) { /* fallthrough legs */ }
        else return BoneId::kBonePelvis;
    }
    if (has(n, "hand")) {
        if (isLeft) return BoneId::kBoneLHand;
        if (isRight) return BoneId::kBoneRHand;
    }
    if (has(n, "forearm") || has(n, "lowerarm") || has(n, "elbow")) {
        if (isLeft) return BoneId::kBoneLElbow;
        if (isRight) return BoneId::kBoneRElbow;
    }
    if (has(n, "shoulder") || has(n, "upperarm") || has(n, "arm")) {
        if (isLeft) return BoneId::kBoneLShoulder;
        if (isRight) return BoneId::kBoneRShoulder;
    }
    if (has(n, "foot")) {
        if (isLeft) return BoneId::kBoneLFoot;
        if (isRight) return BoneId::kBoneRFoot;
    }
    if (has(n, "calf") || has(n, "lowerleg") || has(n, "knee")) {
        if (isLeft) return BoneId::kBoneLKnee;
        if (isRight) return BoneId::kBoneRKnee;
    }
    if (has(n, "thigh") || has(n, "upperleg") || has(n, "upleg")) {
        if (isLeft) return BoneId::kBoneLHip;
        if (isRight) return BoneId::kBoneRHip;
    }
    return -1;
}

void scanBoneFields(void* klass) {
    if (!klass || !api.class_get_fields || !api.field_get_name ||
        !api.field_get_type || !api.type_get_name) return;
    void* iter = nullptr;
    void* f = nullptr;
    int guard = 0;
    while ((f = api.class_get_fields(klass, &iter)) != nullptr && guard++ < 1000) {
        void* t = api.field_get_type(f);
        if (!t) continue;
        char* tn = api.type_get_name(t);
        if (!tn) continue;
        const bool isTransform = strstr(tn, "Transform") != nullptr;
        if (api.free_mem) api.free_mem(tn);
        if (!isTransform) continue;
        const char* fn = api.field_get_name(f);
        const int id = boneIdForName(fn);
        if (id < 0 || id >= BoneId::kBoneCount) continue;
        if (R.fBones[id]) continue;
        R.fBones[id] = f;
        R.nBones++;
    }
}

void resolveLocked() {
    if (R.resolved) return;
    const double now = nowSec();
    if (now - R.lastResolveTry < 1.0) return;
    R.lastResolveTry = now;

    il2::beginLoad();
    if (!il2::ready()) return;
    if (images().empty()) return;

    R.kCamera    = findUnityClass(offsets::kUnityCamera);
    R.kObject    = findUnityClass(offsets::kUnityObject);
    R.kComponent = findUnityClass(offsets::kUnityComponent);
    R.kTransform = findUnityClass(offsets::kUnityTransform);
    if (!R.kCamera || !R.kObject || !R.kComponent || !R.kTransform) return;

    R.kPlayer = nullptr;
    for (int i = 0; offsets::kPlayerClasses[i] && !R.kPlayer; i++) {
        R.kPlayer = findGameClass(offsets::kPlayerClasses[i]);
    }
    if (!R.kPlayer) return;

    R.kBiped            = findGameClass(offsets::kBipedClass);
    R.kCharView         = findGameClass(offsets::kCharacterViewClass);
    R.kPlayerManager    = findGameClass(offsets::kPlayerManagerClass);
    R.kRecoil           = findGameClass(offsets::kRecoilClass);
    R.kWeaponController = findGameClass(offsets::kWeaponControllerClass);
    R.kCameraZoomer     = findGameClass(offsets::kCameraZoomerClass);

    R.miCamMain      = findMethod(R.kCamera, "get_main", 0);
    R.miW2S          = findMethod(R.kCamera, "WorldToScreenPoint", 1);
    R.miPixW         = findMethod(R.kCamera, "get_pixelWidth", 0);
    R.miPixH         = findMethod(R.kCamera, "get_pixelHeight", 0);
    R.miGetComponent = findMethod(R.kComponent, "GetComponent", 1);
    R.miGetTransform = findMethod(R.kComponent, "get_transform", 0);
    R.miGetPos       = findMethod(R.kTransform, "get_position", 0);
    R.miGetRot       = findMethod(R.kTransform, "get_rotation", 0);
    R.miSetRot       = findMethod(R.kTransform, "set_rotation", 1);
    R.miFindObjects  = findMethod(R.kObject, "FindObjectsOfType", 1);
    R.miFindByType   = findMethod(R.kObject, "FindObjectsByType", 2);

    if (!R.miCamMain || !R.miW2S || !R.miPixW || !R.miPixH ||
        !R.miGetComponent || !R.miGetTransform || !R.miGetPos ||
        !R.miGetRot || !R.miSetRot || (!R.miFindObjects && !R.miFindByType))
        return;
    if (!api.runtime_invoke || !api.object_unbox) return;

    R.typePlayer = typeObjectFor(R.kPlayer);
    if (!R.typePlayer) return;
    R.typeBiped = R.kBiped ? typeObjectFor(R.kBiped) : nullptr;
    R.typeRecoil = R.kRecoil ? typeObjectFor(R.kRecoil) : nullptr;

    // ---- player fields ----------------------------------------------------
    R.fTeam = findField(R.kPlayer, offsets::kTeamFields);
    R.fAlive = findField(R.kPlayer, offsets::kAliveFields);
    R.fDead = findField(R.kPlayer, offsets::kDeadFields);
    R.fLocal = findField(R.kPlayer, offsets::kLocalFields);

    R.nHealth = 0;
    for (int i = 0; offsets::kHealthFields[i] && R.nHealth < 8; i++) {
        void* f = findFieldSingle(R.kPlayer, offsets::kHealthFields[i]);
        if (f) R.fHealth[R.nHealth++] = f;
    }
    R.nMaxHealth = 0;
    for (int i = 0; offsets::kMaxHealthFields[i] && R.nMaxHealth < 4; i++) {
        void* f = findFieldSingle(R.kPlayer, offsets::kMaxHealthFields[i]);
        if (f) R.fMaxHealth[R.nMaxHealth++] = f;
    }

    R.nHead = 0;
    if (R.kBiped) {
        for (int i = 0; offsets::kHeadFields[i] && R.nHead < 8; i++) {
            void* f = findFieldSingle(R.kBiped, offsets::kHeadFields[i]);
            if (f) R.fHead[R.nHead++] = f;
        }
    }

    R.nRecoil = 0;
    if (R.kRecoil) {
        for (int i = 0; offsets::kRecoilFields[i] && R.nRecoil < 8; i++) {
            void* f = findFieldSingle(R.kRecoil, offsets::kRecoilFields[i]);
            if (f) R.fRecoil[R.nRecoil++] = f;
        }
    }

    R.nBones = 0;
    for (int i = 0; i < BoneId::kBoneCount; i++) R.fBones[i] = nullptr;
    if (R.kBiped) scanBoneFields(R.kBiped);

    R.resolved = true;

    char buf[384];
    snprintf(buf, sizeof(buf),
             "player=%s biped=%s recoil=%s hp=%d head=%d bones=%d team=%d local=%d find=%s",
             className(R.kPlayer), className(R.kBiped), className(R.kRecoil),
             R.nHealth, R.nHead, R.nBones, R.fTeam ? 1 : 0, R.fLocal ? 1 : 0,
             R.miFindObjects ? "FindObjectsOfType" : "FindObjectsByType");
    R.summary = buf;
}

bool w2s(const Vec3& w, Vec2& out) {
    if (!R.cam || !R.miW2S || R.viewW <= 0.0f || R.viewH <= 0.0f) return false;
    Vec3 wc = w;
    void* params[1] = { &wc };
    Vec3 sp;
    if (!invokeVec3(R.miW2S, R.cam, params, sp)) return false;
    if (sp.z <= 0.01f) return false;
    const float s = R.scale > 0.0f ? R.scale : 1.0f;
    out.x = sp.x / s;
    out.y = (R.viewH - sp.y) / s;
    return true;
}

uint64_t arrayCount(void* arr) {
    if (!arr) return 0;
    if (api.array_length) return (uint64_t)api.array_length(arr);
    return mem::readOr<uint64_t>((uintptr_t)arr + 24, 0);
}

void applyNoRecoilLocked() {
    if (!R.kRecoil || !R.typeRecoil || R.nRecoil <= 0) return;
    if (!api.field_set_value) return;

    void* arr = findObjectsOfType(R.typeRecoil, R.miFindObjects, R.miFindByType);
    uint64_t count = arrayCount(arr);
    if (count == 0 || count > 64) return;

    const uintptr_t data = (uintptr_t)arr + 32;
    for (uint64_t i = 0; i < count; i++) {
        void* rc = mem::readOr<void*>(data + (uintptr_t)i * 8, nullptr);
        if (!rc) continue;
        for (int k = 0; k < R.nRecoil; k++) {
            float zero = 0.0f;
            api.field_set_value(rc, R.fRecoil[k], &zero);
        }
    }
}

} // namespace

namespace game {

void resolve() {
    resolveLocked();
}

bool ready() {
    return R.resolved;
}

float screenScale() {
    R.scale = (float)[UIScreen mainScreen].scale;
    return R.scale;
}

const Vec3& cameraPosition() {
    return R.camPos;
}

bool teamKnown() {
    return R.localTeamKnown;
}

int localTeam() {
    return R.localTeamValue;
}

void currentRotation(Quat& out) {
    if (!R.camTransform || !R.miGetRot) return;
    Quat q;
    if (unboxQuat(invokeM(R.miGetRot, R.camTransform, nullptr), q)) out = q;
}

void setRotation(const Quat& q) {
    if (!R.camTransform || !R.miSetRot) return;
    Quat qc = q;
    void* params[1] = { &qc };
    invokeM(R.miSetRot, R.camTransform, params);
}

Quat rotationTo(const Vec3& from, const Vec3& to) {
    Vec3 dir = to - from;
    float len = dir.length();
    if (len < 1e-4f) return Quat{0, 0, 0, 1};
    dir = dir * (1.0f / len);

    // Unity Vector3.Cross(up, forward) with up = (0,1,0)
    Vec3 right(-dir.z, 0.0f, dir.x);
    float rl = right.length();
    if (rl < 1e-4f) { right = Vec3(1, 0, 0); rl = 1.0f; }
    right = right * (1.0f / rl);

    Vec3 up(
        right.y * dir.z - right.z * dir.y,
        right.z * dir.x - right.x * dir.z,
        right.x * dir.y - right.y * dir.x);

    float m00 = right.x, m01 = up.x, m02 = dir.x;
    float m10 = right.y, m11 = up.y, m12 = dir.y;
    float m20 = right.z, m21 = up.z, m22 = dir.z;

    Quat q;
    float tr = m00 + m11 + m22;
    if (tr > 0.0f) {
        float s = sqrtf(tr + 1.0f) * 2.0f;
        q.w = 0.25f * s;
        q.x = (m21 - m12) / s;
        q.y = (m02 - m20) / s;
        q.z = (m10 - m01) / s;
    } else if (m00 > m11 && m00 > m22) {
        float s = sqrtf(1.0f + m00 - m11 - m22) * 2.0f;
        q.w = (m21 - m12) / s;
        q.x = 0.25f * s;
        q.y = (m01 + m10) / s;
        q.z = (m02 + m20) / s;
    } else if (m11 > m22) {
        float s = sqrtf(1.0f + m11 - m00 - m22) * 2.0f;
        q.w = (m02 - m20) / s;
        q.x = (m01 + m10) / s;
        q.y = 0.25f * s;
        q.z = (m12 + m21) / s;
    } else {
        float s = sqrtf(1.0f + m22 - m00 - m11) * 2.0f;
        q.w = (m10 - m01) / s;
        q.x = (m02 + m20) / s;
        q.y = (m12 + m21) / s;
        q.z = 0.25f * s;
    }
    float n = sqrtf(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (n > 1e-5f) { q.x /= n; q.y /= n; q.z /= n; q.w /= n; }
    return q;
}

void tick() {
    gEntities.clear();
    // With everything switched off the game is not touched at all: no managed
    // calls, no allocations, nothing for the anti-cheat to notice.
    if (!gCfg.esp && !gCfg.aimbot && !gCfg.silentAim && !gCfg.rage && !gCfg.noRecoil) return;
    screenScale();

    if (!R.resolved) {
        resolveLocked();
        return;
    }

    const double now = nowSec();
    if (now - R.lastCollect < offsets::kCollectInterval) {
        if (gCfg.noRecoil && now - R.lastRecoil > offsets::kRecoilInterval) {
            R.lastRecoil = now;
            applyNoRecoilLocked();
        }
        return;
    }
    R.lastCollect = now;

    // --- camera -----------------------------------------------------------
    void* cam = invokeM(R.miCamMain, nullptr, nullptr);
    if (!cam) return;
    R.cam = cam;

    int pw = 0, ph = 0;
    if (!unboxInt(invokeM(R.miPixW, cam, nullptr), pw)) return;
    if (!unboxInt(invokeM(R.miPixH, cam, nullptr), ph)) return;
    if (pw <= 0 || ph <= 0) return;
    R.viewW = (float)pw;
    R.viewH = (float)ph;

    void* camT = invokeM(R.miGetTransform, cam, nullptr);
    if (!camT) return;
    R.camTransform = camT;
    Vec3 camPos;
    if (!invokeVec3(R.miGetPos, camT, nullptr, camPos)) return;
    R.camPos = camPos;

    // --- players (Object.FindObjectsOfType(PlayerController)) -------------
    void* arr = findObjectsOfType(R.typePlayer, R.miFindObjects, R.miFindByType);
    const uint64_t count = arrayCount(arr);
    if (count == 0 || count > 128) return;

    const uintptr_t data = (uintptr_t)arr + 32;
    std::vector<Entity> list;
    list.reserve(16);

    void* localObj = nullptr;
    int localTeamVal = 0;
    bool localTeamKnown = false;

    for (uint64_t i = 0; i < count && list.size() < (size_t)offsets::kMaxEntities; i++) {
        void* pl = mem::readOr<void*>(data + (uintptr_t)i * 8, nullptr);
        if (!pl) continue;

        bool alive = true;
        if (R.fDead) {
            bool dead = false;
            if (fieldBool(pl, R.fDead, dead) && dead) alive = false;
        }
        if (R.fAlive) {
            bool a = true;
            if (fieldBool(pl, R.fAlive, a) && !a) alive = false;
        }
        float hp = 100.0f;
        for (int k = 0; k < R.nHealth; k++) {
            float v = 0.0f;
            if (fieldFloat(pl, R.fHealth[k], v)) { hp = v; break; }
        }
        if (hp <= 0.0f) alive = false;
        float maxHp = 100.0f;
        for (int k = 0; k < R.nMaxHealth; k++) {
            float v = 0.0f;
            if (fieldFloat(pl, R.fMaxHealth[k], v) && v > 0.0f) { maxHp = v; break; }
        }

        void* tr = invokeM(R.miGetTransform, pl, nullptr);
        if (!tr) continue;
        Vec3 feet;
        if (!invokeVec3(R.miGetPos, tr, nullptr, feet)) continue;
        if (feet.x == 0.0f && feet.y == 0.0f && feet.z == 0.0f) continue;

        const float d = (feet - R.camPos).length();
        if (d > offsets::kMaxCollectDist) continue;

        void* biped = nullptr;
        if (R.kBiped && R.typeBiped && R.miGetComponent && (R.nHead > 0 || R.nBones > 0)) {
            void* typeArg = R.typeBiped;
            void* params[1] = { &typeArg };
            biped = invokeM(R.miGetComponent, pl, params);
        }
        Vec3 head(feet.x, feet.y + offsets::kHeadHeight, feet.z);
        if (biped && R.nHead > 0) {
            for (int k = 0; k < R.nHead; k++) {
                Vec3 h;
                if (fieldVec3(biped, R.fHead[k], h) &&
                    (h.x != 0.0f || h.y != 0.0f || h.z != 0.0f)) {
                    head = h;
                    break;
                }
            }
        }

        Entity e;
        e.obj = pl;
        e.feet = feet;
        e.head = head;
        e.chest = Vec3(feet.x, feet.y + offsets::kChestHeight, feet.z);
        e.dist = d;
        e.hp = hp;
        e.maxHp = maxHp;
        e.alive = alive;
        if (R.fTeam) {
            int tv = 0;
            if (fieldInt(pl, R.fTeam, tv)) e.team = tv;
        }

        if (biped && gCfg.esp && gCfg.espSkeleton && R.nBones > 0 && api.field_get_value) {
            for (int b = 0; b < BoneId::kBoneCount; b++) {
                if (!R.fBones[b]) continue;
                void* trObj = nullptr;
                api.field_get_value(biped, R.fBones[b], &trObj);
                if (!trObj) continue;
                Vec3 bp;
                if (invokeVec3(R.miGetPos, trObj, nullptr, bp)) {
                    e.bones[b] = bp;
                    e.bonesMask[b] = true;
                }
            }
            if (e.bonesMask[BoneId::kBoneHead]) e.head = e.bones[BoneId::kBoneHead];
        }

        e.onScreen = w2s(e.head, e.headScreen) &&
                     w2s(e.chest, e.chestScreen) &&
                     w2s(e.feet, e.feetScreen);

        if (gCfg.esp && gCfg.espSkeleton) {
            for (int b = 0; b < BoneId::kBoneCount; b++) {
                if (!e.bonesMask[b]) continue;
                Vec2 bs;
                if (w2s(e.bones[b], bs)) {
                    e.bonesScreen[b] = bs;
                    e.bonesOnScreen[b] = true;
                }
            }
        }

        bool flagLocal = false;
        if (R.fLocal) fieldBool(pl, R.fLocal, flagLocal);
        if (flagLocal && !localObj) {
            localObj = pl;
            localTeamVal = e.team;
            localTeamKnown = R.fTeam != nullptr;
        }

        list.push_back(e);
    }

    if (list.empty()) return;

    // Fallback local player detection: the camera sits at the local player's
    // head, so their feet are ~1.7 m below it — nearest entity wins.
    if (!localObj) {
        size_t best = SIZE_MAX;
        float bestD = 6.0f;
        for (size_t i = 0; i < list.size(); i++) {
            if (list[i].dist < bestD) {
                bestD = list[i].dist;
                best = i;
            }
        }
        if (best != SIZE_MAX) {
            localObj = list[best].obj;
            localTeamVal = list[best].team;
            localTeamKnown = R.fTeam != nullptr;
        }
    }
    R.localTeamValue = localTeamVal;
    R.localTeamKnown = localTeamKnown;

    for (const Entity& e : list) {
        if (localObj && e.obj == localObj) continue;
        if (!e.alive) continue;
        gEntities.push_back(e);
    }

    if (gCfg.noRecoil && now - R.lastRecoil > offsets::kRecoilInterval) {
        R.lastRecoil = now;
        applyNoRecoilLocked();
    }
}

const char* resolverLabel() {
    const int st = il2::loadState().load();
    if (st == 3) return "no il2cpp";
    if (st != 2) return "loading";
    if (!R.resolved) return "waiting";
    return "ok";
}

const char* resolvedSummary() {
    if (R.summary.empty()) return "waiting for game classes";
    return R.summary.c_str();
}

} // namespace game
