# dclient — Standoff 2 1.2.0 (iOS 15 – 27.4)

Dylib-чит **dclient** для **Standoff 2** (Axlebolt, iOS 1.2.0, Unity IL2CPP).
Живёт в репозитории `danyaIOS/standoff2-IPA`. Собирается и вшивается в IPA
автоматически через GitHub Actions.

## Что внутри

- **Rage Mode** — блатной режим: мгновенное наведение на голову по всему экрану,
  без гуманизации и FOV-ограничения (сам включает Aim Bot + Silent Aim + Head).
- **Aim Bot** — плавное доведение камеры до головы/груди цели в радиусе FOV,
  с человеческой реакцией (Humanize), микро-дрожанием и шансом промаха.
- **Silent Aim** — мгновенный доворот камеры без сглаживания в момент выстрела
  (палец на экране).
- **Fire Only** — аим работает только пока палец на экране (кроме Rage).
- **Team Check** — не целиться в союзников, если игра отдаёт поле команды.
- **Humanize** — задержка реакции 70–160 мс, дрожание прицела, случайная
  скорость наведения, опциональный промах.
- **ESP** — боксы, полоса HP, дистанция, точка на голове, снаплайн, FOV-круг;
  дистанция 50–350 м.
- **No Recoil** — обнуляет множители отдачи `RecoilControl`.
- **Anti-Ban** — слой скрытности (см. ниже).
- **Copy class dump** — копирует в буфер обмена дамп классов и полей il2cpp
  текущей сборки игры (чтобы поправить имена в `src/offsets.hpp`, если Axlebolt
  что-то переименует).

## Меню и жидкое стекло

- Панель строго **4:3**, по центру экрана, 3 вкладки: **RAGE / ESP / MISC**.
  Все функции — тумблеры и слайдеры.
- **Открытие: тройной тап по экрану** (в любом месте, в том числе по игровому
  полю). **Закрытие: кнопка-крестик** в правом верхнем углу меню.
- **Перемещение меню: потяни за шапку панели** (область с логотипом и названием
  dclient, кроме крестика) — панель двигается и не выходит за пределы экрана.
- Оформление — **чёрно-серое**: чёрное жидкое стекло, серые тумблеры, слайдеры,
  вкладки и кнопки. Внизу экрана — переливающийся серо-чёрный водяной знак
  **dclient**.
- **Liquid Glass**: на iOS 26+ панель использует системный `UIGlassEffect`
  (подключается в рантайме, так что сборка работает и со старым SDK). На всех
  версиях iOS дополнительно работают собственные слои жидкого стекла в чёрно-серой
  гамме: плавающие серые световые пятна за размытием, глянцевый блик сверху,
  градиентная кайма-блик, медленно проходящая полоса-отсвет и стеклянные
  карточки с верхней подсветкой.
- Вне панели тачи проходят в игру; пока меню открыто, аим не трогает камеру.

## Совместимость

- **iOS 15.0 – 27.4**, архитектуры **arm64 + arm64e**
  (`-miphoneos-version-min=15.0`; Standoff 2 требует iOS 15+).
- Новые API (например, `UIGlassEffect` из iOS 26) используются только после
  проверки в рантайме — на iOS 15–25 и на будущих 27.x всё работает.
- В `esp.mm` / `menu.mm` / `antiban.mm` нет прямых ссылок на символы новее
  iOS 15, поэтому dylib собирается с любым Xcode.

## Сборка и выкладка (GitHub Actions)

Workflow **Build dclient (Standoff 2 IPA + dylib)** (`.github/workflows/build.yml`)
запускается на push в `main` и вручную (Actions → Run workflow):

