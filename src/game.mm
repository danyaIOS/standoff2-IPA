#import "cheat.hpp"
#import "memory.hpp"
#import "il2cpp.hpp"
#import "offsets.hpp"
#import "signatures.hpp"
#import <UIKit/UIKit.h>
#include <stdio.h>
#include <string.h>
#include <vector>

CheatConfig gCfg;
std::atomic<bool> gFiring{false};
std::vector<Entity> gEntities;

namespace {

using namespace il2;

struct Runtime {
    bool resolved = false;
    std::vector<void*> images;

    void* transformClass = nullptr;
    void* cameraClass    = nullptr;
    void* componentClass = nullptr;

    void* fnGetMain      = nullptr; // Camera* Camera::get_main()
    void* fnW2S          = nullptr; // Vector3 Camera::WorldToScreenPoint(Camera*, Vector3)
    void* fnPixW         = nullptr;
    void* fnPixH         = nullptr;
    void* fnGetTransform = nullptr; // Transform* Component::get_transform(Component*)
    void* fnGetPos       = nullptr; // Vector3 Transform::get_position(Transform*)
    void* fnGetRot       = nullptr; // Quaternion Transform::get_rotation(Transform*)
    void* fnSetRot       = nullptr; // void Transform::set_rotation(Transform*, Quaternion)

    void*  rootClass       = nullptr;
    void*  rootStateField  = nullptr; // FieldInfo* of the singleton field
    void*  playerClass     = nullptr;
    size_t offRootList     = SIZE_MAX;
    size_t offHealth       = SIZE_MAX;
    size_t offTeam         = SIZE_MAX;
    size_t offDead         = SIZE_MAX;
    size_t offTransform    = SIZE_MAX;

    void*  listClass       = nullptr;
    size_t offListItems    = SIZE_MAX;
    size_t offListSize     = SIZE_MAX;

    // signature-resolved sources (see signatures.hpp)
    bool      sigCam       = false;
    uintptr_t camSlot      = 0;
    bool      sigList      = false;
    uintptr_t listSlot     = 0;
    bool      usedSig      = false;
    bool      usedNames    = false;

