#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE_SDK_DIR="$ROOT_DIR/.cache/sdk"
WORK_DIR="$ROOT_DIR/build/work"
DIST_DIR="$ROOT_DIR/dist"
PYTHON_BIN="${PYTHON_BIN:-python3}"

if [[ -x "$ROOT_DIR/.venv/bin/python" ]]; then
    PYTHON_BIN="$ROOT_DIR/.venv/bin/python"
fi

mkdir -p "$CACHE_SDK_DIR" "$WORK_DIR" "$DIST_DIR"

verify_app_bundle() {
    local app_path="$1"
    local expected_ver="$2"

    echo "Verifying $app_path ..."
    "$PYTHON_BIN" - "$app_path" "$expected_ver" <<'PY'
import ast
import plistlib
import sys
from pathlib import Path

app = Path(sys.argv[1])
expected_ver = sys.argv[2]

main_py = app / "base" / "main.py"
if not main_py.is_file():
    raise SystemExit(f"Missing {main_py}")
src = main_py.read_text(encoding="utf-8")
assert "RENPY_HOST_GAMEDIR" in src, "base/main.py missing RENPY_HOST_GAMEDIR"
ast.parse(src, filename=str(main_py))

plist_path = app / "Info.plist"
with plist_path.open("rb") as fh:
    plist = plistlib.load(fh)

assert "UIFileSharingEnabled" not in plist, "UIFileSharingEnabled must not be present"
assert "LSSupportsOpeningDocumentsInPlace" not in plist, "LSSupportsOpeningDocumentsInPlace must not be present"
for key in ("NSFaceIDUsageDescription", "CFBundleDisplayName", "Ren2iOSEngineVersion"):
    assert key in plist and plist[key], f"Missing {key} in Info.plist"
assert plist["Ren2iOSEngineVersion"] == expected_ver, f"Version mismatch: {plist['Ren2iOSEngineVersion']}"
print("Verified:", plist["CFBundleDisplayName"], plist["CFBundleIdentifier"], plist["Ren2iOSEngineVersion"])
PY
}

