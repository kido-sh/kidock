#!/usr/bin/env bash
# Copyright (c) 2027 The KiDock authors
# SPDX-License-Identifier: Apache-2.0
#
# Build KiDock.app, an unsigned .ipa, or a TrollStore .tipa for arm64 iPadOS
# (iOS 16.0+) by compiling the Apache-2.0 shell and input layer from source
# against the verified prebuilt KiDockCore.xcframework.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
IOS_MIN="${KIDOCK_IOS_MIN:-16.0}"
BUNDLE_ID="${KIDOCK_BUNDLE_ID:-sh.kido.kidock}"
BUILD_DIR="${KIDOCK_BUILD_DIR:-$ROOT_DIR/build}"
XCFW_DIR="${KIDOCK_CORE_XCFW:-$ROOT_DIR/vendor/KiDockCore.xcframework}"
MODE="app"
OUT_ARCHIVE=""
BUILD_PROFILE=""

REQUIRED_SHIMS=(
    libKidoAVFoundation.dylib
    libKidoAppKit.dylib
    libKidoAppServices.dylib
    libKidoAudioToolbox.dylib
    libKidoAudioUnit.dylib
    libKidoCF.dylib
    libKidoCG.dylib
    libKidoCS.dylib
    libKidoCarbon.dylib
    libKidoCarbonCore.dylib
    libKidoCocoa.dylib
    libKidoColorSync.dylib
    libKidoCoreAudio.dylib
    libKidoCoreVideo.dylib
    libKidoCurl.dylib
    libKidoFoundation.dylib
    libKidoGameController.dylib
    libKidoHIServices.dylib
    libKidoHIToolbox.dylib
    libKidoIOKit.dylib
    libKidoLDAP.dylib
    libKidoLaunchServices.dylib
    libKidoMetal.dylib
    libKidoOpenCL.dylib
    libKidoOpenGL.dylib
    libKidoQC.dylib
    libKidoQuartz.dylib
    libKidoSecFnd.dylib
    libKidoSecurity.dylib
    libKidoSparkleStub.dylib
    libKidoSwiftUI.dylib
    libKidoSysCompat.dylib
    libKidoSystem.dylib
    libKidoVideoToolbox.dylib
    libswiftAppKit.dylib
)

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            MODE="app"
            ;;
        --unsigned-ipa)
            MODE="unsigned-ipa"
            if [[ -n "${2:-}" && "${2}" != -* ]]; then
                OUT_ARCHIVE="$2"
                shift
            fi
            ;;
        --trollstore-tipa)
            MODE="trollstore-tipa"
            if [[ -n "${2:-}" && "${2}" != -* ]]; then
                OUT_ARCHIVE="$2"
                shift
            fi
            ;;
        --profile)
            if [[ -z "${2:-}" ]]; then
                echo "error: --profile requires sideload or trollstore" >&2
                exit 1
            fi
            BUILD_PROFILE="$2"
            shift
            ;;
        --xcframework)
            if [[ -z "${2:-}" ]]; then
                echo "error: --xcframework requires a path" >&2
                exit 1
            fi
            XCFW_DIR="$2"
            shift
            ;;
        --output|-o)
            if [[ -z "${2:-}" ]]; then
                echo "error: --output requires a path" >&2
                exit 1
            fi
            OUT_ARCHIVE="$2"
            shift
            ;;
        -h|--help)
            echo "usage: $0 [--app | --unsigned-ipa [out.ipa] | --trollstore-tipa [out.tipa]] [--profile sideload|trollstore] [--xcframework path]"
            exit 0
            ;;
        *)
            echo "error: unknown option '$1'" >&2
            exit 1
            ;;
    esac
    shift
done

if [[ -z "$BUILD_PROFILE" ]]; then
    if [[ "$MODE" == "trollstore-tipa" ]]; then
        BUILD_PROFILE="trollstore"
    else
        BUILD_PROFILE="sideload"
    fi
fi

case "$BUILD_PROFILE" in
    sideload)
        BUILD_PROFILE_MACRO="KIDOCK_PROFILE_SIDELOAD"
        ;;
    trollstore)
        BUILD_PROFILE_MACRO="KIDOCK_PROFILE_TROLLSTORE"
        ;;
    *)
        echo "error: unsupported profile '$BUILD_PROFILE' (expected sideload or trollstore)" >&2
        exit 1
        ;;
esac

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

CORE_SLICE="$XCFW_DIR/ios-arm64"
CORE_LIB="$CORE_SLICE/libKiDockCore.a"
CORE_HEADERS="$CORE_SLICE/Headers"
CORE_SHIMS="$CORE_SLICE/Frameworks"

if [[ ! -f "$CORE_LIB" || ! -d "$CORE_HEADERS" || ! -d "$CORE_SHIMS" ]]; then
    echo "error: KiDockCore.xcframework not found at $XCFW_DIR" >&2
    echo "Run ./scripts/fetch-kidock-core.sh first." >&2
    exit 1
fi

SCRATCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kidock-shell-build.XXXXXX")"
trap 'rm -rf "$SCRATCH_DIR"' EXIT

