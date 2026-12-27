#import "cheat.hpp"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <mach-o/dyld.h>
#include <mach-o/dyld_images.h>

// The iOS SDK ships no <sys/ptrace.h>: declare what we hook.
extern "C" int ptrace(int request, pid_t pid, caddr_t addr, int data);
#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif
#ifndef P_TRACED
#define P_TRACED 0x00080000
#endif

// ---------------------------------------------------------------------------
// Stealth layer.
//
//  * ObjC runtime swizzles hide jailbreak artefacts from the APIs games
//    actually use (NSFileManager, NSURL, UIApplication, NSProcessInfo) and
//    hide the overlay window from window enumeration. They need no
//    substrate/ellekit and work on stock, non-jailbroken iOS.
//  * When substrate is present (jailbroken devices) the libc / dyld symbols
//    are hooked too, so even direct stat()/access()/sysctl() probes and the
//    dyld image list stay clean.
//  * Nothing is written back into game memory and no files are created, so
//    there is no trace on disk for the anti-cheat to find.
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
    "/usr/lib/TweakInject",
    "/etc/apt",
    "/etc/ssh",
    "/var/mobile/Library/Preferences/com.saurik.Cydia.plist",
    "/private/var/mobile/Library/Preferences/com.saurik.Cydia.plist",
    "SilentEye",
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

#pragma mark - ObjC swizzles

static void fm_swizzle(Class cls, SEL orig, SEL repl) {
    Method m1 = class_getInstanceMethod(cls, orig);
    Method m2 = class_getInstanceMethod(cls, repl);
    if (!m1 || !m2) return;
    BOOL added = class_addMethod(cls, orig, method_getImplementation(m2),
                                 method_getTypeEncoding(m1));
    if (added) {
        class_replaceMethod(cls, repl, method_getImplementation(m1),
                            method_getTypeEncoding(m1));
    } else {
        method_exchangeImplementations(m1, m2);
    }
}

@interface UIApplication (FMAntiBan)
- (void)fm_sendEvent:(UIEvent*)event;
- (NSArray<UIWindow*>*)fm_windows;
- (BOOL)fm_canOpenURL:(NSURL*)url;
@end

@implementation UIApplication (FMAntiBan)

// Tracks whether the player currently holds a finger on the screen. Used by
// the "Fire only" aim bot trigger.
- (void)fm_sendEvent:(UIEvent*)event {
    if (event.type == UIEventTypeTouches) {
        NSSet<UITouch*>* touches = event.allTouches;
        bool down = false;
        for (UITouch* t in touches) {
            UITouchPhase p = t.phase;
            if (p == UITouchPhaseBegan || p == UITouchPhaseMoved || p == UITouchPhaseStationary) {
                down = true;
                break;
            }
        }
        gFiring.store(down);
    }
    [self fm_sendEvent:event];
}

// The overlay window is ours; the game must never see a second window.
- (NSArray<UIWindow*>*)fm_windows {
    NSArray<UIWindow*>* all = [self fm_windows];
    UIWindow* ours = esp::window();
    if (!ours || !gCfg.antiBan || all.count == 0) return all;
    NSMutableArray<UIWindow*>* out = [NSMutableArray arrayWithCapacity:all.count];
    for (UIWindow* w in all) {
        if (w != ours) [out addObject:w];
    }
    return out;
}

- (BOOL)fm_canOpenURL:(NSURL*)url {
    if (gCfg.antiBan && url) {
        NSString* scheme = url.scheme.lowercaseString;
        static NSArray<NSString*>* jbSchemes = nil;
        if (!jbSchemes) {
            jbSchemes = @[@"cydia", @"sileo", @"zbra", @"filza", @"undecimus",
                          @"activator", @"prefs", @"substrate"];
        }
        if ([jbSchemes containsObject:scheme]) return NO;
    }
    return [self fm_canOpenURL:url];
}

@end

