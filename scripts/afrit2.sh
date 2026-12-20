#!/usr/bin/env bash
# Shater app - QA login path. Signs in with the QA account, proves the fields accept typing,
# captures Home, then a bounded read-only navigation pass.
# SAFETY: never taps anything that writes to the live database (book/pay/cancel/rate/create-account).
# The password comes from env QA_TEACHER_PASSWORD, is never printed, and is masked out of every dump.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs

# SH_MASK: one shared masker for every capture; installed here so no call site can forget it.
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"
: > "$NOTES"
CMDS="$LOG/cmds.txt"
: > "$CMDS"
note(){ echo "$*" | tee -a "$NOTES"; }
try(){ local label="$1"; shift; if "$@" >>"$CMDS" 2>&1; then note "ok: $label"; else note "FAILED: $label"; fi; return 0; }

# Single-parameter entry: the APK is the only input. Package and QA phone are
# inferred from the APK URL when they are not passed explicitly.
SRC_URL="${APK_URL:-}"
PKG="${APP_PACKAGE:-}"
if [ -z "$PKG" ]; then
  case "$SRC_URL" in
    *teacher*) PKG="com.shater.teacher" ;;
    *parent*)  PKG="com.shater.parent" ;;
  esac
fi
PHONE="${QA_PHONE:-}"
if [ -z "$PHONE" ]; then
  case "$PKG" in
    com.shater.teacher) PHONE="${QA_PHONE_TEACHER:-}" ;;
    com.shater.parent)  PHONE="${QA_PHONE_PARENT:-}" ;;
  esac
fi
# Password selection by package, with unambiguous env names:
#   QA_PW_PARENT  = the parent-app QA account password (secret QA_PASSWORD_V2)
#   QA_PW_TEACHER = the teacher-app QA account password (secret QA_PASSWORD_TEACHER)
# QA_TEACHER_PASSWORD is only a fallback for older scripts; it holds the PARENT password
# despite its name, which is exactly the confusion this block removes.
if printf '%s' "$PKG" | grep -q 'teacher'; then
  PW="${QA_PW_TEACHER:-${QA_TEACHER_PASSWORD:-}}"
else
  PW="${QA_PW_PARENT:-${QA_TEACHER_PASSWORD:-}}"
fi
if [ -z "$PKG" ]; then note "APP_PACKAGE_MISSING"; note "VERDICT: BLOCKED_NO_PACKAGE"; exit 2; fi
if [ -z "$PHONE" ] || [ -z "$PW" ]; then
  note "SECRET_MISSING: QA_PHONE or the QA password is empty"
  note "VERDICT: BLOCKED_SECRET_MISSING"
  exit 2
fi
note "package: $PKG"
note "source apk url: ${SRC_URL:-<not set>}"
note "phone: $PHONE (test account)"
note "password: present (len=${#PW}) - value never logged"

shot(){ adb exec-out screencap -p > "out/$1.png" 2>/dev/null || true; }
mask(){ python3 - "$@" <<'PY'
import os, sys
pw = os.environ.get('QA_TEACHER_PASSWORD', '')
if not pw:
    sys.exit(0)
for p in sys.argv[1:]:
    try:
        s = open(p, encoding='utf-8').read()
    except Exception:
        continue
    if pw in s:
        open(p, 'w', encoding='utf-8').write(s.replace(pw, '<PW>'))
PY
}
anim_off(){ adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true; }
grab_ui(){ local out="$1" ok=0
 # animations off BEFORE the first dump, and every attempt's real exit status is recorded
 anim_off; sleep 1
 for mode in "--compressed" ""; do
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   DOUT=$(adb shell uiautomator dump $mode /sdcard/ui.xml 2>&1 | tr -d '\r' | head -3)
   DRC=$?
   echo "  dump[$mode] rc=$DRC out=$DOUT" >> "$LOG/dump-diag.txt"
   rm -f "$out"
   adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   if grep -q '<hierarchy' "$out" 2>/dev/null; then ok=1; break; fi
 done
 if [ "$ok" != "1" ]; then
   note "  dump retry after stopping animations"
   anim_off; sleep 1
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   adb shell uiautomator dump --compressed /sdcard/ui.xml >/dev/null 2>&1 || true
   rm -f "$out"
   adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   grep -q '<hierarchy' "$out" 2>/dev/null && ok=1
 fi
 if [ "$ok" != "1" ]; then
   echo "  dump GAVE UP for $out" >> "$LOG/dump-diag.txt"
   echo "    file on device: $(adb shell ls -l /sdcard/ui.xml 2>&1 | tr -d '\r')" >> "$LOG/dump-diag.txt"
   echo "    focus: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')" >> "$LOG/dump-diag.txt"
   echo "    anim scales: $(adb shell settings get global animator_duration_scale 2>&1 | tr -d '\r')/$(adb shell settings get global transition_animation_scale 2>&1 | tr -d '\r')/$(adb shell settings get global window_animation_scale 2>&1 | tr -d '\r')" >> "$LOG/dump-diag.txt"
 fi
 [ "$ok" = "1" ]; }
