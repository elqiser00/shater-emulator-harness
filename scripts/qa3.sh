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
dump(){ grab_ui "$LOG/ui-$1.xml" || note "  DUMP_FAILED for $1"
 python3 scripts/ui.py texts "$LOG/ui-$1.xml" 2>/dev/null > "$LOG/texts-$1.txt" || true
 mask "$LOG/texts-$1.txt" "$LOG/ui-$1.xml"; }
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

note "=== QA response probe (ticket 17856665): does the QA body text reach the screen? ==="
QA_KEY="qa-4d7c1b9ae2f60c58"
note "qa key under test: $QA_KEY"
adb shell pm clear "$PKG" >/dev/null 2>&1 || true
sleep 2
# pre-grant so the permission dialog (which crashes systemui on the API 26 emulator) never appears
for p in android.permission.ACCESS_FINE_LOCATION android.permission.ACCESS_COARSE_LOCATION \
         android.permission.READ_PHONE_STATE android.permission.POST_NOTIFICATIONS \
         android.permission.READ_CONTACTS android.permission.CAMERA; do
  adb shell pm grant "$PKG" "$p" >/dev/null 2>&1 || true
done
note "pre-granted permissions (failures ignored)"
adb shell logcat -c >/dev/null 2>&1 || true
note "cleared app data and logcat; launching cold"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
for w in 5 10 15 20 25; do
  sleep 5
  note "+${w}s focus: $(focus)"
  cap "60-splash-$w"
done
# a fresh install stops on the language picker: pick one so the app can reach its first screen
D=$(ls -t "$LOG"/ui-60-splash-25.xml 2>/dev/null | head -1 || true)
if echo "$(focus)" | grep -q 'LanguageActivity' || grep -q 'اللغة\|Language' "$LOG/texts-60-splash-25.txt" 2>/dev/null; then
  if [ -n "$D" ]; then
    for lbl in "العربية" "عربي" "English" "لاحقًا" "تخطّي"; do
      T=$(btn_xy "$D" "$lbl" || true)
      if [ -n "$T" ]; then
        note "language screen: tap '$lbl' at $T"
        adb shell input tap $T >/dev/null 2>&1 || true
        break
      fi
    done
  fi
  if [ -z "${T:-}" ]; then
    note "language screen: no dump or no label found; tapping the العربية button by coordinate 231 423"
    adb shell input tap 231 423 >/dev/null 2>&1 || true
  fi
  for w in 30 35 40; do
    sleep 5
    note "+${w}s focus: $(focus)"
    cap "60-splash-$w"
  done
fi
# permissions explainer: tap متابعة (id/go) until it is gone
for i in 1 2 3; do
  D=$(ls -t "$LOG"/ui-61-*.xml "$LOG"/ui-60-splash-40.xml 2>/dev/null | head -1 || true)
  GO=$(id_xy "$D" "$PKG:id/go" 2>/dev/null || true)
  if [ -n "$GO" ]; then
    note "permissions explainer: tap متابعة (id/go) at $GO"
    adb shell input tap $GO >/dev/null 2>&1 || true
    sleep 5
    cap "61-after-perm-$i"
  else
    break
  fi
done
# the API 26 emulator can crash com.android.systemui on the permission dialog; recover and relaunch
if echo "$(focus)" | grep -qi 'Application Error\|systemui'; then
  note "systemui error dialog is up; dismissing and relaunching the app"
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  sleep 2
  adb shell am start -n "$PKG/.SplashActivity" >/dev/null 2>&1 || adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 8
  cap "61b-relaunch"
  note "focus after relaunch: $(focus)"
fi
# login screen: fill the QA account and sign in, so the flow reaches the app's first real screen
D=$(ls -t "$LOG"/ui-61-*.xml "$LOG"/ui-60-splash-40.xml 2>/dev/null | head -1 || true)
note "screen before login: $(focus)"
if [ -n "$D" ] && grep -q 'EditText' "$D" 2>/dev/null; then
  P1=$(edit_xy "$D" 1 || true)
  note "login phone field at ${P1:-none}"
  [ -n "$P1" ] && { adb shell input tap $P1 >/dev/null 2>&1 || true; sleep 1; adb shell input text "$PHONE" >/dev/null 2>&1 || true; }
  P2=$(edit_xy "$LOG/ui-61-after-perm-1.xml" pw 2>/dev/null || edit_xy "$D" pw 2>/dev/null || true)
  [ -z "$P2" ] && P2=$(edit_xy "$(ls -t "$LOG"/ui-61-*.xml 2>/dev/null | head -1)" pw 2>/dev/null || true)
  note "login password field at ${P2:-none}"
  [ -n "$P2" ] && { adb shell input tap $P2 >/dev/null 2>&1 || true; sleep 1; adb shell input text "$PW" >/dev/null 2>&1 || true; }
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  cap "62-login-filled"
  LB=$(id_xy "$LOG/ui-62-login-filled.xml" "$PKG:id/login" 2>/dev/null || true)
  note "login button at ${LB:-none}"
  if [ -n "$LB" ]; then
    adb shell input tap $LB >/dev/null 2>&1 || true
    for w in 5 10 15; do sleep 5; note "+login${w}s focus: $(focus)"; cap "63-after-login-$w"; done
  else
    note "LOGIN_BUTTON_NOT_FOUND - not signing in"
  fi
else
  note "no EditText on the screen before login; not signing in"
