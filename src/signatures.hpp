#pragma once
// ---------------------------------------------------------------------------
// AOB-сигнатуры для авто-поиска оффсетов.
//
// Когда игра переименовывает классы и поля, поиск по именам (offsets.hpp)
// перестаёт находить нужное. Тогда нужные адреса добываются сканированием
// __TEXT основного образа (и остальных загруженных образов) по сигнатурам
// из этой таблицы.
//
// Шаблоны ниже — заготовки-примеры. Под свою версию игры их нужно снять
// дизассемблером (Hopper / IDA по бинарнику PUBGM) и подставить сюда:
//   * Camera / PlayerList — последовательность ADRP+LDR (или ADRP+ADD),
//     которая загружает глобальный слот с указателем на Camera / список
//     игроков;
//   * HealthOffset — инструкция LDR с немедленным смещением внутри геттера
//     здоровья; из неё берётся само смещение поля.
// ---------------------------------------------------------------------------
#include <stdint.h>
#include <stddef.h>

namespace sig {

enum class Target : uint8_t {
    Camera = 0,
    PlayerList = 1,
    HealthOffset = 2,
};

enum class Kind : uint8_t {
    DataPointer, // адрес совпадения — сам слот (глобальная переменная)
    AdrpAdd,     // ADRP Xd, page ; ADD Xd, Xd, #lo12  -> адрес слота
    AdrpLdr,     // ADRP Xd, page ; LDR Xd, [Xd, #lo12] -> адрес слота
    PcRelLdr,    // LDR Xt, label (литеральный указатель) -> адрес слота
    ImmOffset,   // иммедиат-смещение поля из совпавшей инструкции LDR
};

struct Entry {
    Target      target;
    const char* pattern;  // "AD 7B 40 F9 ?? ?? ?? ??"
    Kind        kind;
    const char* note;
};

inline constexpr Entry kEntries[] = {
    // --- Камера -----------------------------------------------------------
    // ADRP+LDR, загружающие кэшированный глобал с указателем на Camera.
    { Target::Camera, "88 00 00 90 08 01 40 F9", Kind::AdrpLdr,
      "ADRP+LDR на слот с указателем Camera*" },

    // --- Список игроков ---------------------------------------------------
    // Глобал, в котором лежит List<Player> / Player[] текущего матча.
    { Target::PlayerList, "68 00 00 B0 00 01 40 F9", Kind::AdrpLdr,
      "ADRP+LDR на слот со списком игроков" },

    // --- Здоровье ---------------------------------------------------------
    // LDR S0, [X0, #imm] ; RET внутри геттера здоровья: imm = смещение поля.
    { Target::HealthOffset, "00 04 40 BD C0 03 5F D6", Kind::ImmOffset,
      "LDR S0,[X0,#imm]; RET — смещение поля здоровья" },
};

// Ищет слот по сигнатуре (DataPointer / AdrpAdd / AdrpLdr / PcRelLdr).
// Возвращает адрес слота, который нужно читать как указатель.
bool locate(Target target, uintptr_t& outSlot);

// Извлекает смещение поля из сигнатуры вида ImmOffset.
bool locateOffset(Target target, size_t& outOffset);

// Читает указатель из слота и снимает с него подпись arm64e (PAC).
uintptr_t readSlot(uintptr_t slot);

} // namespace sig