    // refreshed every tick
    void*  cam          = nullptr;
    void*  camTransform = nullptr;
    Vec3   camPos;
    float  viewW = 0, viewH = 0, scale = 1;
};

Runtime R;

std::vector<void*>& images() {
    if (R.images.empty() && api.domain_get && api.domain_get_assemblies) {
        void* domain = api.domain_get();
        if (domain) {
            size_t count = 0;
            void** asms = api.domain_get_assemblies(domain, &count);
            if (asms) {
                for (size_t i = 0; i < count; i++) {
                    void* img = api.assembly_get_image(asms[i]);
                    if (img) R.images.push_back(img);
                }
            }
        }
    }
    return R.images;
}

void* findClass(const char* ns, const char* const* names, size_t count) {
    for (void* img : images()) {
        for (size_t i = 0; i < count; i++) {
            void* k = api.class_from_name(img, ns, names[i]);
            if (!k && ns && ns[0]) k = api.class_from_name(img, "", names[i]);
            if (k) return k;
        }
    }
    return nullptr;
}

void* findClass1(const char* ns, const char* name) {
    const char* names[1] = { name };
    return findClass(ns, names, 1);
}

void* findMethod(void* klass, const char* name, int argc) {
    if (!klass) return nullptr;
    return methodPointer(api.class_get_method_from_name(klass, name, argc));
}

// Look for a field on the class and its parents.
size_t findFieldOffset(void* klass, const char* const* names, size_t count) {
    for (void* k = klass; k; k = api.class_get_parent ? api.class_get_parent(k) : nullptr) {
        for (size_t i = 0; i < count; i++) {
            void* f = api.class_get_field_from_name(k, names[i]);
            if (f) return api.field_get_offset(f);
        }
        if (!api.class_get_parent) break;
    }
    return SIZE_MAX;
}

void* findFieldAny(void* klass, const char* const* names, size_t count) {
    for (void* k = klass; k; k = api.class_get_parent ? api.class_get_parent(k) : nullptr) {
        for (size_t i = 0; i < count; i++) {
            void* f = api.class_get_field_from_name(k, names[i]);
            if (f) return f;
        }
        if (!api.class_get_parent) break;
    }
    return nullptr;
}

#define COUNT_OF(a) (sizeof(a) / sizeof((a)[0]))

// Sanity check for a signature-found player list candidate.
bool looksLikeContainer(void* obj) {
    if (!obj) return false;
    void* cls = api.object_get_class ? api.object_get_class(obj) : nullptr;
    if (!cls) return false;
    const char* n = api.class_get_name ? api.class_get_name(cls) : nullptr;
    if (n) return strstr(n, "List") != nullptr || strstr(n, "Array") != nullptr;
    uint64_t len = mem::readOr<uint64_t>((uintptr_t)obj + 24, 0);
    return len > 0 && len <= 4096;
}

void resolveLocked() {
    if (R.resolved) return;
    if (!il2::load() || images().empty()) return;

    R.cameraClass    = findClass1("UnityEngine", offsets::kUnityCamera);
    R.componentClass = findClass1("UnityEngine", offsets::kUnityComponent);
    R.transformClass = findClass1("UnityEngine", offsets::kUnityTransform);
    if (!R.cameraClass || !R.componentClass || !R.transformClass) return;

    R.fnGetMain      = findMethod(R.cameraClass, "get_main", 0);
    R.fnW2S          = findMethod(R.cameraClass, "WorldToScreenPoint", 1);
    R.fnPixW         = findMethod(R.cameraClass, "get_pixelWidth", 0);
    R.fnPixH         = findMethod(R.cameraClass, "get_pixelHeight", 0);
    R.fnGetTransform = findMethod(R.componentClass, "get_transform", 0);
    R.fnGetPos       = findMethod(R.transformClass, "get_position", 0);
    R.fnGetRot       = findMethod(R.transformClass, "get_rotation", 0);
    R.fnSetRot       = findMethod(R.transformClass, "set_rotation", 1);
    if (!R.fnW2S || !R.fnPixW || !R.fnPixH || !R.fnGetTransform ||
        !R.fnGetPos || !R.fnGetRot || !R.fnSetRot)
        return;

    // --- камера: сначала сигнатура, иначе Camera.get_main по имени --------
    bool sigCam = false;
    {
        uintptr_t slot = 0;
        if (sig::locate(sig::Target::Camera, slot)) {
            uintptr_t camPtr = sig::readSlot(slot);
            void* klass = mem::readOr<void*>(camPtr, nullptr);
            if (camPtr && klass) {
                R.camSlot = slot;
                R.sigCam  = true;
                sigCam    = true;
            }
        }
    }
    if (!sigCam && !R.fnGetMain) return;

    // --- список игроков: сигнатура, иначе синглтон + поле по имени --------
    bool sigList = false;
    {
        uintptr_t slot = 0;
        if (sig::locate(sig::Target::PlayerList, slot)) {
            uintptr_t listPtr = sig::readSlot(slot);
            if (looksLikeContainer((void*)listPtr)) {
                R.listSlot = slot;
                R.sigList  = true;
                sigList    = true;
            }
        }
    }

    bool namesList = false;
    if (!sigList) {
        R.rootClass = findClass("", offsets::kRootClasses, COUNT_OF(offsets::kRootClasses));
        if (R.rootClass) {
            R.rootStateField = findFieldAny(R.rootClass, offsets::kRootSingletonFields,
                                            COUNT_OF(offsets::kRootSingletonFields));
            R.offRootList = findFieldOffset(R.rootClass, offsets::kListFields,
                                            COUNT_OF(offsets::kListFields));
            if (R.rootStateField && R.offRootList != SIZE_MAX) namesList = true;
        }
        if (!namesList) return;
    }

    // --- поля игрока по именам (могут быть переименованы) ------------------
    bool namesFields = false;
    R.playerClass = findClass("", offsets::kPlayerClasses, COUNT_OF(offsets::kPlayerClasses));
    if (R.playerClass) {
        R.offHealth    = findFieldOffset(R.playerClass, offsets::kHealthFields, COUNT_OF(offsets::kHealthFields));
        R.offTeam      = findFieldOffset(R.playerClass, offsets::kTeamFields, COUNT_OF(offsets::kTeamFields));
        R.offDead      = findFieldOffset(R.playerClass, offsets::kDeadFields, COUNT_OF(offsets::kDeadFields));
        R.offTransform = findFieldOffset(R.playerClass, offsets::kTransformFields, COUNT_OF(offsets::kTransformFields));
        namesFields = (R.offHealth != SIZE_MAX || R.offDead != SIZE_MAX ||
                       R.offTransform != SIZE_MAX || R.offTeam != SIZE_MAX);
    }

    // --- здоровье по сигнатуре, если имя поля не нашлось -------------------
    bool sigHealth = false;
    if (R.offHealth == SIZE_MAX) {
        size_t off = 0;
        if (sig::locateOffset(sig::Target::HealthOffset, off) && off >= 0x10 && off < 0x4000) {
            R.offHealth = off;
            sigHealth   = true;
        }
    }

    R.usedSig   = sigCam || sigList || sigHealth;
    R.usedNames = (!sigCam && R.fnGetMain) || namesList || namesFields;
    R.resolved  = true;
}

#undef COUNT_OF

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

bool worldToScreen(const Vec3& w, Vec2& out) {
    if (!R.cam || !R.fnW2S || R.viewW <= 0 || R.viewH <= 0) return false;
    Vec3 sp = ((Vec3 (*)(void*, Vec3))R.fnW2S)(R.cam, w);
    if (sp.z <= 0.01f) return false;
    float s = R.scale > 0 ? R.scale : 1.0f;
    out.x = sp.x / s;
    out.y = (R.viewH - sp.y) / s;
    return true;
}

void currentRotation(Quat& out) {
    if (!R.camTransform || !R.fnGetRot) return;
    out = ((Quat (*)(void*))R.fnGetRot)(R.camTransform);
}

void setRotation(const Quat& q) {
    if (!R.camTransform || !R.fnSetRot) return;
    ((void (*)(void*, Quat))R.fnSetRot)(R.camTransform, q);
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
    screenScale();
    gEntities.clear();

    if (!R.resolved) {
        static double lastTry = 0.0;
        double now = CFAbsoluteTimeGetCurrent();
        if (now - lastTry > 1.5) {
            lastTry = now;
            resolveLocked();
        }
        if (!R.resolved) return;
    }

    // --- camera -----------------------------------------------------------
    void* cam = nullptr;
    if (R.sigCam) cam = (void*)sig::readSlot(R.camSlot);
    if (!cam && R.fnGetMain) cam = ((void* (*)())R.fnGetMain)();
    if (!cam) return;
    R.cam = cam;

    int pw = ((int (*)(void*))R.fnPixW)(cam);
    int ph = ((int (*)(void*))R.fnPixH)(cam);
    if (pw <= 0 || ph <= 0) return;
    R.viewW = (float)pw;
    R.viewH = (float)ph;

    void* camT = ((void* (*)(void*))R.fnGetTransform)(cam);
    if (!camT) return;
    R.camTransform = camT;
    R.camPos = ((Vec3 (*)(void*))R.fnGetPos)(camT);

    // --- player list ------------------------------------------------------
    void* listObj = nullptr;
    if (R.sigList) {
        listObj = (void*)sig::readSlot(R.listSlot);
    } else if (R.rootStateField) {
        void* root = nullptr;
        api.field_static_get_value(R.rootStateField, &root);
        if (root) listObj = mem::readOr<void*>((uintptr_t)root + R.offRootList, nullptr);
    }
    if (!listObj) return;

    void* items = nullptr;
    uint32_t count = 0;

    void* cls = api.object_get_class ? api.object_get_class(listObj) : nullptr;
    const char* cname = (cls && api.class_get_name) ? api.class_get_name(cls) : "";
    bool isList = cname && strstr(cname, "List") != nullptr;

    if (isList) {
        if (R.listClass != cls) {
            R.listClass = cls;
            const char* itemNames[] = { "_items", "items" };
            const char* sizeNames[] = { "_size", "_count" };
            R.offListItems = findFieldOffset(cls, itemNames, 2);
            R.offListSize  = findFieldOffset(cls, sizeNames, 2);
        }
        if (R.offListItems == SIZE_MAX || R.offListSize == SIZE_MAX) return;
        items = mem::readOr<void*>((uintptr_t)listObj + R.offListItems, nullptr);
        int size = mem::readOr<int>((uintptr_t)listObj + R.offListSize, 0);
        if (size > 0) count = (uint32_t)size;
    } else {
        // il2cpp array: data at +32, length at +24
        items = (void*)((uintptr_t)listObj + 32);
        uint64_t len = mem::readOr<uint64_t>((uintptr_t)listObj + 24, 0);
        if (len > 4096) return;
        count = (uint32_t)len;
    }
    if (!items || count == 0 || count > 4096) return;

    // --- entities ---------------------------------------------------------
    const float maxDist = gCfg.espDistance + 15.0f;

    for (uint32_t i = 0; i < count; i++) {
        if (gEntities.size() >= (size_t)offsets::kMaxEntities) break;

        void* pl = mem::readOr<void*>((uintptr_t)items + (uintptr_t)i * sizeof(void*), nullptr);
        if (!pl) continue;

        bool dead = R.offDead != SIZE_MAX
            ? mem::readOr<uint8_t>((uintptr_t)pl + R.offDead, 0) != 0
            : false;
        float hp = R.offHealth != SIZE_MAX
            ? mem::readOr<float>((uintptr_t)pl + R.offHealth, 100.0f)
            : 100.0f;
        if (dead || hp <= 0.0f) continue;

        void* tr = nullptr;
        if (R.offTransform != SIZE_MAX)
            tr = mem::readOr<void*>((uintptr_t)pl + R.offTransform, nullptr);
        if (!tr) tr = ((void* (*)(void*))R.fnGetTransform)(pl);
        if (!tr) continue;

        Vec3 feet = ((Vec3 (*)(void*))R.fnGetPos)(tr);
        float d = (feet - R.camPos).length();
        if (d < 0.8f || d > maxDist) continue; // 0.8m = skip the local player

        Entity e;
        e.obj   = pl;
        e.feet  = feet;
        e.head  = Vec3(feet.x, feet.y + offsets::kHeadHeight, feet.z);
        e.chest = Vec3(feet.x, feet.y + offsets::kChestHeight, feet.z);
        e.dist  = d;
        e.hp    = hp;
        e.team  = R.offTeam != SIZE_MAX
            ? (int)mem::readOr<int32_t>((uintptr_t)pl + R.offTeam, 0)
            : 0;
        e.alive = true;

        if (!worldToScreen(e.head, e.headScreen)) continue;
        if (!worldToScreen(e.chest, e.chestScreen)) continue;
        if (!worldToScreen(e.feet, e.feetScreen)) continue;
        e.onScreen = true;

        gEntities.push_back(e);
    }
}

const char* resolverLabel() {
    if (!R.resolved) return "none";
    if (R.usedSig && R.usedNames) return "sig+names";
    if (R.usedSig) return "sig";
    if (R.usedNames) return "names";
    return "none";
}

const char* resolvedSummary() {
    static std::string s;
    const char* rc = (R.rootClass && api.class_get_name) ? api.class_get_name(R.rootClass) : nullptr;
    const char* pc = (R.playerClass && api.class_get_name) ? api.class_get_name(R.playerClass) : nullptr;
    char buf[512];
    snprintf(buf, sizeof(buf),
             "mode=%s resolved=%d sigCam=%d sigList=%d health=0x%zx team=0x%zx dead=0x%zx transform=0x%zx root=%s player=%s",
             resolverLabel(),
             R.resolved ? 1 : 0,
             R.sigCam ? 1 : 0,
             R.sigList ? 1 : 0,
             R.offHealth, R.offTeam, R.offDead, R.offTransform,
             rc ? rc : "-", pc ? pc : "-");
    s = buf;
    return s.c_str();
}

} // namespace game
