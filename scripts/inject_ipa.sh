#!/bin/bash
# Injects dclient.dylib into a decrypted Standoff 2 IPA, re-signs it ad-hoc
# and repacks the result. macOS only. insert_dylib must be on PATH.
#
# Stealth naming follows the ZENIN approach (libAppTelemetry.dylib with a
# system-looking install name) while loading through UnityFramework, the loader
# point that was proven stable on iOS 15 .. 27.4.

set -euo pipefail

IPA="${1:?usage: inject_ipa.sh input.ipa output.ipa [dylib]}"
OUT="${2:?usage: inject_ipa.sh input.ipa output.ipa [dylib]}"
DYLIB="${3:-dist/dclient.dylib}"

[ -f "$IPA" ] || { echo "ERROR: IPA not found: $IPA" >&2; exit 1; }
[ -f "$DYLIB" ] || { echo "ERROR: dylib not found: $DYLIB" >&2; exit 1; }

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

NEW_LC="@executable_path/Frameworks/libAppTelemetry.dylib"

# 1. Prefer UnityFramework, the loader point used by every build that launched.
if [ -f "$UF_BIN" ]; then
    if otool -L "$UF_BIN" | grep -q "dclient.dylib"; then
        OLD_PATH="$(otool -L "$UF_BIN" | grep "dclient.dylib" | head -1 | awk '{print $1}')"
        echo "    retargeting UnityFramework link: $OLD_PATH -> $NEW_LC"
        install_name_tool -change "$OLD_PATH" "$NEW_LC" "$UF_BIN" 2>/dev/null || true
        if otool -L "$UF_BIN" | grep -q "dclient.dylib"; then
            echo "WARNING: could not retarget old link, keeping legacy dclient.dylib file"
            cp "$DYLIB" "$FRAMEWORKS/dclient.dylib"
            chmod 755 "$FRAMEWORKS/dclient.dylib"
            install_name_tool -id "/usr/lib/libAppTelemetry.dylib" "$FRAMEWORKS/dclient.dylib" 2>/dev/null || true
            codesign --force --sign - "$FRAMEWORKS/dclient.dylib" >/dev/null 2>&1 || true
        fi
    fi
    if ! otool -L "$UF_BIN" | grep -q "dclient.dylib" && \
       ! otool -L "$UF_BIN" | grep -q "libAppTelemetry.dylib"; then
        command -v insert_dylib >/dev/null 2>&1 || { echo "ERROR: insert_dylib not on PATH" >&2; exit 1; }
        echo "    inserting load command into UnityFramework"
        insert_dylib "$NEW_LC" "$UF_BIN" --inplace --all-yes
    fi
fi

UF_OK=0
MAIN_OK=0
if [ -f "$UF_BIN" ] && otool -L "$UF_BIN" | grep -qE "libAppTelemetry.dylib|dclient.dylib"; then UF_OK=1; fi
if [ -f "$MAIN_BIN" ] && otool -L "$MAIN_BIN" | grep -q "libAppTelemetry.dylib"; then MAIN_OK=1; fi

# If UnityFramework loads it, neutralize any leftover main-executable link from
# earlier builds so there is exactly one injection point.
if [ "$UF_OK" -eq 1 ]; then
    if [ "$MAIN_OK" -eq 1 ]; then
        MAIN_PATH="$(otool -L "$MAIN_BIN" | grep "libAppTelemetry.dylib" | head -1 | awk '{print $1}')"
        echo "    neutralizing leftover main link: $MAIN_PATH"
        install_name_tool -change "$MAIN_PATH" "/usr/lib/libobjc.A.dylib" "$MAIN_BIN" 2>/dev/null || true
    fi
elif [ "$MAIN_OK" -ne 1 ]; then
    command -v insert_dylib >/dev/null 2>&1 || { echo "ERROR: insert_dylib not on PATH" >&2; exit 1; }
    echo "    fallback: inserting load command into main executable"
    insert_dylib "$NEW_LC" "$MAIN_BIN" --inplace --all-yes
    MAIN_OK=1
fi

# Remove old dclient.dylib unless an existing load command still needs it.
if [ -f "$UF_BIN" ] && otool -L "$UF_BIN" | grep -q "dclient.dylib"; then
    :
elif otool -L "$MAIN_BIN" | grep -q "dclient.dylib"; then
    :
else
    rm -f "$FRAMEWORKS/dclient.dylib"
fi

LINKED=0
if [ -f "$UF_BIN" ] && otool -L "$UF_BIN" | grep -qE "libAppTelemetry.dylib|dclient.dylib"; then LINKED=1; fi
if otool -L "$MAIN_BIN" | grep -q "libAppTelemetry.dylib"; then LINKED=1; fi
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

echo "==> Verification"
[ -f "$DYLIB_OUT" ] || { echo "ERROR: injected dylib missing: $DYLIB_OUT" >&2; exit 1; }
MAIN_LIBS="$(otool -L "$MAIN_BIN" 2>/dev/null || true)"
UF_LIBS=""
if [ -f "$UF_BIN" ]; then UF_LIBS="$(otool -L "$UF_BIN" 2>/dev/null || true)"; fi
REFS=0
if printf '%s\n' "$MAIN_LIBS" | grep -q "libAppTelemetry.dylib"; then REFS=$((REFS + 1)); fi
if printf '%s\n' "$UF_LIBS" | grep -q "libAppTelemetry.dylib"; then REFS=$((REFS + 1)); fi
{
    echo "== injection report =="
    echo "app: $(basename "$APP")   exec: $(basename "$MAIN_BIN")"
    echo "-- main executable:"
    printf '%s\n' "$MAIN_LIBS" | grep -E "libAppTelemetry|dclient" || echo "   (no dclient reference)"
    echo "-- UnityFramework:"
    if [ -n "$UF_LIBS" ]; then
        printf '%s\n' "$UF_LIBS" | grep -E "libAppTelemetry|dclient" || echo "   (no dclient reference)"
    else
        echo "   (not present)"
    fi
    echo "-- loose dylibs in Frameworks:"
    ls -1 "$FRAMEWORKS" 2>/dev/null | grep -E "\.dylib$" || echo "   (none)"
    echo "load commands pointing at libAppTelemetry.dylib: $REFS"
    echo "-- signature:"
    codesign --verify --deep --strict "$APP" 2>&1 | head -n 6 || true
} > "$OUT_DIR/inject_report.txt" 2>&1
if [ "$REFS" -ne 1 ]; then
    echo "::warning::expected exactly one libAppTelemetry.dylib load command, found $REFS"
fi
echo "    load commands: $REFS (report: inject_report.txt)"

echo "==> Repackaging $OUT_ABS"
rm -f "$OUT_ABS"
( cd "$WORK/x" && zip -qry -9 "$OUT_ABS" Payload )
echo "DONE: $OUT_ABS ($(du -h "$OUT_ABS" | cut -f1))"
