#!/usr/bin/env bash
# FlowRide 0.1.2 - the gate, then "does it actually work": Start, service, 60s, restart.
# What it answers: after the code is accepted, does the overlay clear, does the Smart Control
# Start button turn the service on, does the app survive 60s, and does it reopen WITHOUT a code?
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
sc(){ python3 -c 'import sys,re
code=sys.argv[1] if len(sys.argv)>1 else ""
s=sys.stdin.read()
if code: s=s.replace(code,"[CODE]")
s=re.sub(r"[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}","[CODE]",s)
s=re.sub(r"[A-Z0-9]{4}(-[A-Z0-9]{4}){7,}","[CODE30]",s)
sys.stdout.write(s)' "$CODE"; }
scrub_file(){ [ -f "$1" ] && { sc < "$1" > "$1.tmp" && mv "$1.tmp" "$1"; } || true; }
note(){ printf '%s\n' "$*" | sc | tee -a "$NOTES"; }
mark(){ adb shell log -t HARNESS-STEPS "$1" >/dev/null 2>&1 || true; }

field_has_code(){
  adb shell uiautomator dump /sdcard/uic.xml >/dev/null 2>&1 || true
  adb shell cat /sdcard/uic.xml > /tmp/uic.xml 2>/dev/null || true
  python3 - /tmp/uic.xml "$CODE" <<'PYF'
import sys
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("NO"); sys.exit(0)
code = sys.argv[2] if len(sys.argv) > 2 else ''
if not code: print("NO"); sys.exit(0)
for n in r.iter('node'):
    if code in (n.get('text') or '') or code in (n.get('content-desc') or ''):
        print("YES"); sys.exit(0)
print("NO")
PYF
  rm -f /tmp/uic.xml
  adb shell rm -f /sdcard/uic.xml >/dev/null 2>&1 || true
}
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
  scrub_file "$LOG/lines-$tag.txt"; scrub_file "$LOG/ui-$tag.xml"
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
if [ "$(field_has_code)" = "YES" ]; then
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
  if [ "$(field_has_code)" != "YES" ]; then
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
dump "02-after-code"; scrub_file "$LOG/lines-02-after-code.txt"
note "  screen after the code, verbatim (any code text masked, no frame of the gate is saved):"
sed 's/^/    /' "$LOG/lines-02-after-code.txt" | head -26 >> "$NOTES" || true


note "=== did the redeem go through? (the log decides, not the screen) ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -E 'SikkaGate' | tail -12 > "$LOG/log-redeem.txt" || true
if grep -q 'http=200' "$LOG/log-redeem.txt" 2>/dev/null; then
  note "  REDEEM_OK: the server answered 200"
  sed 's/^/    /' "$LOG/log-redeem.txt" | head -6 >> "$NOTES"
elif grep -q 'redeem' "$LOG/log-redeem.txt" 2>/dev/null; then
  note "  REDEEM_NOT_200 - verbatim:"; sed 's/^/    /' "$LOG/log-redeem.txt" >> "$NOTES"
else
  note "  REDEEM_LINE_MISSING - no SikkaGate redeem line at all (unmeasured, not a pass)"
fi

note "=== what did it open? ==="
F=$(focus); note "  focus: $F"
if printf '%s' "$F" | grep -qE 'Login|Auth|SignIn|Sign_In'; then note "  OPENED: A LOGIN ACTIVITY ($F)"
elif printf '%s' "$F" | grep -q 'GateActivity'; then note "  STILL_ON_THE_GATE ($F)"
else note "  OPENED: $F"; fi

note "=== step 1: clear the onboarding overlay (Skip first, then Next x4) ==="
SKIP_USED=none
dump "02b"; scrub_file "$LOG/lines-02b.txt"
SXY=$(btn_xy "$LOG/ui-02b.xml" "Skip" || true)
if [ -n "$SXY" ]; then
  note "  tapping Skip at $SXY"; adb shell input tap $SXY >/dev/null 2>&1 || true; sleep 5
  cap "04-after-skip"; SKIP_USED=Skip
  note "  screen right after Skip, verbatim:"
  sed 's/^/    /' "$LOG/lines-04-after-skip.txt" | head -26 >> "$NOTES" || true
else note "  SKIP_NOT_FOUND in the dump"; fi
if grep -qiE 'Activate your subscription|Step ' "$LOG/lines-04-after-skip.txt" 2>/dev/null; then
  N=1
  while [ "$N" -le 4 ]; do
    NXY=$(btn_xy "$LOG/ui-04-after-skip.xml" "Next" || true)
    [ -z "$NXY" ] && break
    note "  Next press $N at $NXY"; adb shell input tap $NXY >/dev/null 2>&1 || true; sleep 4
    cap "04-after-next$N"; SKIP_USED="Next x$N"
    if ! grep -qiE 'Activate your subscription|Step ' "$LOG/lines-04-after-next$N.txt" 2>/dev/null; then break; fi
    N=$((N+1))
  done
fi
note "  OVERLAY_DISMISSED_WITH: $SKIP_USED"

note "=== step 2: grant accessibility with the real service name, verify twice ==="
A11Y="com.flowride/com.flowride.automation.accessibility.RideAccessibilityService"
adb root >/dev/null 2>&1 || true; sleep 2; adb wait-for-device >/dev/null 2>&1 || true; sleep 1
PREV=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r' | sed 's/null//')
note "  accessibility services before: ${PREV:-<empty>}"
if [ -z "$PREV" ]; then NEWV="$A11Y"; else NEWV="$PREV:$A11Y"; fi
adb shell settings put secure enabled_accessibility_services "$NEWV" >/dev/null 2>&1 || true
adb shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
adb shell dumpsys deviceidle whitelist +"$PKG" >/dev/null 2>&1 || true
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
note "  POST_NOTIFICATIONS grant result: $(adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -A2 POST_NOTIFICATIONS | head -4 | paste -sd' ' -)"
R1=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
note "  read right after put:  $R1"
sleep 10
R2=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
note "  read 10s after put:    $R2"
note "  verify overlay appop:  $(adb shell appops get "$PKG" SYSTEM_ALERT_WINDOW 2>/dev/null | tr -d '\r' | head -1)"
note "  verify battery:        $(adb shell dumpsys deviceidle whitelist 2>/dev/null | tr -d '\r' | grep -i "$PKG" | head -1)"
A11Y_OK=no
printf '%s' "$R2" | grep -qF "com.flowride.automation.accessibility.RideAccessibilityService" && A11Y_OK=yes
if [ "$A11Y_OK" = yes ]; then
  note "  A11Y_GRANTED_STABLE - the setting still holds the FlowRide service after 10s"
else
  note "  A11Y_REVERTED - settings put did not stick; going through the UI"
  adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1 || true; sleep 5
  dump "03a-home"
  OXY=$(btn_xy "$LOG/ui-03a-home.xml" "Permissions needed" || true)
  if [ -n "$OXY" ]; then
    note "  tapping the Permissions needed banner at $OXY"; adb shell input tap $OXY >/dev/null 2>&1 || true; sleep 5
    dump "03b-perms"
    SXY=$(btn_xy "$LOG/ui-03b-perms.xml" "Open Settings" || true)
    if [ -n "$SXY" ]; then
      note "  tapping Open Settings at $SXY"; adb shell input tap $SXY >/dev/null 2>&1 || true; sleep 8
      cap "03c-a11y-settings"
      note "  accessibility settings screen, verbatim:"
      sed 's/^/    /' "$LOG/lines-03c-a11y-settings.txt" | head -30 >> "$NOTES" || true
      FXY=$(btn_xy "$LOG/ui-03c-a11y-settings.xml" "FlowRide" || true)
      if [ -n "$FXY" ]; then
        note "  tapping FlowRide in the list at $FXY"; adb shell input tap $FXY >/dev/null 2>&1 || true; sleep 5
        cap "03d-a11y-toggle"
        note "  the toggle screen, verbatim:"
        sed 's/^/    /' "$LOG/lines-03d-a11y-toggle.txt" | head -24 >> "$NOTES" || true
        TXY=$(btn_xy "$LOG/ui-03d-a11y-toggle.xml" "Allow" || true)
        [ -z "$TXY" ] && TXY=$(btn_xy "$LOG/ui-03d-a11y-toggle.xml" "OK" || true)
        if [ -n "$TXY" ]; then note "  confirming the warning at $TXY"; adb shell input tap $TXY >/dev/null 2>&1 || true; sleep 4; fi
        adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
        adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3
      else note "  FlowRide_NOT_IN_THE_A11Y_LIST"; fi
    else note "  OPEN_SETTINGS_BUTTON_NOT_FOUND"; fi
  else note "  PERMISSIONS_ENTRY_NOT_FOUND"; fi
  R3=$(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  note "  after the UI path:     $R3"
  printf '%s' "$R3" | grep -qF "com.flowride.automation.accessibility.RideAccessibilityService" && A11Y_OK=yes
fi
note "  A11Y_FINAL: $A11Y_OK"
note "  bound services: $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -iE 'bound|enabled' | grep -i flowride | head -3 | paste -sd' | ' -)"

note "=== step 3: back to the home screen, is the red banner gone? ==="
adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1 || true; sleep 6
cap "05-home-after-grant"
note "  focus: $(focus)"
if grep -qiE 'Permissions needed' "$LOG/lines-05-home-after-grant.txt" 2>/dev/null; then
  note "  BANNER_STILL_THERE - the red Permissions needed banner is still on the home screen"
  BXY=$(btn_xy "$LOG/ui-05-home-after-grant.xml" "Permissions needed" || true)
  [ -z "$BXY" ] && BXY=$(btn_xy "$LOG/ui-05-home-after-grant.xml" "Tap to set up" || true)
  if [ -n "$BXY" ]; then
    note "  tapping the banner at $BXY"; adb shell input tap $BXY >/dev/null 2>&1 || true; sleep 6
    cap "05b-after-banner-tap"
    note "  screen after the banner tap, verbatim:"
    sed 's/^/    /' "$LOG/lines-05b-after-banner-tap.txt" | head -20 >> "$NOTES" || true
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 4
    adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1 || true; sleep 4
  fi
else
  note "  BANNER_GONE - no Permissions needed banner on the home screen"
fi
note "  home screen before Start, verbatim:"
sed 's/^/    /' "$LOG/lines-05-home-after-grant.txt" | head -24 >> "$NOTES" || true

note "=== step 4: press Start, and clear any notice that blocks it ==="
press_start(){ local tag="$1"
  dump "$tag"
  local xy
  xy=$(python3 - "$LOG/ui-$tag.xml" <<'PYS'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    if (n.get('text') or '').strip() == 'Start':
        p = c(n.get('bounds'))
        if p: print(p[0], p[1], n.get('enabled')); sys.exit(0)
PYS
)
  if [ -z "$xy" ]; then note "  START_NOT_FOUND on $tag - nothing tapped (no coordinate fallback)"; return 1; fi
  note "  Start node on $tag: $xy"
  if printf '%s' "$xy" | grep -q 'false'; then note "  START_DISABLED on $tag - not tapped"; return 1; fi
  adb shell input tap $xy >/dev/null 2>&1 || true
  return 0
}
if ! press_start "06-before-start"; then
  note "  the screen, verbatim:"; sed 's/^/    /' "$LOG/lines-06-before-start.txt" | head -24 >> "$NOTES" || true
  note "VERDICT: START_NOT_FOUND"; note "  frames recorded: $(wc -l < "$MAN")"; exit 0
fi
sleep 5
dump "06b-after-first-start"
if grep -qiE 'OK, got it|Important notice' "$LOG/lines-06b-after-first-start.txt" 2>/dev/null; then
  note "  a notice is blocking Start, verbatim:"
  sed 's/^/    /' "$LOG/lines-06b-after-first-start.txt" | head -8 >> "$NOTES" || true
  OXY=$(btn_xy "$LOG/ui-06b-after-first-start.xml" "OK, got it" || true)
  if [ -n "$OXY" ]; then
    note "  tapping OK, got it at $OXY"; adb shell input tap $OXY >/dev/null 2>&1 || true; sleep 4
    cap "06c-after-notice"
    adb shell logcat -c >/dev/null 2>&1 || true
    if ! press_start "06d-second-start"; then
      if grep -q 'Monitoring' "$LOG/lines-06d-second-start.txt" 2>/dev/null && grep -q 'Stop' "$LOG/lines-06d-second-start.txt" 2>/dev/null; then
        note "  STARTED_CONFIRMED_BY_UI - Smart Control says Monitoring and the button is Stop"
      else
        note "  START_NOT_FOUND and the state is not Monitoring - nothing tapped"
        note "VERDICT: START_NOT_FOUND_AFTER_NOTICE"; note "  frames recorded: $(wc -l < "$MAN")"; exit 0
      fi
    fi
  else
    note "  OK_GOT_IT_NOT_FOUND - the notice stayed, nothing else was tapped"
    note "VERDICT: NOTICE_BLOCKS_START"; note "  frames recorded: $(wc -l < "$MAN")"; exit 0
  fi
fi

probe(){ local tag="$1"
  adb shell dumpsys activity services "$PKG" 2>/dev/null | tr -d '\r' > "$LOG/svc-$tag.txt" || true
  adb shell dumpsys notification --noredact 2>/dev/null | tr -d '\r' | grep -A4 -i 'pkg=com.flowride' | head -30 > "$LOG/notif-$tag.txt" || true
  adb shell dumpsys activity processes 2>/dev/null | tr -d '\r' | grep -i 'flowride' | head -10 > "$LOG/proc-$tag.txt" || true
  note "  [$tag] every ServiceRecord: $(grep -oE 'ServiceRecord\{[a-f0-9]+ u0 [^}]+' "$LOG/svc-$tag.txt" 2>/dev/null | paste -sd' | ' -)"
  note "  [$tag] AutomationForegroundService: $(grep -c 'AutomationForegroundService' "$LOG/svc-$tag.txt" 2>/dev/null || echo 0) hit(s)"
  grep -A12 'AutomationForegroundService' "$LOG/svc-$tag.txt" 2>/dev/null | head -14 | sed 's/^/      /' >> "$NOTES" || true
  note "  [$tag] notification lines: $(wc -l < "$LOG/notif-$tag.txt" 2>/dev/null || echo 0)"
  sed 's/^/      /' "$LOG/notif-$tag.txt" 2>/dev/null | head -8 >> "$NOTES" || true
  note "  [$tag] process lines: $(grep -c . "$LOG/proc-$tag.txt" 2>/dev/null || echo 0)"
  sed 's/^/      /' "$LOG/proc-$tag.txt" 2>/dev/null | head -5 >> "$NOTES" || true
}

note "=== step 4b: evidence right after the start ==="
cap "07a-right-after-start"
note "  state now: $(grep -iE 'Idle|Monitoring|Running|Stop|Start' "$LOG/lines-07a-right-after-start.txt" 2>/dev/null | head -4 | paste -sd' | ' -)"
probe "now"
sleep 55
note "=== step 4c: evidence after 60 more seconds ==="
cap "08-after-60s"
note "  state after 60s: $(grep -iE 'Idle|Monitoring|Running|Stop|Start' "$LOG/lines-08-after-60s.txt" 2>/dev/null | head -4 | paste -sd' | ' -)"
probe "after60"
adb shell logcat -d 2>/dev/null | tr -d '\r' > "$LOG/log-after-start.txt" || true
grep -iE 'Sikka|FlowRide|Automation|Monitoring|Accessibility' "$LOG/log-after-start.txt" | tail -60 > "$LOG/log-start-window.txt" || true
note "  log lines from the Start window: $(wc -l < "$LOG/log-start-window.txt" 2>/dev/null || echo 0) · verbatim:"
sed 's/^/    /' "$LOG/log-start-window.txt" | head -60 >> "$NOTES" || true
grep -E 'FATAL EXCEPTION' "$LOG/log-after-start.txt" > "$LOG/fatal-after-start.txt" || true
if [ -s "$LOG/fatal-after-start.txt" ]; then note "  FATAL_AFTER_START:"; sed 's/^/    /' "$LOG/fatal-after-start.txt" | head -8 >> "$NOTES"; else note "  NO_FATAL_AFTER_START"; fi

note "=== step 4d: press Stop - is the stop real? ==="
dump "08b-before-stop"
SXY3=$(btn_xy "$LOG/ui-08b-before-stop.xml" "Stop" || true)
if [ -n "$SXY3" ]; then
  note "  tapping Stop at $SXY3"; adb shell input tap $SXY3 >/dev/null 2>&1 || true; sleep 6
  cap "09-after-stop"
  note "  state after Stop: $(grep -iE 'Idle|Monitoring|Running|Stop|Start' "$LOG/lines-09-after-stop.txt" 2>/dev/null | head -4 | paste -sd' | ' -)"
  probe "afterstop"
else
  note "  STOP_NODE_NOT_FOUND - no Stop button on screen, so nothing was tapped"
fi

note "=== step 5: reboot the emulator - does accessibility survive a real boot? ==="
note "  accessibility before reboot: $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
adb reboot >/dev/null 2>&1 || true
sleep 20
adb wait-for-device >/dev/null 2>&1 || true
I=1
while [ "$I" -le 60 ]; do
  B=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
  [ "$B" = "1" ] && break
  sleep 3; I=$((I+1))
done
note "  sys.boot_completed=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') after ~$((I*3+20))s"
sleep 15
adb root >/dev/null 2>&1 || true; sleep 2; adb wait-for-device >/dev/null 2>&1 || true; sleep 2
note "  [R1] enabled_accessibility_services -> $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
note "  [R2] dumpsys accessibility (flowride) -> $(adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' | grep -i flowride | head -2 | paste -sd' | ' -)"
note "  [R3] POST_NOTIFICATIONS block:"
adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -A6 'POST_NOTIFICATIONS' | head -12 | sed 's/^/      /' >> "$NOTES" || true
note "  [R4] appops POST_NOTIFICATION -> $(adb shell appops get "$PKG" POST_NOTIFICATION 2>/dev/null | tr -d '\r' | head -1)"
note "  [R5] overlay -> $(adb shell appops get "$PKG" SYSTEM_ALERT_WINDOW 2>/dev/null | tr -d '\r' | head -1)"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
cap "10-after-reboot"
note "  focus after reboot+open: $(focus)"
note "  state after reboot: $(grep -iE 'Idle|Monitoring|Permissions needed' "$LOG/lines-10-after-reboot.txt" 2>/dev/null | head -3 | paste -sd' | ' -)"
if grep -qiE 'Permissions needed' "$LOG/lines-10-after-reboot.txt" 2>/dev/null; then
  note "  BANNER_STILL_AFTER_REBOOT"
else
  note "  BANNER_GONE_AFTER_REBOOT"
fi

note "=== step 6: am kill (process kill, not force-stop) ==="
adb shell am kill "$PKG" >/dev/null 2>&1 || true; sleep 3
note "  [K1] enabled_accessibility_services after am kill -> $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 10
cap "11-after-amkill"
note "  focus after am kill+open: $(focus)"
note "  state after am kill: $(grep -iE 'Idle|Monitoring|Permissions needed' "$LOG/lines-11-after-amkill.txt" 2>/dev/null | head -3 | paste -sd' | ' -)"
if grep -qiE 'Permissions needed' "$LOG/lines-11-after-amkill.txt" 2>/dev/null; then
  note "  BANNER_STILL_AFTER_AMKILL"
else
  note "  BANNER_GONE_AFTER_AMKILL"
fi
note "  [K2] accessibility after am kill+open -> $(adb shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')"

note "=== the answers ==="
if [ -n "$NEWSVC" ]; then note "  SERVICE_RUNNING: yes - AutomationForegroundService: $NEWSVC"
else note "  SERVICE_RUNNING: NO - no AutomationForegroundService in dumpsys (FlowRideFcmService alone is a negative signal)"; fi
if grep -qi 'Running' "$LOG/lines-08-after-start-60s.txt" 2>/dev/null; then note "  STATE_RUNNING: yes - the +60s screen says Running"
elif grep -qi 'Idle' "$LOG/lines-08-after-start-60s.txt" 2>/dev/null; then note "  STATE_RUNNING: NO - the +60s screen still says Idle"
else note "  STATE_RUNNING: unmeasured - neither Idle nor Running on the +60s screen"; fi
if printf '%s' "$(focus)" | grep -q 'MainActivity'; then note "  STAYED_60S: yes"; else note "  STAYED_60S: NO - focus was $(focus)"; fi
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: FLOWRIDE_PERMISSIONS_MEASURED"