build_host() {
    local ver="$1"
    local py_major sdl_major bundle_id display_name product_name ipa_name legacy_flag=""

    case "$ver" in
        8.6.2)
            py_major=3
            sdl_major=3
            bundle_id="local.personal.ren2ios"
            display_name="Ren2iOS"
            product_name="Ren2iOS"
            ipa_name="Ren2iOS-8.6.2-unsigned.ipa"
            ;;
        7.8.7)
            py_major=2
            sdl_major=2
            bundle_id="local.personal.ren2ios.legacy"
            display_name="Ren2iOS Legacy"
            product_name="Ren2iOSLegacy"
            ipa_name="Ren2iOS-Legacy-7.8.7-unsigned.ipa"
            legacy_flag="--legacy"
            ;;
        *)
            echo "Unsupported Ren'Py version: $ver (expected 8.6.2 or 7.8.7)" >&2
            exit 1
            ;;
    esac

    if ! xcodebuild -showsdks 2>/dev/null | grep -q "iphoneos"; then
        echo "Error: Xcode with iPhoneOS SDK is required to build .ipa locally." >&2
        echo "Active developer dir: $(xcode-select -p 2>/dev/null || true)" >&2
        exit 1
    fi

    local sdk_zip="$CACHE_SDK_DIR/renpy-${ver}-sdk.zip"
    local renios_zip="$CACHE_SDK_DIR/renpy-${ver}-renios.zip"

    if [[ ! -f "$sdk_zip" ]]; then
        echo "Downloading renpy-${ver}-sdk.zip ..."
        curl -fSL -o "$sdk_zip" "https://www.renpy.org/dl/${ver}/renpy-${ver}-sdk.zip"
    fi
    if [[ ! -f "$renios_zip" ]]; then
        echo "Downloading renpy-${ver}-renios.zip ..."
        curl -fSL -o "$renios_zip" "https://www.renpy.org/dl/${ver}/renpy-${ver}-renios.zip"
    fi

    local ver_work="$WORK_DIR/$ver"
    local sdk_unpack="$ver_work/sdk"
    local sdk_dir="$sdk_unpack/renpy-${ver}-sdk"
    local dummy_proj="$ver_work/dummy_game"
    local xcode_proj_dir="$ver_work/xcode_project"
    local derived_dir="$ver_work/DerivedData"

    rm -rf "$ver_work"
    mkdir -p "$sdk_unpack" "$dummy_proj/game"

    echo "Unpacking Ren'Py $ver SDK + renios ..."
    unzip -q "$sdk_zip" -d "$sdk_unpack"
    unzip -q -o "$renios_zip" -d "$sdk_dir"

    printf 'define config.name = "%s"\ndefine config.version = "1.0"\n' "$product_name" > "$dummy_proj/game/options.rpy"
    printf 'label start:\n    return\n' > "$dummy_proj/game/script.rpy"
    printf '{"build_info": {}, "type": "hidden"}\n' > "$dummy_proj/project.json"

    echo "Running ios_create for $ver ..."
    SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy \
        "$sdk_dir/renpy.sh" "$sdk_dir/launcher" ios_create "$dummy_proj" "$xcode_proj_dir"

    # Ensure zero game bytes in base/game
    rm -rf "$xcode_proj_dir/base/game"
    mkdir -p "$xcode_proj_dir/base/game"

    echo "Generating AppIcon.appiconset ($display_name) ..."
    "$PYTHON_BIN" "$ROOT_DIR/scripts/prepare_icons.py" \
        --create-default \
        --source "$ROOT_DIR/assets/icon.png" \
        --dest "$xcode_proj_dir/Media.xcassets/AppIcon.appiconset" \
        $legacy_flag

    echo "Patching host project ($ver) ..."
    "$PYTHON_BIN" "$ROOT_DIR/scripts/patch_ios_host.py" \
        --project-dir "$xcode_proj_dir" \
        --sdk-dir "$sdk_dir" \
        --host-src "$ROOT_DIR/ios/Ren2iOS" \
        --engine-version "$ver" \
        --py-major "$py_major" \
        --sdl-major "$sdl_major" \
        --bundle-id "$bundle_id" \
        --display-name "$display_name" \
        --product-name "$product_name"

    local xcproj
    xcproj="$(find "$xcode_proj_dir" -maxdepth 1 -name '*.xcodeproj' | head -n 1)"
    local scheme_name
    scheme_name="$(basename "$xcproj" .xcodeproj)"

    echo "Building unsigned .app via xcodebuild ($scheme_name) ..."
    xcodebuild \
        -project "$xcproj" \
        -scheme "$scheme_name" \
        -configuration Release \
        -sdk iphoneos \
        -derivedDataPath "$derived_dir" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGN_IDENTITY="" \
        clean build

    local built_app
    built_app="$(find "$derived_dir/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' | head -n 1)"
    if [[ -z "$built_app" || ! -d "$built_app" ]]; then
        echo "Error: Built .app not found in $derived_dir/Build/Products/Release-iphoneos" >&2
        exit 1
    fi

    verify_app_bundle "$built_app" "$ver"

    local payload_stage="$ver_work/ipa_stage"
    rm -rf "$payload_stage"
    mkdir -p "$payload_stage/Payload"
    cp -R "$built_app" "$payload_stage/Payload/"

    local ipa_out="$DIST_DIR/$ipa_name"
    rm -f "$ipa_out"
    (cd "$payload_stage" && zip -qry "$ipa_out" Payload)
    echo "Built unsigned IPA: $ipa_out"
}

TARGET="${1:-all}"
case "$TARGET" in
    all)
        build_host "8.6.2"
        build_host "7.8.7"
        ;;
    8.6.2|7.8.7)
        build_host "$TARGET"
        ;;
    *)
        echo "Usage: $0 [8.6.2|7.8.7|all]" >&2
        exit 1
        ;;
esac
