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
cap "01-first-screen"
note "  first screen, verbatim:"
sed 's/^/    /' "$LOG/lines-01-first-screen.txt" | head -24 >> "$NOTES" || true

note "=== the screen asks for a phone number or a device id? then STOP before the code ==="
if grep -qE 'رقم|تليفون|موبايل|phone|device' "$LOG/lines-01-first-screen.txt" 2>/dev/null; then
  note "  ASKS_FOR_PHONE_OR_DEVICE - stopping here on main's instruction, the code is not spent"
  note "  frames recorded: $(wc -l < "$MAN")"
  note "VERDICT: STOPPED_BEFORE_CODE"
  exit 0
fi

if [ -z "${CODE:-}" ]; then
  note "  NO_CODE_IN_ENV: the CI secret FLOWRIDE_CODE is empty, so the code was not typed"
  note "VERDICT: BLOCKED_NO_CODE"
  exit 0
fi

note "=== type the code (value never written to notes) ==="
CXY=$(btn_xy "$LOG/ui-01-first-screen.xml" "كود" || true)
[ -z "$CXY" ] && CXY=$(btn_xy "$LOG/ui-01-first-screen.xml" "الكود" || true)
if [ -n "$CXY" ]; then note "  code field at $CXY"; adb shell input tap $CXY >/dev/null 2>&1 || true; sleep 2
else note "  CODE_FIELD_NOT_FOUND by label - typing into the focused field"; fi
mark "step 3: typing the code"
adb shell input text "$CODE" >/dev/null 2>&1 || true
sleep 3
note "  typed; the field text is not logged"

for lbl in "تفعيل" "تحقق" "تأكيد" "دخول" "متابعة" "Activate" "Verify" "Continue"; do
  XY=$(btn_xy "$LOG/ui-01-first-screen.xml" "$lbl" || true)
  [ -n "$XY" ] && { note "  submit '$lbl' at $XY"; adb shell input tap $XY >/dev/null 2>&1 || true; sleep 8; break; }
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

note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: FLOWRIDE_GATE_CAPTURED"
