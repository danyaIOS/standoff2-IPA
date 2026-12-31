#import "cheat.hpp"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// Single entry point. The symbol name is deliberately boring and the whole
// library is built with -fvisibility=hidden: no exported symbols that a
// scanner could recognise as a cheat.
//
// Only the lightweight ObjC stealth layer is installed immediately. The
// overlay, menu and IL2CPP binding start a couple of seconds later so the
// dylib can never get in the way of the game's own startup.
__attribute__((constructor))
static void dc_init(void) {
    @autoreleasepool {
        NSString* bid = [NSBundle mainBundle].bundleIdentifier;
        if (bid && ![bid hasPrefix:@"com.axlebolt"]) return;

        gCfg.antiBan = true;

        // Stealth first: from this point on jailbreak probes see a clean device.
        antiban::install();

        // Device-bound key: load the stored license so the overlay knows at
        // once whether to show the lock screen.
        key::init();

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            esp::install();
            game::resolve();
        });
    }
}
