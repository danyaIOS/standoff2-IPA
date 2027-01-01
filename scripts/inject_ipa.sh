#!/bin/bash
# Injects dclient.dylib into a decrypted Standoff 2 IPA, re-signs it ad-hoc
# and repacks the result. macOS only. insert_dylib must be on PATH.
#
# Usage: inject_ipa.sh input.ipa output.ipa [path/to/dclient.dylib]
set -euo pipefail

IPA="${1:?usage: inject_ipa.sh input.ipa output.ipa [dylib]}"
OUT="${2:?usage: inject_ipa.sh input.ipa output.ipa [dylib]}"
DYLIB="${3:-dist/dclient.dylib}"

[ -f "$IPA" ] || { echo "ERROR: IPA not found: $IPA" >&2; exit 1; }
[ -f "$DYLIB" ] || { echo "ERROR: dylib not found: $DYLIB" >&2; exit 1; }

DYLIB_NAME="$(basename "$DYLIB")"
OUT_DIR="$(cd "$(dirname "$OUT")" && pwd)"
OUT_ABS="$OUT_DIR/$(basename "$OUT")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Extracting $IPA"
unzip -q "$IPA" -d "$WORK/x"
APP="$(find "$WORK/x/Payload" -maxdepth 1 -name '*.app' -type d | head -1)"
[ -n "$APP" ] || { echo "ERROR: no Payload/*.app inside IPA" >&2; exit 1; }

EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist" 2>/dev/null || true)"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist" 2>/dev/null || true)"
echo "    app: $(basename "$APP")  bundle: ${BUNDLE_ID:-?}  exec: ${EXEC_NAME:-?}"

if [ -n "$BUNDLE_ID" ] && [ "${BUNDLE_ID#com.axlebolt}" = "$BUNDLE_ID" ]; then
    echo "WARNING: bundle id is not com.axlebolt.* — is this really the Standoff 2 IPA?" >&2
fi

echo "==> Injecting stealth library (ZENIN-style naming)"
FRAMEWORKS="$APP/Frameworks"
mkdir -p "$FRAMEWORKS"
DYLIB_OUT="$FRAMEWORKS/libAppTelemetry.dylib"
cp "$DYLIB" "$DYLIB_OUT"
chmod 755 "$DYLIB_OUT"
install_name_tool -id "/usr/lib/libAppTelemetry.dylib" "$DYLIB_OUT" 2>/dev/null || true
codesign --force --sign - "$DYLIB_OUT"

UF_BIN="$FRAMEWORKS/UnityFramework.framework/UnityFramework"
MAIN_BIN="$APP/${EXEC_NAME:-Standoff2}"
if [ ! -f "$MAIN_BIN" ]; then
    MAIN_BIN="$(find "$APP" -maxdepth 1 -type f -perm -111 | head -1)"
fi
[ -n "$MAIN_BIN" ] && [ -f "$MAIN_BIN" ] || { echo "ERROR: main binary not found" >&2; exit 1; }

# Remove old runtime-visible dclient traces from previous builds and point the
# old UnityFramework load command at an already loaded system image.
rm -f "$FRAMEWORKS/dclient.dylib"
if [ -f "$UF_BIN" ] && otool -L "$UF_BIN" | grep -q "dclient.dylib"; then
    OLD_PATH="$(otool -L "$UF_BIN" | grep "dclient.dylib" | head -1 | awk '{print $1}')"
    echo "    neutralizing old UnityFramework link: $OLD_PATH"
    install_name_tool -change "$OLD_PATH" "/usr/lib/libobjc.A.dylib" "$UF_BIN" 2>/dev/null || true
fi
if [ -f "$UF_BIN" ] && otool -L "$UF_BIN" | grep -q "dclient.dylib"; then
    echo "WARNING: keeping legacy dclient.dylib path as fallback"
    cp "$DYLIB" "$FRAMEWORKS/dclient.dylib"
    chmod 755 "$FRAMEWORKS/dclient.dylib"
    install_name_tool -id "/usr/lib/libAppTelemetry.dylib" "$FRAMEWORKS/dclient.dylib" 2>/dev/null || true
    codesign --force --sign - "$FRAMEWORKS/dclient.dylib" >/dev/null 2>&1 || true
fi

echo "    load command -> $(basename "$MAIN_BIN")"
if otool -L "$MAIN_BIN" | grep -q "libAppTelemetry.dylib"; then
    echo "    already linked to libAppTelemetry.dylib"
else
    command -v insert_dylib >/dev/null 2>&1 || { echo "ERROR: insert_dylib not on PATH" >&2; exit 1; }
    cp "$MAIN_BIN" "$WORK/main.backup"
    if ! insert_dylib "@executable_path/Frameworks/libAppTelemetry.dylib" "$MAIN_BIN" --inplace --all-yes; then
        echo "WARNING: insert_dylib into main failed, trying UnityFramework"
        cp "$WORK/main.backup" "$MAIN_BIN"
        if [ -f "$UF_BIN" ] && ! otool -L "$UF_BIN" | grep -q "libAppTelemetry.dylib"; then
            insert_dylib "@executable_path/Frameworks/libAppTelemetry.dylib" "$UF_BIN" --inplace --all-yes
        fi
    fi
fi
LINKED=0
otool -L "$MAIN_BIN" | grep -q "libAppTelemetry.dylib" && LINKED=1
if [ -f "$UF_BIN" ] && otool -L "$UF_BIN" | grep -q "libAppTelemetry.dylib"; then LINKED=1; fi
if [ "$LINKED" -ne 1 ]; then
    echo "ERROR: injected load command not found" >&2
    exit 1
fi
echo "    verified load command for libAppTelemetry.dylib"
if [ -f "$UF_BIN" ]; then
    touch -r "$UF_BIN" "$DYLIB_OUT" 2>/dev/null || true
fi

# Sideload tools re-sign the app themselves; the copy we ship stays valid for
# TrollStore / ad-hoc installs.
rm -f "$APP/embedded.mobileprovision"

echo "==> Re-signing (ad-hoc)"
if [ -d "$FRAMEWORKS" ]; then
    while IFS= read -r -d '' fw; do
        codesign --force --sign - "$fw" >/dev/null 2>&1 || true
    done < <(find "$FRAMEWORKS" -maxdepth 1 -name '*.framework' -type d -print0)
fi
[ -f "$MAIN_BIN" ] && codesign --force --sign - "$MAIN_BIN" >/dev/null 2>&1 || true
codesign --force --sign - --deep --preserve-metadata=entitlements,identifier,flags "$APP" >/dev/null 2>&1 \
  || codesign --force --sign - --deep "$APP" >/dev/null 2>&1 \
  || echo "WARNING: codesign --deep returned an error (sideload re-sign will fix it)"

echo "==> Repackaging $OUT_ABS"
rm -f "$OUT_ABS"
( cd "$WORK/x" && zip -qry -9 "$OUT_ABS" Payload )
echo "DONE: $OUT_ABS ($(du -h "$OUT_ABS" | cut -f1))"
