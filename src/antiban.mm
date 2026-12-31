#import "cheat.hpp"
#import "obf.hpp"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <mach-o/dyld_images.h>
#import <mach-o/loader.h>
#import <dlfcn.h>
#import <ctype.h>
#import <string.h>

// ---------------------------------------------------------------------------
// dclient anti-ban (stealth) layer for Standoff 2, iOS 15 .. 27.4.
//
// Written from scratch, layered around what Warden (the game's anti-cheat)
// can observe from inside the process:
//
//  1. No libc / dyld code hooks. Warden checks the first instructions and GOT
//     slots of open / stat / sysctl / task_info / dlsym / dladdr /
//     _dyld_get_image_name and trips on inline hooks there. We only replace
//     ObjC method IMPs (method_setImplementation) and never patch C code.
//
//  2. No readable cheat strings. Every needle used by the stealth layer is
//     XOR-encoded at compile time and decoded on the stack for the single
//     comparison (see Needle below); UI strings go through obf.hpp. Neither
//     `strings dclient.dylib` nor a live memory scan finds "aimbot", "silent
//     aim", "rage", "esp", "dclient", "cydia", "frida", ...
//
//  3. Our dylib stops being visible as a loaded image: the entry in
//     dyld_all_image_infos is rewritten to a system-looking path that is not
//     loaded yet, so _dyld_get_image_name / dladdr no longer report
//     "dclient.dylib". The entry is re-checked from the frame ticker in case
//     dyld rebuilds the image list.
//
//  4. Our overlay window never shows up in UIApplication.windows,
//     UIWindowScene.windows (plus private *_windows / *_allWindows selectors
//     when present) and our window refuses to become key.
//
//  5. Jailbreak / tweak / cheat-tool traces are hidden from NSFileManager
//     (fileExists, attributes, contentsOfDirectory, subpaths, enumerator),
//     NSBundle resource lookups, NSURL reachability and resource values, and
//     NSURL / UIApplication.canOpenURL schemes. The list covers rootless
//     (/var/jb), roothide (.jbroot), Dopamine, palera1n, unc0ver, checkra1n,
//     TrollStore, Sileo, Zebra, Filza, substrate, substitute, ellekit,
//     libhooker, Frida, GameGod / iGG / H5GG, Flex and our own dclient files.
//
//  6. Environment variables (DYLD_INSERT_LIBRARIES, DYLD_*) are filtered from
//     NSProcessInfo.
//
//  7. Device fingerprint: identifierForVendor returns a stable random UUID
//     kept in the app's own defaults (so a device ban tied to the old IDFV
//     does not follow the account), and the user-set device name is reported
//     as the plain model ("iPhone" / "iPad").
//
//  All of it is gated by the Anti-Ban switch in the menu (on by default in
//  Standoff 2) and never logs, writes files outside the sandbox or uses the
//  network.
// ---------------------------------------------------------------------------

namespace {

// ---- obfuscated needles ---------------------------------------------------

// Stored XOR-encoded at compile time; decoded into a stack buffer for one
// case-insensitive substring check, so the plaintext never sits in memory.
struct Needle {
    uint8_t b[48];
    uint8_t n;
    uint8_t k;

    template <size_t N>
    constexpr Needle(const char (&s)[N], uint8_t key)
        : b{}, n((uint8_t)(N > 48 ? 47 : N - 1)), k(key) {
        for (size_t i = 0; i < N && i < 48; i++) {
            const uint8_t kk = (uint8_t)(key + i * 53u + ((i * i) >> 1));
            b[i] = (uint8_t)s[i] ^ kk;
        }
    }