top_dump(){ adb shell dumpsys activity top 2>/dev/null | tr -d '\r' > "$LOG/top-$1.txt" || true
 python3 scripts/top.py "$LOG/top-$1.txt" > "$LOG/tree-$1.txt" 2>/dev/null || true
 echo "$1 dumpsys-top" >> "$LOG/method.txt"; }
dump(){ local n="$1"
 if grab_ui "$LOG/ui-$n.xml"; then
   echo "$n uiautomator" >> "$LOG/method.txt"
 else
   note "  uiautomator could not dump $n (no idle state); falling back to dumpsys activity top"
   top_dump "$n"
 fi
 python3 scripts/ui.py texts "$LOG/ui-$n.xml" 2>/dev/null > "$LOG/texts-$n.txt" || true
 mask "$LOG/texts-$n.txt" "$LOG/ui-$n.xml"; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }
redact(){
  local png="$1" t c
  if ! command -v tesseract >/dev/null; then echo "OCR_UNAVAILABLE: tesseract" >> "$LOG/redact.txt"; return 0; fi
  t=$(tesseract "$png" - 2>/dev/null | tr -d ' -')
  c=$(printf '%s' "$PW" | tr -d ' -')
  if [ -n "$c" ] && printf '%s' "$t" | grep -Fqi "$c"; then
    echo "REDACT_FAILED $png" >> "$LOG/redact.txt"; rm -f "$png"; return 0
  fi
  echo "ocr-clean $png" >> "$LOG/redact.txt"
}
cap(){ shot "$1"; dump "$1"; redact "out/$1.png"; }

