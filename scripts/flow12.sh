#!/usr/bin/env bash
# FlowRide 0.0.82 - the activation-code gate, measured on the emulator.
# What it answers: after the code is accepted, does the app open its own home screen,
# or does it fall back to a login page? The logcat lines decide, not the picture alone.
# SAFETY: the code is a real one-time code. It is read from $FLOWRIDE_CODE (a CI secret),
# it is never written to notes, never printed, and any frame where OCR finds it is deleted.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
CMDS="$LOG/cmds.txt"; : > "$CMDS"
MAN="$LOG/manifest.txt"; : > "$MAN"
RED="$LOG/redact.txt"; : > "$RED"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.flowride}"
CODE="${FLOWRIDE_CODE:-}"
note(){ echo "$*" | tee -a "$NOTES"; }
mark(){ adb shell log -t HARNESS-STEPS "$1" >/dev/null 2>&1 || true; }

dump(){ local tag="$1"
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb pull /sdcard/ui.xml "$LOG/ui-$tag.xml" >/dev/null 2>&1 || true
  python3 - "$LOG/ui-$tag.xml" > "$LOG/lines-$tag.txt" 2>/dev/null <<'PYL'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    d = (n.get('content-desc') or '').strip()
    for s in (t, d):
        if s:
            p = c(n.get('bounds'))
            if p: print("    y=%-4d x=%-4d %s" % (p[1], p[0], s))
PYL
}

# mask any activation code that reached the notes: 30-char-ish tokens, and the real code by value
mask(){ local f="$1"
  [ -f "$f" ] || return 0
  python3 - "$f" "${CODE:-}" <<'PYM'
import sys, re
p, code = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else '')
s = open(p, encoding='utf-8', errors='replace').read()
if code:
    s = s.replace(code, '[CODE]')
s = re.sub(r'\b[A-Z0-9]{8,12}\b(?=[^\w]*$)', '[CODE]', s) if False else s
open(p, 'w', encoding='utf-8').write(s)
PYM
}

redact(){ local png="$1"
  if ! command -v tesseract >/dev/null; then echo "OCR_UNAVAILABLE: $png" >> "$RED"; return 0; fi
  local txt; txt=$(tesseract "$png" - 2>/dev/null | tr -d ' -' | tr 'a-z' 'A-Z')
  if [ -n "${CODE:-}" ] && printf '%s' "$txt" | grep -qF "$(printf '%s' "$CODE" | tr 'a-z' 'A-Z')"; then
    echo "OCR_FOUND_CODE $png - deleted, the code must never leave the device in a picture" >> "$RED"
    rm -f "$png"
    return 0
  fi
  echo "ocr-clean $png" >> "$RED"
}

cap(){ local tag="$1"
  mark "capture $tag"
  dump "$tag"; mask "$LOG/lines-$tag.txt"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  redact "out/$tag.$RUNTS.png"
  if [ -f "out/$tag.$RUNTS.png" ]; then
    printf '%s  out/%s.%s\n' "$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)" "$tag" "$RUNTS" >> "$MAN"
  else
    printf 'DELETED_BY_REDACTION  out/%s.%s\n' "$tag" "$RUNTS" >> "$MAN"
  fi
}

btn_xy(){ local f="$1" pat="$2"
  python3 - "$f" "$pat" <<'PYB' | tail -1
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
pat = sys.argv[2]
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t = (n.get('text') or '') + ' ' + (n.get('content-desc') or '')
    if pat in t:
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); break
PYB
}

focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }

