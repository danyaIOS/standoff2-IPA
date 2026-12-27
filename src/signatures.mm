#import "cheat.hpp"
#import "memory.hpp"
#import "signatures.hpp"
#include <mach-o/dyld.h>
#include <string.h>

// ---------------------------------------------------------------------------
// Сканер сигнатур: ищет паттерн в __TEXT загруженных образов (основной
// первым), декодирует arm64-инструкции и получает адрес нужного глобала
// либо смещение поля.
// ---------------------------------------------------------------------------

namespace sig {
namespace {

uintptr_t stripPAC(uintptr_t p) {
    if (!p) return 0;
    // На arm64e старшие 16 бит указателя заняты подписью.
    if (p >> 48) p &= 0x0000FFFFFFFFFFFFULL;
    return p;
}

// Адрес страницы из ADRP Xd, page; 0 если инструкция не ADRP.
uintptr_t adrpPage(uintptr_t pc) {
    uint32_t insn = 0;
    if (!mem::read(pc, insn)) return 0;
    if ((insn & 0x9F000000u) != 0x90000000u) return 0;
    uint64_t immlo = (insn >> 29) & 0x3u;
    uint64_t immhi = (insn >> 5) & 0x7FFFFu;
    int64_t imm = (int64_t)((immhi << 2) | immlo);
    if (imm & (1LL << 20)) imm -= (1LL << 21);
    return (pc & ~0xFFFULL) + (uintptr_t)(imm << 12);
}

// Достаёт адрес слота из совпадения. Иммедиаты полей пока не нужны.
bool decodeSlot(Kind kind, uintptr_t hit, uintptr_t& out) {
    switch (kind) {
        case Kind::DataPointer:
            out = hit;
            return true;

        case Kind::AdrpLdr: {
            uintptr_t page = adrpPage(hit);
            if (!page) return false;
            uint32_t insn = 0;
            if (!mem::read(hit + 4, insn)) return false;
            // LDR Xt, [Xn, #imm12 * 8]
            if ((insn & 0xFFC00000u) != 0xF9400000u) return false;
            uint32_t imm12 = (insn >> 10) & 0xFFFu;
            out = page + (uintptr_t)imm12 * 8u;
            return true;
        }

        case Kind::AdrpAdd: {
            uintptr_t page = adrpPage(hit);
            if (!page) return false;
            uint32_t insn = 0;
            if (!mem::read(hit + 4, insn)) return false;
            // ADD Xd, Xn, #imm12 (LSL #0 / LSL #12)
            if ((insn & 0xFF800000u) != 0x91000000u) return false;
            uint32_t imm12 = (insn >> 10) & 0xFFFu;
            if ((insn >> 22) & 1u) imm12 <<= 12;
            out = page + imm12;
            return true;
        }

        case Kind::PcRelLdr: {
            uint32_t insn = 0;
            if (!mem::read(hit, insn)) return false;
            // LDR Xt, label: опкод 01 011 0 00
            if ((insn & 0xFF000000u) != 0x58000000u) return false;
            int64_t imm = (int64_t)((insn >> 5) & 0x7FFFFu);
            if (imm & (1LL << 18)) imm -= (1LL << 19);
            out = hit + (uintptr_t)(imm * 4);
            return true;
        }

        case Kind::ImmOffset:
        default:
            return false;
    }
}

// Смещение поля из совпавшей инструкции LDR с иммедиатом.
bool decodeOffset(uintptr_t hit, size_t& out) {
    uint32_t insn = 0;
    if (!mem::read(hit, insn)) return false;
    uint32_t op = insn & 0xFFC00000u;
    uint32_t imm12 = (insn >> 10) & 0xFFFu;
    if (op == 0xBD400000u) { out = (size_t)imm12 * 4u; return true; } // LDR Sd
    if (op == 0xB9400000u) { out = (size_t)imm12 * 4u; return true; } // LDR Wd
    if (op == 0x39400000u) { out = (size_t)imm12;      return true; } // LDR B
    if (op == 0xF9400000u) { out = (size_t)imm12 * 8u; return true; } // LDR Xd
    return false;
}

bool scanImageFor(const Entry& e, const mem::ImageRange& img, uintptr_t& slot, size_t& off) {
    if (!img.base || img.size < 16) return false;
    uintptr_t at = img.base;
    size_t left = img.size;
    while (left > 16) {
        uintptr_t hit = mem::findPattern(at, left, e.pattern);
        if (!hit) return false;
        if (e.kind == Kind::ImmOffset) {
            if (decodeOffset(hit, off)) return true;
        } else {
            uintptr_t s = 0;
            if (decodeSlot(e.kind, hit, s) && s) {
                // Слот должен быть читаем: иначе это ложное совпадение.
                uintptr_t probe = 0;
                if (mem::read(s, probe)) { slot = s; return true; }
            }
        }
        size_t adv = (size_t)(hit - at) + 4;
        if (adv >= left) return false;
        at += adv;
        left -= adv;
    }
    return false;
}

struct Cached {
    bool done = false;
    bool ok   = false;
    uintptr_t slot = 0;
    size_t    off  = 0;
};
Cached gCache[3];

void runScan(Target t) {
    int idx = (int)t;
    if (idx < 0 || idx >= 3) return;
    Cached& c = gCache[idx];
    if (c.done) return;
    c.done = true;

    const uint32_t images = mem::imageCount();
    for (const Entry& e : kEntries) {
        if (e.target != t) continue;
        // Основной образ (индекс 0) проверяем первым, затем остальные.
        for (uint32_t i = 0; i < images; i++) {
            mem::ImageRange img;
            if (!mem::textRange(i, img)) continue;
            uintptr_t slot = 0;
            size_t off = 0;
            bool found = false;
            if (e.kind == Kind::ImmOffset) {
                found = scanImageFor(e, img, slot, off);
                if (found) { c.off = off; c.ok = true; return; }
            } else {
                found = scanImageFor(e, img, slot, off);
                if (found) { c.slot = slot; c.ok = true; return; }
            }
        }
    }
}

} // namespace

bool locate(Target target, uintptr_t& outSlot) {
    runScan(target);
    Cached& c = gCache[(int)target];
    if (!c.ok || !c.slot) return false;
    outSlot = c.slot;
    return true;
}

bool locateOffset(Target target, size_t& outOffset) {
    runScan(target);
    Cached& c = gCache[(int)target];
    if (!c.ok || !c.off) return false;
    outOffset = c.off;
    return true;
}

uintptr_t readSlot(uintptr_t slot) {
    uintptr_t v = 0;
    if (!mem::read(slot, v)) return 0;
    return stripPAC(v);
}

} // namespace sig