@interface NSFileManager (FMAntiBan)
- (BOOL)fm_fileExistsAtPath:(NSString*)path;
- (BOOL)fm_fileExistsAtPath:(NSString*)path isDirectory:(BOOL*)isDir;
- (BOOL)fm_isReadableFileAtPath:(NSString*)path;
- (BOOL)fm_isExecutableFileAtPath:(NSString*)path;
- (NSDictionary*)fm_attributesOfItemAtPath:(NSString*)path error:(NSError**)error;
- (NSArray*)fm_contentsOfDirectoryAtPath:(NSString*)path error:(NSError**)error;
@end

@implementation NSFileManager (FMAntiBan)

- (BOOL)fm_fileExistsAtPath:(NSString*)path {
    if (hiddenPath(path)) return NO;
    return [self fm_fileExistsAtPath:path];
}

- (BOOL)fm_fileExistsAtPath:(NSString*)path isDirectory:(BOOL*)isDir {
    if (hiddenPath(path)) {
        if (isDir) *isDir = NO;
        return NO;
    }
    return [self fm_fileExistsAtPath:path isDirectory:isDir];
}

- (BOOL)fm_isReadableFileAtPath:(NSString*)path {
    if (hiddenPath(path)) return NO;
    return [self fm_isReadableFileAtPath:path];
}

- (BOOL)fm_isExecutableFileAtPath:(NSString*)path {
    if (hiddenPath(path)) return NO;
    return [self fm_isExecutableFileAtPath:path];
}

- (NSDictionary*)fm_attributesOfItemAtPath:(NSString*)path error:(NSError**)error {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
        }
        return nil;
    }
    return [self fm_attributesOfItemAtPath:path error:error];
}

- (NSArray*)fm_contentsOfDirectoryAtPath:(NSString*)path error:(NSError**)error {
    if (hiddenPath(path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
        }
        return nil;
    }
    return [self fm_contentsOfDirectoryAtPath:path error:error];
}

@end

@interface NSURL (FMAntiBan)
- (BOOL)fm_checkResourceIsReachableAndReturnError:(NSError**)error;
@end

@implementation NSURL (FMAntiBan)

- (BOOL)fm_checkResourceIsReachableAndReturnError:(NSError**)error {
    if (hiddenPath(self.path)) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
        }
        return NO;
    }
    return [self fm_checkResourceIsReachableAndReturnError:error];
}

@end

@interface NSProcessInfo (FMAntiBan)
- (NSDictionary<NSString*, NSString*>*)fm_environment;
@end

@implementation NSProcessInfo (FMAntiBan)

- (NSDictionary<NSString*, NSString*>*)fm_environment {
    NSDictionary* env = [self fm_environment];
    if (!gCfg.antiBan || !env) return env;
    NSMutableDictionary* out = [NSMutableDictionary dictionaryWithDictionary:env];
    for (NSString* key in env.allKeys) {
        if ([key hasPrefix:@"DYLD_"]) [out removeObjectForKey:key];
    }
    return out;
}

@end

#pragma mark - libc / dyld hooks (only when substrate is available)

typedef void (*MSHookFunction_t)(void* symbol, void* replace, void** result);
static MSHookFunction_t pMSHook = nullptr;

static int (*orig_stat)(const char*, struct stat*);
static int hook_stat(const char* path, struct stat* st) {
    if (gCfg.antiBan && hiddenPathC(path)) { errno = ENOENT; return -1; }
    return orig_stat(path, st);
}

static int (*orig_lstat)(const char*, struct stat*);
static int hook_lstat(const char* path, struct stat* st) {
    if (gCfg.antiBan && hiddenPathC(path)) { errno = ENOENT; return -1; }
    return orig_lstat(path, st);
}

static int (*orig_access)(const char*, int);
static int hook_access(const char* path, int mode) {
    if (gCfg.antiBan && hiddenPathC(path)) { errno = ENOENT; return -1; }
    return orig_access(path, mode);
}

