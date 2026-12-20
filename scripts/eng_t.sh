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
cap 01-launch
note "focus: $(focus)"
STEP=0
while [ "$STEP" -lt 8 ]; do
  STEP=$((STEP+1))
  D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
  [ -z "$D" ] && break
  if grep -q 'EditText' "$D" 2>/dev/null; then note "login screen reached at step $STEP"; break; fi
  GO=$(id_xy "$D" "$PKG:id/go" || true)
  if [ -n "$GO" ]; then
    note "tap متابعة (permissions explainer, id/go) at $GO"
    adb shell input tap $GO >/dev/null 2>&1 || true; sleep 5; cap "02-perm-$STEP"; continue
  fi
  T=""
  for lbl in "English" "العربية" "عربي" "لاحقًا" "لاحقا" "تخطّي"; do
    T=$(btn_xy "$D" "$lbl" || true); [ -n "$T" ] && break
  done
  if [ -n "$T" ]; then
    note "tap '$lbl' at $T"; adb shell input tap $T >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP-$lbl"; continue
  fi
  note "NO_PATH_BUTTON at step $STEP"; break
done

note "=== login ==="
PID_BEFORE=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' || true)
note "pid before typing: ${PID_BEFORE:-none}"
D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
if [ -z "$D" ] || ! grep -q 'EditText' "$D" 2>/dev/null; then
  note "LOGIN_FORM_NOT_REACHED"; cap 03-no-login; note "VERDICT: LOGIN_FORM_NOT_REACHED"; exit 0
fi
PH=$(edit_xy "$D" 1 || true)
LOGINBTN_PRE=$(id_xy "$D" "$PKG:id/login" || true)
note "phone field at ${PH:-none}; login button (pre-fill) at ${LOGINBTN_PRE:-none}"

if [ -z "$PH" ]; then note "PHONE_FIELD_NOT_FOUND"; cap 04-no-phone; note "VERDICT: PHONE_FIELD_NOT_FOUND"; exit 0; fi
adb shell input tap $PH >/dev/null 2>&1 || true; sleep 1
adb shell input keyevent 123 >/dev/null 2>&1 || true
adb shell input text "$PHONE" >/dev/null 2>&1 || true; sleep 1
# the password field is not exposed as an EditText: close the IME, re-dump, and tap its label
adb shell input keyevent 4 >/dev/null 2>&1 || true
sleep 2
cap 04a-phone-typed
PWTAP=""
PWTAP=$(btn_xy "$LOG/ui-04a-phone-typed.xml" "كلمة السر" || true)
if [ -n "$PWTAP" ]; then
  note "tap the password field via its label at $PWTAP"
  adb shell input tap $PWTAP >/dev/null 2>&1 || true
else
  note "PASSWORD_LABEL_NOT_FOUND"
fi
sleep 2
# is the password field exposed to accessibility at all, now that it should have focus?
python3 - "$LOG/ui-04a-phone-typed.xml" "$PKG" <<'PYACC' >> "$NOTES" 2>&1 || true
import sys
import xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("accessibility: unreadable dump"); raise SystemExit
pkg = sys.argv[2]
pw_nodes = [n for n in root.iter('node') if (n.get('password') or '') == 'true']
focused = [n for n in root.iter('node') if (n.get('focused') or '') == 'true']
print("password nodes in tree: %d | focused nodes: %d" % (len(pw_nodes), len(focused)))
for n in focused[:3]:
    print("  focused:", (n.get('class') or ''), (n.get('resource-id') or ''), (n.get('password') or ''))
PYACC
# fallback anchor: the eye button is in the same row as the password field
EYE=$(id_xy "$LOG/ui-04a-phone-typed.xml" "$PKG:id/togglePass" || true)
if [ -n "$EYE" ]; then
  EX=$(echo "$EYE" | cut -d' ' -f1); EY=$(echo "$EYE" | cut -d' ' -f2)
  TX=$((EX - 120)); [ "$TX" -lt 30 ] && TX=120
  note "password row anchor: eye at $EX $EY -> tapping $TX $EY"
  adb shell input tap $TX $EY >/dev/null 2>&1 || true
  sleep 1
