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

echo "==> Injecting $DYLIB_NAME"
FRAMEWORKS="$APP/Frameworks"
mkdir -p "$FRAMEWORKS"
cp "$DYLIB" "$FRAMEWORKS/$DYLIB_NAME"
chmod 755 "$FRAMEWORKS/$DYLIB_NAME"
install_name_tool -id "@executable_path/Frameworks/$DYLIB_NAME" "$FRAMEWORKS/$DYLIB_NAME" 2>/dev/null || true
codesign --force --sign - "$FRAMEWORKS/$DYLIB_NAME"

UF_BIN="$FRAMEWORKS/UnityFramework.framework/UnityFramework"
MAIN_BIN="$APP/${EXEC_NAME:-Standoff2}"
if [ -f "$UF_BIN" ]; then
    TARGET_BIN="$UF_BIN"
elif [ -f "$MAIN_BIN" ]; then
    TARGET_BIN="$MAIN_BIN"
else
    TARGET_BIN="$(find "$APP" -maxdepth 1 -type f -perm -111 | head -1)"
fi
[ -n "$TARGET_BIN" ] && [ -f "$TARGET_BIN" ] || { echo "ERROR: main binary not found" >&2; exit 1; }
if [ -f "$UF_BIN" ]; then
    # Blend the injected file's timestamp with the framework's so a bundle
    # listing does not stick out as "modified today".
    touch -r "$UF_BIN" "$FRAMEWORKS/$DYLIB_NAME" 2>/dev/null || true
fi
echo "    load command -> $(basename "$TARGET_BIN")"
if otool -L "$TARGET_BIN" | grep -q "$DYLIB_NAME"; then
    echo "    already linked to $DYLIB_NAME, just swapping the dylib"
else
    command -v insert_dylib >/dev/null 2>&1 || { echo "ERROR: insert_dylib not on PATH" >&2; exit 1; }
    insert_dylib "@executable_path/Frameworks/$DYLIB_NAME" "$TARGET_BIN" --inplace --all-yes
fi
if ! otool -L "$TARGET_BIN" | grep -q "$DYLIB_NAME"; then
    echo "ERROR: insert_dylib did not add the load command" >&2
    exit 1
fi
echo "    verified load command: $(otool -L "$TARGET_BIN" | grep "$DYLIB_NAME" | head -1 | awk '{print $1}')"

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
