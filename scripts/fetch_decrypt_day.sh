#!/bin/bash
# Best-effort automatic download of the decrypted Standoff 2 1.2.0 IPA from
# decrypt.day (file: com.axlebolt.standoff2_v1.2.0_und3fined.ipa, ~1.95 GB).
# decrypt.day gates the free link behind a session / Turnstile check and a
# daily limit, so this can fail; the workflow then reports what to upload.
#
# Usage: fetch_decrypt_day.sh output.ipa
set -euo pipefail

OUT="${1:-source.ipa}"
APP_ID="id1359706682"
DL_TOKEN="m4cg5-I17WmxXzYrbb-cD"
UA="Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
CJ="$(mktemp)"
trap 'rm -f "$CJ"' EXIT

PAGE="https://decrypt.day/app/${APP_ID}/dl/${DL_TOKEN}"

curl -fsSL --connect-timeout 20 --max-time 60 -A "$UA" -c "$CJ" -b "$CJ" "https://decrypt.day/app/${APP_ID}" -o /dev/null
curl -fsSL --connect-timeout 20 --max-time 60 -A "$UA" -c "$CJ" -b "$CJ" "$PAGE" -o /dev/null

RESP="$(curl -fsSL --connect-timeout 20 --max-time 90 -A "$UA" -c "$CJ" -b "$CJ" \
  -H "x-sveltekit-action: true" \
  -H "accept: application/json" \
  -H "Origin: https://decrypt.day" \
  -H "Referer: $PAGE" \
  -F "token=${DL_TOKEN}" -F "hasher=" "$PAGE" || true)"
echo "decrypt.day response: $(printf '%s' "$RESP" | head -c 500)"
echo

URL="$(printf '%s' "$RESP" | python3 -c '
import sys, re
s = sys.stdin.read()
m = re.search(r"https://decrypt\.day/fs/dl/[^\"\\\\]+", s)
print(m.group(0).replace("\\u0026", "&") if m else "")
')"

if [ -z "$URL" ]; then
    echo "decrypt.day did not return a download link (Turnstile / daily limit)." >&2
    exit 1
fi

curl -fL --retry 3 -A "$UA" -o "$OUT" "$URL"
ls -lh "$OUT"
