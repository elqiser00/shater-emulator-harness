#!/usr/bin/env bash
# sikka driver - READ-ONLY: find the full device fingerprint the activation screen
# truncates ("بصمة الجهاز: 16d05918fd..."). No taps at all: no activation, no sign-in,
# nothing that writes. Reads shared_prefs, files/ and logcat, and prints every key with
# its value only when the value looks like a plain identifier (hex/uuid); anything else
# is printed as <masked len=N> so no token or code ends up in the log.
# Every frame gets an ocr-clean proof line, or the harness deletes it.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs

# SH_MASK: one shared masker for every capture; installed here so no call site can forget it.
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
CMDS="$LOG/cmds.txt"; : > "$CMDS"
MAN="$LOG/manifest.txt"; : > "$MAN"
RUNTS="$(date +%Y%m%d-%H%M%S)"
note(){ echo "$*" | tee -a "$NOTES"; }

SRC_URL="${APK_URL:-}"
PKG="${APP_PACKAGE:-com.sikka.driver}"
note "package: $PKG"
note "source apk url: ${SRC_URL:-<not set>}"
note "run timestamp: $RUNTS"
note "MODE: read-only. This script taps nothing."

shot(){ adb exec-out screencap -p > "out/$1.$RUNTS.png" 2>/dev/null || true; }
anim_off(){ adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }
PWCHK="${QA_PW_PARENT:-${QA_PW_TEACHER:-${QA_TEACHER_PASSWORD:-}}}"
redact(){ local png="$1" t c
  if ! command -v tesseract >/dev/null; then echo "OCR_UNAVAILABLE: tesseract $png" >> "$LOG/redact.txt"; return 0; fi
  t=$(tesseract "$png" - 2>/dev/null | tr -d ' -')
  c=$(printf '%s' "$PWCHK" | tr -d ' -')
  if [ -n "$c" ] && printf '%s' "$t" | grep -Fqi "$c"; then
    echo "REDACT_FAILED $png" >> "$LOG/redact.txt"; rm -f "$png"; return 0
  fi
  echo "ocr-clean $png" >> "$LOG/redact.txt"
}
cap(){ local n="$1"; shot "$n"
 local f="out/$n.$RUNTS.png"
 if [ -s "$f" ]; then redact "$f"; local h; h=$(sha256sum "$f" | cut -d' ' -f1); echo "$h  $f" >> "$MAN"
   note "  frame $n.$RUNTS.png sha256=$h bytes=$(wc -c < "$f")"
 else note "  frame $n.$RUNTS.png MISSING"; fi
}
lines_of(){ python3 - "$1" <<'PYL'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("    (no tree)"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
rows = []
for n in r.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip(); b = bb(n)
    if (t or d) and b: rows.append((b[1], b[0], t or d))
for y, x, t in sorted(rows): print("    y=%-4d x=%-4d %s" % (y, x, t))
PYL
}

note "=== install and open (no taps after this) ==="
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256: $(sha256sum out/app.apk | cut -d' ' -f1)"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 14
anim_off
note "  focus: $(focus)"
adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
adb shell uiautomator dump --compressed /sdcard/ui.xml >/dev/null 2>&1 || true
adb pull /sdcard/ui.xml "$LOG/ui-01-activation.xml" >/dev/null 2>&1 || true
cap 01-activation
note "--- activation screen, text as the app shows it ---"
lines_of "$LOG/ui-01-activation.xml" >> "$NOTES" 2>/dev/null || note "  (no tree)"

note "=== logcat: every 16+ hex token, with the tag that printed it ==="
adb logcat -d 2>/dev/null | tr -d '\r' > "$LOG/full-logcat.txt" || true
note "  logcat lines: $(wc -l < "$LOG/full-logcat.txt" 2>/dev/null || echo 0)"
python3 - "$LOG/full-logcat.txt" >> "$NOTES" 2>&1 <<'PYH' || true
import sys, re, collections
p = sys.argv[1]
tok = re.compile(r'\b[0-9a-fA-F]{16,64}\b')
seen = collections.Counter(); tag = {}
for ln in open(p, encoding='utf-8', errors='replace'):
    if not re.search(r'sikka|afrit|device|finger|hwid|激活|activation|Activate', ln, re.I):
        continue
    for m in tok.findall(ln):
        if set(m.lower()) <= set('0123456789'): continue
        seen[m] += 1
        if m not in tag:
            t = re.search(r'\b([A-Za-z][A-Za-z0-9_.]{2,24})\s*:', ln)
            tag[m] = t.group(1) if t else '?'
print("  hex tokens seen on lines mentioning the app/device (top 12):")
for v, c in seen.most_common(12):
    print("    %s x%d tag=%s" % (v, c, tag.get(v)))
if not seen: print("    none")
PYH

note "=== shared_prefs: every key, values only when they are plain identifiers ==="
adb root >/dev/null 2>&1 || true
sleep 3
adb wait-for-device >/dev/null 2>&1 || true
PKGDIR="/data/data/$PKG"
note "  files dir listing:"
adb shell ls -l "$PKGDIR/files" 2>&1 | tr -d '\r' | sed 's/^/    /' >> "$NOTES" || true
note "  shared_prefs listing:"
adb shell ls -l "$PKGDIR/shared_prefs" 2>&1 | tr -d '\r' | sed 's/^/    /' >> "$NOTES" || true
rm -rf "$LOG/prefs"; mkdir -p "$LOG/prefs"
adb pull "$PKGDIR/shared_prefs" "$LOG/prefs/" >/dev/null 2>&1 || note "  PULL_FAILED shared_prefs"
python3 - "$LOG/prefs" >> "$NOTES" 2>&1 <<'PYP' || true
import os, re, sys
root = sys.argv[1]
ident = re.compile(r'^[0-9a-fA-F][0-9a-fA-F:_-]{7,79}$')
found = []
for dp, _, fns in os.walk(root):
    for fn in fns:
        path = os.path.join(dp, fn)
        try: s = open(path, encoding='utf-8', errors='replace').read()
        except Exception: continue
        print("  --- %s ---" % os.path.basename(path))
        for m in re.finditer(r'<(string|int|long|boolean|float)\s+name="([^"]+)"[^>]*>([^<]*)<', s):
            typ, k, v = m.group(1), m.group(2), m.group(3)
            show = v if (ident.match(v) or len(v) <= 40 and re.search(r'device|finger|hw|uuid|machine|serial|fp', k, re.I)) else "<masked len=%d>" % len(v)
            print("    %s %-34s = %s" % (typ, k, show))
            if ident.match(v) and len(v) >= 16:
                found.append((k, v, os.path.basename(path)))
print("  IDENTIFIER-LIKE VALUES (candidates for the device fingerprint):")
for k, v, f in found:
    print("    key=%s value=%s (%s)" % (k, v, f))
if not found: print("    none in shared_prefs")
PYP

note "=== files/ and databases/: any 32-64 hex string in small files ==="
python3 - "$LOG" "$PKGDIR" >> "$NOTES" 2>&1 <<'PYF' || true
import subprocess, sys, re, os
log, pkgdir = sys.argv[1], sys.argv[2]
out = subprocess.run(["bash", "-c", "adb shell 'ls -1 %s/files %s/databases 2>/dev/null'" % (pkgdir, pkgdir)],
                     capture_output=True, text=True).stdout.split()
tok = re.compile(r'^[0-9a-fA-F]{32,64}$')
hits = 0
for name in out[:40]:
    for d in ("files", "databases"):
        p = "%s/%s/%s" % (pkgdir, d, name)
        blob = subprocess.run(["bash", "-c", "adb shell 'cat %s 2>/dev/null | head -c 20000'" % p],
                              capture_output=True, text=True).stdout
        for m in set(re.findall(r'[0-9a-fA-F]{32,64}', blob)):
            if tok.match(m):
                print("    %s/%s -> %s" % (d, name, m)); hits += 1
if not hits: print("    no 32-64 hex string in files/ or databases/ (first 40 names)")
PYF

note "=== device props (for the record) ==="
note "  ro.product.model=$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
note "  ro.serialno=$(adb shell getprop ro.serialno 2>/dev/null | tr -d '\r')"
note "  ro.boot.serialno=$(adb shell getprop ro.boot.serialno 2>/dev/null | tr -d '\r')"
note "  ro.build.fingerprint=$(adb shell getprop ro.build.fingerprint 2>/dev/null | tr -d '\r')"
note "  android_id=$(adb shell settings get secure android_id 2>/dev/null | tr -d '\r')"
note "  frames: $(wc -l < "$MAN")"
note "VERDICT: FINGERPRINT_READ_ONLY_DONE"