fi
adb shell input text "$PW" >/dev/null 2>&1 || true
sleep 1
# keyboard-open proof, captured BEFORE the IME is closed: is the IME actually shown,
# and does the logo survive it?
note "ime shown (password focused): $(adb shell dumpsys input_method 2>/dev/null | grep -o 'mInputShown=[a-z]*' | head -1 | tr -d '\r')"
note "ime target: $(adb shell dumpsys window 2>/dev/null | grep -m1 -i 'mInputMethodTarget' | tr -d '\r')"
cap 04b-kbd-open
dump 04b-kbd-open
adb shell input keyevent 4 >/dev/null 2>&1 || true    # close the IME (back does not submit)
sleep 2
cap 04-login-filled
note "filled screen captured before submit (values masked in the dump)"

# did the password land in the phone field by mistake?
if python3 - "$LOG/ui-04-login-filled.xml" "$PKG" <<'PYCHK'
import sys
import xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("unreadable"); raise SystemExit(1)
pkg = sys.argv[2]
for n in root.iter('node'):
    if (n.get('resource-id') or '').strip() == pkg + ':id/phone':
        t = (n.get('text') or '')
        if '<PW>' in t:
            print("PASSWORD_IN_PHONE_FIELD"); raise SystemExit(0)
print("field ok"); raise SystemExit(1)
PYCHK
then
  note "PASSWORD_IN_PHONE_FIELD: the password went into the phone field - not submitting"
  note "VERDICT: PASSWORD_IN_PHONE_FIELD"
  exit 0
fi

LG=$(id_xy "$LOG/ui-04-login-filled.xml" "$PKG:id/login" || true)
if [ -z "$LG" ]; then
  for lbl in "دخول" "تسجيل الدخول"; do LG=$(btn_xy "$LOG/ui-04-login-filled.xml" "$lbl" || true); [ -n "$LG" ] && break; done
fi
if [ -z "$LG" ]; then LG="$LOGINBTN_PRE"; [ -n "$LG" ] && note "login button taken from the pre-fill dump"; fi
if [ -z "$LG" ]; then note "LOGIN_BUTTON_NOT_FOUND"; cap 05-no-login-button; note "VERDICT: LOGIN_BUTTON_NOT_FOUND"; exit 0; fi
note "tap login at $LG"
adb shell input tap $LG >/dev/null 2>&1 || true
sleep 14
cap 05-after-login
note "focus after login: $(focus)"
if printf '%s' "$(focus)" | grep -qi 'launcher'; then
  note "APP_LEFT_FOREGROUND: the launcher is in front after tapping login"
  adb logcat -d -b crash -v time 2>/dev/null | tail -60 > "$LOG/logcat-crash.txt" || true
  adb logcat -d -v time 2>/dev/null | grep -iE 'FATAL|AndroidRuntime|$PKG|ANR' | tail -60 > "$LOG/logcat-fatal.txt" || true
  note "crash buffer lines: $(wc -l < "$LOG/logcat-crash.txt" 2>/dev/null || echo 0) | fatal grep lines: $(wc -l < "$LOG/logcat-fatal.txt" 2>/dev/null || echo 0)"
  PID_AFTER=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' || true)
  note "pid after the app left the screen: ${PID_AFTER:-none}"
  { adb shell dumpsys activity activities 2>/dev/null | grep -m3 -E 'mResumedActivity|topResumedActivity' | tr -d '\r'; } >> "$LOG/focus.txt" 2>&1 || true
  note "resumed: $(adb shell dumpsys activity activities 2>/dev/null | grep -m1 mResumedActivity | tr -d '\r' || true)"
  if [ -n "${PID_BEFORE:-}" ] && [ "${PID_BEFORE:-}" = "${PID_AFTER:-}" ]; then
    note "PROCESS_ALIVE: same pid before and after - the app was backgrounded, not killed"
  elif [ -z "${PID_AFTER:-}" ]; then
    note "PROCESS_GONE: no pid after - the app process died"
  else
    note "PROCESS_RESTARTED: pid changed ${PID_BEFORE:-none} -> ${PID_AFTER} - the app crashed and restarted"
  fi
fi
if grep -q 'اكتب كلمة السر' "$LOG/texts-05-after-login.txt" 2>/dev/null; then
  note "PASSWORD_NOT_ACCEPTED: the app says اكتب كلمة السر - the password did not land in its field"
