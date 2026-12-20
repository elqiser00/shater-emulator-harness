#!/usr/bin/env bash
# Flowride: fetch the XAPK from the public link inside the runner and report what actually came back.
# Nothing is installed and no screen is touched; this only answers "can this machine download it".
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RUNTS="$(date +%Y%m%d-%H%M%S)"
if [ -f "$(dirname "$0")/lib/mask.sh" ]; then . "$(dirname "$0")/lib/mask.sh"; sh_mask_install; fi
note(){ echo "$*" | tee -a "$NOTES"; }

URL="https://d.apkpure.com/b/XAPK/com.flowride?version=latest"
note "flowride fetch test"
note "url: $URL"
note "run timestamp: $RUNTS"

note "=== is flowride already on this device? ==="
note "  pm path com.flowride: $(adb shell pm path com.flowride 2>/dev/null | tr -d '\r' || echo '<none>')"
note "  installed packages matching flow|ride: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -iE 'flow|ride' | paste -sd' ' - || echo none)"

note "=== download attempt (the runner's IP, not the user's) ==="
HDR="$LOG/flowride-headers.txt"
CODE=$(curl -sSL -A 'Mozilla/5.0 (Linux; Android 11) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36' \
  -D "$HDR" -o out/flowride.download -w '%{http_code}' "$URL" 2>/dev/null || echo 000)
SIZE=$(wc -c < out/flowride.download 2>/dev/null || echo 0)
note "  http=$CODE bytes=$SIZE"
note "  content-type: $(grep -i '^content-type:' "$HDR" 2>/dev/null | tail -1 | tr -d '\r')"
note "  content-disposition: $(grep -i '^content-disposition:' "$HDR" 2>/dev/null | tail -1 | tr -d '\r')"
note "  final url: $(grep -i '^location:' "$HDR" 2>/dev/null | tail -1 | tr -d '\r')"
if [ "$CODE" = "200" ] && [ "$SIZE" -gt 1000000 ]; then
  note "  file type: $(file -b out/flowride.download 2>/dev/null)"
  note "  sha256: $(sha256sum out/flowride.download | cut -d' ' -f1)"
  if unzip -l out/flowride.download >/dev/null 2>&1; then
    note "  zip contents (first 15):"
    unzip -l out/flowride.download 2>/dev/null | head -15 | sed 's/^/    /' >> "$NOTES"
    cp out/flowride.download out/flowride.xapk
    note "  kept as out/flowride.xapk for the artifact"
  else
    cp out/flowride.download out/flowride.xapk
    note "  not a zip - kept as out/flowride.xapk anyway"
  fi
else
  note "  DOWNLOAD_REFUSED http=$CODE bytes=$SIZE"
  head -c 300 out/flowride.download 2>/dev/null | sed 's/^/    body: /' >> "$NOTES" || true
fi
note "VERDICT: FLOWRIDE_FETCH_ATTEMPTED"
