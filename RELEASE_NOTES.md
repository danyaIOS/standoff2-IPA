dclient — Standoff 2 1.2.0 (iOS 15 – 27.4)

Что в релизе:
- dclient_Standoff2_1.2.0.ipa — расшифрованный IPA Standoff 2 1.2.0 с уже
  вшитым dclient.dylib (arm64 + arm64e, iOS 15.0+), подпись ad-hoc. Подпишите
  своим Apple ID в ESign / Scarlet / Sideloadly или установите через TrollStore.
- dclient.dylib — сам чит (если хотите вшить вручную через ESign).
- Если IPA больше 2 ГиБ, он приложен частями .part-aa / .part-ab.

Как пользоваться:
1. Установите IPA и запустите игру.
2. Тройной тап по экрану — открыть меню (4:3, liquid glass).
3. Крестик в правом верхнем углу меню — закрыть.
4. Вкладки RAGE / ESP / MISC: Rage Mode, Aim Bot, Silent Aim, Aim Head,
   Fire Only, Humanize, Team Check, FOV/Speed, ESP (Box/Health/Head dot/
   Snapline/FOV circle/Distance), No Recoil, Anti-Ban, Copy class dump.

Анти-бан:
- никаких хуков libc/dyld (Warden проверяет прологи и GOT);
- окно скрыто из UIApplication.windows и UIWindowScene.windows;
- следы джейлбрейка и dclient.dylib скрыты от NSFileManager/NSURL/NSProcessInfo;
- нейтральные имена классов и dylib, без логов, файлов и сети;
- Humanize включён по умолчанию. Для игры «как без бана» используйте Aim Bot +
  Humanize; Rage Mode — самый заметный режим.

Важно:
- Использование сторонних модификаций нарушает правила Standoff 2; 100%
  гарантии отсутствия бана нет — используйте аккаунт, который не жалко.
- Если после обновления игры статус в меню показывает waiting — нажмите
  MISC → Copy class dump и обновите имена в src/offsets.hpp.