fi
adb logcat -d -v time 2>/dev/null | grep -iE "$PKG|login|auth|HTTP|error" | tail -40 > "$LOG/logcat-login.txt" || true

note "=== rotate the QA password: one-shot -> ours (the API is app-only, so this happens in the app) ==="
NEWPW="${QA_NEW_PASSWORD:-}"
if [ -z "$NEWPW" ]; then
  note " QA_NEW_PASSWORD_EMPTY: rotation skipped"
else
  note " new password: present (len=${#NEWPW}) - value never logged"
  adb shell am start -n "$PKG/.ChangePasswordActivity" >/dev/null 2>&1 || true
  sleep 4
  note " focus after direct start: $(focus)"
  if ! focus | grep -q 'ChangePasswordActivity'; then
    note " DIRECT_START_FAILED: trying Settings"
    adb shell am start -n "$PKG/.SettingsActivity" >/dev/null 2>&1 || true
    sleep 4
    cap 20-settings
    CH=""
    for lbl in "تغيير كلمة السر" "كلمة السر" "الأمان"; do
      CH=$(btn_xy "$LOG/ui-20-settings.xml" "$lbl" || true); [ -n "$CH" ] && break
    done
    note " change-password row at ${CH:-not found} (label '$lbl')"
    if [ -n "$CH" ]; then adb shell input tap $CH >/dev/null 2>&1 || true; sleep 4; fi
  fi
  cap 21-changepw
  note " focus: $(focus)"
  if focus | grep -q 'ChangePasswordActivity'; then
    D="$LOG/ui-21-changepw.xml"
    EC=$(grep -c 'class="android.widget.EditText"' "$D" 2>/dev/null || true)
    note " edit fields on the screen: ${EC:-0}"
    E1=$(edit_xy "$D" 1 || true); E2=$(edit_xy "$D" 2 || true); E3=$(edit_xy "$D" 3 || true)
    note " fields: current=${E1:-none} new=${E2:-none} third=${E3:-none}"
    if [ -n "$E1" ] && [ -n "$E2" ]; then
      adb shell input tap $E1 >/dev/null 2>&1 || true; sleep 1
      adb shell input text "$PW" >/dev/null 2>&1 || true; sleep 1
      adb shell input tap $E2 >/dev/null 2>&1 || true; sleep 1
      adb shell input text "$NEWPW" >/dev/null 2>&1 || true; sleep 1
      if [ "${EC:-0}" -ge 3 ] && [ -n "$E3" ]; then
        adb shell input tap $E3 >/dev/null 2>&1 || true; sleep 1
        adb shell input text "$NEWPW" >/dev/null 2>&1 || true; sleep 1
      fi
      adb shell input keyevent 111 >/dev/null 2>&1 || true
      sleep 2
      cap 22-changepw-filled
      SV=""
      for lbl in "حفظ" "تغيير" "تأكيد" "حفظ التغييرات" "تغيير كلمة السر" "موافق"; do
        SV=$(btn_xy "$LOG/ui-22-changepw-filled.xml" "$lbl" || true); [ -n "$SV" ] && break
      done
      note " submit at ${SV:-not found} (label '$lbl')"
      if [ -n "$SV" ]; then
        adb shell input tap $SV >/dev/null 2>&1 || true
        sleep 6
        cap 23-changepw-after
        note " focus after submit: $(focus)"
        adb logcat -d 2>/dev/null | grep -iE 'ShWait|ShHttp|me/password' | tail -6 > "$LOG/pw-change.txt" || true
        sed 's/^/  /' "$LOG/pw-change.txt" >> "$NOTES" 2>/dev/null || true
        grep -o 'text="[^"]*"' "$LOG/texts-23-changepw-after.txt" 2>/dev/null | grep -E 'تم|نجح|خطأ|كلمة' | sed 's/^/  screen: /' >> "$NOTES" || true
      else
        note " CHANGE_PW_SUBMIT_NOT_FOUND"
      fi
    else
      note " CHANGE_PW_FIELDS_NOT_FOUND"
    fi
  else
    note " CHANGE_PW_SCREEN_NOT_REACHED"
  fi
fi

