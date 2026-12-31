#!/usr/bin/env bash
# Copyright (c) 2027 The KiDock authors
# SPDX-License-Identifier: Apache-2.0
#
# Download (or verify locally) the matching prebuilt KiDockCore.xcframework
# archive from GitHub Releases and verify its exact SHA-256 checksum before
# extracting into vendor/KiDockCore.xcframework.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${KIDOCK_CORE_VERSION:-0.1.0}"
ARCHIVE_NAME="KiDockCore-v${VERSION}.xcframework.zip"
EXPECTED_ZIP_SHA256="35d22653b4085883081ed13c787aa23ee17c557b47c2edf6f297a4f992d395aa"
EXPECTED_LIB_SHA256="ed387b2808cacb7c17277e72104ac534da541e3099301ded8aaf7c5d8b77ddb5"
RELEASE_URL="${KIDOCK_CORE_URL:-https://github.com/kido-sh/kidock/releases/download/v${VERSION}/${ARCHIVE_NAME}}"

VENDOR_DIR="${KIDOCK_VENDOR_DIR:-$ROOT_DIR/vendor}"
LOCAL_ARCHIVE="${KIDOCK_CORE_ARCHIVE:-}"
FORCE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --local)
            if [[ -z "${2:-}" ]]; then
                echo "error: --local requires a path to ${ARCHIVE_NAME}" >&2
                exit 1
            fi
            LOCAL_ARCHIVE="$2"
            shift
            ;;
        --out|-o)
            if [[ -z "${2:-}" ]]; then
                echo "error: --out requires a directory path" >&2
                exit 1
            fi
            VENDOR_DIR="$2"
            shift
            ;;
        --force)
            FORCE=1
            ;;
        -h|--help)
            echo "usage: $0 [--local /path/to/${ARCHIVE_NAME}] [--out vendor_dir] [--force]"
            exit 0
            ;;
        *)
            echo "error: unknown option '$1'" >&2
            exit 1
            ;;
    esac
    shift
done

sha256_of() {
    shasum -a 256 "$1" | awk '{print $1}'
}

TARGET_XCFW="$VENDOR_DIR/KiDockCore.xcframework"
TARGET_LIB="$TARGET_XCFW/ios-arm64/libKiDockCore.a"
TARGET_SHIMS_DIR="$TARGET_XCFW/ios-arm64/Frameworks"

if [[ "$FORCE" == "0" && -f "$TARGET_LIB" && -d "$TARGET_SHIMS_DIR" ]]; then
    cur_lib_sha="$(sha256_of "$TARGET_LIB")"
    cur_shim_count="$(find "$TARGET_SHIMS_DIR" -maxdepth 1 -name '*.dylib' | wc -l | tr -d ' ')"
    if [[ "$cur_lib_sha" == "$EXPECTED_LIB_SHA256" && "$cur_shim_count" == "35" ]]; then
        echo "KiDockCore v${VERSION} already verified at $TARGET_XCFW (SHA-256 ok, 35 shims)"
        exit 0
    fi
fi

SCRATCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kidock-core-fetch.XXXXXX")"
trap 'rm -rf "$SCRATCH_DIR"' EXIT

ARCHIVE_PATH="$SCRATCH_DIR/$ARCHIVE_NAME"
if [[ -n "$LOCAL_ARCHIVE" ]]; then
    if [[ ! -f "$LOCAL_ARCHIVE" ]]; then
        echo "error: local archive not found: $LOCAL_ARCHIVE" >&2
        exit 1
    fi
    cp "$LOCAL_ARCHIVE" "$ARCHIVE_PATH"
    echo "Using local KiDockCore archive: $LOCAL_ARCHIVE"
else
    echo "Downloading $RELEASE_URL ..."
    curl -fsSL --retry 3 -o "$ARCHIVE_PATH" "$RELEASE_URL"
fi

ACTUAL_ZIP_SHA256="$(sha256_of "$ARCHIVE_PATH")"
if [[ "$ACTUAL_ZIP_SHA256" != "$EXPECTED_ZIP_SHA256" ]]; then
    echo "error: SHA-256 mismatch for $ARCHIVE_NAME" >&2
    echo "  expected: $EXPECTED_ZIP_SHA256" >&2
    echo "  actual:   $ACTUAL_ZIP_SHA256" >&2
    exit 1
fi
echo "Verified archive SHA-256: $ACTUAL_ZIP_SHA256"

STAGE_DIR="$SCRATCH_DIR/extract"
mkdir -p "$STAGE_DIR"
unzip -q "$ARCHIVE_PATH" -d "$STAGE_DIR"

EXTRACTED_XCFW="$STAGE_DIR/KiDockCore.xcframework"
EXTRACTED_LIB="$EXTRACTED_XCFW/ios-arm64/libKiDockCore.a"
EXTRACTED_SHIMS="$EXTRACTED_XCFW/ios-arm64/Frameworks"

if [[ ! -f "$EXTRACTED_LIB" || ! -d "$EXTRACTED_SHIMS" ]]; then
    echo "error: extracted archive missing ios-arm64/libKiDockCore.a or ios-arm64/Frameworks" >&2
    exit 1
fi

ACTUAL_LIB_SHA256="$(sha256_of "$EXTRACTED_LIB")"
if [[ "$ACTUAL_LIB_SHA256" != "$EXPECTED_LIB_SHA256" ]]; then
    echo "error: inner libKiDockCore.a SHA-256 mismatch" >&2
    echo "  expected: $EXPECTED_LIB_SHA256" >&2
    echo "  actual:   $ACTUAL_LIB_SHA256" >&2
    exit 1
fi

SHIM_COUNT="$(find "$EXTRACTED_SHIMS" -maxdepth 1 -name '*.dylib' | wc -l | tr -d ' ')"
if [[ "$SHIM_COUNT" != "35" ]]; then
    echo "error: expected 35 compatibility shims inside KiDockCore.xcframework, found $SHIM_COUNT" >&2
    exit 1
fi

mkdir -p "$VENDOR_DIR"
rm -rf "$TARGET_XCFW"
mv "$EXTRACTED_XCFW" "$TARGET_XCFW"

echo "Installed KiDockCore v${VERSION} into $TARGET_XCFW (libKiDockCore.a SHA-256 verified, 35 shims)"