1. `scripts/build_dylib.sh` собирает `dclient.dylib` под arm64 + arm64e.
2. Ищет исходный **расшифрованный IPA игры** в таком порядке:
   - `ipa_url` из ручного запуска workflow;
   - переменная репозитория `SOURCE_IPA_URL` (Settings → Secrets and variables →
     Actions → Variables);
   - `.ipa`-ассет любого релиза, имя которого не начинается с `dclient` /
     `DanyaCheat` (например, `source.ipa` или `Standoff2_1.2.0.ipa`);
   - `scripts/fetch_decrypt_day.py` — автоматическая попытка скачать
     `com.axlebolt.standoff2_v1.2.0_und3fined.ipa` (1.95 ГБ) с decrypt.day через
     Playwright/Chromium (кликает «Download for free» → бесплатный «Download» →
     «Get download link» → «Download» и качает подписанную ссылку). Если бесплатная
     ссылка упёрлась в дневной лимит или проверку — workflow всё равно завершится
     с собранным `dclient.dylib` и предупреждением.
3. `scripts/inject_ipa.sh` распаковывает IPA, кладёт dylib в
   `Standoff2.app/Frameworks/dclient.dylib`, добавляет `LC_LOAD_DYLIB` в
   `UnityFramework.framework/UnityFramework` через `insert_dylib`, подписывает
   ad-hoc и упаковывает IPA обратно.
4. Публикует релиз **standoff2-1.2.0-dclient** с
   `dclient_Standoff2_1.2.0.ipa` и `dclient.dylib` (если IPA > 2 ГиБ — режет на
   части `.part-aa/.part-ab`). Артефакты `dclient-dylib` и `dclient-ipa` также
   доступны во вкладке Actions.

### Где взять исходный IPA (Standoff 2 1.2.0)

- **decrypt.day** → Standoff 2, версия 1.2.0, файл
  `com.axlebolt.standoff2_v1.2.0_und3fined.ipa`, 1.95 ГБ (страница
  `https://decrypt.day/app/id1359706682`). Нужна расшифрованная (decrypted) IPA,
  обычная App Store-копия не подойдёт.
- Скачанный файл один раз приложите к любому релизу репозитория под именем
  `source.ipa` — дальше workflow будет брать его сам (или прописывайте прямую
  ссылку в `SOURCE_IPA_URL` / `ipa_url`).

## Установка IPA

- **ESign / Scarlet / Sideloadly**: импортируйте `dclient_Standoff2_1.2.0.ipa`
  и подпишите своим Apple ID (бесплатная подпись — на 7 дней).
- **TrollStore**: откройте IPA в TrollStore (iOS 14–17 с подходящей версией
  TrollStore; на новых iOS — через ESign/Sideloadly).
- В игре тапните три раза по экрану — появится меню.

## Настройка под версию игры

Имена классов и полей Standoff 2 1.2.0 лежат в одном файле — `src/offsets.hpp`:
`PlayerController`, `BipedMap`, `RecoilControl`, `CameraScopeZoomer`, поля
`_hp/_health`, `_team`, `_alive`, `_isLocal`, `headPosition` и т. д. Всё ищется
в рантайме через IL2CPP-рефлексию (`il2cpp_class_from_name`,
`il2cpp_class_get_field_from_name`), а список игроков — через
`UnityEngine.Object.FindObjectsOfType(PlayerController)`.

Если после обновления игры ESP/аим перестали видеть игроков — откройте меню →
**MISC → Copy class dump** → вставьте отчёт в чат/заметку и поправьте имена в
`src/offsets.hpp` под новую сборку. Статус в меню показывает `entities: N · ok`
(или `waiting` / `no il2cpp`), а в строке ниже — какие поля найдены
(`player=… biped=… recoil=… hp=… head=… team=… local=…`).

## Анти-бан: что сделано, чтобы не поймать бан

1. **Не трогаем код игры.** ESP читает через `vm_read_overwrite` / IL2CPP API;
   наведение — только через штатный `Transform.set_rotation`. Никаких хуков,
   свайзлов и патчей GOT (Warden проверяет прологи и GOT-слоты `open /
   task_info / dlsym / dladdr / _dyld_get_image_name`).