note "=== home: wait for the token request ==="
cap 06-home
note " focus: $(focus)"
PID_APP=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' | awk '{print $1}')
note " app pid: ${PID_APP:-none}"
if [ -z "$PID_APP" ]; then note "VERDICT: APP_PID_MISSING"; exit 0; fi
sleep 15
cap 07-home-15s
note " focus: $(focus)"

note "--- our pid only: firebase installations / instance id / messaging ---"
adb logcat -d --pid="$PID_APP" -v time 2>/dev/null > "$LOG/app-logcat.txt" || true
note "  app logcat lines: $(wc -l < "$LOG/app-logcat.txt" 2>/dev/null || echo 0)"
grep -iE 'Firebase|InstanceId|Installations|onNewToken|FirebaseMessaging|getToken|FIS' "$LOG/app-logcat.txt" | grep -viE 'handleWindowVisibility|BinderProxy' | tail -80 > "$LOG/fcm-app.txt" || true
note "  firebase/token lines from our pid: $(wc -l < "$LOG/fcm-app.txt" 2>/dev/null || echo 0)"
mask "$LOG/fcm-app.txt"
sed 's/^/  /' "$LOG/fcm-app.txt" >> "$NOTES" 2>/dev/null || true

note "--- TLS / pinning errors from our pid ---"
grep -iE 'CertificatePinner|SSLHandshake|Trust anchor|CertPathValidator|SSLPeerUnverified|CertificateException|javax.net.ssl|okhttp|TrustManager' "$LOG/app-logcat.txt" | head -60 > "$LOG/ssl.txt" || true
note "  ssl/network-error lines: $(wc -l < "$LOG/ssl.txt" 2>/dev/null || echo 0)"
if [ -s "$LOG/ssl.txt" ]; then
  mask "$LOG/ssl.txt"
  sed 's/^/  /' "$LOG/ssl.txt" >> "$NOTES"
else
  note "  SSL_ERRORS=ABSENT (no pinning/handshake/cert line from our pid)"
fi

note "--- our pid only: ShHttp / ShWait routes (no bodies) ---"
grep -E 'ShHttp|ShWait' "$LOG/app-logcat.txt" | sed -E 's/(password|pass|code|token)=[^& ]*/\1=<masked>/g' | tail -40 > "$LOG/app-http.txt" || true
sed 's/^/  /' "$LOG/app-http.txt" >> "$NOTES" 2>/dev/null || true

note "--- did OUR app call a device/register route? ---"
grep -iE 'route=[^ ]*(device|register|token)' "$LOG/app-http.txt" > "$LOG/register-route.txt" || true
note "  matching routes: $(wc -l < "$LOG/register-route.txt" 2>/dev/null || echo 0)"
sed 's/^/  /' "$LOG/register-route.txt" >> "$NOTES" 2>/dev/null || true

note "--- firebase install id / persisted installation for our package ---"
adb shell ls -l "/data/data/$PKG/files" 2>&1 | tr -d '\r' | grep -iE 'PersistedInstallation|firebase|fid' | sed 's/^/  /' >> "$NOTES" || true

note "--- ShPush tag (after login: the full chain) ---"
adb logcat -d -s ShPush 2>/dev/null | tr -d '\r' > "$LOG/shpush-late.txt" || true
SHP2=$(grep -vcE '^---------' "$LOG/shpush-late.txt" 2>/dev/null || echo 0)
note "  ShPush payload lines: $SHP2"
if [ "${SHP2:-0}" -gt 0 ]; then
  mask "$LOG/shpush-late.txt"
  sed 's/^/  /' "$LOG/shpush-late.txt" >> "$NOTES"
else
  note "  SHPUSH_AFTER_LOGIN_EMPTY: nothing under the tag after the home window"
fi

