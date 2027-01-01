#import "cheat.hpp"
#import "memory.hpp"
#import "il2cpp.hpp"
#import "offsets.hpp"
#import <UIKit/UIKit.h>
#import <math.h>
#include <stdio.h>
#include <string.h>
#include <ctype.h>
#include <string>
#include <vector>
#include <algorithm>

CheatConfig gCfg;
std::atomic<bool> gFiring{false};
std::vector<Entity> gEntities;

namespace {

using namespace il2;

double nowSec() { return CFAbsoluteTimeGetCurrent(); }

// Per-property accessors discovered at runtime on the player object and its
// components. The index order matches the kProp* constants below.
enum {
    kPropHealth = 0,
    kPropMaxHealth,
    kPropArmor,
    kPropTeam,
    kPropDead,
    kPropAlive,
    kPropLocal,
    kPropName,
    kPropCount
};

struct DbgAccessor {
    int kind = 0;    // 0 none, 1 field, 2 method
    void* ptr = nullptr;
    int vtype = 0;   // 1 int, 2 float, 3 bool
    bool probed = false;
};

struct ClassProbe {
    void* klass = nullptr;
    char name[64] = "";
    DbgAccessor prop[kPropCount];
};

struct Col4 { float r = 1, g = 1, b = 1, a = 1; };

struct PlayerRecord {
    void* host = nullptr;
    void* player = nullptr;
    void* transform = nullptr;
    double lastSeen = 0.0;
    double lastRefresh = 0.0;
    double bonesScanAt = 0.0;
    int nComps = 0;
    std::vector<void*> objs;
    std::vector<int> objClass;
    int bindObj[kPropCount];
    int bindClass[kPropCount];
    void* boneTr[BoneId::kBoneCount] = {};
    int boneScore[BoneId::kBoneCount] = {};
    int nBonesFound = 0;
    int bonesTries = 0;
    void* chamsMats[16] = {};
    Col4 chamsOrig[16] = {};
    Col4 chamsLast;
    int nChamsMats = 0;
    int chamsTries = 0;
    bool chamsApplied = false;
    Vec3 lastCenter;
    double lastCenterTime = 0.0;
    Vec3 velocity;
    PlayerRecord() {
        for (int i = 0; i < kPropCount; i++) { bindObj[i] = -1; bindClass[i] = -1; }
    }
};

struct OwnerRef {
    void* klass = nullptr;
    void* field = nullptr;
    void* type = nullptr;
};

struct Runtime {
    bool resolved = false;
    double lastResolveTry = 0.0;
    double lastCollect = 0.0;
    double lastRecoil = 0.0;
    double lastMetaScan = 0.0;
    double lastAllTry = 0.0;
    double lastFallbackTry = 0.0;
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
    void* kGameObject = nullptr;
    void* kResources = nullptr;
    void* kRenderer = nullptr;
    void* kMaterial = nullptr;
    bool playerIsComponent = false;

    // metadata fallbacks
    bool ownersScanned = false;
    std::vector<OwnerRef> owners;
    bool playerishScanned = false;
    std::vector<void*> playerish;

    // System.Type objects for managed calls
    void* typePlayer = nullptr;
    void* typeBiped = nullptr;
    void* typeRecoil = nullptr;
    void* typeCharView = nullptr;
    void* typePlayerManager = nullptr;
    void* typeComponent = nullptr;
    void* typeCamera = nullptr;
    void* typeRenderer = nullptr;

    // MethodInfo* (all calls go through il2cpp_runtime_invoke)
    void* miCamMain = nullptr;
    void* miW2S = nullptr;
    void* miPixW = nullptr;
    void* miPixH = nullptr;
    void* miGetComponent = nullptr;
    void* miGetComponents = nullptr;
    void* miGoGetComponent = nullptr;
    void* miGoGetComponents = nullptr;
    void* miGoGetActive = nullptr;
    void* miGetGameObject = nullptr;
    void* miGetTransform = nullptr;
    void* miGetName = nullptr;
    void* miGetChildCount = nullptr;
    void* miGetChild = nullptr;
    void* miGetPos = nullptr;
    void* miGetRot = nullptr;
    void* miSetRot = nullptr;
    void* miGetFov = nullptr;
    void* miSetFov = nullptr;
    void* miFindObjects = nullptr;
    void* miFindByType2 = nullptr;
    void* miFindByType3 = nullptr;
    void* miFindAll = nullptr;
    void* miGetCompInChildren = nullptr;
    void* miGetRendererMaterial = nullptr;
    void* miGetMaterialColor = nullptr;
    void* miSetMaterialColor = nullptr;