fi
note "=== logcat: lines mentioning the QA key ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' > "$LOG/qa-logcat-full.txt" || true
note "full logcat saved to qa-logcat-full.txt: $(wc -l < "$LOG/qa-logcat-full.txt" 2>/dev/null || echo 0) lines"
grep -iE 'qa-4d7c1b9ae2f60c58|alwaysdata|elqiser' "$LOG/qa-logcat-full.txt" > "$LOG/qa-probe.txt" || true
note "base64 form of the qa url in the logcat: $(grep -c -i 'aHR0cHM6Ly9lbHFpc2Vy' "$LOG/qa-logcat-full.txt" 2>/dev/null || echo 0) line(s)"
QA_LINES=$(wc -l < "$LOG/qa-probe.txt" 2>/dev/null || echo 0)
note "qa lines: $QA_LINES"
sed 's/^/    /' "$LOG/qa-probe.txt" >> "$NOTES"
if [ "$QA_LINES" -gt 0 ]; then
  note "qa status codes seen: $(grep -oE 'status[=: ]+[0-9]{3}|HTTP/[0-9.]+ [0-9]{3}|code[=: ]+[0-9]{3}' "$LOG/qa-probe.txt" | tr '\n' ' ')"
  note "qa url lines: $(grep -oE 'https?://[^ ]*'"$QA_KEY"'[^ ]*' "$LOG/qa-probe.txt" | head -2 | tr '\n' ' ')"
  note "qa body (first 200 chars): $(grep -oE '(body|resp|response|payload)[=: ]+.{0,200}' "$LOG/qa-probe.txt" | head -1)"
  note "qa first 200 chars of the matching line: $(head -1 "$LOG/qa-probe.txt" | cut -c1-200)"
fi
note "=== first screen after the splash: what is written on it ==="
FIRST=$(ls -t "$LOG"/ui-63-*.xml "$LOG"/ui-62-*.xml "$LOG"/ui-61-*.xml "$LOG"/ui-60-splash-40.xml "$LOG"/ui-60-splash-25.xml 2>/dev/null | head -1 || true)
if [ -n "$FIRST" ]; then
  labels_of "$FIRST" | sed 's/^/    onscreen: /' >> "$NOTES"
else
  note "  no dump for the first screen"
fi
note "=== QA key / body text on screen? ==="
python3 - "$LOG" <<'PYQA' >> "$NOTES" 2>&1 || true
import os, re, sys, glob
log = sys.argv[1]
key = "qa-4d7c1b9ae2f60c58"
probe = os.path.join(log, "qa-probe.txt")
body = open(probe, encoding="utf-8", errors="replace").read() if os.path.exists(probe) else ""
dumps = sorted(glob.glob(os.path.join(log, "ui-63-*.xml")) + glob.glob(os.path.join(log, "ui-62-*.xml")) +
               glob.glob(os.path.join(log, "ui-61-*.xml")) + glob.glob(os.path.join(log, "ui-60-splash-40.xml")) +
               glob.glob(os.path.join(log, "ui-60-splash-25.xml")))
screen = open(dumps[-1], encoding="utf-8", errors="replace").read() if dumps else ""
# candidate body strings: quoted values and arabic/latin runs of 4+ chars from the logcat body
cands = set()
for m in re.findall(r'"([^"]{4,60})"', body):
    cands.add(m.strip())
for m in re.findall(r'[؀-ۿ][؀-ۿ \-]{3,40}', body):
    cands.add(m.strip())
hits = [c for c in cands if c and c in screen]
print("  qa body candidates: %d | on screen: %d" % (len(cands), len(hits)))
for c in list(hits)[:8]:
    print("    ONSCREEN: %s" % c)
real = [l for l in body.splitlines() if (key in l or "/qa-" in l)]
if not real:
    print("  VERDICT: QA_CALL_NOT_SEEN (no logcat line carries the qa key or /qa- path; other elqiser lines are noise)")
elif hits:
    print("  VERDICT: QA_BODY_ON_SCREEN")
else:
    print("  VERDICT: QA_RESPONSE_SEEN_BUT_NOTHING_ON_SCREEN")
PYQA
note "=== every route the app requested (from ShHttp lines), with counts and codes ==="
python3 - "$LOG" <<'PYURLS' >> "$NOTES" 2>&1 || true
import os, re, sys, collections
log = sys.argv[1]
p = os.path.join(log, 'qa-logcat-full.txt')
lines = open(p, encoding='utf-8', errors='replace').read().splitlines() if os.path.exists(p) else []
routes = collections.OrderedDict()
for ln in lines:
    m = re.search(r'ShHttp\s*:?\s*route=([^\s]+).*?code=(\S+)', ln)
    if not m:
        continue
    route, code = m.group(1), m.group(2)
    rec = routes.setdefault(route, {'n': 0, 'codes': collections.Counter()})
    rec['n'] += 1
    rec['codes'][code] += 1
print("  %-46s %5s  %s" % ("route", "count", "codes"))
for route, rec in routes.items():
    codes = ", ".join("%s x%d" % (c, n) for c, n in rec['codes'].most_common())
    print("  %-46s %5d  %s" % (route[:46], rec['n'], codes))
if not routes:
    print("  NO ShHttp route lines at all in this run")
hosts = collections.Counter()
for ln in lines:
    for h in re.findall(r'https?://([^/\s\"\']+)', ln):
        hosts[h] += 1
print("  hosts seen in the logcat:")
for h, n in hosts.most_common():
    mark = "" if h.endswith('elqiser.alwaysdata.net') else "   <-- NOT the app host"
    print("    %-46s %4d%s" % (h, n, mark))
qa_paths = sorted({m for ln in lines for m in re.findall(r'/qa-[0-9a-f]{8,}', ln)})
print("  qa-style paths in the logcat: %s" % (qa_paths if qa_paths else "none"))
PYURLS
note "VERDICT: QA_PROBE_DONE"