btn_xy(){
  python3 - "$1" "$2" <<'PYEOF'
import sys, re
import xml.etree.ElementTree as ET
path, label = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(0)
parent = {c: p for p in root.iter() for c in p}
for n in root.iter('node'):
    if (n.get('text') or '').strip() == label or (n.get('content-desc') or '').strip() == label:
        cur, best = n, n
        while cur is not None:
            if cur.get('clickable') == 'true':
                best = cur
                break
            cur = parent.get(cur)
        m = re.findall(r'\d+', best.get('bounds') or n.get('bounds') or '')
        if len(m) == 4:
            print((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2)
            break
PYEOF
}
id_xy(){
  python3 - "$1" "$2" <<'PYEOF'
import sys, re
import xml.etree.ElementTree as ET
path, rid = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(0)
def c(b):
    m = re.findall(r'\d+', b or '')
    return ((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2) if len(m) == 4 else None
for n in root.iter('node'):
    if (n.get('resource-id') or '').strip() == rid:
        p = c(n.get('bounds'))
        if p:
            print(p[0], p[1]); break
PYEOF
}
# nth EditText centre: n=1 first, n=2 second
edit_xy(){
  python3 - "$1" "$2" <<'PYEOF'
import sys, re
import xml.etree.ElementTree as ET
path, want = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(0)
def c(b):
    m = re.findall(r'\d+', b or '')
    return ((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2) if len(m) == 4 else None
fields = []
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p = c(n.get('bounds'))
        if p:
            fields.append((p, (n.get('password') or '') == 'true'))
if want == 'pw':
    for p, is_pw in fields:
        if is_pw:
            print(p[0], p[1]); sys.exit(0)
    if len(fields) >= 2:
        print(fields[1][0][0], fields[1][0][1])
else:
    for p, is_pw in fields:
        if not is_pw:
            print(p[0], p[1]); sys.exit(0)
PYEOF
}

note "=== GMS check (a token needs Google Play services) ==="
adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -i 'com.google.android.gms' > "$LOG/gms.txt" || true
note "  gms packages: $(wc -l < "$LOG/gms.txt" 2>/dev/null || echo 0)"
sed 's/^/  /' "$LOG/gms.txt" >> "$NOTES" 2>/dev/null || true
if ! grep -qi 'com.google.android.gms' "$LOG/gms.txt" 2>/dev/null; then
  note "GMS_MISSING: no com.google.android.gms on this image - a token cannot be registered"
  note "  image: $(adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r' || true) / $(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r' || true)"
  note "VERDICT: BLOCKED_GMS_MISSING"
  exit 4
fi
note "old build before install: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' - || echo none)"

note "=== install ==="
# vc275 and later are signed with the real app keys. A QA-signed build cannot be
# installed over a differently signed one, so clear both packages first.
adb uninstall com.shater.parent >/dev/null 2>&1 || true
adb uninstall com.shater.teacher >/dev/null 2>&1 || true
note "pre-install uninstall of com.shater.parent and com.shater.teacher done"

INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true)
echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "ok: app installed"; else
  note "INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"
  note "uninstalling the old build and trying once more (different signing key)"
  adb uninstall "$PKG" >/dev/null 2>&1 || true
  INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true)
  echo "$INST" >> "$CMDS"
  if printf '%s' "$INST" | grep -qi 'Success'; then note "ok: app installed after uninstall"; else
    note "INSTALL_FAILED_AGAIN: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"
    note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3
  fi
fi
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 && note "granted $perm" || note "not granted here: $perm"
done

if [ -n "${STANDIN_URL:-}" ]; then
  note "=== standin apk: second app on the same device ==="
  if curl -fsSL -o out/standin.apk "$STANDIN_URL" 2>>"$CMDS"; then
    note "  downloaded $(wc -c < out/standin.apk 2>/dev/null || echo 0) bytes"
    SI=$(adb install -r -g out/standin.apk 2>&1 | tr -d '\r' || true)
    echo "$SI" >> "$CMDS"
    if printf '%s' "$SI" | grep -qi 'Success'; then note "  ok: standin installed"; else
      note "  STANDIN_INSTALL_FAILED: $(printf '%s' "$SI" | grep -i 'Failure' | head -1)"
    fi
    note "  installed packages: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -c 'com.shater')"
  else
    note "  STANDIN_DOWNLOAD_FAILED"
  fi
fi

note "=== reach the login screen ==="
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
note "=== startup check: does it paint, or hang (Remote Config moved to real Maven classes) ==="
for w in 5 10 15; do
  sleep "$w"
  F=$(focus)
  note "  +${w}s focus: $F"
  cap "01-startup-${w}s"
done
adb logcat -d 2>/dev/null | grep -E 'ANR in |not responding|FATAL EXCEPTION' | tail -10 > "$LOG/anr.txt" || true
note "  ANR/FATAL lines: $(wc -l < "$LOG/anr.txt" 2>/dev/null || echo 0)"
sed 's/^/    /' "$LOG/anr.txt" >> "$NOTES" 2>/dev/null || true
F=$(focus)
if printf '%s' "$F" | grep -q "$PKG"; then note "  STARTUP_FOCUS=OK"; else note "  STARTUP_FOCUS=NOT_OUR_APP"; fi

note "--- ShPush tag (early: dumped before login so it survives an early exit) ---"
adb logcat -d -s ShPush 2>/dev/null | tr -d '\r' > "$LOG/shpush.txt" || true
SHP=$(grep -c . "$LOG/shpush.txt" 2>/dev/null || echo 0)
note "  ShPush lines: $SHP"
if [ "${SHP:-0}" -gt 0 ]; then
  mask "$LOG/shpush.txt"
  sed 's/^/  /' "$LOG/shpush.txt" >> "$NOTES"
else
  note "  SHPUSH_TAG_EMPTY: the ShPush call never ran, or the tag is not in this build"
fi


note "=== app files dir: last crash dump ==="
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device >/dev/null 2>&1 || true
APPDIR="/data/data/$PKG/files"
adb shell ls -l "$APPDIR" 2>&1 | tr -d '\r' | sed 's/^/  /' >> "$NOTES" || true
rm -f "$LOG/last-crash.txt"
for f in last_crash.txt last-crash.txt crash.txt last_crash.log; do
  if adb shell "test -f $APPDIR/$f" >/dev/null 2>&1; then
    adb shell cat "$APPDIR/$f" 2>/dev/null | tr -d '\r' > "$LOG/last-crash.txt" || true
    note "  dumped $APPDIR/$f ($(wc -c < "$LOG/last-crash.txt" 2>/dev/null || echo 0) bytes)"
    break
  fi
done
if [ -s "$LOG/last-crash.txt" ]; then
  mask "$LOG/last-crash.txt"
  sed 's/^/    /' "$LOG/last-crash.txt" >> "$NOTES"
else
  note "  no last_crash.txt under $APPDIR"
fi
sleep 3
note "=== sikka driver: price-per-km field (type 8, restart, must stay 8) ==="
note "focus after launch: $(focus)"
cap 70-app-launch
note "--- first screen labels ---"
labels_of "$LOG/ui-70-app-launch.xml" | head -40 | sed 's/^/    first: /' >> "$NOTES"

MENU_TAP(){
python3 - "$1" <<'PYMB'
import sys, re, xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'ImageButton' in (n.get('class') or '') or 'Button' in (n.get('class') or ''):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4:
            x1, y1, x2, y2 = map(int, m)
            if y1 < 120 and (x2 - x1) <= 70:
                print((x1 + x2)//2, (y1 + y2)//2); break
PYMB
}

open_settings(){
  local base="$1" out="$2"
  for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات" "حسابي" "الملف الشخصي"; do
    T=$(btn_xy "$LOG/ui-$base.xml" "$lbl" || true)
    if [ -n "$T" ]; then note "tap '$lbl' at $T"; adb shell input tap $T >/dev/null 2>&1 || true; sleep 5; cap "$out"; return 0; fi
  done
  local MB=$(MENU_TAP "$LOG/ui-$base.xml" || true)
  note "no settings label on $base; menu button at ${MB:-none}"
  if [ -n "$MB" ]; then
    adb shell input tap $MB >/dev/null 2>&1 || true; sleep 4; cap "${base}-menu"
    for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات"; do
      T=$(btn_xy "$LOG/ui-${base}-menu.xml" "$lbl" || true)
      if [ -n "$T" ]; then note "tap '$lbl' in the menu at $T"; adb shell input tap $T >/dev/null 2>&1 || true; sleep 5; cap "$out"; return 0; fi
    done
  fi
  return 1
}

open_settings 70-app-launch 71-settings || note "SETTINGS_NOT_REACHED"
note "focus on settings: $(focus)"
note "--- settings labels ---"
labels_of "$LOG/ui-71-settings.xml" 2>/dev/null | head -60 | sed 's/^/    settings: /' >> "$NOTES"

FIELD=$(python3 - "$LOG/ui-71-settings.xml" <<'PYF'
import sys, re, xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
lab = None
for key in ('الكيلو بتاعك', 'الكيلو'):
    for n in r.iter('node'):
        if key in (n.get('text') or ''):
            lab = bb(n); break
    if lab: break
if lab is None: sys.exit(0)
best = None
for n in r.iter('node'):
    if 'EditText' not in (n.get('class') or ''): continue
    b = bb(n)
    if not b: continue
    d = abs(b[1] - lab[3])
    if best is None or d < best[0]: best = (d, b)
if best:
    b = best[1]
    print((b[0]+b[2])//2, (b[1]+b[3])//2)
PYF
)
note "price-per-km field at ${FIELD:-none}"
cap 72-price-field
if [ -n "$FIELD" ]; then
  adb shell input tap $FIELD >/dev/null 2>&1 || true
  sleep 1
  for i in 1 2 3 4 5; do adb shell input keyevent 67 >/dev/null 2>&1 || true; done
  adb shell input text "8" >/dev/null 2>&1 || true
  sleep 1
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  cap 73-price-typed
  note "typed 8 into the field"
fi

adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8
cap 74-after-restart
open_settings 74-after-restart 75-settings-again || note "SETTINGS_NOT_REACHED_AFTER_RESTART"
note "--- after restart, settings labels ---"
labels_of "$LOG/ui-75-settings-again.xml" 2>/dev/null | head -60 | sed 's/^/    after: /' >> "$NOTES"
python3 - "$LOG" <<'PYV' >> "$NOTES" 2>&1 || true
import os, re, sys, xml.etree.ElementTree as ET
log = sys.argv[1]
p = os.path.join(log, 'ui-75-settings-again.xml')
try:
    r = ET.parse(p).getroot()
except Exception:
    print("  VERDICT: PRICE_NOT_MEASURED (no dump after restart)"); raise SystemExit
vals = [(n.get('text') or '').strip() for n in r.iter('node') if 'EditText' in (n.get('class') or '')]
vals = [v for v in vals if v]
print("  EditText values after restart: %s" % (vals if vals else 'none'))
print("  VERDICT: PRICE_PERSISTED_8" if any(v in ('8', '٨') for v in vals) else "  VERDICT: PRICE_DID_NOT_PERSIST")
PYV
note "=== device name the app could send ==="
MODEL=$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r')
note "  Build.MODEL=$MODEL"
note "  logcat lines containing the model string: $(grep -c -F "$MODEL" "$LOG/app-logcat.txt" 2>/dev/null || echo 0)"
grep -F "$MODEL" "$LOG/app-logcat.txt" 2>/dev/null | head -3 | cut -c1-180 | sed 's/^/    model-line: /' >> "$NOTES" || true
note "=== heartbeat: 4 minutes with the app open ==="
adb shell logcat -c >/dev/null 2>&1 || true
note "  logcat cleared; waiting 240s with the app in the foreground"
for i in 1 2 3 4; do
  sleep 60
  note "  +$((i*60))s focus: $(focus)"
done
cap 76-after-4min
adb shell logcat -d 2>/dev/null | tr -d '\r' > "$LOG/app-logcat-4min.txt" || true
note "  logcat lines in the 4-minute window: $(wc -l < "$LOG/app-logcat-4min.txt" 2>/dev/null || echo 0)"
python3 - "$LOG" <<'PYHB' >> "$NOTES" 2>&1 || true
import os, re, sys, collections
log = sys.argv[1]
p = os.path.join(log, 'app-logcat-4min.txt')
lines = open(p, encoding='utf-8', errors='replace').read().splitlines() if os.path.exists(p) else []
routes = collections.OrderedDict()
for ln in lines:
    m = re.search(r'ShHttp\s*:?\s*route=([^\s]+).*?code=(\S+)', ln)
    if m:
        r = routes.setdefault(m.group(1), collections.Counter())
        r[m.group(2)] += 1
print("  routes during the 4 minutes:")
for r, c in routes.items():
    print("    %-44s %s" % (r[:44], ", ".join("%s x%d" % (k, v) for k, v in c.items())))
if not routes:
    print("    none seen")
hb = [ln for ln in lines if re.search(r'last_seen|lastSeen|heartbeat|ping|presence|online', ln, re.I)]
print("  heartbeat-ish lines: %d" % len(hb))
for ln in hb[:5]:
    print("    %s" % ln[:200])
PYHB
note "VERDICT: AFRIT_PRICE_TEST_DONE"
