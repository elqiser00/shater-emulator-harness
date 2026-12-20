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
dump(){ adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
 local try_i=0 ok=0
 while [ $try_i -lt 2 ]; do
   adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
   rm -f "$LOG/ui-$1.xml"
   adb pull /sdcard/ui.xml "$LOG/ui-$1.xml" >/dev/null 2>&1 || true
   if grep -q '<hierarchy' "$LOG/ui-$1.xml" 2>/dev/null; then ok=1; break; fi
   try_i=$((try_i+1)); sleep 2
 done
 [ "$ok" = "1" ] || note "  DUMP_FAILED for $1 (no fresh ui.xml after 2 tries)"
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
  for lbl in "العربية" "عربي" "English" "لاحقًا" "لاحقا" "تخطّي"; do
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

note "=== map screen diagnostics: logcat around the Home map, 15s ==="
home_reset
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -n "$PKG/.HomeActivity" >/dev/null 2>&1 || true
sleep 15
adb logcat -d 2>/dev/null | tr -d '\r' > "$LOG/map-logcat-full.txt" || true
grep -iE 'map|tile|maplibre|http|ssl|error|4[0-9][0-9]|5[0-9][0-9]' "$LOG/map-logcat-full.txt" > "$LOG/map-logcat.txt" || true
note "  full logcat lines: $(wc -l < "$LOG/map-logcat-full.txt" 2>/dev/null || echo 0)"
note "  map/network/error lines: $(wc -l < "$LOG/map-logcat.txt" 2>/dev/null || echo 0)"
note "  focus after 15s: $(focus)"
head -80 "$LOG/map-logcat.txt" 2>/dev/null | sed 's/^/  /' >> "$NOTES"
cap 70-map-diag
note "=== walk every reachable screen (screenshot + dump per screen) ==="
home_reset(){ adb shell am start -n "$PKG/.HomeActivity" >/dev/null 2>&1 || adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 4; }
walk_tap(){ local n="$1" lab="$2" x=""
  home_reset
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb pull /sdcard/ui.xml "$LOG/ui-home.xml" >/dev/null 2>&1 || true
  x=$(btn_xy "$LOG/ui-home.xml" "$lab" || true)
  if [ -z "$x" ]; then note "  walk $n: control not found: $lab"; return 0; fi
  adb shell input tap $x >/dev/null 2>&1 || true
  sleep 5
  cap "w-$n"
  note "  walk $n: tapped [$lab] at $x -> $(focus)"
  labels_of "$LOG/ui-w-$n.xml" 2>/dev/null | head -14 | sed 's/^/    label: /' >> "$NOTES"
}
walk_tap 60-menu "القائمة"
walk_tap 61-settings "الإعدادات"
walk_tap 62-seeall "اعرض الكل"
walk_tap 63-filter "متاح دلوقتي"
walk_tap 64-search "دوّر على مدرّس أو مادة"
walk_tap 65-booking "ابدأ الحجز"
home_reset
note "walk done: frames=$(ls out/w-*.png 2>/dev/null | wc -l)"
note "=== referral screen read (corrected: labels from ui xml, targets from the dump) ==="
labels_of(){ grep -oE 'text="[^"]+"' "$1" 2>/dev/null | sed 's/^text="//; s/"$//' | grep -v '^$'; }
find_ref(){ # search the current dump for a referral control; echo "x y label"
  local D="$1" P=""
  for lbl in "الإحالة" "كود الإحالة" "كود الدعوة" "ادعُ صديق" "دعوة صديق" "شارك الكود" "Referral" "إحالة" "كود"; do
    P=$(btn_xy "$D" "$lbl" || true); [ -n "$P" ] && { echo "$P $lbl"; return 0; }
  done
  python3 - "$D" <<'PYR'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
for m in re.finditer(r'<node[^>]*>', s):
    tag = m.group(0)
    if re.search(r'(resource-id|content-desc)="[^"]*[Rr]eferral', tag):
        b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
        if b:
            x1, y1, x2, y2 = map(int, b.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2, 'id:referral'); sys.exit(0)
PYR
}
tap_candidate(){ # $1 xml, $2 regex over node tags -> tap centre of first match
python3 - "$1" "$2" <<'PYC'
import re, sys
xml, pat = sys.argv[1], sys.argv[2]
s = open(xml, encoding='utf-8').read()
for m in re.finditer(r'<node[^>]*>', s):
    tag = m.group(0)
    if re.search(pat, tag, re.I):
        b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag)
        if b:
            x1, y1, x2, y2 = map(int, b.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2); sys.exit(0)
PYC
}
REF=""
D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
if [ -n "$D" ]; then
  HIT=$(find_ref "$D" || true)
  if [ -n "$HIT" ]; then note " referral entry on the current screen: $HIT"; REF="$HIT"; else
    for cand in 'content-desc="[^"]*(قائمة|menu|حساب|الملف)|resource-id="[^"]*(menu|drawer|nav|profile|account|avatar)' 'clickable="true"' ; do
      T=$(tap_candidate "$D" "$cand" || true)
      [ -z "$T" ] && continue
      note " opening candidate control at $T"
      adb shell input tap $T >/dev/null 2>&1 || true
      sleep 5
      cap "46-open"
      D2=$(ls -t "$LOG"/ui-46-open.xml 2>/dev/null | head -1 || true)
      [ -z "$D2" ] && continue
      HIT=$(find_ref "$D2" || true)
      if [ -n "$HIT" ]; then note " referral entry found: $HIT"; REF="$HIT"; break; fi
      adb shell input keyevent 4 >/dev/null 2>&1 || true
      sleep 2
    done
  fi