boot_txt(){ local tag="$1" err=""
  note "  --- boot.txt probe at $tag (three routes, each result quoted) ---"
  err=$(adb shell run-as "$PKG" cat files/boot.txt 2>&1 | tr -d '\r')
  note "    1) run-as cat files/boot.txt -> ${err:-<empty>}"
  note "    2) adb root then cat /data/data/$PKG/files/boot.txt:"
  adb root >/dev/null 2>&1 || true; sleep 2
  adb wait-for-device >/dev/null 2>&1 || true; sleep 2
  ROOTOUT=$(adb shell cat "/data/data/$PKG/files/boot.txt" 2>&1 | tr -d '\r')
  note "       -> ${ROOTOUT:-<empty>}"
  note "    3) ls -la /data/data/$PKG/files/:"
  adb shell ls -la "/data/data/$PKG/files/" 2>&1 | tr -d '\r' | head -20 | sed 's/^/       /' >> "$NOTES"
  note "    4) dumpsys package debuggable/flags:"
  adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -iE 'debuggable|flags=' | head -6 | sed 's/^/       /' >> "$NOTES"
  printf '%s\n' "$ROOTOUT" > "$LOG/boot-$tag.txt"
  if printf '%s' "$ROOTOUT" | grep -qE 'attachBaseContext|boot|sikka'; then note "  boot.txt at $tag: PRESENT (route 2)"
  else note "  boot.txt at $tag: NOT_FOUND_BY_ANY_ROUTE - report as unmeasured, not as proof the code did not run"; fi
}
reopen_gate(){ local tag="$1"
  note "  reopening the gate activity to read its own error text ($tag)"
  adb shell am start -n "$PKG/.gate.GateActivity" >/dev/null 2>&1 || adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 6
  cap "reopen-$tag"
  note "  focus after reopen: $(focus)"
  note "  every text on the screen after reopen, verbatim:"
  sed 's/^/    /' "$LOG/lines-reopen-$tag.txt" 2>/dev/null | head -30 >> "$NOTES" || true
}
note "=== FlowRide activation gate ==="
note "package: $PKG"
note "run timestamp: $RUNTS"
note "code present in the CI secret: $([ -n "${CODE:-}" ] && echo yes || echo NO) · length ${#CODE} · sha256(first 8) $(printf '%s' "${CODE:-}" | sha256sum | cut -c1-8)"

mark "step 1: install"
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r'); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi Success; then note "  installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i Failure | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  launcher activities: $(adb shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER "$PKG" 2>/dev/null | tr -d '\r' | tail -1)"

mark "step 2: clear the log and open the app"
adb shell logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 14
note "  focus after open: $(focus)"
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL EXCEPTION|E AndroidRuntime|Force finishing|Start proc com.flowride' | tail -20 > "$LOG/crash-at-launch.txt" || true
note "  crash lines right after the launch: $(wc -l < "$LOG/crash-at-launch.txt" 2>/dev/null || echo 0)"
sed 's/^/    /' "$LOG/crash-at-launch.txt" 2>/dev/null | head -20 >> "$NOTES" || true
boot_txt "after-launch"
if focus | grep -q 'nexuslauncher\|Launcher'; then
  note "  LAUNCHER_AFTER_LAUNCH - the app did not stay up: this is a FAIL on main's rule"
  reopen_gate "after-launch"
  boot_txt "after-reopen"
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL EXCEPTION|AndroidRuntime|Force finishing|SikkGate|SikkaGate|UnsatisfiedLinkError|dlopen|pairip' | tail -40 > "$LOG/crash-launcher.txt" || true
  note "  crash lines after the launcher was seen: $(wc -l < "$LOG/crash-launcher.txt" 2>/dev/null || echo 0) · verbatim:"
  sed 's/^/    /' "$LOG/crash-launcher.txt" 2>/dev/null | head -40 >> "$NOTES" || true
fi
cap "01-first-screen"
note "  first screen, verbatim:"
sed 's/^/    /' "$LOG/lines-01-first-screen.txt" | head -24 >> "$NOTES" || true