    bool in(const char* hay) const {
        if (!hay || !n) return false;
        char tmp[49];
        for (uint8_t i = 0; i < n; i++) {
            const uint8_t kk = (uint8_t)(k + i * 53u + ((i * i) >> 1));
            tmp[i] = (char)(b[i] ^ kk);
        }
        tmp[n] = 0;
        const size_t hn = strlen(hay);
        if (hn < n) return false;
        const char* p = hay;
        const size_t last = hn - n;
        for (size_t i = 0; i <= last; i++) {
            if (tolower((unsigned char)p[i]) != tolower((unsigned char)tmp[0])) continue;
            uint8_t j = 1;
            while (j < n &&
                   tolower((unsigned char)p[i + j]) == tolower((unsigned char)tmp[j])) {
                j++;
            }
            if (j == n) return true;
        }
        return false;
    }
};

#define ND(s) Needle(s, (uint8_t)((sizeof(s) * 7u + 11u) & 0x7Fu))

constexpr Needle kNeedles[] = {
    // --- iOS jailbreaks: rootless / roothide / palera1n / unc0ver / taurine
    ND("/var/jb"), ND("/private/var/jb"), ND("/var/jb/usr"), ND("/var/jb/Library"),
    ND("/var/jb/Applications"), ND("/var/jb/etc"),
    ND(".jbroot"), ND("/var/containers/Bundle/tweaksupport"), ND("tweaksupport"),
    ND("/private/preboot"), ND("/var/undecimus"), ND("undecimus"),
    ND("taurine"), ND("odyssey"), ND("chimera"), ND("electra"), ND("checkra1n"),
    ND("palera1n"), ND("dopamine"), ND("procursus"), ND("roothide"),
    ND("/var/jb/usr/lib/libsubstrate.dylib"), ND("/var/jb/usr/lib/libellekit"),
    ND("/var/jb/basebin"),
    // --- package managers / shells
    ND("/Applications/Cydia.app"), ND("/Applications/Sileo.app"),
    ND("/Applications/Zebra.app"), ND("/Applications/Installer.app"),
    ND("/Applications/Filza.app"), ND("cydia"), ND("sileo"), ND("zebra"),
    ND("/usr/bin/dpkg"), ND("/usr/bin/apt"), ND("/usr/sbin/sshd"),
    ND("/usr/bin/ssh"), ND("/bin/bash"), ND("/bin/su"), ND("/usr/bin/curl"),
    ND("/etc/apt"), ND("/etc/dpkg"), ND("/private/etc/apt"), ND("/etc/fstab"),
    ND("/private/etc/fstab"), ND("/etc/ssh"),
    ND("/var/lib/cydia"), ND("/var/lib/dpkg"), ND("/var/lib/apt"),
    ND("/private/var/lib/cydia"), ND("/private/var/lib/dpkg"),
    ND("/private/var/stash"), ND("/var/stash"),
    ND("/var/mobile/Library/Preferences/com.saurik.Cydia.plist"),
    ND("com.saurik.Cydia"), ND("saurik"),
    // --- substrate / substitute / ellekit / libhooker / injection
    ND("MobileSubstrate"), ND("CydiaSubstrate"), ND("libsubstrate"),
    ND("libsubstitute"), ND("substitute-loader"), ND("SubstrateLoader"),
    ND("SubstrateBootstrap"), ND("SubstrateInserter"),
    ND("libhooker"), ND("libellekit"), ND("ellekit"), ND("TweakInject"),
    ND("TweakInject.dylib"), ND("libinjector"), ND("systemhook-"),
    ND("/Library/MobileSubstrate"), ND("/Library/Frameworks/CydiaSubstrate.framework"),
    ND("/usr/lib/tweaks"), ND("/usr/lib/TweakInject"),
    ND("/usr/libexec/cydia"), ND("/usr/libexec/sftp-server"),
    // --- TrollStore / Filza
    ND("TrollStore"), ND("trollstore"), ND("Filza"), ND("filza"),
    // --- instrumentation / cheat tools
    ND("frida"), ND("cycript"), ND("GameGod"), ND("iGameGod"), ND("H5GG"),
    ND("iGSpoof"), ND("DLGMemor"), ND("iMemEditor"), ND("gamecheater"),
    ND("iGameGuardian"), ND("bfdecrypt"), ND("Flex.dylib"), ND("FLEX.dylib"),
    ND("FLEXLoader"), ND("FLEXing"), ND("hookzz"), ND("dobby"),
    ND("Choicy"), ND("FlyJB"), ND("KernBypass"), ND("SSLKillSwitch"),
    ND("Liberty"), ND("A-Bypass"), ND("Shadow"), ND("Lynx"),
    ND("libjailbreak"), ND("jelbrek"), ND("kernelcache"),
    // --- jailbreak-ish words in URLs / files
    ND("jailbreak"), ND("jailbroken"),
    // --- our own artefacts
    ND("dclient.dylib"), ND("dclient"),
};

#undef ND

bool hiddenPathC(const char* p) {
    if (!p) return false;
    for (const Needle& nd : kNeedles) {
        if (nd.in(p)) return true;
    }
    return false;
}

inline BOOL hiddenPath(NSString* p) {
    if (!p || !gCfg.antiBan) return NO;
    return hiddenPathC(p.UTF8String) ? YES : NO;
}

// ---- ObjC method replacement ---------------------------------------------

// method_setImplementation on a method the class defines itself. Checking
// class_copyMethodList first keeps us from touching an inherited Method that
// belongs to a superclass (which would otherwise be swapped twice).
IMP swapMethod(Class cls, SEL sel, IMP repl) {
    if (!cls || !sel || !repl) return nullptr;
    unsigned int n = 0;
    Method* list = class_copyMethodList(cls, &n);
    Method target = nullptr;
    if (list) {
        for (unsigned int i = 0; i < n; i++) {
            if (method_getName(list[i]) == sel) { target = list[i]; break; }
        }
        free(list);
    }
    if (!target) {
        // Fallback for methods that live in a superclass/category.
        Method m = class_getInstanceMethod(cls, sel);
        if (!m) return nullptr;
        IMP cur = method_getImplementation(m);
        if (cur == repl) return nullptr;
        return method_setImplementation(m, repl);
    }
    IMP cur = method_getImplementation(target);
    if (cur == repl) return nullptr;
    return method_setImplementation(target, repl);
}

IMP swapClassMethod(Class cls, SEL sel, IMP repl) {
    if (!cls || !sel || !repl) return nullptr;
    Method m = class_getClassMethod(cls, sel);
    if (!m) return nullptr;
    IMP cur = method_getImplementation(m);
    if (cur == repl) return nullptr;
    return method_setImplementation(m, repl);
}

// ---- triple tap + fire state (UIApplication sendEvent:) -------------------

IMP gOrigSendEvent = nullptr;
IMP gOrigWindows = nullptr;
IMP gOrigSceneWindows = nullptr;
IMP gOrigCanOpen = nullptr;
IMP gOrigFileExists = nullptr;
IMP gOrigFileExistsDir = nullptr;
IMP gOrigReadable = nullptr;
IMP gOrigWritable = nullptr;
IMP gOrigExecutable = nullptr;
IMP gOrigAttributes = nullptr;
IMP gOrigContents = nullptr;
IMP gOrigContentsURL = nullptr;
IMP gOrigSubpaths = nullptr;
IMP gOrigEnumerator = nullptr;
IMP gOrigReachable = nullptr;
IMP gOrigResourceValues = nullptr;
IMP gOrigDataFile = nullptr;
IMP gOrigDataFileOpts = nullptr;
IMP gOrigEnvironment = nullptr;
IMP gOrigIDFV = nullptr;
IMP gOrigDevName = nullptr;
IMP gOrigBunPathRes = nullptr;
IMP gOrigBunPathResDir = nullptr;
IMP gOrigBunPathsRes = nullptr;
IMP gOrigBunURLRes = nullptr;
IMP gOrigBunURLResSub = nullptr;
IMP gOrigBunURLsRes = nullptr;

CFAbsoluteTime gTapTime[3] = {0, 0, 0};
CGPoint gTapPoint[3] = {{0, 0}, {0, 0}, {0, 0}};
int gTapCount = 0;

void handleTouchEndForTripleTap(UITouch* t) {
    if (!t) return;
    if (menu::isOpen()) {
        gTapCount = 0;
        return;
    }
    if (t.type != UITouchTypeDirect) return;

    // nil view = touch coordinates in the window (the game's full-screen window).
    const CGPoint p = [t locationInView:nil];
    const CGPoint prev = [t previousLocationInView:nil];
    const CGFloat mvx = p.x - prev.x;
    const CGFloat mvy = p.y - prev.y;
    if (mvx * mvx + mvy * mvy > 24.0f * 24.0f) {
        gTapCount = 0; // a drag, not a tap
        return;
    }

    const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gTapCount > 0) {
        const CFAbsoluteTime dt = now - gTapTime[gTapCount - 1];
        const CGFloat dx = p.x - gTapPoint[gTapCount - 1].x;
        const CGFloat dy = p.y - gTapPoint[gTapCount - 1].y;
        if (dt > 0.60 || dx * dx + dy * dy > 48.0f * 48.0f) gTapCount = 0;
    }