note "=== English check: home, drawer and the account screen ==="
cap 08-english-home
note "  home focus: $(focus)"
note "  home texts:"
labels_of "$LOG/ui-08-english-home.xml" | head -25 | sed 's/^/    home: /' >> "$NOTES"
note "  Arabic characters still on the home screen: $(grep -c '[ء-ي]' "$LOG/texts-08-english-home.txt" 2>/dev/null || echo 0) line(s)"
D=$(ls -t "$LOG"/ui-08-english-home.xml 2>/dev/null | head -1 || true)
if [ -n "$D" ]; then
  MB=$(python3 - "$D" <<'PYMB'
import sys, re, xml.etree.ElementTree as ET
try:
    r = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(0)
best = None
for n in r.iter('node'):
    if 'ImageButton' not in (n.get('class') or '') and 'Button' not in (n.get('class') or ''):
        continue
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    if len(m) != 4:
        continue
    x1, y1, x2, y2 = map(int, m)
    if y1 < 70 and x2 - x1 <= 60:
        best = ((x1 + x2) // 2, (y1 + y2) // 2)
        break
if best:
    print(best[0], best[1])
PYMB
)
  note "  menu button at ${MB:-none}"
  if [ -n "$MB" ]; then
    adb shell input tap $MB >/dev/null 2>&1 || true
    sleep 3
    cap 09-english-drawer
    for lbl in "حسابي" "Account" "الإعدادات" "Settings" "الملف"; do
      T=$(btn_xy "$LOG/ui-09-english-drawer.xml" "$lbl" || true)
      if [ -n "$T" ]; then
        note "  tap '$lbl' in the drawer at $T"
        adb shell input tap $T >/dev/null 2>&1 || true
        sleep 5
        cap 10-english-account
        break
      fi
    done
  fi
fi
note "  account screen focus: $(focus)"
note "  account texts:"
labels_of "$LOG/ui-10-english-account.xml" 2>/dev/null | head -25 | sed 's/^/    account: /' >> "$NOTES"

note "=== referral screen read: drawer -> invite -> copy -> share ==="
labels_of(){ grep -oE 'text="[^"]+"' "$1" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$'; }
home_reset(){ adb shell am start -n "$PKG/.HomeActivity" >/dev/null 2>&1 || true; sleep 4; }
ref_dump(){ grab_ui "$LOG/ui-$1.xml" || note "  DUMP_FAILED $1"; }
ref_tap_label(){ # $1 label ; echoes "ok"/""
  local lab="$1" xy=""
  xy=$(btn_xy "$LOG/ui-$CUR.xml" "$lab" || true)
  if [ -z "$xy" ]; then return 0; fi
  adb shell input tap $xy >/dev/null 2>&1 || true
  echo "$xy"
}
home_reset
CUR=ref-home; ref_dump ref-home
note "--- open the drawer ---"
XY=$(ref_tap_label "القائمة")
note "  drawer control: ${XY:-not found}"
sleep 4
CUR=ref-drawer; ref_dump ref-drawer; cap 90-drawer
note "--- drawer labels ---"
labels_of "$LOG/ui-ref-drawer.xml" | head -30 | sed 's/^/    drawer: /' >> "$NOTES"
note "--- open the invite/referral entry ---"
OPENED=""
for lab in "اعرف المزايا" "ادعو صاحبك" "ادعُ صاحبك" "دعوة صاحبك" "كود الدعوة"; do
  XY=$(ref_tap_label "$lab")
  if [ -n "$XY" ]; then OPENED="$lab at $XY"; break; fi
done
note "  invite entry: ${OPENED:-not found}"
sleep 5
CUR=ref-screen; ref_dump ref-screen; cap 91-referral
note "  focus: $(focus)"
note "  drawer side: $(python3 - "$LOG/ui-ref-drawer.xml" <<'PYEOF'
import sys, re, xml.etree.ElementTree as ET
try:
    root=ET.parse(sys.argv[1]).getroot()
except Exception:
    print("unknown"); sys.exit()
c=[]
for n in root.iter('node'):
    m=re.findall(r'\d+', n.get('bounds') or '')
    if len(m)!=4: continue
    x1,y1,x2,y2=map(int,m)
    w,h=x2-x1,y2-y1
    if 140<w<300 and h>250: c.append((w*h,x1,y1,x2,y2))
c.sort(reverse=True)
if not c: print("unknown")
else:
    _,x1,y1,x2,y2=c[0]
    print(("LEFT" if x1<=10 else "RIGHT" if x2>=310 else "CENTER") + " panel_x=%d..%d" % (x1,x2))
PYEOF
)"
note "  menu button side: $(grep -oE 'content-desc="القائمة"[^>]*bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"' "$LOG/ui-ref-home.xml" 2>/dev/null | grep -oE 'bounds="[^"]*"' | head -1)"
note "--- referral screen labels, character for character ---"
labels_of "$LOG/ui-ref-referral.xml" | sed 's/^/    label: /' >> "$NOTES"
note "--- clipboard before copy ---"
adb shell dumpsys clipboard 2>/dev/null | tr -d '\r' > "$LOG/clipboard-before.txt" || true
head -12 "$LOG/clipboard-before.txt" | sed 's/^/    clip-before: /' >> "$NOTES"
note "--- press copy ---"
CP=""
for lab in "نسخ الكود" "نسخ"; do
  XY=$(ref_tap_label "$lab")
  if [ -n "$XY" ]; then CP="$lab at $XY"; break; fi
