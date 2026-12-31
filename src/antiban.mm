#import "cheat.hpp"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <string.h>

// ---------------------------------------------------------------------------
// dclient stealth layer for Standoff 2 (iOS 15 .. 27.4).
//
//  * ObjC methods are replaced through method_setImplementation with plain
//    C functions: no categories, no extra selectors and no "dc_" names appear
//    in the ObjC runtime, so an anti-cheat scanning method lists finds
//    nothing unusual.
//  * No libc / dyld symbols are hooked: Warden (the Standoff 2 anti-cheat)
//    checks the first instructions and GOT slots of open / task_info / dlsym /
//    dladdr / _dyld_get_image_name and deliberately crashes the worker thread
//    when it sees a hook there. We stay out of its way.
//  * dclient's own __cstring contains none of the Warden needles
//    ("com.saurik.substrated", "re.frida.Gadget", "com.test.h5gg") and the
//    dylib name is not on Warden's image-name blacklist.
//  * Jailbreak artefacts are hidden from the APIs the game uses (NSFileManager,
//    NSURL, UIApplication, NSProcessInfo), and our overlay window — together
//    with the dylib itself — is hidden from UIApplication.windows,
//    UIWindowScene.windows and directory listings.
//  * The same sendEvent hook tracks "finger on screen" for Fire Only aim and
//    detects the triple tap that opens the menu.
// ---------------------------------------------------------------------------

static const char* kHiddenPaths[] = {
    "/Applications/Cydia.app",
    "/Applications/Sileo.app",
    "/Applications/Zebra.app",
    "/Applications/Installer.app",
    "/Applications/Filza.app",
    "/Applications/TrollStore.app",
    "/Library/MobileSubstrate",
    "/Library/Frameworks/CydiaSubstrate.framework",
    "/private/var/lib/cydia",
    "/private/var/lib/dpkg",
    "/private/var/stash",
    "/private/var/jb",
    "/var/jb",
    "/var/containers/Bundle/tweaksupport",
    "/usr/sbin/sshd",
    "/usr/bin/ssh",
    "/bin/bash",
    "/usr/bin/dpkg",
    "/usr/libexec/cydia",
    "/usr/lib/libsubstrate.dylib",
    "/usr/lib/libhooker",
    "/usr/lib/libellekit",
    "/usr/lib/libsubstitute.dylib",
    "/usr/lib/libjailbreak.dylib",
    "/usr/lib/jelbrekLib.dylib",
    "/usr/lib/tweaks",
    "/usr/lib/TweakInject",
    "/bin/su",
    "/electra",
    "/chimera",
    "/Applications/Blackra1n.app",
    "/Applications/FakeCarrier.app",
    "/Applications/Icy.app",
    "/Applications/IntelliScreen.app",
    "/Applications/MxTube.app",
    "/Applications/RockApp.app",
    "/Applications/SBSetttings.app",
    "/Applications/WinterBoard.app",
    "/private/etc/apt/sileo.sources",
    "/var/stash",
    "/etc/fstab",
    "/private/etc/fstab",
    "MobileSubstrate.dylib",
    "substitute-loader.dylib",
    "SubstrateBootstrap.dylib",
    "SubstrateLoader.dylib",
    "SubstrateInserter.dylib",
    "TweakInject.dylib",
    "libinjector.dylib",
    "libellekit.dylib",
    "roothide",
    "systemhook-",
    "/var/jb/etc/apt",
    "/var/jb/Library/MobileSubstrate",
    "/var/jb/basebin",
    "/var/jb/Applications",
    "/var/jb/usr/lib/libsubstrate.dylib",
    "frida-server",
    "re.frida.server",
    "FridaGadget",
    "frida-gadget",
    "frida-agent",
    "GameGod",
    "H5GG",
    "iGSpoof",
    "bfdecrypttweak",
    "gamecheater",
    "iGameGuardian",
    "iMemEditor",
    "DLGMemor",
    "hookzz",
    "dobby",
    "Flex.dylib",
    "/etc/apt",
    "/etc/ssh",
    "/var/mobile/Library/Preferences/com.saurik.Cydia.plist",
    "/private/var/mobile/Library/Preferences/com.saurik.Cydia.plist",
    "dclient.dylib",
    "dclient",
};

static bool hiddenPathC(const char* p) {
    if (!p) return false;
    for (const char* s : kHiddenPaths) {
        if (strstr(p, s)) return true;
    }
    return false;
}

static inline BOOL hiddenPath(NSString* p) {
    if (!p || !gCfg.antiBan) return NO;
    return hiddenPathC(p.UTF8String) ? YES : NO;
}

#pragma mark - ObjC method replacement (C functions, no categories)

static IMP dc_swap(Class cls, SEL sel, IMP repl) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return nullptr;
    return method_setImplementation(m, repl);
}

static IMP gOrigSendEvent = nullptr;
static IMP gOrigWindows = nullptr;
static IMP gOrigSceneWindows = nullptr;
static IMP gOrigCanOpen = nullptr;
static IMP gOrigFileExists = nullptr;
static IMP gOrigFileExistsDir = nullptr;
static IMP gOrigReadable = nullptr;
static IMP gOrigExecutable = nullptr;
static IMP gOrigAttributes = nullptr;
static IMP gOrigContents = nullptr;
static IMP gOrigReachable = nullptr;
static IMP gOrigEnvironment = nullptr;

// ---- triple tap state (main thread only) ----------------------------------
static CFAbsoluteTime gTapTime[3] = {0, 0, 0};
static CGPoint        gTapPoint[3] = {{0, 0}, {0, 0}, {0, 0}};
static int            gTapCount = 0;