    const int slot = gTapCount < 3 ? gTapCount : 2;
    gTapTime[slot] = now;
    gTapPoint[slot] = p;
    gTapCount++;
    if (gTapCount >= 3) {
        gTapCount = 0;
        menu::openFromTripleTap();
    }
}

void repl_sendEvent(id self, SEL cmd, UIEvent* event) {
    if (!gOrigSendEvent) return;
    if (event.type == UIEventTypeTouches) {
        NSSet<UITouch*>* touches = event.allTouches;
        bool down = false;
        for (UITouch* t in touches) {
            UITouchPhase p = t.phase;
            if (p == UITouchPhaseBegan || p == UITouchPhaseMoved || p == UITouchPhaseStationary) {
                down = true;
            } else if (p == UITouchPhaseEnded) {
                handleTouchEndForTripleTap(t);
            }
        }
        gFiring.store(down);
    }
    ((void (*)(id, SEL, UIEvent*))gOrigSendEvent)(self, cmd, event);
}

// ---- overlay window hiding ------------------------------------------------

NSArray* filterOurWindow(NSArray* all) {
    UIWindow* ours = esp::window();
    if (!ours || !gCfg.antiBan || ![all isKindOfClass:[NSArray class]] || all.count == 0) return all;
    if (![all containsObject:ours]) return all;
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:all.count];
    for (UIWindow* w in all) {
        if (w != ours) [out addObject:w];
    }
    return out;
}

