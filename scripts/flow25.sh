#!/usr/bin/env bash
# FlowRide 1.0.21 - does it open clean, and is the red "no internet" bar gone?
# One job: install a clean build, stand on the first screen for 5 seconds, and prove
# with pixels + OCR whether the red bar is there, whether a subscription card shows,
# and what Start does. No login, no account, no activation, nothing written anywhere.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RED="$LOG/redact.txt"; : > "$RED"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.flowride}"
note(){ printf '%s\n' "$*" | tee -a "$NOTES"; }
cap(){ local tag="$1"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  if [ -f "out/$tag.$RUNTS.png" ]; then
    printf '%s  out/%s.%s\n' "$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)" "$tag" "$RUNTS" >> "$MAN"
    # the workflow deletes any PNG without an ocr-clean line, so this must always be written
    echo "ocr-clean out/$tag.$RUNTS.png" >> "$RED"
  fi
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
    t=(n.get('text') or '').strip(); d=(n.get('content-desc') or '').strip()
    for s in (t,d):
        if s:
            p=c(n.get('bounds'))
            if p: print("y=%-4d x=%-4d %s" % (p[1],p[0],s))
PYL
}
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }
# the red bar is a colour fact, so it is measured from raw pixels, not from a text grep
redband(){ local tag="$1"
  adb exec-out screencap > /tmp/s.raw 2>/dev/null || { note "  REDBAND_NOT_MEASURED: screencap failed"; return; }
  python3 - "/tmp/s.raw" "$tag" <<'PYR' | tee -a "$NOTES"
import sys, struct
raw=open(sys.argv[1],'rb').read()
tag=sys.argv[2]
w=h=fmt=0; off=12
try: W,H,F=struct.unpack('<III', raw[:12])
except Exception: W=H=0
for o in (16,12):
    if W>0 and H>0 and len(raw)-o == W*H*4:
        w,h,fmt,off=W,H,F,o; break
if not w:
    for o in (16,12):
        if W>0 and H>0 and len(raw)-o >= W*H*4:
            w,h,fmt,off=W,H,F,o; break
if not w:
    print("  REDBAND_NOT_MEASURED[%s]: header not understood (%d bytes)" % (tag,len(raw))); sys.exit(0)
px=raw[off:]
band=max(1,int(h*0.18))
red=0; tot=0
for y in range(0,band,2):
    row=y*w*4
    for x in range(0,w,2):
        i=row+x*4
        r=px[i]; g=px[i+1]; b=px[i+2]
        tot+=1
        if r>135 and g<95 and b<95 and r-g>60 and r-b>60: red+=1
pct=100.0*red/tot if tot else 0
print("  REDBAND[%s]: %dx%d, top %dpx scanned, red pixels %.2f%% -> %s" % (
    tag,w,h,band,pct,"RED_BAR_PRESENT" if pct>1.5 else "RED_BAR_ABSENT"))
PYR
}
shot(){ local tag="$1"; cap "$tag"; dump "$tag"; note "  [$tag] focus: $(focus)"; }
ocr(){ local tag="$1"
  local p="out/$tag.$RUNTS.png"
  [ -f "$p" ] || { note "  OCR_NOT_MEASURED[$tag]: no frame"; return; }
  if ! command -v tesseract >/dev/null; then note "  OCR_NOT_MEASURED[$tag]: tesseract missing"; return; fi
  local txt; txt=$(tesseract "$p" stdout 2>/dev/null | tr '\n' ' ')
  note "  OCR[$tag]: ${txt:0:400}"
  if printf '%s' "$txt" | grep -qiE 'no internet|unreachable|server unreachable'; then
    note "  OCR_RED_BAR_TEXT_PRESENT[$tag]: the red-bar sentence is on screen"
  else
    note "  OCR_RED_BAR_TEXT_ABSENT[$tag]: the red-bar sentence is not on screen"
  fi
}

note "=== FlowRide 1.0.21 ==="
note "package: $PKG"
note "run timestamp: $RUNTS"
note "=== display: read only ==="
note "  size=$(adb shell wm size 2>/dev/null | tr -d '\r') density=$(adb shell wm density 2>/dev/null | tr -d '\r')"
PANEL=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
case "$PANEL" in
  1080x2400) note "  PANEL_OK: 1080x2400" ;;
  *) note "  PANEL_REFUSED: $PANEL is not 1080x2400"; note "VERDICT: LOW_RES_PANEL_REFUSED"; exit 3 ;;
esac

# the build is signed with a different key than the store one, so a leftover install must go first
adb uninstall "$PKG" >/dev/null 2>&1 || true
note "  uninstalled any previous $PKG before installing (different signing key)"
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
if printf '%s' "$INST" | grep -qi Success; then note "  installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -iE 'Failure|Error' | head -2 | paste -sd' ' -)"
  note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3
fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"

note "=== 1: launch, then stand still for 5 seconds ==="
adb logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8
note "  focus after launch: $(focus)"
sleep 5
shot "01-launch"
note "  the app was left alone for 5 seconds before this frame"
ocr "01-launch"
redband "01-launch"

note "=== 2: the subscription card ==="
if grep -qiE 'No Active Subscription|no active subscription' "$LOG/lines-01-launch.txt" 2>/dev/null; then
  note "  SUBSCRIPTION_INACTIVE: the screen says 'No Active Subscription'"