static FILE* (*orig_fopen)(const char*, const char*);
static FILE* hook_fopen(const char* path, const char* mode) {
    if (gCfg.antiBan && hiddenPathC(path)) { errno = ENOENT; return nullptr; }
    return orig_fopen(path, mode);
}

static DIR* (*orig_opendir)(const char*);
static DIR* hook_opendir(const char* path) {
    if (gCfg.antiBan && hiddenPathC(path)) { errno = ENOENT; return nullptr; }
    return orig_opendir(path);
}

static ssize_t (*orig_readlink)(const char*, char*, size_t);
static ssize_t hook_readlink(const char* path, char* buf, size_t len) {
    if (gCfg.antiBan && hiddenPathC(path)) { errno = ENOENT; return -1; }
    return orig_readlink(path, buf, len);
}

static char* (*orig_getenv)(const char*);
static char* hook_getenv(const char* name) {
    if (gCfg.antiBan && name) {
        if (strcmp(name, "DYLD_INSERT_LIBRARIES") == 0 ||
            strcmp(name, "DYLD_LIBRARY_PATH") == 0 ||
            strcmp(name, "DYLD_FRAMEWORK_PATH") == 0)
            return nullptr;
    }
    return orig_getenv(name);
}

static int (*orig_sysctl)(int*, u_int, void*, size_t*, void*, size_t);
static int hook_sysctl(int* mib, u_int n, void* oldp, size_t* oldlenp, void* newp, size_t newlen) {
    int r = orig_sysctl(mib, n, oldp, oldlenp, newp, newlen);
    if (gCfg.antiBan && r == 0 && mib && oldp && n == 4 &&
        mib[0] == CTL_KERN && mib[1] == KERN_PROC &&
        mib[2] == KERN_PROC_PID) {
        struct kinfo_proc* kp = (struct kinfo_proc*)oldp;
        kp->kp_proc.p_flag &= ~P_TRACED; // hide the debugger flag
    }
    return r;
}

static int (*orig_ptrace)(int, pid_t, caddr_t, int);
static int hook_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (gCfg.antiBan && req == PT_DENY_ATTACH) return 0;
    return orig_ptrace(req, pid, addr, data);
}

static pid_t (*orig_fork)(void);
static pid_t hook_fork(void) {
    if (gCfg.antiBan) { errno = ENOSYS; return -1; }
    return orig_fork();
}

static uint32_t (*orig_imageCount)(void);
static const struct mach_header* (*orig_getImageHeader)(uint32_t);
static const char* (*orig_getImageName)(uint32_t);
static uint32_t gSelfIndex = UINT32_MAX;

static uint32_t hook_imageCount(void) {
    uint32_t n = orig_imageCount();
    if (gCfg.antiBan && gSelfIndex != UINT32_MAX && n > gSelfIndex) n--;
    return n;
}

static uint32_t adjustedIndex(uint32_t idx) {
    if (gCfg.antiBan && gSelfIndex != UINT32_MAX && idx >= gSelfIndex) return idx + 1;
    return idx;
}

static const struct mach_header* hook_getImageHeader(uint32_t idx) {
    return orig_getImageHeader(adjustedIndex(idx));
}

static const char* hook_getImageName(uint32_t idx) {
    return orig_getImageName(adjustedIndex(idx));
}

static void fm_findSelfIndex() {
    Dl_info info;
    if (!dladdr((void*)&fm_findSelfIndex, &info) || !info.dli_fname) return;
    uint32_t n = orig_imageCount ? orig_imageCount() : _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char* name = orig_getImageName ? orig_getImageName(i) : _dyld_get_image_name(i);
        if (name && strcmp(name, info.dli_fname) == 0) {
            gSelfIndex = i;
            return;
        }
    }
}

static void fm_hookSymbol(MSHookFunction_t hook, const char* name, void* replace, void** orig) {
    void* sym = dlsym(RTLD_DEFAULT, name);
    if (!sym) return;
    hook(sym, replace, orig);
}