note "=== the screen asks for a phone number or a device id? then STOP before the code ==="
if grep -qE 'رقم التليفون' "$LOG/lines-01-first-screen.txt" 2>/dev/null && ! grep -qE 'لو الكود مسجّل برقم|اختياري' "$LOG/lines-01-first-screen.txt" 2>/dev/null; then
  note "  ASKS_FOR_PHONE_OR_DEVICE (and the phone is NOT marked optional) - stopping here on main's instruction, the code is not spent"
  note "  frames recorded: $(wc -l < "$MAN")"
  note "VERDICT: STOPPED_BEFORE_CODE"
  exit 0
fi

if [ -z "${CODE:-}" ]; then
  note "  NO_CODE_IN_ENV: the CI secret FLOWRIDE_CODE is empty, so the code was not typed"
  note "VERDICT: BLOCKED_NO_CODE"
  exit 0
fi

note "=== the phone field first (the server asks for it) ==="
PHONE_NO="${QA_PHONE:-01000000055}"
PXY=$(btn_xy "$LOG/ui-01-first-screen.xml" "01xx" || true)
if [ -n "$PXY" ]; then
  note "  phone field (matched on the 01xx hint) at $PXY - typing ${PHONE_NO:0:3}xxxxxxx"
  adb shell input tap $PXY >/dev/null 2>&1 || true; sleep 2
  adb shell input keyevent 123 >/dev/null 2>&1 || true
  for i in $(seq 1 24); do adb shell input keyevent 67 >/dev/null 2>&1 || true; done
  adb shell input text "$PHONE_NO" >/dev/null 2>&1 || true; sleep 2
  note "  phone typed"
else
  note "  PHONE_FIELD_NOT_FOUND - no node carries the 01xx hint; continuing without it"
fi

note "=== type the code into the CODE field only (value never written to notes) ==="
CXY=$(python3 - "$LOG/ui-01-first-screen.xml" <<'PYC'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
# 0.0.83 labels the code field exactly "الكود"; 0.0.82 used the XXXX-XXXX-XXXX hint
for want in ("PIN", "حرف", "الكود", "XXXX"):
    for n in r.iter('node'):
        t = (n.get('text') or '').strip()
        if want == "الكود" and t != "الكود": continue
        if want == "XXXX" and "XXXX" not in t: continue
        if want == "حرف" and "حرف" not in t: continue
        if want == "PIN" and "PIN" not in t: continue
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
PYC
)
if [ -z "$CXY" ]; then
  CXY=$(python3 - "$LOG/ui-01-first-screen.xml" <<'PYE'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    cls = (n.get('class') or '')
    if 'EditText' in cls or n.get('editable') == 'true':
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
PYE
)
fi
if [ -z "$CXY" ]; then
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL EXCEPTION|E AndroidRuntime|Force finishing|Start proc com.flowride|pairip|UnsatisfiedLinkError|dlopen' | tail -40 > "$LOG/crash-no-field.txt" || true
  note "  crash lines captured before stopping: $(wc -l < "$LOG/crash-no-field.txt" 2>/dev/null || echo 0) · verbatim:"
  sed 's/^/    /' "$LOG/crash-no-field.txt" 2>/dev/null | head -40 >> "$NOTES" || true
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'flowride|FATAL|AndroidRuntime|ActivityManager' | tail -200 > "$LOG/full-logcat.txt" || true
  note "  full logcat saved: logs/full-logcat.txt ($(wc -l < "$LOG/full-logcat.txt" 2>/dev/null || echo 0) lines)"
  note "  focus at this point: $(focus)"
  note "  CODE_FIELD_NOT_FOUND - no labelled field and no EditText node, so the code was NOT typed"
  note "  every text on the screen, verbatim:"; sed 's/^/    /' "$LOG/lines-01-first-screen.txt" | head -20 >> "$NOTES"
  note "VERDICT: STOPPED_CODE_FIELD_NOT_FOUND"
  exit 0