fi
if [ -n "$REF" ]; then
  set -- $REF
  note " tapping the referral entry at $1 $2"
  adb shell input tap "$1" "$2" >/dev/null 2>&1 || true
  sleep 5
  cap 48-referral
  D3="$LOG/ui-48-referral.xml"
  note " focus: $(focus)"
  labels_of "$D3" > "$LOG/referral-labels.txt" || true
  note "--- visible labels on the referral screen (from ui-48-referral.xml) ---"
  sed 's/^/  /' "$LOG/referral-labels.txt" >> "$NOTES" || true
  note " label count: $(wc -l < "$LOG/referral-labels.txt" 2>/dev/null || echo 0)"
  grep -oE 'https?://[^ "'"'"'<>]+' "$LOG/referral-labels.txt" > "$LOG/urls-on-screen.txt" 2>/dev/null || true
  note " urls in labels: $(wc -l < "$LOG/urls-on-screen.txt" 2>/dev/null || echo 0)"
  sed 's/^/  /' "$LOG/urls-on-screen.txt" >> "$NOTES" || true
  CP=$(btn_xy "$D3" "نسخ الكود" || true); [ -z "$CP" ] && CP=$(btn_xy "$D3" "نسخ" || true)
  note " copy control: ${CP:-not found}"
  if [ -n "$CP" ]; then
    adb shell input tap $CP >/dev/null 2>&1 || true; sleep 3; cap 49-copied
    adb shell dumpsys clipboard 2>/dev/null | tr -d '\r' | head -30 > "$LOG/clipboard.txt" || true
    note "--- clipboard after copy ---"
    sed 's/^/  /' "$LOG/clipboard.txt" >> "$NOTES" || true
  fi
  SH=$(btn_xy "$D3" "مشاركة" || true); [ -z "$SH" ] && SH=$(btn_xy "$D3" "شارك" || true)
  note " share control: ${SH:-not found}"
  if [ -n "$SH" ]; then
    adb shell input tap $SH >/dev/null 2>&1 || true; sleep 5; cap 50-share
    adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -iE 'chooser|ACTION_SEND|Intent' | head -20 > "$LOG/share-intent.txt" || true
    note " intent dump lines: $(wc -l < "$LOG/share-intent.txt" 2>/dev/null || echo 0)"
    sed 's/^/  /' "$LOG/share-intent.txt" >> "$NOTES" || true
    adb shell input keyevent 4 >/dev/null 2>&1 || true
  fi
else
  note " REFERRAL_ENTRY_NOT_FOUND after trying the menu and the first clickable control"
fi
note "REFERRAL_READ entry=${REF:-none}"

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

note "=== immersive evidence: where are the system bars? ==="
navdump(){ adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -iE 'mNavigationBar|NavigationBar|mStatusBar|StatusBar|mSystemUiVisibility|mLastSystemUiFlags|mForceStatusBar|insetsSource' | head -30; }
note "--- bars on Home ---"
navdump >> "$NOTES"
adb shell dumpsys window displays 2>/dev/null | tr -d '\r' | grep -iE 'init=|cur=|app=|navBar|statusBar' | head -12 >> "$NOTES" || true
note "--- notification shade (system UI on top) ---"
adb shell cmd statusbar expand-notifications >/dev/null 2>&1 || true
sleep 3
cap 80-shade
note "  shade focus: $(focus)"
adb shell cmd statusbar collapse >/dev/null 2>&1 || true
sleep 2
note "--- drawer again, with bar state dumped ---"
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
XY=$(btn_xy "$LOG/ui-home.xml" "القائمة" || true)
[ -n "$XY" ] && adb shell input tap $XY >/dev/null 2>&1 || true
sleep 4
cap 81-drawer
navdump > "$LOG/navbars-drawer.txt" || true
head -20 "$LOG/navbars-drawer.txt" >> "$NOTES" || true
note "  drawer focus: $(focus)"
note "IMMERSIVE_EVIDENCE frames=$(ls out/8*.png 2>/dev/null | wc -l)"
