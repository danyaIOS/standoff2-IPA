#import "cheat.hpp"
#import "obf.hpp"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonHMAC.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <atomic>

// ---------------------------------------------------------------------------
// Offline device-bound key system.
//
//   key format:  DCL-<8 hex chars expiry (unix seconds)>-<16 hex chars hmac>
//   signature:   HMAC-SHA256(secret, "<device id>|<expiry hex>") first 8 bytes
//
// The device id is a random UUID kept in the system keychain, so it survives
// reinstall and identifies the device. A key only validates on the device whose
// id it was generated for, and stops working after its expiry time.
// ---------------------------------------------------------------------------

namespace {

std::atomic<bool> gActive{false};
std::atomic<double> gExpiry{0.0};
std::string gDeviceId;
bool gInited = false;

std::string secretHex() {
    return OBF("3f7c1a9b5e2d4806c3a1f0e9d8b7a6c5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9");
}

bool hexVal(char c, uint8_t& out) {
    if (c >= '0' && c <= '9') { out = (uint8_t)(c - '0'); return true; }
    if (c >= 'a' && c <= 'f') { out = (uint8_t)(c - 'a' + 10); return true; }
    if (c >= 'A' && c <= 'F') { out = (uint8_t)(c - 'A' + 10); return true; }
    return false;
}

bool parseHexBytes(const std::string& hex, uint8_t* out, size_t n) {
    if (hex.size() != n * 2) return false;
    for (size_t i = 0; i < n; i++) {
        uint8_t a = 0, b = 0;
        if (!hexVal(hex[i * 2], a) || !hexVal(hex[i * 2 + 1], b)) return false;
        out[i] = (uint8_t)((a << 4) | b);
    }
    return true;
}

std::string toHex(const uint8_t* p, size_t n) {
    static const char* kHex = "0123456789ABCDEF";
    std::string s;
    s.resize(n * 2);
    for (size_t i = 0; i < n; i++) {
        s[i * 2] = kHex[p[i] >> 4];
        s[i * 2 + 1] = kHex[p[i] & 0x0F];
    }
    return s;
}

std::string toUpper(std::string s) {
    for (char& c : s) {
        if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
    }
    return s;
}

std::string trim(const std::string& s) {
    size_t a = 0, b = s.size();
    while (a < b && (s[a] == ' ' || s[a] == '\n' || s[a] == '\r' || s[a] == '\t')) a++;
    while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\n' || s[b - 1] == '\r' || s[b - 1] == '\t')) b--;
    return s.substr(a, b - a);
}

void signFor(const std::string& device, const std::string& expiryHex, uint8_t out[32]) {
    uint8_t secret[32];
    std::string hex = secretHex();
    if (!parseHexBytes(hex, secret, sizeof(secret))) {
        memset(secret, 0, sizeof(secret));
    }
    std::string msg = device + "|" + expiryHex;
    CCHmac(kCCHmacAlgSHA256, secret, sizeof(secret), msg.data(), msg.size(), out);
}

// ---- keychain device id ---------------------------------------------------

NSString* readKeychainId() {
    NSDictionary* q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: OBFNS("axlebolt.s2.device"),
        (__bridge id)kSecAttrAccount: OBFNS("id"),
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef res = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &res) == errSecSuccess && res) {
        NSData* d = (__bridge_transfer NSData*)res;
        NSString* s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        if (s.length == 36) return s;
    }
    return nil;
}

void writeKeychainId(NSString* s) {
    NSDictionary* q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: OBFNS("axlebolt.s2.device"),
        (__bridge id)kSecAttrAccount: OBFNS("id"),
    };
    SecItemDelete((__bridge CFDictionaryRef)q);
    NSMutableDictionary* add = [q mutableCopy];
    add[(__bridge id)kSecValueData] = [s dataUsingEncoding:NSUTF8StringEncoding];
    add[(__bridge id)kSecAttrAccessible] =
        (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    SecItemAdd((__bridge CFDictionaryRef)add, NULL);
}

std::string computeDeviceId() {
    NSString* s = readKeychainId();
    if (!s) {
        NSString* fresh = [NSUUID UUID].UUIDString;
        writeKeychainId(fresh);
        s = readKeychainId();
        if (!s) s = fresh;
    }
    std::string out = s ? std::string(s.UTF8String) : std::string();
    if (out.empty()) {
        NSString* f = [UIDevice currentDevice].identifierForVendor.UUIDString;
        out = f ? std::string(f.UTF8String) : std::string("00000000-0000-0000-0000-000000000000");
    }
    return toUpper(out);
}