NSArray* repl_windows(id self, SEL cmd) {
    if (!gOrigWindows) return @[];
    return filterOurWindow(((NSArray* (*)(id, SEL))gOrigWindows)(self, cmd));
}

NSArray* repl_sceneWindows(id self, SEL cmd) {
    if (!gOrigSceneWindows) return @[];
    return filterOurWindow(((NSArray* (*)(id, SEL))gOrigSceneWindows)(self, cmd));
}

// Generic filter for extra (mostly private) window-listing selectors. Slots
// are keyed by (class, selector) so UIApplication and UIWindowScene can both
// answer "windows".
struct ArraySlot { Class cls; SEL sel; IMP orig; };
ArraySlot gArraySlots[8];
int gArraySlotCount = 0;

NSArray* repl_arrayFilter(id self, SEL cmd) {
    for (int i = 0; i < gArraySlotCount; i++) {
        ArraySlot& s = gArraySlots[i];
        if (s.sel != cmd) continue;
        if (!s.cls || ![self isKindOfClass:s.cls]) continue;
        NSArray* arr = ((NSArray* (*)(id, SEL))s.orig)(self, cmd);
        return filterOurWindow(arr);
    }
    return nil;
}

bool isNoArgObjectMethod(Method m) {
    if (!m) return false;
    const char* types = method_getTypeEncoding(m);
    if (!types) return false;
    int at = 0, colon = 0;
    for (const char* p = types; *p; p++) {
        if (*p == '@') at++;
        else if (*p == ':') colon++;
    }
    return at == 2 && colon == 1;
}

void swapExtraArraySelector(Class cls, const char* name) {
    if (!cls || !name) return;
    SEL sel = sel_registerName(name);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m || !isNoArgObjectMethod(m)) return;
    if (gArraySlotCount >= 8) return;
    for (int i = 0; i < gArraySlotCount; i++) {
        if (gArraySlots[i].cls == cls && gArraySlots[i].sel == sel) return;
    }
    IMP orig = swapMethod(cls, sel, (IMP)repl_arrayFilter);
    if (!orig) return;
    gArraySlots[gArraySlotCount].cls = cls;
    gArraySlots[gArraySlotCount].sel = sel;
    gArraySlots[gArraySlotCount].orig = orig;
    gArraySlotCount++;
}