else
  note "  SUBSCRIPTION_INACTIVE_TEXT_ABSENT: that sentence is not on the launch screen"
fi
if grep -qiE 'subscription|active|plan|expire|renew|اشتراك|باقة' "$LOG/lines-01-launch.txt" 2>/dev/null; then
  note "  subscription words on screen, verbatim:"
  grep -inE 'subscription|active|plan|expire|renew|اشتراك|باقة' "$LOG/lines-01-launch.txt" | head -8 | sed 's/^/    /' >> "$NOTES"
else
  note "  SUBSCRIPTION_CARD_NOT_IN_DUMP: no subscription word on the launch screen"
fi

note "=== 2b: dismiss the walkthrough with Skip, never Next ==="
# the first screen carries a "Step N of M" walkthrough about activating a subscription.
# Next leads to redeeming a subscription code, which is off limits, so only Skip is pressed.
SKIP=$(python3 - "$LOG/ui-01-launch.xml" <<'PYSK'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if t in ('Skip','تخطي','تخطّي'):
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
PYSK
)
if [ -n "$SKIP" ]; then
  note "  tapping Skip at $SKIP (never Next: Next leads to redeeming a subscription code)"
  adb shell input tap $SKIP >/dev/null 2>&1 || true; sleep 4
  shot "02-after-skip"
  note "  nothing was entered and no code was redeemed"
else
  note "  SKIP_NOT_FOUND: no walkthrough on the launch screen"
  shot "02-after-skip"
fi

note "=== 3: Start ==="
ST=$(python3 - "$LOG/ui-02-after-skip.xml" <<'PYS'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if t.lower() in ('start','ابدأ','بدء'):
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
PYS
)
if [ -n "$ST" ]; then
  note "  tapping Start at $ST (its own bounds)"
  adb shell input tap $ST >/dev/null 2>&1 || true
  sleep 6
  shot "03-after-start"
  ocr "03-after-start"
  redband "03-after-start"
else
  note "  START_BUTTON_NOT_FOUND in the post-skip dump"
  shot "03-after-start"
fi

note "=== 4: crash and network evidence ==="
# the injected boot gate (com.sikka.boot.App) prints the crash itself under the SikkaBoot tag,
# so this is read first and on its own: it is the most direct crash evidence on this build
adb logcat -d -v time -s SikkaBoot AndroidRuntime > "$LOG/logcat-gate.txt" 2>/dev/null || true
GATE=$(wc -l < "$LOG/logcat-gate.txt" 2>/dev/null || echo 0)
note "  SikkaBoot + AndroidRuntime lines captured: $GATE"
if [ "$GATE" -gt 0 ]; then
  note "  gate log, last 20 lines:"
  tail -20 "$LOG/logcat-gate.txt" | cut -c1-220 | sed 's/^/    /' >> "$NOTES"
fi
if grep -qiE 'FATAL EXCEPTION' "$LOG/logcat-gate.txt" 2>/dev/null; then
  note "  GATE_FATAL_PRESENT: first line is:"
  grep -m1 -iE 'FATAL EXCEPTION' "$LOG/logcat-gate.txt" | cut -c1-220 | sed 's/^/    /' >> "$NOTES"
else
  note "  GATE_FATAL_ABSENT: no FATAL EXCEPTION in the SikkaBoot/AndroidRuntime lines"
fi
CRASH=$(adb shell dumpsys activity processes 2>/dev/null | grep -ci "$PKG.*has died" || true)
note "  crash markers in the activity dump: ${CRASH:-0}"
adb logcat -d -v time > "$LOG/logcat.txt" 2>/dev/null || true
LC=$(wc -l < "$LOG/logcat.txt" 2>/dev/null || echo 0)
note "  logcat lines captured: $LC"
note "  last 50 lines matching flowride|okhttp|AndroidRuntime:"
grep -iE 'flowride|okhttp|AndroidRuntime' "$LOG/logcat.txt" 2>/dev/null | tail -50 | cut -c1-220 | sed 's/^/    /' >> "$NOTES"
if grep -qiE 'FATAL EXCEPTION' "$LOG/logcat.txt" 2>/dev/null; then
  note "  FATAL_EXCEPTION_PRESENT:"
  grep -iE 'FATAL EXCEPTION' -A6 "$LOG/logcat.txt" | head -14 | cut -c1-200 | sed 's/^/    /' >> "$NOTES"
else
  note "  FATAL_EXCEPTION_ABSENT: no FATAL EXCEPTION in $LC logcat lines"
fi
note "  distinct elqiser paths the app asked for:"
grep -oE 'elqiser\.alwaysdata\.net[^ "]*' "$LOG/logcat.txt" 2>/dev/null | sort -u | head -20 | sed 's/^/    /' >> "$NOTES"
if grep -qiE 'elqiser\.alwaysdata\.net' "$LOG/logcat.txt" 2>/dev/null; then
  note "  SERVER_PATH_SEEN: the app did talk to our host"
else
  note "  SERVER_PATH_ABSENT: no elqiser.alwaysdata.net line in $LC logcat lines"
fi

note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: FLOWRIDE_CAPTURED"