static void fm_installLibcHooks() {
    pMSHook = (MSHookFunction_t)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (!pMSHook) return; // stock iOS: ObjC-level stealth only

    fm_hookSymbol(pMSHook, "stat", (void*)hook_stat, (void**)&orig_stat);
    if (!orig_stat) fm_hookSymbol(pMSHook, "stat$INODE64", (void*)hook_stat, (void**)&orig_stat);
    fm_hookSymbol(pMSHook, "lstat", (void*)hook_lstat, (void**)&orig_lstat);
    if (!orig_lstat) fm_hookSymbol(pMSHook, "lstat$INODE64", (void*)hook_lstat, (void**)&orig_lstat);
    fm_hookSymbol(pMSHook, "access", (void*)hook_access, (void**)&orig_access);
    fm_hookSymbol(pMSHook, "fopen", (void*)hook_fopen, (void**)&orig_fopen);
    fm_hookSymbol(pMSHook, "opendir", (void*)hook_opendir, (void**)&orig_opendir);
    fm_hookSymbol(pMSHook, "readlink", (void*)hook_readlink, (void**)&orig_readlink);
    fm_hookSymbol(pMSHook, "getenv", (void*)hook_getenv, (void**)&orig_getenv);
    fm_hookSymbol(pMSHook, "sysctl", (void*)hook_sysctl, (void**)&orig_sysctl);
    fm_hookSymbol(pMSHook, "ptrace", (void*)hook_ptrace, (void**)&orig_ptrace);
    fm_hookSymbol(pMSHook, "fork", (void*)hook_fork, (void**)&orig_fork);

    // dyld image list: find our index first, then install the hooks.
    orig_imageCount   = (uint32_t (*)(void))dlsym(RTLD_DEFAULT, "_dyld_image_count");
    orig_getImageHeader = (const struct mach_header* (*)(uint32_t))dlsym(RTLD_DEFAULT, "_dyld_get_image_header");
    orig_getImageName = (const char* (*)(uint32_t))dlsym(RTLD_DEFAULT, "_dyld_get_image_name");
    if (orig_imageCount && orig_getImageHeader && orig_getImageName) {
        fm_findSelfIndex();
        pMSHook((void*)orig_imageCount, (void*)hook_imageCount, nullptr);
        pMSHook((void*)orig_getImageHeader, (void*)hook_getImageHeader, nullptr);
        pMSHook((void*)orig_getImageName, (void*)hook_getImageName, nullptr);
    }
}

namespace antiban {

void install() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fm_swizzle([UIApplication class], @selector(sendEvent:), @selector(fm_sendEvent:));
        fm_swizzle([UIApplication class], @selector(windows), @selector(fm_windows));
        fm_swizzle([UIApplication class], @selector(canOpenURL:), @selector(fm_canOpenURL:));

        fm_swizzle([NSFileManager class], @selector(fileExistsAtPath:),
                   @selector(fm_fileExistsAtPath:));
        fm_swizzle([NSFileManager class], @selector(fileExistsAtPath:isDirectory:),
                   @selector(fm_fileExistsAtPath:isDirectory:));
        fm_swizzle([NSFileManager class], @selector(isReadableFileAtPath:),
                   @selector(fm_isReadableFileAtPath:));
        fm_swizzle([NSFileManager class], @selector(isExecutableFileAtPath:),
                   @selector(fm_isExecutableFileAtPath:));
        fm_swizzle([NSFileManager class], @selector(attributesOfItemAtPath:error:),
                   @selector(fm_attributesOfItemAtPath:error:));
        fm_swizzle([NSFileManager class], @selector(contentsOfDirectoryAtPath:error:),
                   @selector(fm_contentsOfDirectoryAtPath:error:));

        fm_swizzle([NSURL class], @selector(checkResourceIsReachableAndReturnError:),
                   @selector(fm_checkResourceIsReachableAndReturnError:));
        fm_swizzle([NSProcessInfo class], @selector(environment), @selector(fm_environment));

        fm_installLibcHooks();
    });
}

} // namespace antiban