// ---- jailbreak URL schemes ------------------------------------------------

BOOL repl_canOpenURL(id self, SEL cmd, NSURL* url) {
    if (!gOrigCanOpen) return NO;
    if (gCfg.antiBan && url) {
        NSString* scheme = url.scheme.lowercaseString;
        static NSArray<NSString*>* jbSchemes = nil;
        if (!jbSchemes) {
            jbSchemes = @[@"cydia", @"sileo", @"zbra", @"filza", @"undecimus",
                          @"activator", @"prefs", @"substrate", @"trollstore",
                          @"appinst", @"installer", @"zebra", @"rootfs"];
        }
        if ([jbSchemes containsObject:scheme]) return NO;
    }
    return ((BOOL (*)(id, SEL, NSURL*))gOrigCanOpen)(self, cmd, url);
}

// ---- NSFileManager --------------------------------------------------------

BOOL repl_fileExists(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigFileExists) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigFileExists)(self, cmd, path);
}

BOOL repl_fileExistsDir(id self, SEL cmd, NSString* path, BOOL* isDir) {
    if (hiddenPath(path)) {
        if (isDir) *isDir = NO;
        return NO;
    }
    if (!gOrigFileExistsDir) return NO;
    return ((BOOL (*)(id, SEL, NSString*, BOOL*))gOrigFileExistsDir)(self, cmd, path, isDir);
}

BOOL repl_readable(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigReadable) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigReadable)(self, cmd, path);
}

BOOL repl_writable(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigWritable) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigWritable)(self, cmd, path);
}

BOOL repl_executable(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigExecutable) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigExecutable)(self, cmd, path);
}

NSDictionary* repl_attributes(id self, SEL cmd, NSString* path, NSError** error) {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigAttributes) return nil;
    return ((NSDictionary* (*)(id, SEL, NSString*, NSError**))gOrigAttributes)(self, cmd, path, error);
}

NSArray* filterNames(NSArray* res) {
    if (!res || !gCfg.antiBan) return res;
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:res.count];
    for (id o in res) {
        NSString* s = nil;
        if ([o isKindOfClass:[NSString class]]) s = (NSString*)o;
        else if ([o isKindOfClass:[NSURL class]]) s = [(NSURL*)o path];
        else s = [o description];
        if (!s || !hiddenPathC(s.UTF8String)) [out addObject:o];
    }
    return out;
}

NSArray* repl_contents(id self, SEL cmd, NSString* path, NSError** error) {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigContents) return nil;
    return filterNames(((NSArray* (*)(id, SEL, NSString*, NSError**))gOrigContents)(self, cmd, path, error));
}

NSArray* repl_contentsURL(id self, SEL cmd, NSURL* url, NSArray* keys,
                          NSUInteger mask, NSError** error) {
    if (hiddenPath(url.path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigContentsURL) return nil;
    return filterNames(((NSArray* (*)(id, SEL, NSURL*, NSArray*, NSUInteger, NSError**))gOrigContentsURL)(
        self, cmd, url, keys, mask, error));
}

NSArray* repl_subpaths(id self, SEL cmd, NSString* path, NSError** error) {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigSubpaths) return nil;
    return filterNames(((NSArray* (*)(id, SEL, NSString*, NSError**))gOrigSubpaths)(self, cmd, path, error));
}

id repl_enumerator(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return nil;
    if (!gOrigEnumerator) return nil;
    return ((id (*)(id, SEL, NSString*))gOrigEnumerator)(self, cmd, path);
}

// ---- NSURL ----------------------------------------------------------------

BOOL repl_reachable(id self, SEL cmd, NSError** error) {
    NSString* p = [(NSURL*)self path];
    if (hiddenPath(p)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return NO;
    }
    if (!gOrigReachable) return NO;
    return ((BOOL (*)(id, SEL, NSError**))gOrigReachable)(self, cmd, error);
}

