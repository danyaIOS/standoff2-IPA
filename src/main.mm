#import "cheat.hpp"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// Single entry point. The symbol name is deliberately boring and the whole
// library is built with -fvisibility=hidden: no exported symbols that a
// scanner could recognise as a cheat.
__attribute__((constructor))
static void dc_init(void) {
    @autoreleasepool {
        NSString* bid = [NSBundle mainBundle].bundleIdentifier;
        if (bid && ![bid hasPrefix:@"com.axlebolt"]) return;

        gCfg.antiBan = true;

        // Stealth first: from this point on jailbreak probes see a clean device.
        antiban::install();

        // Overlay/menu need a live run loop and a window scene.
        dispatch_async(dispatch_get_main_queue(), ^{
            esp::install();
            game::resolve();
        });
    }
}