static void handleTouchEndForTripleTap(UITouch* t) {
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

static void repl_sendEvent(id self, SEL cmd, UIEvent* event) {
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

static NSArray* filterOurWindow(NSArray* all) {
    UIWindow* ours = esp::window();
    if (!ours || !gCfg.antiBan || all.count == 0) return all;
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:all.count];
    for (UIWindow* w in all) {
        if (w != ours) [out addObject:w];
    }
    return out;
}

static NSArray* repl_windows(id self, SEL cmd) {
    if (!gOrigWindows) return @[];
    return filterOurWindow(((NSArray* (*)(id, SEL))gOrigWindows)(self, cmd));
}

static NSArray* repl_sceneWindows(id self, SEL cmd) {
    if (!gOrigSceneWindows) return @[];
    return filterOurWindow(((NSArray* (*)(id, SEL))gOrigSceneWindows)(self, cmd));
}

static BOOL repl_canOpenURL(id self, SEL cmd, NSURL* url) {
    if (!gOrigCanOpen) return NO;
    if (gCfg.antiBan && url) {
        NSString* scheme = url.scheme.lowercaseString;
        static NSArray<NSString*>* jbSchemes = nil;
        if (!jbSchemes) {
            jbSchemes = @[@"cydia", @"sileo", @"zbra", @"filza", @"undecimus",
                          @"activator", @"prefs", @"substrate"];
        }
        if ([jbSchemes containsObject:scheme]) return NO;
    }
    return ((BOOL (*)(id, SEL, NSURL*))gOrigCanOpen)(self, cmd, url);
}

static BOOL repl_fileExists(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigFileExists) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigFileExists)(self, cmd, path);
}

static BOOL repl_fileExistsDir(id self, SEL cmd, NSString* path, BOOL* isDir) {
    if (hiddenPath(path)) {
        if (isDir) *isDir = NO;
        return NO;
    }
    if (!gOrigFileExistsDir) return NO;
    return ((BOOL (*)(id, SEL, NSString*, BOOL*))gOrigFileExistsDir)(self, cmd, path, isDir);
}

static BOOL repl_readable(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigReadable) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigReadable)(self, cmd, path);
}

static BOOL repl_executable(id self, SEL cmd, NSString* path) {
    if (hiddenPath(path)) return NO;
    if (!gOrigExecutable) return NO;
    return ((BOOL (*)(id, SEL, NSString*))gOrigExecutable)(self, cmd, path);
}

static NSDictionary* repl_attributes(id self, SEL cmd, NSString* path, NSError** error) {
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

static NSArray* repl_contents(id self, SEL cmd, NSString* path, NSError** error) {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileNoSuchFileError
                                     userInfo:nil];
        }
        return nil;
    }
    if (!gOrigContents) return nil;
    NSArray* res = ((NSArray* (*)(id, SEL, NSString*, NSError**))gOrigContents)(self, cmd, path, error);
    if (!res || !gCfg.antiBan) return res;
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:res.count];
    for (NSString* name in res) {
        if (!hiddenPathC(name.UTF8String)) [out addObject:name];
    }
    return out;
}

static BOOL repl_reachable(id self, SEL cmd, NSError** error) {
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

static NSDictionary* repl_environment(id self, SEL cmd) {
    if (!gOrigEnvironment) return @{};
    NSDictionary* env = ((NSDictionary* (*)(id, SEL))gOrigEnvironment)(self, cmd);
    if (!gCfg.antiBan || !env) return env;
    NSMutableDictionary* out = [NSMutableDictionary dictionaryWithDictionary:env];
    for (NSString* key in env.allKeys) {
        if ([key hasPrefix:@"DYLD_"]) [out removeObjectForKey:key];
    }
    return out;
}

namespace antiban {

void install() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gOrigSendEvent = dc_swap([UIApplication class], @selector(sendEvent:), (IMP)repl_sendEvent);
        gOrigWindows   = dc_swap([UIApplication class], @selector(windows), (IMP)repl_windows);
        gOrigCanOpen   = dc_swap([UIApplication class], @selector(canOpenURL:), (IMP)repl_canOpenURL);

        Class sceneCls = NSClassFromString(@"UIWindowScene");
        if (sceneCls) {
            gOrigSceneWindows = dc_swap(sceneCls, @selector(windows), (IMP)repl_sceneWindows);
        }

        gOrigFileExists    = dc_swap([NSFileManager class], @selector(fileExistsAtPath:), (IMP)repl_fileExists);
        gOrigFileExistsDir = dc_swap([NSFileManager class], @selector(fileExistsAtPath:isDirectory:), (IMP)repl_fileExistsDir);
        gOrigReadable      = dc_swap([NSFileManager class], @selector(isReadableFileAtPath:), (IMP)repl_readable);
        gOrigExecutable    = dc_swap([NSFileManager class], @selector(isExecutableFileAtPath:), (IMP)repl_executable);
        gOrigAttributes    = dc_swap([NSFileManager class], @selector(attributesOfItemAtPath:error:), (IMP)repl_attributes);
        gOrigContents      = dc_swap([NSFileManager class], @selector(contentsOfDirectoryAtPath:error:), (IMP)repl_contents);

        gOrigReachable     = dc_swap([NSURL class], @selector(checkResourceIsReachableAndReturnError:), (IMP)repl_reachable);
        gOrigEnvironment   = dc_swap([NSProcessInfo class], @selector(environment), (IMP)repl_environment);
    });
}

} // namespace antiban