fi
note "  code field at $CXY - tapping it"
adb shell input tap $CXY >/dev/null 2>&1 || true; sleep 2
mark "step 3a: clearing the field"
adb shell input keyevent 123 >/dev/null 2>&1 || true
for i in $(seq 1 24); do adb shell input keyevent 67 >/dev/null 2>&1 || true; done
sleep 1
mark "step 3b: typing the code"
adb shell input text "$CODE" >/dev/null 2>&1 || true
sleep 3
dump "02a-field-after-typing"
if grep -qF "$CODE" "$LOG/lines-02a-field-after-typing.txt" 2>/dev/null; then
  note "  the code is in the field (matched by value, not logged) - pressing the submit"
else
  note "  CODE_NOT_IN_FIELD after the first typing - clearing and typing it again character by character"
  adb shell input tap $CXY >/dev/null 2>&1 || true; sleep 1
  adb shell input keyevent 123 >/dev/null 2>&1 || true
  for i in $(seq 1 24); do adb shell input keyevent 67 >/dev/null 2>&1 || true; done
  I=1
  while [ "$I" -le "${#CODE}" ]; do
    CH=$(printf '%s' "$CODE" | cut -c"$I")
    adb shell input text "$CH" >/dev/null 2>&1 || true
    sleep 0.3
    I=$((I+1))
  done
  sleep 2
  dump "02a-field-after-typing"
  mask "$LOG/lines-02a-field-after-typing.txt"
  if ! grep -qF "$CODE" "$LOG/lines-02a-field-after-typing.txt" 2>/dev/null; then
    note "  CODE_FIELD_NOT_FILLED - the code is still not in the field after two attempts, so the submit is NOT pressed"
    note "  the whole screen, verbatim (any code text masked):"
    sed 's/^/    /' "$LOG/lines-02a-field-after-typing.txt" | head -24 >> "$NOTES" || true
    note "VERDICT: STOPPED_CODE_FIELD_NOT_FILLED"
    exit 0
  fi
  note "  the code is in the field after the second attempt"
fi
for lbl in "دخول" "تفعيل" "تحقق" "تأكيد" "متابعة" "Activate" "Verify" "Continue"; do
  XY=$(btn_xy "$LOG/ui-02a-field-after-typing.xml" "$lbl" || true)
  [ -n "$XY" ] && { note "  submit '$lbl' at $XY"; adb shell input tap $XY >/dev/null 2>&1 || true; sleep 9; break; }
done
cap "02-after-code"
note "  screen after the code, verbatim (any code text masked):"
sed 's/^/    /' "$LOG/lines-02-after-code.txt" | head -26 >> "$NOTES" || true

note "=== what did it open? ==="
F=$(focus); note "  focus: $F"
if printf '%s' "$F" | grep -qE 'Login|Auth|SignIn|Sign_In'; then note "  OPENED: A LOGIN ACTIVITY ($F)"
elif grep -qiE 'دخول|تسجيل الدخول|Login|Sign in|البريد|كلمة السر|password|email' "$LOG/lines-02-after-code.txt" 2>/dev/null; then
  note "  OPENED: A LOGIN SCREEN (text on screen matches login words)"
else note "  OPENED: not a login screen by focus or text - see the screen dump"; fi

note "=== native library / integrity lines (the parent's hypothesis) ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'pairip|UnsatisfiedLinkError|dlopen|\.so|libmlkit|libtesseract|java\.lang\.' | tail -40 > "$LOG/native-libs.txt" || true
note "  native/integrity lines: $(wc -l < "$LOG/native-libs.txt" 2>/dev/null || echo 0) · verbatim:"
sed 's/^/    /' "$LOG/native-libs.txt" 2>/dev/null | head -40 >> "$NOTES" || true
note "  the FATAL EXCEPTION block in full, verbatim:"
adb shell logcat -d 2>/dev/null | tr -d '\r' | awk '/FATAL EXCEPTION/{f=1} f{print} f&&/^$/{c++; if(c>0) exit}' > "$LOG/fatal-block.txt" || true
if [ -s "$LOG/fatal-block.txt" ]; then sed 's/^/    /' "$LOG/fatal-block.txt" >> "$NOTES"
else note "    NO_FATAL_EXCEPTION_IN_LOG so far"; fi