bool parseKey(const std::string& raw, uint32_t& expiryOut, std::string& expiryHexOut,
              std::string& sigOut, bool& universalOut) {
    std::string s = toUpper(trim(raw));
    universalOut = false;
    // "DCLU-" = universal key (works on any device), "DCL-" = device key.
    if (s.rfind("DCLU-", 0) == 0) {
        universalOut = true;
        s = s.substr(5);
    } else if (s.rfind("DCL-", 0) == 0) {
        s = s.substr(4);
    } else {
        return false;
    }
    // strip optional dashes/spaces
    std::string compact;
    for (char c : s) {
        if (c == '-' || c == ' ') continue;
        compact.push_back(c);
    }
    if (compact.size() != 24) return false;
    expiryHexOut = compact.substr(0, 8);
    sigOut = compact.substr(8, 16);
    uint32_t v = 0;
    for (int i = 0; i < 8; i++) {
        uint8_t x = 0;
        if (!hexVal(expiryHexOut[i], x)) return false;
        v = (v << 4) | x;
    }
    expiryOut = v;
    return true;
}

// Validates the key string against this device (or the universal tag) and
// returns its expiry time in unix seconds.
bool verifyKey(const std::string& raw, double& expOut) {
    uint32_t e = 0;
    std::string eh, sig;
    bool uni = false;
    if (!parseKey(raw, e, eh, sig, uni)) return false;
    uint8_t mac[32];
    if (uni) signFor("UNIVERSAL", eh, mac);
    else signFor(gDeviceId, eh, mac);
    if (toUpper(sig) != toHex(mac, 8)) return false;
    const double now = (double)time(nullptr);
    if ((double)e <= now) return false;
    expOut = (double)e;
    return true;
}

std::string buildKey(int days, bool universal, const std::string& device) {
    if (days < 1) return std::string();
    double t = (double)time(nullptr) + (double)days * 86400.0;
    uint32_t exp = (uint32_t)t;
    char eh[16];
    snprintf(eh, sizeof(eh), "%08X", exp);
    std::string expiryHex(eh);
    uint8_t mac[32];
    if (universal) signFor("UNIVERSAL", expiryHex, mac);
    else signFor(toUpper(trim(device)), expiryHex, mac);
    return std::string(universal ? "DCLU-" : "DCL-") + expiryHex + "-" + toHex(mac, 8);
}

void refreshState() {
    const double now = (double)time(nullptr);
    double exp = gExpiry.load();
    gActive.store(exp > now && exp > 0.0, std::memory_order_release);
}

} // namespace

namespace key {

void init() {
    if (gInited) return;
    gInited = true;
    gDeviceId = computeDeviceId();
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSString* stored = [d stringForKey:OBFNS("licenseKey")];
    double exp = 0.0;
    if (stored && stored.length > 0) {
        double e = 0.0;
        if (verifyKey(stored.UTF8String, e)) exp = e;
    }
    gExpiry.store(exp, std::memory_order_release);
    refreshState();
}

void tick() {
    if (!gInited) init();
    refreshState();
}

bool active() {
    return gActive.load(std::memory_order_acquire);
}

double expiry() {
    return gExpiry.load(std::memory_order_acquire);
}

std::string deviceId() {
    if (!gInited) init();
    return gDeviceId;
}

std::string makeKey(const std::string& device, int days) {
    const std::string dev = toUpper(trim(device));
    if (dev.empty() || days < 1) return std::string();
    return buildKey(days, false, dev);
}

std::string makeUniversalKey(int days) {
    if (days < 1) return std::string();
    return buildKey(days, true, std::string());
}

bool activate(const std::string& keyString) {
    if (!gInited) init();
    double e = 0.0;
    if (!verifyKey(keyString, e)) return false;
    gExpiry.store(e, std::memory_order_release);
    refreshState();
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    [d setObject:[NSString stringWithUTF8String:trim(keyString).c_str()]
          forKey:OBFNS("licenseKey")];
    [d synchronize];
    return true;
}

void clear() {
    gExpiry.store(0.0, std::memory_order_release);
    refreshState();
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    [d removeObjectForKey:OBFNS("licenseKey")];
}

} // namespace key