2. **Библиотеки нет в списке образов dyld.** dylib называется
   `libAppTelemetry.dylib` с install-name `/usr/lib/libAppTelemetry.dylib`, а
   dyld подставляется копия списка образов без неё (`dyld_all_image_infos`
   находится через `task_info`, сам массив dyld не меняется — только
   указатель). `_dyld_image_count()`, `_dyld_get_image_name()` и
   `_dyld_get_image_header()` видят столько же библиотек, сколько в чистой
   игре; при загрузке новой библиотеки список пересобирается по колбэку dyld.
3. **Имя в load command UnityFramework** в памяти переписывается на системный
   путь (`/usr/lib/libAccessibility.dylib`).
4. **До открытия меню dylib ничего не делает:** ни окна, ни CADisplayLink, ни
   обращений к IL2CPP, ни Keychain — всё создаётся при первом трёхпальцевом
   двойном тапе. На экране входа от нас только жест на окне игры.
5. **Тихая библиотека:** `-fvisibility=hidden`, нейтральные имена ObjC-классов
   (`DCGlassPanelView`, `DCRenderView`, `DCSurfaceWindow`, `DCGlassCard`), без
   логов, файлов и сетевых запросов.
6. **Humanize** включён по умолчанию — наведение не выглядит роботом. Для
   «без бана» играйте с Aim Bot + Humanize; Rage Mode — самый заметный режим,
   его лучше не держать включённым постоянно.
7. **Честно:** Warden снимает отпечаток приложения (включая хеш кода образов в
   бандле и признаки sideload-подписи) и отправляет его на сервер при входе.
   Полностью невидимым для серверных проверок sideload-IPA с dylib не бывает —
   этот слой снижает риск, но 100% гарантии «без бана» не даёт. Используйте
   аккаунт, который не жалко.

## Структура

| Файл | Что внутри |
|------|------------|
| `src/main.mm` | точка входа (`__attribute__((constructor))`), проверка bundle id, запуск модулей |
| `src/cheat.hpp` | конфиг, типы, объявления модулей |
| `src/memory.hpp` | безопасное чтение памяти (`vm_read_overwrite`) |
| `src/il2cpp.hpp` | рантайм-загрузка il2cpp API (UnityFramework → все образы → symtab) |
| `src/offsets.hpp` | имена классов/полей Standoff 2 1.2.0 |
| `src/game.mm` | камера, сбор игроков через FindObjectsOfType, world→screen, no-recoil, вращение камеры |
| `src/aim.mm` | aimbot, silent aim, rage, humanize |
| `src/esp.mm` | оверлейное окно, отрисовка ESP/FOV-круга, CADisplayLink-тик |
| `src/menu.mm` | меню 4:3, liquid glass, вкладки RAGE/ESP/MISC, тумблеры/слайдеры, тройной тап, крестик |
| `src/antiban.mm` | ObjC-свайплы, скрытие следов, детект тройного тапа и «палец на экране» |
| `src/dumper.mm` | дамп классов il2cpp в буфер обмена |
| `scripts/build_dylib.sh` | сборка `dclient.dylib` (arm64 + arm64e) |
| `scripts/inject_ipa.sh` | вшивание dylib в IPA + ad-hoc подпись |
| `scripts/fetch_decrypt_day.py` | автоматическая загрузка IPA с decrypt.day через Playwright |
| `.github/workflows/build.yml` | CI: dylib + IPA + релиз |

## Ручная сборка (macOS/Theos)

```sh
bash scripts/build_dylib.sh dist/dclient.dylib   # без Theos
# или
make                                              # Theos, если установлен
bash scripts/inject_ipa.sh Standoff2.ipa out.ipa dist/dclient.dylib
```

## Оговорки

- Код собирается в CI; в игре на реальном устройстве он не проверялся. Если
  классы игры отличаются от имён в `offsets.hpp`, меню и анти-бан всё равно
  заработают, а статус покажет `waiting` — снимите class dump и поправьте имена.
- Использование сторонних модификаций — нарушение правил Standoff 2; бан
  возможен.