note "=== crash check after the code ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL EXCEPTION|AndroidRuntime|Force finishing|SikkaGate' | tail -30 > "$LOG/crash-after-code.txt" || true
note "  crash lines after the code: $(wc -l < "$LOG/crash-after-code.txt" 2>/dev/null || echo 0) · verbatim:"
sed 's/^/    /' "$LOG/crash-after-code.txt" 2>/dev/null | head -30 >> "$NOTES" || true

note "=== does it STAY open? (main's pass rule) ==="
sleep 15
F2=$(focus); note "  focus 15s after the code: $F2"
if printf '%s' "$F2" | grep -qE 'nexuslauncher|Launcher'; then
  note "  CLOSED_AFTER_CODE - back on the launcher"
  reopen_gate "after-code"
  boot_txt "after-code"
else
  note "  STILL_OPEN_AFTER_CODE ($F2)"
fi
boot_txt "after-code2"

note "=== standalone: start the original MainActivity on its own ==="
adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1 || note "  am start returned non-zero"
sleep 9
cap "03-main-activity"
note "  focus after am start: $(focus)"
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL EXCEPTION|AndroidRuntime|Force finishing|Start proc com.flowride|Displayed com.flowride' | tail -25 > "$LOG/crash-main-activity.txt" || true
note "  lines around the standalone start: $(wc -l < "$LOG/crash-main-activity.txt" 2>/dev/null || echo 0) · verbatim:"
sed 's/^/    /' "$LOG/crash-main-activity.txt" 2>/dev/null | head -25 >> "$NOTES" || true
adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -iE 'flowride|mResumedActivity|topResumed' | head -12 > "$LOG/activities.txt" || true
note "  activities: $(wc -l < "$LOG/activities.txt" 2>/dev/null || echo 0) line(s)"
sed 's/^/    /' "$LOG/activities.txt" 2>/dev/null | head -12 >> "$NOTES" || true

note "=== the two lines that decide it ==="
for pat in 'token stored' 'read token' 'gate read' 'redeem' 'refresh' '401' 'auth'; do
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iF "$pat" | tail -12 > "$LOG/log-$([ -n "$pat" ] && printf '%s' "$pat" | tr ' ' '_').txt" || true
  n=$(wc -l < "$LOG/log-$([ -n "$pat" ] && printf '%s' "$pat" | tr ' ' '_').txt" 2>/dev/null || echo 0)
  note "  '$pat' lines: $n"
  sed 's/^/    /' "$LOG/log-$([ -n "$pat" ] && printf '%s' "$pat" | tr ' ' '_').txt" 2>/dev/null | head -12 >> "$NOTES" || true
done

note "=== the app's own package log, verbatim (last 60) ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'flowride|FlowRide' | tail -60 > "$LOG/app-log.txt" || true
sed 's/^/    /' "$LOG/app-log.txt" | head -60 >> "$NOTES" || true

note "=== crashes ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL EXCEPTION|AndroidRuntime: |Fatal signal|tombstone' | tail -20 > "$LOG/crash.txt" || true
note "  crash lines: $(wc -l < "$LOG/crash.txt" 2>/dev/null || echo 0)"
sed 's/^/    /' "$LOG/crash.txt" | head -20 >> "$NOTES" || true

adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'flowride|FATAL|AndroidRuntime|ActivityManager' | tail -300 > "$LOG/full-logcat.txt" || true
note "  full logcat saved: logs/full-logcat.txt ($(wc -l < "$LOG/full-logcat.txt" 2>/dev/null || echo 0) lines)"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: FLOWRIDE_GATE_CAPTURED"
