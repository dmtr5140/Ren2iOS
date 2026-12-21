# Ren2iOS - любая игра движка Ren'Py на iOS.

( 🇷🇺 Русский | [🇺🇸 English](README.en.md) )

Плеер Ren'Py для iOS. Всё хранится и работает строго локально на устройстве, без телеметрии.

Репозиторий собирает **два пустых unsigned `.ipa`**:
- **Ren2iOS** (`local.personal.ren2ios`) — **Ren'Py 8.6.2** (Python 3.12, SDL3), для новых игр. iOS 15.0+, нативный **Liquid Glass** на iOS 26+ (с возможностью вернуть классический дизайн в настройках) и классический тёмный интерфейс на iOS ≤ 18.
- **Ren2iOS Legacy** (`local.personal.ren2ios.legacy`) — **Ren'Py 7.8.7** (Python 2.7, SDL2), для старых игр. iOS 15.0+, классический тёмный интерфейс на всех версиях iOS и янтарный бейдж **`7`** на иконке.

---

## Возможности

- **Кроссплатформенность»:** поддержка `.apk`, `.zip`, `.xapk`, `.apks`, `.obb` и распакованных папок через `UIDocumentPickerViewController` (`asCopy: false`), потоковая распаковка поверх `zlib` с защитой от Zip Slip.
- **Проверка совместимости до распаковки:** безопасный парсер `.rpyc` (`REN'PY RPC2` и legacy) на Swift без выполнения pickle-кода определяет поколение Python (2 vs 3) и предупреждает, если игру нужно импортировать в другой хост.
- **Приватность:**
  - `UIFileSharingEnabled` и `LSSupportsOpeningDocumentsInPlace` удалены из `Info.plist`.
  - Контейнеры игр лежат под UUID в `Library/Application Support/vault/<UUID>/` с `URLFileProtection.complete` и `isExcludedFromBackup = true`.
  - Каталог (`catalog.enc`) и обложки (`covers/<uuid>.enc`) шифруются **AES-256-GCM** (`CryptoKit`) ключом из Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
  - На старте запрашивается Face ID / Touch ID / код-пароль (`LAContext`), а при уходе в фон (`willResignActive` / `willDeactivate`) поверх всех окон мгновенно выводится непрозрачная заглушка для App Switcher.
- **Интерфейс:**
  - Нижнее меню из двух вкладок (**Игры** | **Настройки**), сверху кнопка **`+`** для импорта.
  - В контекстном меню карточки: переименование, смена обложки (Фото / Файлы), режим клавиатуры (`Авто` / `Всегда показывать` / `Скрыть`), удаление контейнера.
  - Вкладка **Настройки**: переключатель **Liquid Glass** (в `Ren2iOS` на iOS 26+), проверка `embedded.mobileprovision` и `App Group` (`ProvisioningInspector`), просмотр и копирование `logs/log.txt` и `traceback.txt`.
- **Запуск игр:**
  - Одна игра за сессию (`exit(0)` при выходе).
  - При старте игры экран автоматически переводится и фиксируется в горизонтальной ориентации (landscape).
  - Для PC-игр (и при режиме «Всегда показывать») поверх SDL поднимается перетаскиваемая кнопка с оверлеем клавиатуры (**Ren'Py**: `Esc`, `Space`, `Enter`, `Tab`, тумблер `Ctrl`, `H`, `S`, `PgUp`, `PgDn`, `Shift+O/D/R`; **WASD / Буквы**; **`⌨️`** для системной клавиатуры).

---

## Структура репозитория

```text
Ren2iOS/
├── SPEC.md
├── README.md
├── assets/icon.png
├── ios/Ren2iOS/
│   ├── Ren2iOS-Bridging-Header.h
│   ├── Security/
│   ├── Storage/
│   ├── UI/
│   └── Bridge/
├── scripts/
│   ├── prepare_icons.py
│   ├── patch_ios_host.py
│   └── build_local.sh
├── tools/
│   ├── rpyc.py
│   ├── detect.py
│   └── tests/
└── .github/workflows/hosts.yml
```

---

## Получение `.ipa`

### Готовые сборки
В вкладке Release лежат готовые .ipa файлы, доступные к скачиванию любому желающему. Остается лишь подписать пакет, установить и пользоваться.

### Через GitHub Actions
Workflow [`.github/workflows/hosts.yml`](.github/workflows/hosts.yml) автоматически запускает `pytest` и собирает оба артефакта:
- `Ren2iOS-8.6.2-unsigned` (`macos-26`, Xcode 26 SDK)
- `Ren2iOS-Legacy-7.8.7-unsigned` (`macos-15`, Xcode 16 SDK)

Артефакты хранятся 1 день. Скачать можно во вкладке **Actions** или через `gh run download`.

### Локально на macOS
Требуется установленный **Xcode** с платформой **iOS** и Python 3 + `pillow`:
```bash
./scripts/build_local.sh        # собрать оба .ipa
./scripts/build_local.sh 8.6.2  # только Ren2iOS
./scripts/build_local.sh 7.8.7  # только Ren2iOS Legacy
```
Готовые файлы сохраняются в `dist/`:
- `dist/Ren2iOS-8.6.2-unsigned.ipa`
- `dist/Ren2iOS-Legacy-7.8.7-unsigned.ipa`

Подпись выполняется отдельно на устройстве (Feather / ESign / zsign) личным UDID-сертификатом `.p12` + `.mobileprovision`.

---

## Python-утилиты для десктопа

Запуск тестов:
```bash
pytest -v tools/tests/
```

Проверка игры перед переносом на iPhone (показывает формат, поколение Python и версию Ren'Py; `.rpa` читает напрямую без `pickle.loads()`):
```bash
python3 -m tools.detect /path/to/game.zip
python3 -m tools.rpyc /path/to/script.rpyc
```
*(Если игра распространяется в `.7z`, на десктопе распакуй её в папку или перепакуй в `.zip` — внутри iOS-приложения `.7z` намеренно не поддерживается.)*

### Сделано с помощью ИИ. (Gemini Hydrogen)