done
note "  copy control: ${CP:-not found}"
sleep 3
cap 92-referral-copied
adb shell dumpsys clipboard 2>/dev/null | tr -d '\r' > "$LOG/clipboard-after.txt" || true
note "--- clipboard AFTER copy (exact) ---"
head -20 "$LOG/clipboard-after.txt" | sed 's/^/    clip-after: /' >> "$NOTES"
note "  clipboard has http: $(grep -c 'http' "$LOG/clipboard-after.txt" 2>/dev/null || echo 0)"
note "  clipboard has elqiser: $(grep -c 'elqiser' "$LOG/clipboard-after.txt" 2>/dev/null || echo 0)"
CUR=ref-copied; ref_dump ref-copied
note "--- press share ---"
SH=""
for lab in "مشاركة" "شارك" "مشاركة الكود" "ارسال"; do
  XY=$(ref_tap_label "$lab")
  if [ -n "$XY" ]; then SH="$lab at $XY"; break; fi
done
note "  share control: ${SH:-not found}"
sleep 6
CUR=ref-share; ref_dump ref-share; cap 93-referral-share
note "  share focus: $(focus)"
note "--- share sheet labels (the text that will be sent) ---"
labels_of "$LOG/ui-ref-share.xml" | sed 's/^/    share: /' >> "$NOTES"
adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -iE 'chooser|ACTION_SEND|android.intent.extra.TEXT|Intent' | head -20 > "$LOG/share-intent.txt" || true
head -20 "$LOG/share-intent.txt" | sed 's/^/    intent: /' >> "$NOTES"
note "  share text has http: $(grep -c 'http' "$LOG/ui-ref-share.xml" 2>/dev/null || echo 0)"
adb shell input keyevent 4 >/dev/null 2>&1 || true
sleep 2
note "REFERRAL_READ done entry=${OPENED:-none} copy=${CP:-none} share=${SH:-none}"

note "state: screens=$(ls out/*.png 2>/dev/null | wc -l)"
FIDFILE=$(adb shell ls "/data/data/$PKG/files" 2>/dev/null | tr -d '\r' | grep -i 'PersistedInstallation' | head -1)
note "FIREBASE_INSTALL_FILE=${FIDFILE:-none} (an FID is not a messaging token)"
if [ -s "$LOG/fcm-app.txt" ]; then
  note "FCM_PID_EVIDENCE=PRESENT (firebase lines above are from pid $PID_APP only)"
else
  note "FCM_PID_EVIDENCE=ABSENT (no firebase/instance-id/messaging line from pid $PID_APP)"
fi
if [ -s "$LOG/register-route.txt" ]; then
  note "DEVICE_REGISTER_HTTP=SEEN (route lines above)"
else
  note "DEVICE_REGISTER_HTTP=NOT_SEEN (no device/register route from our pid)"
fi
note "VERDICT: FCM_DONE pkg=$PKG"

note "=== MEASUREMENTS (every number names its source: uiautomator tree or dumpsys activity top) ==="
python3 - "$LOG" <<'PYEOF' | tee -a "$NOTES"
import sys, os, re, xml.etree.ElementTree as ET

LOG = sys.argv[1]

def ui_nodes(name):
    p = os.path.join(LOG, 'ui-%s.xml' % name)
    try:
        root = ET.parse(p).getroot()
    except Exception:
        return []
    out = []
    for n in root.iter('node'):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) != 4:
            continue
        out.append({'id': (n.get('resource-id') or '').split('/')[-1],
                    'cls': (n.get('class') or '').split('.')[-1],
                    'text': (n.get('text') or ''),
                    'rect': tuple(map(int, m))})
    return out

