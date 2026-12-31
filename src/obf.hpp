#pragma once
#include <cstdint>
#include <string>
#import <Foundation/Foundation.h>

// Compile-time encoded strings.
//
// Every literal handed to OBF() is XOR-folded during compilation, so the
// plaintext never lands in the dylib's __cstring. A memory or binary scanner
// looking for words like "Aim Bot", "Silent Aim" or "dclient" finds nothing.
//
//   OBF("...")   -> std::string with the decoded text
//   OBFNS("...") -> NSString built from the decoded text
template <size_t N, uint8_t K>
struct ObfStr {
    char d[N];
    constexpr ObfStr(const char (&s)[N]) : d{} {
        for (size_t i = 0; i < N; i++) {
            const uint8_t k = (uint8_t)(K + i * 37u + ((i * i) >> 1));
            d[i] = (char)((uint8_t)s[i] ^ k);
        }
    }
};

template <size_t N, uint8_t K>
static inline std::string obfDecode(const ObfStr<N, K>& o) {
    std::string r(N - 1, '\0');
    for (size_t i = 0; i + 1 < N; i++) {
        const uint8_t k = (uint8_t)(K + i * 37u + ((i * i) >> 1));
        r[i] = (char)((uint8_t)o.d[i] ^ k);
    }
    return r;
}

#define OBF_KEY(s) (uint8_t)(((sizeof(s) * 53u) ^ (__LINE__ * 19u) ^ 0xA5u) & 0x7Fu)

#define OBF(s) ([]{ \
    static constexpr ObfStr<sizeof(s), OBF_KEY(s)> obfStorage(s); \
    return obfDecode(obfStorage); \
}())

#define OBFNS(s) ([NSString stringWithUTF8String:OBF(s).c_str()])
