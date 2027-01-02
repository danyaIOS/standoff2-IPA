#import "cheat.hpp"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// Single entry point. The symbol name is deliberately boring and the whole
// library is built with -fvisibility=hidden: no exported symbols that a
// scanner could recognise as a cheat.
//
// All setup is deferred to the main queue so the dylib never touches UIKit,
// Keychain or NSUserDefaults while dyld is still running its initialisers
// (iOS 15 .. 27.4).
__attribute__((constructor))
static void dc_init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @autoreleasepool {
            NSString* bid = [NSBundle mainBundle].bundleIdentifier;
            if (bid && ![bid hasPrefix:@"com.axlebolt"]) return;

            gCfg.antiBan = true;

            // Stealth only: the library is shipped under a system-looking name
            // and its own entry is taken out of dyld's image list (see
            // antiban.mm). No game code, GOT slot or hook is patched.
            antiban::install();

            // Everything else (keychain license, overlay, gesture, IL2CPP) is
            // started on demand — the first time the menu is opened — so the
            // dylib runs nothing of its own while the game starts and logs in.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                esp::install();
            });
        }
    });
}