    // Recoil fields (No Recoil)
    void* fRecoil[8] = {};
    int nRecoil = 0;
    bool recoilScanned = false;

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
std::vector<ClassProbe> gClassProbes;
std::vector<PlayerRecord> gRecords;

// ---- basic metadata helpers ------------------------------------------------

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

const char* className(void* klass) {
    if (!klass || !api.class_get_name) return "-";
    const char* n = api.class_get_name(klass);
    return n ? n : "?";
}

bool containsCI(const char* s, const char* sub) {
    if (!s || !sub || !*sub) return false;
    const size_t n = strlen(sub);
    for (const char* p = s; *p; p++) {
        size_t i = 0;
        while (i < n && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)sub[i])) i++;
        if (i == n) return true;
    }
    return false;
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

void* findClassByNameContains(const char* sub) {
    if (!sub || !api.image_get_class_count || !api.image_get_class) return nullptr;
    for (void* img : images()) {
        size_t cc = api.image_get_class_count(img);
        if (cc == 0 || cc > 500000) continue;
        for (size_t i = 0; i < cc; i++) {
            void* k = api.image_get_class(img, i);
            if (!k) continue;
            const char* kn = className(k);
            if (containsCI(kn, sub)) return k;
        }
    }
    return nullptr;
}

void* findMethod(void* klass, const char* name, int argc) {
    if (!klass || !api.class_get_method_from_name) return nullptr;
    return api.class_get_method_from_name(klass, name, argc);
}

void* findMethodHierarchy(void* klass, const char* name, int argc) {
    int guard = 0;
    for (void* k = klass; k && guard++ < 32; k = api.class_get_parent ? api.class_get_parent(k) : nullptr) {
        void* m = findMethod(k, name, argc);
        if (m) return m;
        if (!api.class_get_parent) break;
    }
    return nullptr;
}

void* findFieldSingle(void* klass, const char* name) {
    if (!klass || !name) return nullptr;
    int guard = 0;
    for (void* k = klass; k && guard++ < 32; k = api.class_get_parent ? api.class_get_parent(k) : nullptr) {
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

bool isComponentClass(void* klass) {
    int guard = 0;
    for (void* k = klass; k && guard++ < 32; k = api.class_get_parent ? api.class_get_parent(k) : nullptr) {
        const char* n = className(k);
        if (strcmp(n, "Component") == 0 || strcmp(n, "MonoBehaviour") == 0 ||
            strcmp(n, "Behaviour") == 0) return true;
        if (!api.class_get_parent) break;
    }
    return false;
}

// ---- managed calls through il2cpp_runtime_invoke --------------------------

void* invokeM(void* mi, void* obj, void** params) {
    if (!mi || !api.runtime_invoke) return nullptr;
    void* exc = nullptr;
    void* res = api.runtime_invoke(mi, obj, params, &exc);
    if (exc) return nullptr;
    return res;
}

void* objClass(void* obj) {
    if (!obj) return nullptr;
    if (api.object_get_class) {
        void* k = api.object_get_class(obj);
        if (k) return k;
    }
    return mem::readOr<void*>((uintptr_t)obj, nullptr);
}

bool readMemRaw(uintptr_t addr, void* out, size_t len) {
    if (addr < 0x10000 || !out || len == 0) return false;
    vm_size_t got = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (mach_vm_address_t)addr,
                                         (mach_vm_size_t)len, (mach_vm_address_t)out, &got);
    return kr == KERN_SUCCESS && got == len;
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

bool unboxBool(void* boxed, bool& out) {
    if (!boxed || !api.object_unbox) return false;
    void* p = api.object_unbox(boxed);
    if (!p) return false;
    uint8_t v = 0;
    memcpy(&v, p, 1);
    out = v != 0;
    return true;
}

bool invokeInt(void* mi, void* obj, void** params, int& out) {
    return unboxInt(invokeM(mi, obj, params), out);
}

bool invokeBool(void* mi, void* obj, void** params, bool& out) {
    return unboxBool(invokeM(mi, obj, params), out);
}

bool stringToChars(void* str, char* out, size_t cap) {
    if (!str || cap < 2) return false;
    int32_t len = 0;
    if (!mem::read((uintptr_t)str + 16, len)) return false;
    if (len <= 0) return false;
    size_t n = (size_t)len;
    if (n > cap - 1) n = cap - 1;
    if (n > 63) n = 63;
    uint16_t buf[64];
    memset(buf, 0, sizeof(buf));
    if (!readMemRaw((uintptr_t)str + 20, buf, n * 2)) return false;
    size_t o = 0;
    for (size_t i = 0; i < n; i++) {
        if (buf[i] == 0) break;
        out[o++] = buf[i] < 128 ? (char)buf[i] : '?';
    }
    out[o] = 0;
    return o > 0;
}

bool objectName(void* obj, char* out, size_t cap) {
    if (!obj || !R.miGetName || cap < 2) return false;
    void* str = invokeM(R.miGetName, obj, nullptr);
    if (!str) return false;
    return stringToChars(str, out, cap);
}

void* getComponentOfType(void* comp, void* typeObj) {
    if (!comp || !typeObj) return nullptr;
    void* typeArg = typeObj;
    void* params[1] = { &typeArg };
    if (R.miGetComponent) {
        void* r = invokeM(R.miGetComponent, comp, params);
        if (r) return r;
    }
    return nullptr;
}

void* getComponentsArray(void* host, bool* viaGameObject) {
    if (viaGameObject) *viaGameObject = false;
    if (!host || !R.typeComponent) return nullptr;
    void* typeArg = R.typeComponent;
    void* params[1] = { &typeArg };
    if (R.miGetComponents) {
        void* arr = invokeM(R.miGetComponents, host, params);
        if (arr) return arr;
    }
    if (R.miGetGameObject && R.miGoGetComponents) {
        void* go = invokeM(R.miGetGameObject, host, nullptr);
        if (go) {
            void* arr = invokeM(R.miGoGetComponents, go, params);
            if (arr) {
                if (viaGameObject) *viaGameObject = true;
                return arr;
            }
        }
    }
    return nullptr;
}

bool objectActive(void* comp) {
    if (!comp || !R.miGetGameObject || !R.miGoGetActive) return true;
    void* go = invokeM(R.miGetGameObject, comp, nullptr);
    if (!go) return true;
    bool active = true;
    if (!invokeBool(R.miGoGetActive, go, nullptr, active)) return true;
    return active;
}

uint64_t arrayCount(void* arr) {
    if (!arr) return 0;
    if (api.array_length) return (uint64_t)api.array_length(arr);
    return mem::readOr<uint64_t>((uintptr_t)arr + 24, 0);
}

void* arrayAt(void* arr, uint64_t i) {
    if (!arr) return nullptr;
    return mem::readOr<void*>((uintptr_t)arr + 32 + (uintptr_t)i * 8, nullptr);
}

void* findObjectsArray(void* typeObj) {
    if (!typeObj) return nullptr;
    void* typeArg = typeObj;
    if (R.miFindObjects) {
        void* params[1] = { &typeArg };
        void* arr = invokeM(R.miFindObjects, nullptr, params);
        if (arr) return arr;
    }
    if (R.miFindByType2) {
        int sortMode = 0;
        void* params[2] = { &typeArg, &sortMode };
        void* arr = invokeM(R.miFindByType2, nullptr, params);
        if (arr) return arr;
    }
    if (R.miFindByType3) {
        int inactive = 0, sortMode = 0;
        void* params[3] = { &typeArg, &inactive, &sortMode };
        void* arr = invokeM(R.miFindByType3, nullptr, params);
        if (arr) return arr;
    }
    return nullptr;
}

void* findObjectsAllArray(void* typeObj) {
    if (!typeObj || !R.miFindAll) return nullptr;
    void* typeArg = typeObj;
    void* params[1] = { &typeArg };
    return invokeM(R.miFindAll, nullptr, params);
}

// ---- typed field access ----------------------------------------------------

int typeNameVType(const char* tn) {
    if (!tn) return 0;
    if (strstr(tn, "String")) return 4;
    if (strstr(tn, "Boolean")) return 3;
    if (strstr(tn, "Single") || strstr(tn, "Double") || strstr(tn, "float")) return 2;
    if (strstr(tn, "Int32") || strstr(tn, "UInt32") || strstr(tn, "Int16") ||
        strstr(tn, "UInt16") || strstr(tn, "Int64") || strstr(tn, "UInt64") ||
        strstr(tn, "Byte") || strstr(tn, "SByte")) return 1;
    return 0;
}

int fieldVType(void* field) {
    if (!field || !api.field_get_type || !api.type_get_name) return 0;
    void* t = api.field_get_type(field);
    if (!t) return 0;
    char* tn = api.type_get_name(t);
    int vt = typeNameVType(tn);
    if (tn && api.free_mem) api.free_mem(tn);
    return vt;
}

bool readFieldValue(void* obj, void* field, int vtype, float& out) {
    if (!obj || !field || vtype <= 0) return false;
    if (api.field_get_value) {
        switch (vtype) {
            case 1: {
                int32_t v = 0;
                api.field_get_value(obj, field, &v);
                out = (float)v;
                return true;
            }
            case 2: {
                float v = 0.0f;
                api.field_get_value(obj, field, &v);
                if (!isfinite(v)) return false;
                out = v;
                return true;
            }
            case 3: {
                uint8_t v = 0;
                api.field_get_value(obj, field, &v);
                out = v ? 1.0f : 0.0f;
                return true;
            }
            default: return false;
        }
    }
    if (!api.field_get_offset) return false;
    size_t off = api.field_get_offset(field);
    if (vtype == 1) {
        int32_t v = 0;
        if (!mem::read((uintptr_t)obj + off, v)) return false;
        out = (float)v;
        return true;
    }
    if (vtype == 2) {
        float v = 0.0f;
        if (!mem::read((uintptr_t)obj + off, v) || !isfinite(v)) return false;
        out = v;
        return true;
    }
    if (vtype == 3) {
        uint8_t v = 0;
        if (!mem::read((uintptr_t)obj + off, v)) return false;
        out = v ? 1.0f : 0.0f;
        return true;
    }
    return false;
}

// Call a zero-argument getter and read its primitive (boxed) return value.
bool invokeGetter(void* obj, void* method, int wantVType, float& out) {
    if (!obj || !method || !api.object_unbox) return false;
    void* res = invokeM(method, obj, nullptr);
    if (!res) return false;
    int vt = wantVType;
    if (vt <= 0) {
        void* rklass = objClass(res);
        const char* rn = className(rklass);
        vt = typeNameVType(rn);
        if (vt <= 0) return false;
    }
    void* p = api.object_unbox(res);
    if (!p) return false;
    switch (vt) {
        case 1: {
            int32_t v = 0;
            memcpy(&v, p, sizeof(int32_t));
            out = (float)v;
            return true;
        }
        case 2: {
            float v = 0.0f;
            memcpy(&v, p, sizeof(float));
            if (!isfinite(v)) return false;
            out = v;
            return true;
        }
        case 3: {
            uint8_t v = 0;
            memcpy(&v, p, 1);
            out = v ? 1.0f : 0.0f;
            return true;
        }
        default: return false;
    }
}

// ---- per-class property probe cache ---------------------------------------

int classProbeIndex(void* klass) {
    if (!klass) return -1;
    for (size_t i = 0; i < gClassProbes.size(); i++) {
        if (gClassProbes[i].klass == klass) return (int)i;
    }
    if (gClassProbes.size() >= 512) return -1;
    ClassProbe cp;
    cp.klass = klass;
    strlcpy(cp.name, className(klass), sizeof(cp.name));
    gClassProbes.push_back(cp);
    return (int)gClassProbes.size() - 1;
}

const char* const* fieldListFor(int prop) {
    switch (prop) {
        case kPropHealth:    return offsets::kHealthFields;
        case kPropMaxHealth: return offsets::kMaxHealthFields;
        case kPropArmor:     return offsets::kArmorFields;
        case kPropTeam:      return offsets::kTeamFields;
        case kPropDead:      return offsets::kDeadFields;
        case kPropAlive:     return offsets::kAliveFields;
        case kPropLocal:     return offsets::kLocalFields;
        case kPropName:      return offsets::kNameFields;
        default: return nullptr;
    }
}

const char* const* getterListFor(int prop) {
    switch (prop) {
        case kPropHealth:    return offsets::kHealthGetters;
        case kPropMaxHealth: return offsets::kMaxHealthGetters;
        case kPropArmor:     return offsets::kArmorGetters;
        case kPropTeam:      return offsets::kTeamGetters;
        case kPropDead:      return offsets::kDeadGetters;
        case kPropAlive:     return offsets::kAliveGetters;
        case kPropLocal:     return offsets::kLocalGetters;
        case kPropName:      return offsets::kNameGetters;
        default: return nullptr;
    }
}

bool probeAccessor(int cidx, int prop, void* obj) {
    if (cidx < 0 || cidx >= (int)gClassProbes.size()) return false;
    DbgAccessor& a = gClassProbes[cidx].prop[prop];
    if (a.probed) return a.kind != 0;
    a.probed = true;
    void* klass = gClassProbes[cidx].klass;

    void* f = findField(klass, fieldListFor(prop));
    if (f) {
        int vt = fieldVType(f);
        if (vt > 0) {
            a.kind = 1;
            a.ptr = f;
            a.vtype = vt;
            return true;
        }
    }

    if (!obj) return false;
    const char* const* getters = getterListFor(prop);
    for (int i = 0; getters && getters[i]; i++) {
        void* m = findMethodHierarchy(klass, getters[i], 0);
        if (!m) continue;
        void* res = invokeM(m, obj, nullptr);
        if (!res) continue;
        const int rvt = typeNameVType(className(objClass(res)));
        if (rvt <= 0) continue;
        void* p = api.object_unbox(res);
        if (!p) continue;
        if (rvt == 2) {
            float v = 0.0f;
            memcpy(&v, p, sizeof(float));
            if (!isfinite(v)) continue;
        }
        a.kind = 2;
        a.ptr = m;
        a.vtype = rvt;
        return true;
    }
    return false;
}

bool readProp(const PlayerRecord& rec, int prop, float& out) {
    if (prop < 0 || prop >= kPropCount) return false;
    const int oi = rec.bindObj[prop];
    const int ci = rec.bindClass[prop];
    if (oi < 0 || ci < 0) return false;
    if (oi >= (int)rec.objs.size()) return false;
    if (ci >= (int)gClassProbes.size()) return false;
    void* obj = rec.objs[(size_t)oi];
    const DbgAccessor& a = gClassProbes[(size_t)ci].prop[prop];
    if (a.kind == 1) return readFieldValue(obj, a.ptr, a.vtype, out);
    if (a.kind == 2) return invokeGetter(obj, a.ptr, a.vtype, out);
    return false;
}

bool readPropString(const PlayerRecord& rec, int prop, char* out, size_t cap) {
    if (prop < 0 || prop >= kPropCount || cap < 2) return false;
    const int oi = rec.bindObj[prop];
    const int ci = rec.bindClass[prop];
    if (oi < 0 || ci < 0) return false;
    if (oi >= (int)rec.objs.size()) return false;
    if (ci >= (int)gClassProbes.size()) return false;
    void* obj = rec.objs[(size_t)oi];
    const DbgAccessor& a = gClassProbes[(size_t)ci].prop[prop];
    void* str = nullptr;
    if (a.kind == 1) {
        if (api.field_get_value) {
            api.field_get_value(obj, a.ptr, &str);
        } else if (api.field_get_offset) {
            str = mem::readOr<void*>((uintptr_t)obj + api.field_get_offset(a.ptr), nullptr);
        }
    } else if (a.kind == 2) {
        str = invokeM(a.ptr, obj, nullptr);
    }
    if (!str) return false;
    return stringToChars(str, out, cap);
}

// ---- bone names ------------------------------------------------------------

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

int boneIdForName(const char* raw, int& scoreOut) {
    const std::string orig = normName(raw);
    scoreOut = 0;
    if (orig.empty()) return -1;
    std::string n = orig;
    static const char* kPrefixes[] = {
        "bip001", "bip01", "mixamorig", "armature", "skeleton", "character", "rig"
    };
    for (const char* p : kPrefixes) {
        const size_t l = strlen(p);
        if (n.size() > l && n.compare(0, l, p) == 0) {
            n = n.substr(l);
            break;
        }
    }

    bool left = has(n, "left");
    bool right = has(n, "right");
    if (!left && !right) {
        static const char* kParts[] = {
            "upperarm", "lowerarm", "forearm", "shoulder", "clavicle",
            "upperleg", "lowerleg", "thigh", "calf", "hand", "foot",
            "knee", "elbow", "arm", "leg"
        };
        for (const char* p : kParts) {
            std::string lp = std::string("l") + p;
            std::string rp = std::string("r") + p;
            std::string pl = std::string(p) + "l";
            std::string pr = std::string(p) + "r";
            if (has(n, lp.c_str()) || has(n, pl.c_str())) left = true;
            if (has(n, rp.c_str()) || has(n, pr.c_str())) right = true;
        }
        if (!left && !right && n.size() > 1 && n[0] == 'l' && n.compare(0, 5, "lower") != 0) {
            if (has(n, "arm") || has(n, "hand") || has(n, "leg") || has(n, "foot") ||
                has(n, "knee") || has(n, "elbow") || has(n, "shoulder") || has(n, "thigh") ||
                has(n, "calf")) left = true;
        }
    }

    auto exactScore = [&](const char* simple) -> int {
        return n == simple ? 100 : 0;
    };
    auto subScore = [&]() -> int {
        return n.size() < 59 ? (int)(60 - n.size()) : 1;
    };

    int id = -1;
    if (has(n, "head") && !has(n, "fore")) {
        id = kBoneHead;
        scoreOut = exactScore("head") ? 100 : subScore();
    } else if (has(n, "neck")) {
        id = kBoneNeck;
        scoreOut = exactScore("neck") ? 100 : subScore();
    } else if (has(n, "clavicle") || has(n, "shoulder")) {
        id = left ? kBoneLShoulder : (right ? kBoneRShoulder : -1);
        scoreOut = 50;
    } else if (has(n, "forearm") || has(n, "lowerarm") || has(n, "elbow")) {
        id = left ? kBoneLElbow : (right ? kBoneRElbow : -1);
        scoreOut = 55;
    } else if (has(n, "hand") || has(n, "wrist")) {
        id = left ? kBoneLHand : (right ? kBoneRHand : -1);
        scoreOut = 60;
    } else if (has(n, "upperarm") || has(n, "arm")) {
        id = left ? kBoneLShoulder : (right ? kBoneRShoulder : -1);
        scoreOut = 45;
    } else if (has(n, "chest") || has(n, "upperchest")) {
        id = kBoneChest;
        scoreOut = exactScore("chest") ? 100 : 55;
    } else if (has(n, "spine")) {
        id = (has(n, "spine2") || has(n, "spine3") || has(n, "spine4")) ? kBoneChest : kBoneSpine;
        scoreOut = 50;
    } else if (has(n, "hips") || has(n, "pelvis") || n == "hip") {
        id = kBonePelvis;
        scoreOut = (n == "hips" || has(n, "pelvis")) ? 95 : 50;
    } else if (has(n, "upperleg") || has(n, "upleg") || has(n, "thigh")) {
        id = left ? kBoneLHip : (right ? kBoneRHip : -1);
        scoreOut = 55;
    } else if (has(n, "calf") || has(n, "lowerleg") || has(n, "shin") || has(n, "knee")) {
        id = left ? kBoneLKnee : (right ? kBoneRKnee : -1);
        scoreOut = 55;
    } else if (has(n, "foot") || has(n, "ankle") || has(n, "toe")) {
        id = left ? kBoneLFoot : (right ? kBoneRFoot : -1);
        scoreOut = 50;
    }
    if (id < 0 || id >= BoneId::kBoneCount) return -1;
    if (left && right) {
        // ambiguous (e.g. "leftright"): reject unless exact
        if (scoreOut < 90) return -1;
    }
    return id;
}

void collectBones(void* rootTr, void* out[BoneId::kBoneCount],
                  int scores[BoneId::kBoneCount], int& found) {
    for (int i = 0; i < BoneId::kBoneCount; i++) { out[i] = nullptr; scores[i] = -1; }
    found = 0;
    if (!rootTr || !R.miGetChildCount || !R.miGetChild || !R.miGetName) return;
    struct Node { void* tr; int depth; };
    Node q[160];
    int qh = 0, qt = 0;
    q[qt++] = {rootTr, 0};
    int visited = 0;
    while (qh < qt && visited < 160) {
        Node nd = q[qh++];
        visited++;
        char nm[64];
        if (objectName(nd.tr, nm, sizeof(nm))) {
            int sc = 0;
            const int id = boneIdForName(nm, sc);
            if (id >= 0 && id < BoneId::kBoneCount && sc > scores[id]) {
                if (!out[id]) found++;
                out[id] = nd.tr;
                scores[id] = sc;
            }
        }
        if (nd.depth >= 6) continue;
        int cc = 0;
        if (!invokeInt(R.miGetChildCount, nd.tr, nullptr, cc)) continue;
        if (cc <= 0 || cc > 64) continue;
        for (int i = 0; i < cc && qt < 160; i++) {
            int idx = i;
            void* params[1] = { &idx };
            void* child = invokeM(R.miGetChild, nd.tr, params);
            if (child) q[qt++] = {child, nd.depth + 1};
        }
    }
}

// ---- player records --------------------------------------------------------

void updateSummary(const PlayerRecord* rec) {
    char buf[320];
    if (!rec) {
        const char* findLabel = R.miFindObjects ? "FindObjectsOfType" :
                                (R.miFindByType2 ? "FindObjectsByType" :
                                 (R.miFindByType3 ? "FindObjectsByType3" : "-"));
        snprintf(buf, sizeof(buf),
                 "player=%s (%s) · %s\nEnable ESP or AIM to scan players",
                 className(R.kPlayer), R.playerIsComponent ? "component" : "object", findLabel);
    } else {
        snprintf(buf, sizeof(buf),
                 "player=%s · objs=%d · bones=%d\nhp=%d team=%d dead=%d local=%d",
                 className(R.kPlayer), (int)rec->objs.size(), rec->nBonesFound,
                 rec->bindObj[kPropHealth] >= 0 ? 1 : 0,
                 rec->bindObj[kPropTeam] >= 0 ? 1 : 0,
                 (rec->bindObj[kPropDead] >= 0 || rec->bindObj[kPropAlive] >= 0) ? 1 : 0,
                 rec->bindObj[kPropLocal] >= 0 ? 1 : 0);
    }
    R.summary = buf;
}

PlayerRecord* findRecord(void* host) {
    for (PlayerRecord& r : gRecords) {
        if (r.host == host) return &r;
    }
    return nullptr;
}

void pruneRecords(double now) {
    for (size_t i = 0; i < gRecords.size(); ) {
        if (now - gRecords[i].lastSeen > 8.0) {
            gRecords.erase(gRecords.begin() + (long)i);
        } else {
            i++;
        }
    }
}

void sortComponentsByPreference(std::vector<void*>& comps) {
    std::stable_sort(comps.begin(), comps.end(), [](void* a, void* b) {
        const char* na = className(objClass(a));
        const char* nb = className(objClass(b));
        const int pa = containsCI(na, "player") ? 0 : 1;
        const int pb = containsCI(nb, "player") ? 0 : 1;
        return pa < pb;
    });
}

void collectChamsMaterials(PlayerRecord& rec, void* host);

bool rebuildRecord(PlayerRecord& rec, void* host, void* player, double now) {
    rec.host = host;
    rec.player = player;
    rec.lastRefresh = now;
    rec.nComps = 0;
    rec.objs.clear();
    rec.objClass.clear();
    for (int i = 0; i < kPropCount; i++) { rec.bindObj[i] = -1; rec.bindClass[i] = -1; }

    if (!host) return false;
    rec.transform = invokeM(R.miGetTransform, host, nullptr);

    std::vector<void*> comps;
    bool viaGo = false;
    void* arr = getComponentsArray(host, &viaGo);
    if (arr) {
        const uint64_t cnt = arrayCount(arr);
        if (cnt > 0 && cnt <= 128) {
            for (uint64_t i = 0; i < cnt && comps.size() < 32; i++) {
                void* c = arrayAt(arr, i);
                if (c) comps.push_back(c);
            }
        }
    }
    // Known player-side components are requested explicitly too, in case
    // GetComponents(typeof(Component)) does not return every script.
    if (R.miGetComponent) {
        void* knownTypes[4] = { R.typeCharView, R.typePlayerManager, R.typeBiped, R.typeRecoil };
        for (int i = 0; i < 4; i++) {
            if (!knownTypes[i]) continue;
            void* c = getComponentOfType(host, knownTypes[i]);
            if (!c) continue;
            bool dup = false;
            for (void* e : comps) if (e == c) { dup = true; break; }
            if (!dup && comps.size() < 32) comps.push_back(c);
        }
    }
    if (rec.transform == nullptr) {
        for (void* c : comps) {
            void* tr = invokeM(R.miGetTransform, c, nullptr);
            if (tr) { rec.transform = tr; break; }
        }
    }
    rec.nComps = (int)comps.size();
    sortComponentsByPreference(comps);

    auto addObj = [&](void* o) {
        if (!o || rec.objs.size() >= 32) return;
        for (void* e : rec.objs) if (e == o) return;
        rec.objs.push_back(o);
        const int ci = classProbeIndex(objClass(o));
        rec.objClass.push_back(ci);
    };
    addObj(player);
    addObj(host);
    for (void* c : comps) addObj(c);

    // Bind each property to the first object that exposes a field or getter.
    for (int prop = 0; prop < kPropCount; prop++) {
        for (size_t oi = 0; oi < rec.objs.size(); oi++) {
            const int ci = rec.objClass[oi];
            if (ci < 0) continue;
            if (!probeAccessor(ci, prop, rec.objs[oi])) continue;
            rec.bindObj[prop] = (int)oi;
            rec.bindClass[prop] = ci;
            break;
        }
    }

    // Bone transforms (cached; rescanned only a few times until the head bone
    // is found so scanning never causes a hitch during play).
    if (rec.transform &&
        (rec.nBonesFound == 0 || rec.boneTr[BoneId::kBoneHead] == nullptr) &&
        rec.bonesTries < 3) {
        rec.bonesTries++;
        rec.bonesScanAt = now;
        int saved[BoneId::kBoneCount];
        void* savedTr[BoneId::kBoneCount];
        for (int i = 0; i < BoneId::kBoneCount; i++) {
            saved[i] = rec.boneScore[i];
            savedTr[i] = rec.boneTr[i];
        }
        void* outTr[BoneId::kBoneCount];
        int outSc[BoneId::kBoneCount];
        int found = 0;
        collectBones(rec.transform, outTr, outSc, found);
        if (found >= rec.nBonesFound) {
            for (int i = 0; i < BoneId::kBoneCount; i++) {
                rec.boneTr[i] = outTr[i];
                rec.boneScore[i] = outSc[i];
            }
            rec.nBonesFound = found;
        } else {
            for (int i = 0; i < BoneId::kBoneCount; i++) {
                rec.boneTr[i] = savedTr[i];
                rec.boneScore[i] = saved[i];
            }
        }
    }
    updateSummary(&rec);
    if (rec.nChamsMats == 0 && rec.chamsTries < 2) collectChamsMaterials(rec, host);
    return true;
}

// ---- chams: tint the player renderers through Material.color --------------

void collectChamsMaterials(PlayerRecord& rec, void* host) {
    if (rec.nChamsMats > 0 || rec.chamsTries >= 2) return;
    rec.chamsTries++;
    if (!host || !R.miGetCompInChildren || !R.typeRenderer || !R.miGetRendererMaterial) return;
    void* typeArg = R.typeRenderer;
    void* params[1] = { &typeArg };
    void* arr = invokeM(R.miGetCompInChildren, host, params);
    if (!arr) return;
    const uint64_t cnt = arrayCount(arr);
    if (cnt == 0 || cnt > 64) return;
    for (uint64_t i = 0; i < cnt && rec.nChamsMats < 16; i++) {
        void* rend = arrayAt(arr, i);
        if (!rend) continue;
        void* mat = invokeM(R.miGetRendererMaterial, rend, nullptr);
        if (!mat) continue;
        bool dup = false;
        for (int k = 0; k < rec.nChamsMats; k++) {
            if (rec.chamsMats[k] == mat) { dup = true; break; }
        }
        if (!dup) rec.chamsMats[rec.nChamsMats++] = mat;
    }
}

bool readMatColor(void* mat, Col4& out) {
    if (!mat || !R.miGetMaterialColor || !api.object_unbox) return false;
    void* res = invokeM(R.miGetMaterialColor, mat, nullptr);
    if (!res) return false;
    void* p = api.object_unbox(res);
    if (!p) return false;
    memcpy(&out, p, sizeof(Col4));
    return true;
}

void writeMatColor(void* mat, const Col4& c) {
    if (!mat || !R.miSetMaterialColor) return;
    Col4 cc = c;
    void* params[1] = { &cc };
    invokeM(R.miSetMaterialColor, mat, params);
}

void applyChamsToRecord(PlayerRecord& rec, bool enable, const Col4& color) {
    if (rec.nChamsMats <= 0) return;
    if (!enable) {
        if (!rec.chamsApplied) return;
        for (int i = 0; i < rec.nChamsMats; i++) writeMatColor(rec.chamsMats[i], rec.chamsOrig[i]);
        rec.chamsApplied = false;
        return;
    }
    if (!rec.chamsApplied) {
        for (int i = 0; i < rec.nChamsMats; i++) {
            if (!readMatColor(rec.chamsMats[i], rec.chamsOrig[i])) {
                rec.chamsOrig[i] = Col4{1, 1, 1, 1};
            }
        }
        rec.chamsApplied = true;
        rec.chamsLast = Col4{-999, -999, -999, -999};
    }
    if (fabsf(rec.chamsLast.r - color.r) < 0.01f &&
        fabsf(rec.chamsLast.g - color.g) < 0.01f &&
        fabsf(rec.chamsLast.b - color.b) < 0.01f) return;
    for (int i = 0; i < rec.nChamsMats; i++) writeMatColor(rec.chamsMats[i], color);
    rec.chamsLast = color;
}

PlayerRecord* getRecord(void* host, void* player, double now) {
    PlayerRecord* rec = findRecord(host);
    if (!rec) {
        if (gRecords.size() >= 128) return nullptr;
        PlayerRecord nr;
        nr.lastSeen = now;
        gRecords.push_back(nr);
        rec = &gRecords.back();
    }
    rec->lastSeen = now;
    if (rec->transform == nullptr || rec->objs.empty() || now - rec->lastRefresh > 3.0) {
        rebuildRecord(*rec, host, player, now);
    } else {
        rec->player = player;
    }
    return rec;
}

// ---- metadata fallback scans ----------------------------------------------

void scanOwners() {
    if (R.ownersScanned) return;
    R.ownersScanned = true;
    if (!R.kPlayer || R.playerIsComponent) return;
    if (!api.image_get_class_count || !api.image_get_class || !api.class_get_fields) return;
    const char* target = className(R.kPlayer);
    if (!target || !*target) return;
    static const char* kHints[] = {
        "player", "character", "unit", "entity", "pawn", "actor", "avatar", "member",
        "view", "controller", "binding", "facade", "match", "world", "hub", "connection",
        "user", "network", "participant", nullptr
    };
    for (void* img : images()) {
        const size_t cc = api.image_get_class_count(img);
        if (cc == 0 || cc > 500000) continue;
        for (size_t i = 0; i < cc && R.owners.size() < 24; i++) {
            void* k = api.image_get_class(img, i);
            if (!k || k == R.kPlayer) continue;
            const char* kn = className(k);
            bool hint = false;
            for (int h = 0; kHints[h]; h++) {
                if (containsCI(kn, kHints[h])) { hint = true; break; }
            }
            if (!hint) continue;
            if (!isComponentClass(k)) continue;
            void* iter = nullptr;
            void* f = nullptr;
            int guard = 0;
            while ((f = api.class_get_fields(k, &iter)) != nullptr && guard++ < 512) {
                if (!api.field_get_type || !api.type_get_name) break;
                void* t = api.field_get_type(f);
                if (!t) continue;
                char* tn = api.type_get_name(t);
                const bool match = tn && strstr(tn, target) != nullptr;
                if (tn && api.free_mem) api.free_mem(tn);
                if (!match) continue;
                void* type = typeObjectFor(k);
                if (!type) continue;
                OwnerRef o;
                o.klass = k;
                o.field = f;
                o.type = type;
                R.owners.push_back(o);
            }
        }
    }
}

void scanPlayerish() {
    if (R.playerishScanned) return;
    R.playerishScanned = true;
    if (!api.image_get_class_count || !api.image_get_class) return;
    for (void* img : images()) {
        const size_t cc = api.image_get_class_count(img);
        if (cc == 0 || cc > 500000) continue;
        for (size_t i = 0; i < cc && R.playerish.size() < 48; i++) {
            void* k = api.image_get_class(img, i);
            if (!k) continue;
            if (k == R.kPlayer || k == R.kCharView || k == R.kPlayerManager) continue;
            const char* kn = className(k);
            if (!containsCI(kn, "player") && !containsCI(kn, "character")) continue;
            if (!isComponentClass(k)) continue;
            R.playerish.push_back(k);
        }
    }
}

void scanRecoil() {
    if (R.recoilScanned) return;
    R.recoilScanned = true;
    void* k = R.kRecoil;
    if (!k) k = findClassByNameContains("Recoil");
    if (!k) return;
    R.kRecoil = k;
    R.typeRecoil = typeObjectFor(k);
    R.nRecoil = 0;
    for (int i = 0; offsets::kRecoilFields[i] && R.nRecoil < 8; i++) {
        void* f = findFieldSingle(k, offsets::kRecoilFields[i]);
        if (!f) continue;
        if (fieldVType(f) != 2) continue;
        R.fRecoil[R.nRecoil++] = f;
    }
}

// ---- source discovery ------------------------------------------------------

struct Source {
    void* player = nullptr;
    void* host = nullptr;
};

void addSource(std::vector<Source>& sources, void* player, void* host) {
    if (!host) return;
    if (sources.size() >= 128) return;
    for (const Source& s : sources) {
        if (s.host == host) return;
        if (player && s.player == player) return;
    }
    Source s;
    s.player = player;
    s.host = host;
    sources.push_back(s);
}

void addFromComponent(std::vector<Source>& sources, void* comp) {
    if (!comp) return;
    if (R.playerIsComponent) {
        void* pb = nullptr;
        if (objClass(comp) == R.kPlayer) {
            pb = comp;
        } else {
            pb = getComponentOfType(comp, R.typePlayer);
        }
        if (!pb) return;
        addSource(sources, pb, pb);
    }
}

void collectSources(std::vector<Source>& sources) {
    const double now = nowSec();
    if (R.playerIsComponent && R.typePlayer) {
        void* arr = findObjectsArray(R.typePlayer);
        uint64_t cnt = arrayCount(arr);
        if (cnt > 0 && cnt <= 256) {
            for (uint64_t i = 0; i < cnt; i++) {
                void* pb = arrayAt(arr, i);
                if (pb) addSource(sources, pb, pb);
            }
        }
        if (sources.empty() && now - R.lastAllTry > 2.0) {
            R.lastAllTry = now;
            void* all = findObjectsAllArray(R.typePlayer);
            const uint64_t ac = arrayCount(all);
            if (ac > 0 && ac <= 512) {
                for (uint64_t i = 0; i < ac; i++) {
                    void* pb = arrayAt(all, i);
                    if (!pb || !objectActive(pb)) continue;
                    addSource(sources, pb, pb);
                }
            }
        }
    } else if (R.kPlayer) {
        if (!R.ownersScanned && now - R.lastMetaScan > 1.0) {
            R.lastMetaScan = now;
            scanOwners();
        }
        for (const OwnerRef& o : R.owners) {
            void* arr = findObjectsArray(o.type);
            uint64_t cnt = arrayCount(arr);
            if (cnt == 0 || cnt > 256) continue;
            for (uint64_t i = 0; i < cnt; i++) {
                void* comp = arrayAt(arr, i);
                if (!comp) continue;
                void* pb = nullptr;
                if (api.field_get_value) {
                    api.field_get_value(comp, o.field, &pb);
                } else if (api.field_get_offset) {
                    pb = mem::readOr<void*>((uintptr_t)comp + api.field_get_offset(o.field), nullptr);
                }
                if (pb) addSource(sources, pb, comp);
            }
        }
    }

    // Known player-side components: also collect from PlayerAnimationData and
    // PlayerStatisticData (they live on the same GameObject as the bindings).
    if (R.playerIsComponent) {
        void* extraTypes[2] = { R.typeCharView, R.typePlayerManager };
        for (int t = 0; t < 2; t++) {
            if (!extraTypes[t]) continue;
            void* arr = findObjectsArray(extraTypes[t]);
            const uint64_t cnt = arrayCount(arr);
            if (cnt == 0 || cnt > 256) continue;
            for (uint64_t i = 0; i < cnt; i++) {
                void* comp = arrayAt(arr, i);
                if (comp) addFromComponent(sources, comp);
            }
        }
    }

    if (sources.empty() && now - R.lastFallbackTry > 3.0) {
        R.lastFallbackTry = now;
        scanPlayerish();
        if (R.playerIsComponent) {
            for (void* k : R.playerish) {
                void* type = typeObjectFor(k);
                if (!type) continue;
                void* arr = findObjectsArray(type);
                const uint64_t cnt = arrayCount(arr);
                if (cnt == 0 || cnt > 256) continue;
                for (uint64_t i = 0; i < cnt; i++) {
                    void* comp = arrayAt(arr, i);
                    if (comp) addFromComponent(sources, comp);
                }
                if (!sources.empty()) break;
            }
        }
    }
}

// ---- camera / world-to-screen ---------------------------------------------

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

void applyNoRecoilLocked() {
    if (!R.kRecoil || !R.typeRecoil || R.nRecoil <= 0) return;
    if (!api.field_set_value) return;
    void* arr = findObjectsArray(R.typeRecoil);
    uint64_t count = arrayCount(arr);
    if (count == 0 || count > 64) return;
    for (uint64_t i = 0; i < count; i++) {
        void* rc = arrayAt(arr, i);
        if (!rc) continue;
        for (int k = 0; k < R.nRecoil; k++) {
            float zero = 0.0f;
            api.field_set_value(rc, R.fRecoil[k], &zero);
        }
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
    R.kGameObject = findUnityClass(offsets::kUnityGameObject);
    R.kResources = findUnityClass(offsets::kUnityResources);
    R.kRenderer = findUnityClass("Renderer");
    R.kMaterial = findUnityClass("Material");
    if (!R.kCamera || !R.kObject || !R.kComponent || !R.kTransform) return;

    R.kPlayer = nullptr;
    for (int i = 0; offsets::kPlayerClasses[i] && !R.kPlayer; i++) {
        R.kPlayer = findGameClass(offsets::kPlayerClasses[i]);
    }
    if (!R.kPlayer) return;
    R.playerIsComponent = isComponentClass(R.kPlayer);

    R.kBiped            = findGameClass(offsets::kBipedClass);
    R.kCharView         = findGameClass(offsets::kCharacterViewClass);
    R.kPlayerManager    = findGameClass(offsets::kPlayerManagerClass);
    R.kRecoil           = findGameClass(offsets::kRecoilClass);
    R.kWeaponController = findGameClass(offsets::kWeaponControllerClass);
    R.kCameraZoomer     = findGameClass(offsets::kCameraZoomerClass);

    R.miCamMain         = findMethod(R.kCamera, "get_main", 0);
    R.miW2S             = findMethod(R.kCamera, "WorldToScreenPoint", 1);
    R.miPixW            = findMethod(R.kCamera, "get_pixelWidth", 0);
    R.miPixH            = findMethod(R.kCamera, "get_pixelHeight", 0);
    R.miGetComponent    = findMethodHierarchy(R.kComponent, "GetComponent", 1);
    R.miGetComponents   = findMethodHierarchy(R.kComponent, "GetComponents", 1);
    R.miGoGetComponent  = findMethodHierarchy(R.kGameObject, "GetComponent", 1);
    R.miGoGetComponents = findMethodHierarchy(R.kGameObject, "GetComponents", 1);
    R.miGoGetActive     = findMethodHierarchy(R.kGameObject, "get_activeInHierarchy", 0);
    R.miGetGameObject   = findMethodHierarchy(R.kComponent, "get_gameObject", 0);
    R.miGetTransform    = findMethodHierarchy(R.kComponent, "get_transform", 0);
    R.miGetName         = findMethodHierarchy(R.kObject, "get_name", 0);
    R.miGetChildCount   = findMethodHierarchy(R.kTransform, "get_childCount", 0);
    R.miGetChild        = findMethodHierarchy(R.kTransform, "GetChild", 1);
    R.miGetPos          = findMethodHierarchy(R.kTransform, "get_position", 0);
    R.miGetRot          = findMethodHierarchy(R.kTransform, "get_rotation", 0);
    R.miSetRot          = findMethodHierarchy(R.kTransform, "set_rotation", 1);
    R.miGetFov          = findMethodHierarchy(R.kCamera, "get_fieldOfView", 0);
    R.miSetFov          = findMethodHierarchy(R.kCamera, "set_fieldOfView", 1);
    R.miFindObjects     = findMethodHierarchy(R.kObject, "FindObjectsOfType", 1);
    R.miFindByType2     = findMethodHierarchy(R.kObject, "FindObjectsByType", 2);
    R.miFindByType3     = findMethodHierarchy(R.kObject, "FindObjectsByType", 3);
    R.miFindAll         = R.kResources ? findMethodHierarchy(R.kResources, "FindObjectsOfTypeAll", 1) : nullptr;
    R.miGetCompInChildren = findMethodHierarchy(R.kComponent, "GetComponentsInChildren", 1);
    R.miGetRendererMaterial = R.kRenderer ? findMethodHierarchy(R.kRenderer, "get_material", 0) : nullptr;
    R.miGetMaterialColor = R.kMaterial ? findMethodHierarchy(R.kMaterial, "get_color", 0) : nullptr;
    R.miSetMaterialColor = R.kMaterial ? findMethodHierarchy(R.kMaterial, "set_color", 1) : nullptr;

    if (!R.miCamMain || !R.miW2S || !R.miPixW || !R.miPixH ||
        !R.miGetTransform || !R.miGetPos || !R.miGetRot || !R.miSetRot)
        return;
    if (!R.miFindObjects && !R.miFindByType2 && !R.miFindByType3) return;
    if (!api.runtime_invoke || !api.object_unbox) return;

    R.typePlayer = typeObjectFor(R.kPlayer);
    if (!R.typePlayer) return;
    R.typeComponent = typeObjectFor(R.kComponent);
    R.typeBiped = R.kBiped ? typeObjectFor(R.kBiped) : nullptr;
    R.typeRecoil = R.kRecoil ? typeObjectFor(R.kRecoil) : nullptr;
    R.typeCharView = R.kCharView ? typeObjectFor(R.kCharView) : nullptr;
    R.typePlayerManager = R.kPlayerManager ? typeObjectFor(R.kPlayerManager) : nullptr;
    R.typeCamera = typeObjectFor(R.kCamera);
    R.typeRenderer = R.kRenderer ? typeObjectFor(R.kRenderer) : nullptr;

    scanRecoil();

    R.resolved = true;
    updateSummary(nullptr);
}

// Read a bone world position through its cached Transform.
bool bonePos(const PlayerRecord& rec, int boneId, Vec3& out) {
    if (boneId < 0 || boneId >= BoneId::kBoneCount) return false;
    void* tr = rec.boneTr[boneId];
    if (!tr) return false;
    if (!invokeVec3(R.miGetPos, tr, nullptr, out)) return false;
    if (!isfinite(out.x) || !isfinite(out.y) || !isfinite(out.z)) return false;
    return true;
}

bool validPos(const Vec3& v) {
    if (!isfinite(v.x) || !isfinite(v.y) || !isfinite(v.z)) return false;
    if (fabsf(v.x) > 100000.0f || fabsf(v.y) > 100000.0f || fabsf(v.z) > 100000.0f) return false;
    return true;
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

bool anyFeatureEnabled() {
    if (gCfg.esp || gCfg.espBox || gCfg.espCorners || gCfg.espSkeleton ||
        gCfg.espHealth || gCfg.espArmor || gCfg.espName || gCfg.espWeapon ||
        gCfg.espDistance || gCfg.espHeadDot || gCfg.espSnapline ||
        gCfg.espOffscreen || gCfg.espSound || gCfg.espRadar || gCfg.showFov) return true;
    if (gCfg.aimbot || gCfg.aimAssist || gCfg.silentAim || gCfg.vectorAim ||
        gCfg.rage || gCfg.targetMarker) return true;
    if (gCfg.noRecoil || gCfg.removeRecoil || gCfg.rcs || gCfg.standaloneRcs) return true;
    if (gCfg.chamsEnemy || gCfg.chamsLocal || gCfg.chamsHands || gCfg.chamsGloves ||
        gCfg.chamsWeapon) return true;
    if (gCfg.nightMode || fabsf(gCfg.worldBrightness - 1.0f) > 0.01f) return true;
    if (gCfg.cameraFov > 1.0f) return true;
    return false;
}

void tick() {
    gEntities.clear();
    // Nothing switched on and the menu closed: the game is not touched at all
    // (no il2cpp calls, no managed allocations, no metadata lookups), so the
    // dylib stays completely quiet while the game starts and logs in.
    if (!anyFeatureEnabled() && !menu::isOpen()) return;
    if (!R.resolved) resolveLocked();
    // With everything switched off the game is not touched at all: no managed
    // calls, no allocations, nothing for the anti-cheat to notice.
    if (!anyFeatureEnabled()) return;
    screenScale();

    if (!R.resolved) return;

    const double now = nowSec();
    const bool aiming = gCfg.aimbot || gCfg.aimAssist || gCfg.silentAim ||
                        gCfg.vectorAim || gCfg.rage;
    const double interval = aiming ? 0.04 : (double)offsets::kCollectInterval;
    if (now - R.lastCollect < interval) {
        if ((gCfg.noRecoil || gCfg.removeRecoil || gCfg.rcs || gCfg.standaloneRcs) &&
            now - R.lastRecoil > offsets::kRecoilInterval) {
            R.lastRecoil = now;
            applyNoRecoilLocked();
        }
        return;
    }
    R.lastCollect = now;

    // --- camera -----------------------------------------------------------
    void* cam = invokeM(R.miCamMain, nullptr, nullptr);
    if (!cam && R.typeCamera) {
        void* arr = findObjectsArray(R.typeCamera);
        if (arrayCount(arr) > 0) cam = arrayAt(arr, 0);
    }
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
    if (gCfg.cameraFov > 1.0f && R.miSetFov) {
        float fov = gCfg.cameraFov;
        void* params[1] = { &fov };
        invokeM(R.miSetFov, cam, params);
    }

    // --- gather player objects ---------------------------------------------
    std::vector<Source> sources;
    sources.reserve(32);
    collectSources(sources);
    if (sources.empty()) {
        pruneRecords(now);
        return;
    }

    std::vector<Entity> list;
    list.reserve(16);
    std::vector<PlayerRecord*> listRecs;
    listRecs.reserve(16);

    void* localObj = nullptr;
    int localTeamVal = 0;
    bool localTeamKnown = false;

    for (const Source& src : sources) {
        if (list.size() >= (size_t)offsets::kMaxEntities) break;
        PlayerRecord* rec = getRecord(src.host, src.player, now);
        if (!rec || !rec->transform) continue;

        Vec3 rootPos;
        if (!invokeVec3(R.miGetPos, rec->transform, nullptr, rootPos)) continue;
        if (!validPos(rootPos)) continue;
        if (rootPos.x == 0.0f && rootPos.y == 0.0f && rootPos.z == 0.0f) continue;

        // property values
        float hp = 100.0f;
        bool haveHealth = false;
        float v = 0.0f;
        if (readProp(*rec, kPropHealth, v) && isfinite(v) && v >= 0.0f && v <= 100000.0f) {
            hp = v;
            haveHealth = true;
        }
        float maxHp = 100.0f;
        if (readProp(*rec, kPropMaxHealth, v) && isfinite(v) && v > 0.0f && v <= 100000.0f) {
            maxHp = v;
        }
        if (maxHp < hp) maxHp = hp > 0.0f ? hp : 100.0f;
        float armor = 0.0f;
        if (readProp(*rec, kPropArmor, v) && isfinite(v) && v >= 0.0f && v <= 100000.0f) {
            armor = v;
        }
        char playerName[32] = {};
        readPropString(*rec, kPropName, playerName, sizeof(playerName));
        bool dead = false;
        if (readProp(*rec, kPropDead, v) && isfinite(v) && v != 0.0f) dead = true;
        if (readProp(*rec, kPropAlive, v) && isfinite(v) && v == 0.0f) dead = true;
        if (haveHealth && hp <= 0.0f) dead = true;

        int team = 0;
        if (readProp(*rec, kPropTeam, v) && isfinite(v)) team = (int)lroundf(v);
        bool localFlag = false;
        if (readProp(*rec, kPropLocal, v) && isfinite(v) && v != 0.0f) localFlag = true;

        // key bones
        Vec3 pHead, pNeck, pChest, pSpine, pPelvis, pLFoot, pRFoot;
        const bool hasHeadBone = bonePos(*rec, kBoneHead, pHead) && validPos(pHead) &&
                                 !(pHead.x == 0.0f && pHead.y == 0.0f && pHead.z == 0.0f);
        const bool hasNeck = bonePos(*rec, kBoneNeck, pNeck) && validPos(pNeck);
        const bool hasChest = bonePos(*rec, kBoneChest, pChest) && validPos(pChest);
        const bool hasSpine = bonePos(*rec, kBoneSpine, pSpine) && validPos(pSpine);
        const bool hasPelvis = bonePos(*rec, kBonePelvis, pPelvis) && validPos(pPelvis);
        const bool hasLFoot = bonePos(*rec, kBoneLFoot, pLFoot) && validPos(pLFoot);
        const bool hasRFoot = bonePos(*rec, kBoneRFoot, pRFoot) && validPos(pRFoot);

        Vec3 head, feet, chest;
        if (!hasHeadBone) {
            // No skeleton bones: the player transform is at the feet.
            feet = rootPos;
            head = Vec3(feet.x, feet.y + offsets::kHeadHeight, feet.z);
            chest = Vec3(feet.x, feet.y + offsets::kChestHeight, feet.z);
        } else {
            head = pHead;
            bool feetSet = false;
            if (hasLFoot && hasRFoot) {
                feet = (pLFoot + pRFoot) * 0.5f;
                feetSet = true;
            }
            if (!feetSet) {
                const float dy = head.y - rootPos.y;
                const float dx = head.x - rootPos.x;
                const float dz = head.z - rootPos.z;
                const float dh = sqrtf(dx * dx + dz * dz);
                if (dy > 0.8f && dy < 2.4f && dh < 1.6f) {
                    feet = rootPos;
                    feetSet = true;
                }
            }
            if (!feetSet && hasPelvis && head.y > pPelvis.y + 0.2f) {
                // Hips are ~0.53 of the height, head ~0.93: extrapolate down.
                feet = pPelvis + (pPelvis - head) * 1.36f;
                feetSet = true;
            }
            if (!feetSet) {
                feet = Vec3(head.x, head.y - offsets::kBodyHeight, head.z);
            }
            if (feet.y > head.y - 0.3f) {
                feet = Vec3(head.x, head.y - offsets::kBodyHeight, head.z);
            }

            if (hasChest) {
                chest = pChest;
            } else if (hasSpine) {
                chest = Vec3(pSpine.x, pSpine.y + 0.15f, pSpine.z);
            } else if (hasPelvis) {
                chest = pPelvis + (head - pPelvis) * 0.62f;
            } else if (hasNeck) {
                chest = Vec3(pNeck.x, pNeck.y - 0.18f, pNeck.z);
            } else {
                chest = Vec3(head.x, head.y - 0.45f, head.z);
            }
        }

        const Vec3 center((head.x + feet.x) * 0.5f, (head.y + feet.y) * 0.5f,
                          (head.z + feet.z) * 0.5f);
        const float d = (center - R.camPos).length();
        if (d > offsets::kMaxCollectDist) continue;

        // Smoothed velocity for movement prediction / extrapolation.
        if (rec->lastCenterTime > 0.0) {
            const double pdt = now - rec->lastCenterTime;
            if (pdt > 0.004 && pdt < 0.5) {
                Vec3 inst = (center - rec->lastCenter) * (float)(1.0 / pdt);
                const float sp = inst.length();
                if (sp > 30.0f) inst = inst * (30.0f / sp);
                rec->velocity = rec->velocity * 0.45f + inst * 0.55f;
            }
        }
        rec->lastCenter = center;
        rec->lastCenterTime = now;

        Entity e;
        e.obj = rec->player ? rec->player : rec->host;
        e.feet = feet;
        e.head = head;
        e.chest = chest;
        e.dist = d;
        e.hp = hp;
        e.maxHp = maxHp;
        e.armor = armor;
        strlcpy(e.name, playerName, sizeof(e.name));
        e.velocity = rec->velocity;
        e.alive = !dead;
        e.team = team;

        e.onScreen = w2s(e.head, e.headScreen) &&
                     w2s(e.chest, e.chestScreen) &&
                     w2s(e.feet, e.feetScreen);

        if (gCfg.espSkeleton && rec->nBonesFound > 0) {
            for (int b = 0; b < BoneId::kBoneCount; b++) {
                if (!rec->boneTr[b]) continue;
                Vec3 bp;
                if (!bonePos(*rec, b, bp) || !validPos(bp)) continue;
                if (bp.x == 0.0f && bp.y == 0.0f && bp.z == 0.0f) continue;
                Vec2 bs;
                if (w2s(bp, bs)) {
                    e.bones[b] = bp;
                    e.bonesScreen[b] = bs;
                    e.bonesOnScreen[b] = true;
                    e.bonesMask[b] = true;
                }
            }
            if (e.bonesMask[BoneId::kBoneHead]) e.head = e.bones[BoneId::kBoneHead];
        }

        if (localFlag && !localObj) {
            localObj = e.obj;
            localTeamVal = e.team;
            localTeamKnown = true;
        }

        list.push_back(e);
        listRecs.push_back(rec);
    }

    if (list.empty()) {
        pruneRecords(now);
        return;
    }

    // Fallback local player detection: the camera sits at the local player's
    // head, so their feet are ~1.7 m below it — nearest entity wins.
    if (!localObj) {
        size_t best = SIZE_MAX;
        float bestD = 8.0f;
        for (size_t i = 0; i < list.size(); i++) {
            if (list[i].dist < bestD) {
                bestD = list[i].dist;
                best = i;
            }
        }
        if (best != SIZE_MAX) {
            localObj = list[best].obj;
            localTeamVal = list[best].team;
            localTeamKnown = true;
        }
    }
    R.localTeamValue = localTeamVal;
    R.localTeamKnown = localTeamKnown;

    for (const Entity& e : list) {
        if (localObj && e.obj == localObj) continue;
        if (!e.alive) continue;
        gEntities.push_back(e);
    }

    // Chams: tint enemy or local renderers; harmless when material access is
    // unavailable (nothing is touched then).
    const bool anyChams = gCfg.chamsEnemy || gCfg.chamsLocal || gCfg.chamsHands ||
                          gCfg.chamsGloves || gCfg.chamsWeapon;
    if (listRecs.size() == list.size() && !list.empty()) {
        Col4 chamCol;
        chamCol.r = gCfg.chamsR; chamCol.g = gCfg.chamsG; chamCol.b = gCfg.chamsB;
        chamCol.a = 1.0f;
        for (size_t i = 0; i < list.size() && i < listRecs.size(); i++) {
            const bool isLocal = (localObj && list[i].obj == localObj);
            bool enable;
            if (!anyChams) enable = false;
            else if (isLocal) enable = gCfg.chamsLocal || gCfg.chamsHands || gCfg.chamsGloves || gCfg.chamsWeapon;
            else enable = gCfg.chamsEnemy;
            applyChamsToRecord(*listRecs[i], enable, chamCol);
        }
    }

    if ((gCfg.noRecoil || gCfg.removeRecoil || gCfg.rcs || gCfg.standaloneRcs) &&
        now - R.lastRecoil > offsets::kRecoilInterval) {
        R.lastRecoil = now;
        applyNoRecoilLocked();
    }

    pruneRecords(now);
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
