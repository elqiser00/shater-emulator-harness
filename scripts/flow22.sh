#!/usr/bin/env bash
# FlowRide 1.0.17 slim (Alber's own APK with the login screen, the register page and the ads removed)
# Answers five questions with a frame each:
#   1 install + launch: does it open on its own, crash, sit blank, or say "download from Play"?
#   2 any ad banner on any screen?
#   3 any Register / Create Account entry from the login screen?
#   4 can we sign in and reach home? (only if credentials are supplied)
#   5 does "About" say 1.0.17?
# No activation code is used. Nothing is written to the live database.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.flowride}"
PH="${QA_PHONE_FLOWRIDE:-}"; PW="${QA_PW_FLOWRIDE:-}"
note(){ printf '%s\n' "$*" | tee -a "$NOTES"; }
cap(){ local tag="$1"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  [ -f "out/$tag.$RUNTS.png" ] && printf '%s  out/%s.%s\n' "$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)" "$tag" "$RUNTS" >> "$MAN"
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
shot(){ cap "$1"; dump "$1"; note "  [$1] focus: $(focus)"; }

note "=== FlowRide 1.0.17 slim ==="
note "package: $PKG"
note "run timestamp: $RUNTS"
note "credentials present: phone=$([ -n "$PH" ] && echo yes || echo NO) password=$([ -n "$PW" ] && echo yes || echo NO)"

adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
if printf '%s' "$INST" | grep -qi Success; then note "  installed (clean: uninstalled first)"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -iE 'Failure|Error' | head -1)"
  note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3
fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"

note "=== 1: launch ==="
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
shot "01-launch"
L1="$LOG/lines-01-launch.txt"
if grep -qiE 'download (the )?app from|play\.google\.com|حمّل التطبيق|من بلاي' "$L1" 2>/dev/null; then
  note "  PLAY_GATE: the screen asks to download the app from Play"
else
  note "  no Play gate text on the launch screen"
fi
F1=$(focus)
case "$F1" in
  *flowride*) note "  app window is in front: $F1" ;;
  *) note "  APP_NOT_IN_FRONT: $F1" ;;
esac
if [ -f "out/01-launch.$RUNTS.png" ]; then
  SZ=$(stat -c%s "out/01-launch.$RUNTS.png")
  note "  launch frame bytes: $SZ"
fi
CRASH=$(adb shell dumpsys activity processes 2>/dev/null | grep -ci "com.flowride.*has died" || true)
note "  crash markers in activity dump: ${CRASH:-0}"

note "=== 2: ads ==="
ADS=0
for tag in 01-launch; do
  if grep -qiE 'AdView|ads\.|إعلان|sponsored|إعلانات' "$LOG/lines-$tag.txt" 2>/dev/null; then ADS=$((ADS+1)); fi
done
note "  ad markers on the launch screen: $ADS (0 = none found in the dump)"
note "  ad SDK classes in the package:"
adb shell "pm dump $PKG 2>/dev/null | grep -ci 'com.google.android.gms.ads'" 2>/dev/null | tr -d '\r' | sed 's/^/    gms.ads hits: /' | tee -a "$NOTES" || true

note "=== 3: register entry ==="
if grep -qiE 'إنشاء حساب|تسجيل حساب|حساب جديد|Register|Create Account|Sign up|Sign Up' "$L1" 2>/dev/null; then
  note "  REGISTER_ENTRY_PRESENT: found a register link on the launch screen"
  grep -inE 'إنشاء حساب|تسجيل حساب|حساب جديد|Register|Create Account|Sign up' "$L1" | head -3 | sed 's/^/    /' >> "$NOTES"
else
  note "  REGISTER_ENTRY_ABSENT: no register link on the launch screen"
fi

note "=== 4: sign in ==="
if [ -z "$PW" ] || [ -z "$PH" ]; then
  note "  LOGIN_NOT_MEASURED: no FlowRide QA credentials supplied to this run"
else
  F=$(python3 - "$LOG/ui-01-launch.xml" <<'PYE'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
els=[n for n in r.iter('node') if 'EditText' in (n.get('class') or '')]
if els:
    p=c(els[0].get('bounds'))
    if p: print(p[0], p[1])
PYE
)
  note "  first field at ${F:-none}"
  if [ -n "$F" ]; then
    adb shell input tap $F >/dev/null 2>&1 || true; sleep 3
    adb shell input text "$PH" >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 61 >/dev/null 2>&1 || true; sleep 2
    adb shell input text "$PW" >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3
    shot "04-after-typing"
    BTN=$(grep -iE 'دخول|Login|Sign in' "$LOG/lines-04-after-typing.txt" 2>/dev/null | head -1 | sed -E 's/^y=[0-9]+ +x=([0-9]+).*/\1/')
    BY=$(grep -iE 'دخول|Login|Sign in' "$LOG/lines-04-after-typing.txt" 2>/dev/null | head -1 | sed -E 's/^y=([0-9]+).*/\1/')
    if [ -n "$BTN" ] && [ -n "$BY" ]; then
      note "  tapping the login button at $BTN $BY"
      adb shell input tap "$BTN" "$BY" >/dev/null 2>&1 || true; sleep 15
      shot "05-home"
      case "$(focus)" in
        *Login*|*login*) note "  LOGIN_FAILED: still on the login screen" ;;
        *) note "  LOGIN_OK: left the login screen" ;;
      esac
    else
      note "  LOGIN_BUTTON_NOT_FOUND"
    fi
  fi
fi

note "=== 5: about / version ==="
VER=$(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 versionName | tr -d '\r' | sed 's/.*versionName=//')
note "  versionName from the package manager: ${VER:-unknown}"
if grep -q '1\.0\.17' "$LOG/lines-01-launch.txt" 2>/dev/null; then
  note "  ABOUT_VERSION_1_0_17: the version string 1.0.17 is on screen"
else
  note "  ABOUT_VERSION_NOT_ON_LAUNCH_SCREEN: About not opened in this walk (package manager says ${VER:-unknown})"
fi

note "=== frames ==="
wc -l < "$MAN" | sed 's/^/  recorded: /' >> "$NOTES"
note "VERDICT: SLIM_WALK_DONE"