OBJ_DIR="$SCRATCH_DIR/obj"
APP_DIR="$BUILD_DIR/KiDock.app"
rm -rf "$APP_DIR"
mkdir -p "$OBJ_DIR" "$APP_DIR/Frameworks"

echo "[1/4] Staging 35 compatibility shims from KiDockCore.xcframework..."
for base in "${REQUIRED_SHIMS[@]}"; do
    src="$CORE_SHIMS/$base"
    if [[ ! -f "$src" ]]; then
        echo "error: missing required shim in KiDockCore.xcframework: $base" >&2
        exit 1
    fi
    cp "$src" "$APP_DIR/Frameworks/$base"
done

echo "[2/4] Compiling Apache-2.0 shell and input layer (arm64-apple-ios${IOS_MIN}, profile=${BUILD_PROFILE})..."
IOS_FLAGS=(
    -arch arm64
    "-mios-version-min=${IOS_MIN}"
    -O2
    -Wall
    -Wextra
    -Werror
    -Wunguarded-availability
    -Wunguarded-availability-new
    -Wframe-larger-than=8192
    "-DKIDOCK_BUILD_PROFILE=${BUILD_PROFILE_MACRO}"
    -I "$ROOT_DIR/include"
    -I "$ROOT_DIR/input"
    -I "$ROOT_DIR/shell"
    -I "$CORE_HEADERS"
)

C_SRCS=(
    input/kidock_input_core.c
    input/kidock_touch_input.c
    input/kidock_virtual_controls_core.c
    input/kidock_hud_layout.c
    shell/kidock_icns_parser.c
)

OBJC_SRCS=(
    input/kidock_input_bridge.m
    input/kidock_input_dispatch.m
    shell/kidock_menu_bridge.m
    shell/kidock_panel_bridge.m
    shell/kidock_memory_guard.m
    shell/kidock_app_catalog.m
    shell/kidock_icon_loader.m
    shell/kidock_settings.m
    shell/kidock_symbol_report.m
    shell/kidock_settings_vc.m
    shell/kidock_virtual_controls.m
    shell/kidock_virtual_gamepad_bridge.m
    shell/kidock_hud_widgets.m
    shell/kidock_hud_overlay.m
    shell/kidock_soft_keyboard.m
    shell/kidock_control_popover.m
    shell/kidock_guest_host_vc.m
    shell/kidock_launchpad_views.m
    shell/kidock_launchpad_vc.m
    shell/kidock_shell_app.m
    shell/main.m
)

OBJS=()
for s in "${C_SRCS[@]}"; do
    obj="$OBJ_DIR/$(echo "$s" | tr '/' '_').o"
    xcrun -sdk iphoneos clang "${IOS_FLAGS[@]}" -c "$ROOT_DIR/$s" -o "$obj"
    OBJS+=("$obj")
done

for s in "${OBJC_SRCS[@]}"; do
    obj="$OBJ_DIR/$(echo "$s" | tr '/' '_').o"
    xcrun -sdk iphoneos clang "${IOS_FLAGS[@]}" -fobjc-arc -c "$ROOT_DIR/$s" -o "$obj"
    OBJS+=("$obj")
done

xcrun -sdk iphoneos clang -arch arm64 "-mios-version-min=${IOS_MIN}" -fobjc-arc \
    -Wl,-rpath,@executable_path/Frameworks \
    "${OBJS[@]}" \
    "$CORE_LIB" \
    -framework UIKit \
    -framework Foundation \
    -framework CoreFoundation \
    -framework CoreGraphics \
    -framework ImageIO \
    -framework QuartzCore \
    -framework Security \
    -framework GameController \
    -framework UniformTypeIdentifiers \
    -lz -lbz2 -lcompression \
    -o "$APP_DIR/KiDock"

echo "[3/4] Compiling AppIcon Assets.xcassets and packaging Info.plist..."
ASSETS_DIR="$ROOT_DIR/shell/resources/Assets.xcassets"
ACTOOL_PARTIAL_PLIST="$SCRATCH_DIR/actool-partial-info.plist"
xcrun actool \
    --compile "$APP_DIR" \
    --platform iphoneos \
    --minimum-deployment-target "$IOS_MIN" \
    --target-device ipad \
    --target-device iphone \
    --app-icon AppIcon \
    --output-partial-info-plist "$ACTOOL_PARTIAL_PLIST" \
    "$ASSETS_DIR" >/dev/null

python3 - "$ROOT_DIR/shell/resources/Info.plist" "$ACTOOL_PARTIAL_PLIST" "$APP_DIR/Info.plist" "$BUNDLE_ID" "$IOS_MIN" <<'PY'
import plistlib, sys
src, partial_path, dst, bundle_id, ios_min = sys.argv[1:6]
with open(src, "rb") as f:
    pl = plistlib.load(f)
with open(partial_path, "rb") as f:
    partial = plistlib.load(f)