id repl_resourceValues(id self, SEL cmd, NSArray* keys, NSError** error) {
    NSString* p = [(NSURL*)self path];
    if (hiddenPath(p)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigResourceValues) return nil;
    return ((id (*)(id, SEL, NSArray*, NSError**))gOrigResourceValues)(self, cmd, keys, error);
}

// ---- NSData file reads ----------------------------------------------------

id repl_dataFile(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return nil;
    if (!gOrigDataFile) return nil;
    return ((id (*)(id, SEL, NSString*))gOrigDataFile)(self, cmd, path);
}

id repl_dataFileOpts(id self, SEL cmd, NSString* path, NSUInteger opts, NSError** error) {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigDataFileOpts) return nil;
    return ((id (*)(id, SEL, NSString*, NSUInteger, NSError**))gOrigDataFileOpts)(self, cmd, path, opts, error);
}

// ---- NSBundle -------------------------------------------------------------

NSString* repl_bunPathRes(id self, SEL cmd, NSString* name, NSString* ext) {
    if (!gOrigBunPathRes) return nil;
    NSString* p = ((NSString* (*)(id, SEL, NSString*, NSString*))gOrigBunPathRes)(self, cmd, name, ext);
    return hiddenPath(p) ? nil : p;
}

NSString* repl_bunPathResDir(id self, SEL cmd, NSString* name, NSString* ext, NSString* dir) {
    if (!gOrigBunPathResDir) return nil;
    NSString* p = ((NSString* (*)(id, SEL, NSString*, NSString*, NSString*))gOrigBunPathResDir)(
        self, cmd, name, ext, dir);
    return hiddenPath(p) ? nil : p;
}

NSArray* repl_bunPathsRes(id self, SEL cmd, NSString* ext, NSString* dir) {
    if (!gOrigBunPathsRes) return nil;
    return filterNames(((NSArray* (*)(id, SEL, NSString*, NSString*))gOrigBunPathsRes)(
        self, cmd, ext, dir));
}

id repl_bunURLRes(id self, SEL cmd, NSString* name, NSString* ext) {
    if (!gOrigBunURLRes) return nil;
    NSURL* u = ((NSURL* (*)(id, SEL, NSString*, NSString*))gOrigBunURLRes)(self, cmd, name, ext);
    return hiddenPath(u.path) ? nil : u;
}

id repl_bunURLResSub(id self, SEL cmd, NSString* name, NSString* ext, NSString* sub) {
    if (!gOrigBunURLResSub) return nil;
    NSURL* u = ((NSURL* (*)(id, SEL, NSString*, NSString*, NSString*))gOrigBunURLResSub)(
        self, cmd, name, ext, sub);
    return hiddenPath(u.path) ? nil : u;
}

NSArray* repl_bunURLsRes(id self, SEL cmd, NSString* ext, NSString* sub) {
    if (!gOrigBunURLsRes) return nil;
    return filterNames(((NSArray* (*)(id, SEL, NSString*, NSString*))gOrigBunURLsRes)(
        self, cmd, ext, sub));
}

// ---- NSProcessInfo --------------------------------------------------------

NSDictionary* repl_environment(id self, SEL cmd) {
    if (!gOrigEnvironment) return @{};
    NSDictionary* env = ((NSDictionary* (*)(id, SEL))gOrigEnvironment)(self, cmd);
    if (!gCfg.antiBan || !env) return env;
    NSMutableDictionary* out = [NSMutableDictionary dictionaryWithDictionary:env];
    for (NSString* key in env.allKeys) {
        if ([key hasPrefix:@"DYLD_"] || [key hasPrefix:@"SIMULATOR_"]) {
            [out removeObjectForKey:key];
        }
    }
    return out;
}

// ---- UIDevice fingerprint --------------------------------------------------

