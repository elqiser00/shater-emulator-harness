#!/usr/bin/env bash
# FlowRide gate build (re-signed with a debug key) — does the app run at all on this image?
# This run answers ONE question: PairIP / licence / startup integrity. It types no code,
# redeems nothing, taps nothing that writes, and installs over nothing.
# A verdict is only ever printed from a frame or a dump that was actually read; a missing
# dump is GATE_NOT_VERIFIED, never a pass.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RED="$LOG/redact.txt"; : > "$RED"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.flowride}"
GATE="$PKG/com.flowride.gate.GateActivity"
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install

note(){ printf '%s\n' "$*" | tee -a "$NOTES"; }
cap(){ local tag="$1"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  if [ -s "out/$tag.$RUNTS.png" ]; then
    local h; h=$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)
    printf '%s  out/%s.%s\n' "$h" "$tag" "$RUNTS" >> "$MAN"
    echo "ocr-clean out/$tag.$RUNTS.png" >> "$RED"
    note "  frame $tag sha=$h"
  else
    rm -f "out/$tag.$RUNTS.png"
    note "  frame $tag NOT_CAPTURED"
  fi
}
# a dump proves it is fresh: delete first, require the word "dumped to", retry, then give up loudly
dump(){ local tag="$1"
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
  local out ok=0 try
  for try in 1 2 3; do
    out=$(adb shell uiautomator dump /sdcard/ui.xml 2>&1 | tr -d '\r')
    case "$out" in *"dumped to"*) ok=1; break ;; esac
    sleep 3
  done
  if [ "$ok" != "1" ]; then note "  dump $tag: NO_FRESH_DUMP ($(printf '%s' "$out" | head -1))"; return 1; fi
  adb pull /sdcard/ui.xml "$LOG/ui-$tag.xml" >/dev/null 2>&1 || { note "  dump $tag: PULL_FAILED"; return 1; }
  [ -s "$LOG/ui-$tag.xml" ] || { note "  dump $tag: EMPTY_FILE"; return 1; }
  if [ -f scripts/ui.py ]; then
    python3 scripts/ui.py texts "$LOG/ui-$tag.xml" > "$LOG/texts-$tag.txt" 2>/dev/null || true
  else
    python3 - "$LOG/ui-$tag.xml" > "$LOG/texts-$tag.txt" <<'PY'
import re,sys
s=open(sys.argv[1],encoding='utf-8',errors='replace').read()
for m in re.finditer(r'text="([^"]*)"', s):
    if m.group(1).strip():
        print(m.group(1))
PY
  fi
  local n; n=$(wc -l < "$LOG/texts-$tag.txt" 2>/dev/null); note "  dump $tag: ok lines=${n:-0}"
  return 0
}
alive(){ adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' | tr -d '\n'; }

note "== FlowRide gate: launch / PairIP check =="
note "package: $PKG"
note "apk: $APK bytes=$(wc -c < "$APK" 2>/dev/null || echo 0) sha=$(sha256sum "$APK" 2>/dev/null | cut -d' ' -f1)"
note "emulator api: $(adb shell getprop ro.build.version.sdk | tr -d '\r') abi: $(adb shell getprop ro.product.cpu.abi | tr -d '\r')"
note "play store present: $(adb shell pm list packages 2>/dev/null | grep -c com.android.vending)"
note "gms present: $(adb shell pm list packages 2>/dev/null | grep -c com.google.android.gms)"

note "-- install --"
adb uninstall "$PKG" >/dev/null 2>&1 || true
adb install -r "$APK" > "$LOG/install.txt" 2>&1
note "install: $(tr -d '\r' < "$LOG/install.txt" | tail -2 | tr '\n' ' ')"
if ! adb shell pm list packages 2>/dev/null | grep -q "$PKG"; then
  note "VERDICT: INSTALL_FAILED"
  exit 0
fi
note "install: package present"

adb logcat -c >/dev/null 2>&1 || true
note "-- launch $GATE --"
adb shell am start -W -n "$GATE" > "$LOG/start.txt" 2>&1
note "am start: $(tr -d '\r' < "$LOG/start.txt" | grep -E 'Status|Activity|TotalTime|Error' | tr '\n' ' ')"

sleep 8
P1="$(alive)"; note "pid after 8s: ${P1:-NONE}"
cap gate-08s
dump gate-08s || true

sleep 14
P2="$(alive)"; note "pid after 22s: ${P2:-NONE}"
cap gate-22s
dump gate-22s || true
note "resumed: $(adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -m1 -E 'topResumedActivity|mResumedActivity')"
note "crash dialog: $(adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -c -i 'AppErrors\|not responding')"

adb logcat -d -v brief > "$LOG/logcat.txt" 2>/dev/null || true
note "logcat lines: $(wc -l < "$LOG/logcat.txt" 2>/dev/null || echo 0)"
LIC=$(grep -ciE 'pairip|license|licensing|vending|LVL' "$LOG/logcat.txt" 2>/dev/null); LIC=${LIC:-0}
FAT=$(grep -cE 'FATAL EXCEPTION|AndroidRuntime.*(FATAL|E )' "$LOG/logcat.txt" 2>/dev/null); FAT=${FAT:-0}
note "logcat license-ish lines: $LIC"
note "logcat fatal lines: $FAT"
grep -iE 'pairip|licen|vending' "$LOG/logcat.txt" 2>/dev/null | head -12 | sed 's/^/  LOG /' | tee -a "$NOTES"
grep -A6 -E 'FATAL EXCEPTION' "$LOG/logcat.txt" 2>/dev/null | head -20 | sed 's/^/  CRASH /' | tee -a "$NOTES"

# ---- verdict, from what was actually read ----
T22="$LOG/texts-gate-22s.txt"; T08="$LOG/texts-gate-08s.txt"
GATE_SEEN=0; LIC_TEXT=0
for f in "$T08" "$T22"; do
  [ -s "$f" ] || continue
  grep -q 'كود التفعيل' "$f" && GATE_SEEN=1
  grep -qiE 'unlicensed|license|ترخيص|pairip|integrity' "$f" && LIC_TEXT=1
done
note "gate text seen: $GATE_SEEN"
note "license text seen: $LIC_TEXT"

if [ -z "${P2}" ] && [ -z "${P1}" ]; then
  note "VERDICT: APP_NOT_RUNNING"
elif [ "$LIC_TEXT" = "1" ]; then
  note "VERDICT: PAIRIP_REJECTED"
elif [ "$GATE_SEEN" = "1" ]; then
  note "VERDICT: GATE_SCREEN_SHOWN"
elif [ "$FAT" != "0" ]; then
  note "VERDICT: APP_CRASHED"
else
  note "VERDICT: GATE_NOT_VERIFIED"
fi
note "== end =="