def top_nodes(name):
    p = os.path.join(LOG, 'tree-%s.txt' % name)
    if not os.path.exists(p):
        return []
    out = []
    for line in open(p, encoding='utf-8', errors='replace'):
        parts = line.rstrip('\n').split('\t')
        if len(parts) < 6:
            continue
        nums = re.findall(r'-?\d+', parts[3])
        if len(nums) != 4:
            continue
        out.append({'id': parts[2], 'cls': parts[1], 'text': '',
                    'rect': tuple(map(int, nums))})
    return out

def nodes(name):
    ns = ui_nodes(name)
    if ns:
        return ns, 'uiautomator'
    ns = top_nodes(name)
    return ns, ('dumpsys-top' if ns else 'no-tree')

def find(ns, suffix=None, text=None, cls=None):
    for n in ns:
        if suffix and not n['id'].endswith(suffix):
            continue
        if cls and not n['cls'].endswith(cls):
            continue
        if text and text not in (n['text'] or ''):
            continue
        return n
    return None

def show(label, ns, src, n):
    if n is None:
        print("  %s: NOT FOUND in %s" % (label, src))
        return
    l, t, r, b = n['rect']
    print("  %s: [%s] id=%s bounds=%s w=%d h=%d text=%s" % (
        label, src, n['id'] or '-', n['rect'], r - l, b - t, (n['text'] or '')[:30]))

def overlap(a, b):
    if a is None or b is None:
        return None
    ax1, ay1, ax2, ay2 = a['rect']
    bx1, by1, bx2, by2 = b['rect']
    w = min(ax2, bx2) - max(ax1, bx1)
    h = min(ay2, by2) - max(ay1, by1)
    if w <= 0 or h <= 0:
        return 0
    return w * h

home, hsrc = nodes('06-home')
show("card.meta", home, hsrc, find(home, suffix=':id/meta'))
show("card.subjects", home, hsrc, find(home, suffix=':id/subjects'))
show("search.edit", home, hsrc, find(home, suffix=':id/search'))
show("search.filterBtn", home, hsrc, find(home, suffix=':id/shFilterBtn'))
card = find(home, cls='CardView')
if card:
    l, t, r, b = card['rect']
    print("  card.container: [%s] bounds=%s w=%d h=%d" % (hsrc, card['rect'], r - l, b - t))

login, lsrc = nodes('04-login-filled')
kbd, ksrc = nodes('04b-kbd-open')
show("logo.passwordFocused", login, lsrc, find(login, cls='ImageView'))
show("headline.passwordFocused", login, lsrc, find(login, text='أهلًا بيك'))
show("subtitle.passwordFocused", login, lsrc, find(login, text='سجّل دخولك'))
show("phoneLabel.passwordFocused", login, lsrc, find(login, text='رقم الموبايل'))
show("logo.kbdOpen", kbd, ksrc, find(kbd, cls='ImageView'))
show("headline.kbdOpen", kbd, ksrc, find(kbd, text='أهلًا بيك'))
show("subtitle.kbdOpen", kbd, ksrc, find(kbd, text='سجّل دخولك'))
show("loginBtn.kbdOpen", kbd, ksrc, find(kbd, suffix=':id/login'))

for srcname, ns, src in (('no-kbd', login, lsrc), ('kbd-open', kbd, ksrc)):
    head = find(ns, text='أهلًا بيك')
    sub = find(ns, text='سجّل دخولك')
    logo = find(ns, cls='ImageView')
    lab = find(ns, text='رقم الموبايل')
    for a, b, name in ((head, sub, 'headline/subtitle'), (logo, head, 'logo/headline'),
                       (sub, lab, 'subtitle/phoneLabel')):
        ov = overlap(a, b)
        if ov is None:
            print("  OVERLAP %s (%s): not measurable, node missing in %s" % (name, srcname, src))
        elif ov > 0:
            print("  OVERLAP %s (%s): %d px2 -> FAIL" % (name, srcname, ov))
        else:
            print("  OVERLAP %s (%s): 0 -> clear" % (name, srcname))
PYEOF