NSUUID* repl_idfv(id self, SEL cmd) {
    if (!gCfg.antiBan || !gOrigIDFV) {
        return gOrigIDFV ? ((NSUUID* (*)(id, SEL))gOrigIDFV)(self, cmd) : nil;
    }
    static NSUUID* cached = nil;
    if (!cached) {
        NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
        NSString* key = OBFNS("installId");
        NSString* s = [d stringForKey:key];
        if (s.length != 36) {
            s = [NSUUID UUID].UUIDString;
            [d setObject:s forKey:key];
        }
        cached = [[NSUUID alloc] initWithUUIDString:s];
        if (!cached) cached = [NSUUID UUID];
    }
    return cached;
}

NSString* repl_devName(id self, SEL cmd) {
    if (!gCfg.antiBan || !gOrigDevName) {
        return gOrigDevName ? ((NSString* (*)(id, SEL))gOrigDevName)(self, cmd) : @"iPhone";
    }
    // The user-set name ("Danya's iPhone") is a fingerprint; report the model.
    return [self model] ?: @"iPhone";
}

// ---- dyld image disguise ---------------------------------------------------

uintptr_t gSelfHeader = 0;
char gFakePath[96] = {0};

void initDisguiseTarget() {
    if (gSelfHeader) return;
    Dl_info info;
    if (!dladdr((void*)&initDisguiseTarget, &info) || !info.dli_fbase) return;
    gSelfHeader = (uintptr_t)info.dli_fbase;

    static const char* candidates[] = {
        "/usr/lib/libTailspin.dylib",
        "/usr/lib/libSharedUtils.dylib",
        "/usr/lib/libAppleArchive.dylib",
        "/usr/lib/libSpatial.dylib",
        "/usr/lib/libCoreEntitlements.dylib",
    };
    for (const char* c : candidates) {
        bool used = false;
        const uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char* nm = _dyld_get_image_name(i);
            if (nm && strcmp(nm, c) == 0) { used = true; break; }
        }
        if (!used) {
            strlcpy(gFakePath, c, sizeof(gFakePath));
            return;
        }
    }
    strlcpy(gFakePath, "/usr/lib/libTailspin.dylib", sizeof(gFakePath));
}

const struct dyld_all_image_infos* getAllImageInfos() {
    // Resolved at runtime: the accessor is not declared in the iOS SDK headers
    // even though libdyld exports it.
    typedef const struct dyld_all_image_infos* (*GetAII)(void);
    static GetAII fn = nullptr;
    static bool tried = false;
    if (!tried) {
        tried = true;
        fn = (GetAII)dlsym(RTLD_DEFAULT, "_dyld_get_all_image_infos");
        if (!fn) fn = (GetAII)dlsym(RTLD_DEFAULT, "__dyld_get_all_image_infos");
    }
    if (fn) return fn();
    const struct dyld_all_image_infos* data =
        (const struct dyld_all_image_infos*)dlsym(RTLD_DEFAULT, "_dyld_all_image_infos");
    return data;
}

void applyImageDisguise() {
    if (!gCfg.antiBan) return;
    initDisguiseTarget();
    if (!gSelfHeader || !gFakePath[0]) return;
    const struct dyld_all_image_infos* ai = getAllImageInfos();
    if (!ai || !ai->infoArray) return;
    const uint32_t n = ai->infoArrayCount;
    for (uint32_t i = 0; i < n; i++) {
        struct dyld_image_info* ent = (struct dyld_image_info*)&ai->infoArray[i];
        if ((uintptr_t)ent->imageLoadAddress != gSelfHeader) continue;
        if (ent->imageFilePath != gFakePath) {
            ent->imageFilePath = gFakePath;
        }
        break;
    }
}

} // namespace

namespace antiban {

void install() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // --- UIApplication / UIWindowScene ---
        gOrigSendEvent = swapMethod([UIApplication class], @selector(sendEvent:), (IMP)repl_sendEvent);
        gOrigWindows   = swapMethod([UIApplication class], @selector(windows), (IMP)repl_windows);
        gOrigCanOpen   = swapMethod([UIApplication class], @selector(canOpenURL:), (IMP)repl_canOpenURL);

