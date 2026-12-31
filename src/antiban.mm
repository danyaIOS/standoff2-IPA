#import "cheat.hpp"
#import "obf.hpp"

// ---------------------------------------------------------------------------
// dclient stealth layer (Standoff 2, iOS 15 .. 27.4).
//
// Deliberately minimal: the cheat installs no libc/dyld hooks and no ObjC
// method swizzles at all. Nothing in the process changes the behaviour of
// Foundation / UIKit / dyld, so an anti-cheat calling NSFileManager,
// NSProcessInfo, UIApplication or iterating the dyld image list sees exactly
// what an untouched game sees. The only anti-ban techniques left in the build
// are passive ones:
//
//   * every cheat-identifying string (menu labels, watermark, dump header) is
//     XOR-encoded at compile time (see obf.hpp), so `strings dclient.dylib`
//     and memory scans find no "Aim Bot", "Silent Aim", "Rage Mode", "dclient";
//   * the dylib is built with -fvisibility=hidden and stripped of local
//     symbols, so no C++ names like "antiban" leak;
//   * no logs, no files, no network, no pasteboard access at runtime.
//
// ---------------------------------------------------------------------------

namespace antiban {

void install() {
    // Nothing to hook: keeping the process untouched is the stealth.
}

void tick() {
}

} // namespace antiban
