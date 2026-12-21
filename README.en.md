# Ren2iOS - any Ren'Py game on iOS.

( [🇷🇺 Русский](README.md) | 🇺🇸 English )

A Ren'Py player for iOS. Everything is stored and executed strictly locally on the device, with no telemetry.

This repository builds **two empty unsigned `.ipa` hosts**:
- **Ren2iOS** (`local.personal.ren2ios`) — **Ren'Py 8.6.2** (Python 3.12, SDL3), for newer games. iOS 15.0+, native **Liquid Glass** on iOS 26+ (with a toggle in Settings to revert to the classic design) and classic dark UI on iOS ≤ 18.
- **Ren2iOS Legacy** (`local.personal.ren2ios.legacy`) — **Ren'Py 7.8.7** (Python 2.7, SDL2), for older games. iOS 15.0+, classic dark UI across all iOS versions and an amber **`7`** badge on the app icon.

---

## Features

- **Cross-platform formats:** supports `.apk`, `.zip`, `.xapk`, `.apks`, `.obb`, and unpacked folders via `UIDocumentPickerViewController` (`asCopy: false`), using streaming `zlib` extraction with Zip Slip protection.
- **Pre-extraction compatibility check:** a safe `.rpyc` parser (`RENPY RPC2` and legacy) in Swift inspects opcodes without executing pickle payloads to detect Python 2 vs Python 3 and warns if the game should be imported into the other host.
- **Privacy:**
  - `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` are removed from `Info.plist`.
  - Game containers live under UUIDs in `Library/Application Support/vault/<UUID>/` with `URLFileProtection.complete` and `isExcludedFromBackup = true`.
  - The catalog (`catalog.enc`) and covers (`covers/<uuid>.enc`) are encrypted with **AES-256-GCM** (`CryptoKit`) using a Keychain key (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
  - Face ID / Touch ID / device passcode (`LAContext`) is required on launch, and an opaque neutral privacy shield appears over all windows on `willResignActive` / `willDeactivate` to hide game frames in the App Switcher.
- **Interface:**
  - Bottom two-tab bar (**Games** | **Settings**) with **`+`** at the top for importing.
  - Card context menu: rename, change cover (Photos / Files), keyboard mode (`Auto` / `Always Show` / `Hide`), and delete container.
  - **Settings** tab: **Liquid Glass** toggle (in `Ren2iOS` on iOS 26+), `embedded.mobileprovision` and `App Group` diagnostics (`ProvisioningInspector`), and `logs/log.txt` & `traceback.txt` viewer with copy support.
- **Game runtime:**
  - One game per session (`exit(0)` on exit).
  - Automatically rotates and locks into landscape orientation when launching a game.
  - For PC builds (and when set to "Always Show"), a draggable floating button opens a keyboard overlay over SDL (**Ren'Py**: `Esc`, `Space`, `Enter`, `Tab`, `Ctrl` toggle, `H`, `S`, `PgUp`, `PgDn`, `Shift+O/D/R`; **WASD / Letters**; **`⌨️`** for the system keyboard).

---

## Repository Structure

```text
Ren2iOS/
├── SPEC.md
├── README.md
├── README.en.md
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

## Getting `.ipa` Files

### Prebuilt Releases
Prebuilt `.ipa` files are available in the **Releases** tab for anyone to download. All you need to do is sign the package, install, and enjoy.

### Via GitHub Actions
The [`.github/workflows/hosts.yml`](.github/workflows/hosts.yml) workflow automatically runs `pytest` and builds both artifacts:
- `Ren2iOS-8.6.2-unsigned` (`macos-26`, Xcode 26 SDK)
- `Ren2iOS-Legacy-7.8.7-unsigned` (`macos-15`, Xcode 16 SDK)

Artifacts are retained for 1 day and can be downloaded from the **Actions** tab or via `gh run download`.

### Locally on macOS
Requires **Xcode** with the **iOS** platform SDK and Python 3 + `pillow`:
```bash
./scripts/build_local.sh        # build both .ipa files
./scripts/build_local.sh 8.6.2  # Ren2iOS only
./scripts/build_local.sh 7.8.7  # Ren2iOS Legacy only
```
Built files are saved to `dist/`:
- `dist/Ren2iOS-8.6.2-unsigned.ipa`
- `dist/Ren2iOS-Legacy-7.8.7-unsigned.ipa`

Signing is performed separately on the device (Feather / ESign / zsign) using your personal `.p12` + `.mobileprovision`.

---

## Desktop Python Utilities

Run unit tests:
```bash
pytest -v tools/tests/
```

Inspect a game before transferring it to iPhone (shows format, Python generation, and Ren'Py version; reads `.rpa` archives directly without `pickle.loads()`):
```bash
python3 -m tools.detect /path/to/game.zip
python3 -m tools.rpyc /path/to/script.rpyc
```
*(If a game is distributed as `.7z`, unpack it into a folder or repackage it as `.zip` on desktop — `.7z` is intentionally not supported inside the iOS app.)*

### Made with AI. (Gemini Hydrogen)