for icon_key in ("CFBundleIcons", "CFBundleIcons~ipad"):
    val = partial.get(icon_key)
    if not isinstance(val, dict) or not val:
        sys.stderr.write(f"error: actool partial Info.plist missing {icon_key}\n")
        raise SystemExit(1)
    pl[icon_key] = val
pl["CFBundleIdentifier"] = bundle_id
pl["MinimumOSVersion"] = ios_min
with open(dst, "wb") as f:
    plistlib.dump(pl, f, fmt=plistlib.FMT_BINARY)
PY

python3 - "$APP_DIR" "$IOS_MIN" "${REQUIRED_SHIMS[@]}" <<'PY'
import os, re, subprocess, sys
app_dir, expected_minos = sys.argv[1:3]
bins = [os.path.join(app_dir, "KiDock")] + [os.path.join(app_dir, "Frameworks", s) for s in sys.argv[3:]]
plat_re = re.compile(r"^\s*platform\s+IOS\s*$", re.MULTILINE)
minos_re = re.compile(rf"^\s*minos\s+{re.escape(expected_minos)}\s*$", re.MULTILINE)
for b in bins:
    vt = subprocess.run(["xcrun", "vtool", "-show-build", b], capture_output=True, text=True)
    if vt.returncode != 0 or not plat_re.search(vt.stdout) or not minos_re.search(vt.stdout):
        sys.stderr.write(f"error: unexpected LC_BUILD_VERSION on {b}\n{vt.stdout}{vt.stderr}\n")
        raise SystemExit(1)
print(f"  Verified platform IOS minos {expected_minos} across {len(bins)} binaries")
PY

package_archive() {
    local raw_out="$1"
    local stage_name="$2"
    local out_dir out_base out_abs tmp_archive stage_dir
    out_dir="$(dirname "$raw_out")"
    out_base="$(basename "$raw_out")"
    mkdir -p "$out_dir"
    out_abs="$(cd "$out_dir" && pwd)/$out_base"
    tmp_archive="${out_abs}.tmp.$$"
    stage_dir="$SCRATCH_DIR/$stage_name"
    rm -rf "$stage_dir" "$tmp_archive"
    mkdir -p "$stage_dir/Payload"
    cp -R "$APP_DIR" "$stage_dir/Payload/KiDock.app"
    (cd "$stage_dir" && zip -qry "$tmp_archive" Payload)
    mv -f "$tmp_archive" "$out_abs"
    PACKAGED_OUT="$out_abs"
}

if [[ "$MODE" == "app" ]]; then
    echo "[4/4] Built unsigned KiDock.app bundle: $APP_DIR"
    exit 0
fi

if [[ "$MODE" == "unsigned-ipa" ]]; then
    echo "[4/4] Packaging unsigned .ipa..."
    rm -rf "$APP_DIR/_CodeSignature" "$APP_DIR/embedded.mobileprovision"
    OUT_PATH="${OUT_ARCHIVE:-$BUILD_DIR/KiDock-unsigned.ipa}"
    package_archive "$OUT_PATH" "ipa_stage"
    echo "Built unsigned IPA: $PACKAGED_OUT (profile=${BUILD_PROFILE}, minos=${IOS_MIN}, shims=35)"
    exit 0
fi

if [[ "$MODE" == "trollstore-tipa" ]]; then
    echo "[4/4] Applying safe TrollStore entitlements and packaging .tipa..."
    rm -f "$APP_DIR/embedded.mobileprovision"
    TS_ENT="$SCRATCH_DIR/entitlements-trollstore.merged.plist"
    python3 - "$ROOT_DIR/shell/resources/entitlements-trollstore.plist" "$TS_ENT" "$BUNDLE_ID" <<'PY'
import plistlib, sys
src, dst, bundle_id = sys.argv[1:4]
expected = {
    "application-identifier",
    "get-task-allow",
    "com.apple.developer.kernel.increased-memory-limit",
    "com.apple.developer.kernel.extended-virtual-addressing",
}
with open(src, "rb") as f:
    ents = plistlib.load(f)
if not isinstance(ents, dict) or set(ents.keys()) != expected:
    sys.stderr.write("error: entitlements-trollstore.plist must match exact 4-key allowlist\n")
    raise SystemExit(1)
ents["application-identifier"] = f"TROLLSTORE.{bundle_id}"
with open(dst, "wb") as f:
    plistlib.dump(ents, f)
PY
    for base in "${REQUIRED_SHIMS[@]}"; do
        codesign --force --sign - --timestamp=none "$APP_DIR/Frameworks/$base"
    done
    codesign --force --sign - --timestamp=none \
        --generate-entitlement-der \
        --entitlements "$TS_ENT" \
        "$APP_DIR"
    codesign --verify --strict --deep "$APP_DIR"
    OUT_PATH="${OUT_ARCHIVE:-$BUILD_DIR/KiDock-TrollStore.tipa}"
    package_archive "$OUT_PATH" "tipa_stage"
    echo "Built TrollStore TIPA: $PACKAGED_OUT (profile=${BUILD_PROFILE}, minos=${IOS_MIN}, shims=35)"
    exit 0
fi