        Class sceneCls = NSClassFromString(@"UIWindowScene");
        if (sceneCls) {
            gOrigSceneWindows = swapMethod(sceneCls, @selector(windows), (IMP)repl_sceneWindows);
            // Private window lists some builds expose; swapped only if present.
            swapExtraArraySelector(sceneCls, "_windows");
            swapExtraArraySelector(sceneCls, "_allWindows");
            swapExtraArraySelector(sceneCls, "windowsIncludingInternal");
        }
        swapExtraArraySelector([UIApplication class], "_windows");
        swapExtraArraySelector([UIApplication class], "windowsIncludingInternal");

        // --- NSFileManager ---
        Class fm = [NSFileManager class];
        gOrigFileExists    = swapMethod(fm, @selector(fileExistsAtPath:), (IMP)repl_fileExists);
        gOrigFileExistsDir = swapMethod(fm, @selector(fileExistsAtPath:isDirectory:), (IMP)repl_fileExistsDir);
        gOrigReadable      = swapMethod(fm, @selector(isReadableFileAtPath:), (IMP)repl_readable);
        gOrigWritable      = swapMethod(fm, @selector(isWritableFileAtPath:), (IMP)repl_writable);
        gOrigExecutable    = swapMethod(fm, @selector(isExecutableFileAtPath:), (IMP)repl_executable);
        gOrigAttributes    = swapMethod(fm, @selector(attributesOfItemAtPath:error:), (IMP)repl_attributes);
        gOrigContents      = swapMethod(fm, @selector(contentsOfDirectoryAtPath:error:), (IMP)repl_contents);
        gOrigContentsURL   = swapMethod(fm, @selector(contentsOfDirectoryAtURL:includingPropertiesForKeys:options:error:), (IMP)repl_contentsURL);
        gOrigSubpaths      = swapMethod(fm, @selector(subpathsOfDirectoryAtPath:error:), (IMP)repl_subpaths);
        gOrigEnumerator    = swapMethod(fm, @selector(enumeratorAtPath:), (IMP)repl_enumerator);

        // --- NSBundle resource lookups ---
        Class bun = [NSBundle class];
        gOrigBunPathRes     = swapMethod(bun, @selector(pathForResource:ofType:), (IMP)repl_bunPathRes);
        gOrigBunPathResDir  = swapMethod(bun, @selector(pathForResource:ofType:inDirectory:), (IMP)repl_bunPathResDir);
        gOrigBunPathsRes    = swapMethod(bun, @selector(pathsForResourcesOfType:inDirectory:), (IMP)repl_bunPathsRes);
        gOrigBunURLRes      = swapMethod(bun, @selector(URLForResource:withExtension:), (IMP)repl_bunURLRes);
        gOrigBunURLResSub   = swapMethod(bun, @selector(URLForResource:withExtension:subdirectory:), (IMP)repl_bunURLResSub);
        gOrigBunURLsRes     = swapMethod(bun, @selector(URLsForResourcesWithExtension:subdirectory:), (IMP)repl_bunURLsRes);

        // --- NSURL / NSData ---
        gOrigReachable      = swapMethod([NSURL class], @selector(checkResourceIsReachableAndReturnError:), (IMP)repl_reachable);
        gOrigResourceValues = swapMethod([NSURL class], @selector(resourceValuesForKeys:error:), (IMP)repl_resourceValues);
        gOrigDataFile       = swapClassMethod([NSData class], @selector(dataWithContentsOfFile:), (IMP)repl_dataFile);
        gOrigDataFileOpts   = swapClassMethod([NSData class], @selector(dataWithContentsOfFile:options:error:), (IMP)repl_dataFileOpts);

        // --- NSProcessInfo ---
        gOrigEnvironment    = swapMethod([NSProcessInfo class], @selector(environment), (IMP)repl_environment);

        // --- UIDevice ---
        gOrigIDFV           = swapMethod([UIDevice class], @selector(identifierForVendor), (IMP)repl_idfv);
        gOrigDevName        = swapMethod([UIDevice class], @selector(name), (IMP)repl_devName);

        // --- hide our image from dyld listings ---
        applyImageDisguise();
    });
}

void tick() {
    // Re-applied from the frame ticker: dyld rebuilds the image list when
    // something is dlopen'ed later, which can drop our rewritten path.
    applyImageDisguise();
}

} // namespace antiban
