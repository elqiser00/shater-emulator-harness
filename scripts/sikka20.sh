#!/usr/bin/env bash
# Shater parent - teacher pins on the map, screen 06, at three sizes. (map18: map measured FIRST, right after sign-in, before any language walk; home re-asserted before every size capture, but tapping the login button left the screen unchanged - so the field is blurred first, the tap is followed by a captured frame and a longer wait, and ENTER is the fallback)
# sikka18: sikka17 plus the run-77 fix. run 77 pressed the app's own «ابدأ» and the app answered
#   «مقدرتش أبدأ: الخدمة مفعّلة بس لسه بتبدأ» - because the accessibility service was ENABLED but never BOUND:
#   settings put bound it, then the activation force-stop killed the process hosting it, and dumpsys showed
#   Bound services:{} with the service in Crashed services. So here the only enable happens AFTER activation,
#   through the Settings UI, with a dumpsys check (and one forced re-enable) before the start button is pressed.
# Chain for 0.6.95: start -> 5.5 min idle + PIN -> close from recents -> adb reboot -> fixture -> four states.
# What it proves or disproves, in numbers:
#   centroid_y of the navy pin against the band centre the app itself logs,
#   the liftApplied yes/no sequence from the same session (the double-apply guard),
#   and ACCEPTANCE=PIN_FULL only when the pin sits at the band centre and is fully on screen.
# The pin colour is the one the app logs (mid=#ff14213d); the band top comes from the
# app's own ShMarkers line, so the measurement is anchored to what the app says.
# SAFETY: read-only walk. Sign-in with the QA account, no booking, no payment, no creation.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
CMDS="$LOG/cmds.txt"; : > "$CMDS"
MAN="$LOG/manifest.txt"; : > "$MAN"
RUNTS="$(date +%Y%m%d-%H%M%S)"
# The source-screen fixture (a test app with four offer states). Fill these in before the run.
FIXTURE_URL="${FIXTURE_URL:-https://elqiser.alwaysdata.net/qa-be92da64da2b759d/dl/sikka-fixture-1.0.apk}"
FIXTURE_SHA="${FIXTURE_SHA:-fff0e6b7ca5abd41643d334e3860526cfa73c692f772e4d15e77e9bbed4370c2}"
FIXTURE_PKG="com.sikka.fixture"
# the shared masker, when the harness provides it: masks $LOG on exit, whatever the script forgot
if [ -f "$(dirname "$0")/lib/mask.sh" ]; then . "$(dirname "$0")/lib/mask.sh"; sh_mask_install; fi
note(){ echo "$*" | tee -a "$NOTES"; }
# a marker written INTO logcat, so a force-stop can be attributed to the exact command that was running
mark(){ adb shell log -t HARNESS-STEPS "$1" >/dev/null 2>&1 || true; }

SRC_URL="${APK_URL:-}"
PKG="${APP_PACKAGE:-}"
[ -z "$PKG" ] && case "$SRC_URL" in *teacher*) PKG="com.shater.teacher" ;; *parent*) PKG="com.shater.parent" ;; esac
if printf '%s' "$PKG" | grep -q teacher; then
  PH="${QA_PHONE:-${QA_PHONE_TEACHER:-}}"; PWF="${QA_PW_TEACHER:-${QA_TEACHER_PASSWORD:-}}"
else
  PH="${QA_PHONE:-${QA_PHONE_PARENT:-}}"; PWF="${QA_PW_PARENT:-${QA_TEACHER_PASSWORD:-}}"
fi
note "package: $PKG"
note "source apk url: ${SRC_URL:-<not set>}"
note "run timestamp: $RUNTS"

shot(){ adb exec-out screencap -p > "out/$1.$RUNTS.png" 2>/dev/null || true; }
anim_off(){ adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }

ensure_home(){ local i f
  for i in 1 2 3 4 5; do
    f=$(focus)
    if printf '%s' "$f" | grep -q 'HomeActivity'; then echo "  home asserted: $f"; return 0; fi
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
    adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 6
  done
  echo "  HOME_NOT_REACHED: $(focus)"; return 1
}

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
cap(){ local n="$1"; shot "$n"; dump "$n"
 local f="out/$n.$RUNTS.png"
 if [ -s "$f" ]; then redact "$f"; if [ -s "$f" ]; then
   local h; h=$(sha256sum "$f" | cut -d' ' -f1); echo "$h  $f" >> "$MAN"
   note "  frame $n.$RUNTS.png sha256=$h bytes=$(wc -c < "$f")"
 else note "  frame $n.$RUNTS.png deleted by the redaction check"; fi
 else note "  frame $n.$RUNTS.png MISSING"; fi
}
grab_ui(){ local out="$1" ok=0
 anim_off; sleep 1
 for mode in "--compressed" ""; do
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   adb shell uiautomator dump $mode /sdcard/ui.xml >/dev/null 2>&1 || true
   rm -f "$out"; adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   if grep -q '<hierarchy' "$out" 2>/dev/null; then ok=1; break; fi
 done
 [ "$ok" = "1" ]; }
maskfile(){ python3 - "$1" "${PH:-}" "${PWF:-}" <<'PYM'
import sys
f, ph, pw = sys.argv[1], sys.argv[2], sys.argv[3]
try: s = open(f, encoding='utf-8', errors='replace').read()
except Exception: raise SystemExit
for v, tag in ((pw, '[PW]'), (ph, '[PHONE]')):
    if v: s = s.replace(v, tag)
open(f, 'w', encoding='utf-8').write(s)
PYM
}
dump(){ local n="$1"
 if grab_ui "$LOG/ui-$n.xml"; then
   local nodes; nodes=$(grep -o '<node' "$LOG/ui-$n.xml" 2>/dev/null | wc -l)
   echo "$n uiautomator nodes=$nodes" >> "$LOG/method.txt"
   [ "$nodes" -lt 8 ] && note "  THIN_DUMP $n nodes=$nodes"
 else note "  DUMP_FAILED $n"; fi
 lines_of "$LOG/ui-$n.xml" > "$LOG/lines-$n.txt" 2>/dev/null || true
 maskfile "$LOG/lines-$n.txt"
 maskfile "$LOG/ui-$n.xml"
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
for y, x, t in sorted(rows)[:40]: print("    y=%-4d x=%-4d %s" % (y, x, t[:60]))
PYL
}
btn_xy(){ python3 - "$1" "$2" <<'PYB'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
label = sys.argv[2]
parent = {c: p for p in root.iter() for c in p}
for n in root.iter('node'):
    if (n.get('text') or '').strip() == label or (n.get('content-desc') or '').strip() == label:
        cur, best = n, n
        while cur is not None:
            if cur.get('clickable') == 'true': best = cur; break
            cur = parent.get(cur)
        m = re.findall(r'\d+', best.get('bounds') or n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); break
PYB
}
id_xy(){ python3 - "$1" "$2" <<'PYI'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
want = sys.argv[2]
def c(b):
    m = re.findall(r'\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
for n in root.iter('node'):
    rid = n.get('resource-id') or ''
    if rid == want or rid.split('/')[-1] == want:
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); break
PYI
}
pw_xy(){ python3 - "$1" <<'PYP'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
f = []
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p = c(n.get('bounds'))
        if p: f.append((p, n.get('password') == 'true'))
for p, is_pw in f:
    if is_pw: print(p[0], p[1]); sys.exit(0)
if len(f) >= 2: print(f[1][0][0], f[1][0][1])
PYP
}

# the pin: a solid navy blob (mid=#ff14213d) inside the visible map band only.
# A blob wider or taller than 60px is NOT the pin: report NOT_MEASURED instead of a number.
pin_centroid(){ local png="$1" bandtop="${2:-0}" sheetbot="${3:-99999}"
 if ! command -v convert >/dev/null; then echo "no_image_tool"; return 0; fi
 convert "$png" txt:- 2>/dev/null | awk -F'[,:() ]+' -v bt="$bandtop" -v sb="$sheetbot" '
   NR>1 { x=$1; y=$2; r=$3; g=$4; b=$5;
     if (y>=bt+0 && y<=sb+0 && r>=12 && r<=30 && g>=24 && g<=42 && b>=52 && b<=72) {
       n[y]++; sx[y]+=x; if (mnx[y]==""||x<mnx[y])mnx[y]=x; if (x>mxx[y])mxx[y]=x } }
   END {
     # group consecutive rows that carry navy pixels into runs
     best=0; bx=0; by=0; bw=0; bh=0; cy=0; cur=0
     for (y=0; y<=sb+1; y++) {
       if (n[y] >= 3) {
         if (!cur) { cur=1; y0=y; x1=mnx[y]; x2=mxx[y]; c=0; s=0 }
         if (mnx[y]<x1) x1=mnx[y]; if (mxx[y]>x2) x2=mxx[y]
         c += n[y]; s += sx[y]
       } else if (cur) {
         cur=0; h=y-y0; w=x2-x1+1
         if (w<=60 && h<=60 && w>=12 && h>=8) {
           if (c>best) { best=c; bx=s/c; by=y0; bw=w; bh=h; cy=y0+(h-1)/2 }
         } else {
           if (c>best) { best=c; bx=-1; bw=w; bh=h; cy=0 }
         }
       }
     }
     if (best>0 && bx>=0) printf "%d %.1f %d %d %d\n", best, cy, bw, bh, y0
     else if (best>0) printf "NOT_MEASURED blob_too_big w=%d h=%d px=%d\n", bw, bh, best
     else print "NOT_MEASURED no_navy_blob"
   }'
}

note "=== install and open ==="
note "  sikka packages on the device BEFORE: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -i sikka | paste -sd' ' -)"
note "  removing the release package so only ONE build is installed (main's hypothesis for the health card):"
note "    adb uninstall com.sikka.driver -> $(adb uninstall com.sikka.driver 2>&1 | tr -d '\r' | head -1)"
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  sikka packages on the device AFTER: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -i sikka | paste -sd' ' -)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS FOREGROUND_SERVICE; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 || note "  not granted here: $perm"
done
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
adb shell dumpsys deviceidle whitelist "+$PKG" >/dev/null 2>&1 || true
adb shell wm size 412x915 >/dev/null 2>&1 || true
sleep 3
note "=== accessibility is NOT enabled before the first launch (the run-77 fix) ==="
note "  run 77 enabled it with settings put; the activation force-stop then killed the process hosting it,"
note "  the service landed in Crashed services, Bound services stayed empty, and the start button was refused."
note "  the only enable in this run happens AFTER activation, through the Settings UI, with no kill after it."
SVC="$PKG/com.sikka.driver.service.SikkaAccessibilityService"
a11y_snap(){ local tag="$1"; local f="$LOG/dumpsys-a11y-$tag.txt"
  adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' > "$f" || true
  note "  --- dumpsys accessibility at $tag ---"
  grep -E 'Bound services|Enabled services|Crashed services|Binding services' "$f" 2>/dev/null | head -6 | sed 's/^/    /' >> "$NOTES" || true
  if grep -q 'Bound services:{Service' "$f" 2>/dev/null; then note "    A11Y_BOUND: yes"
  elif grep -q 'Bound services:{}' "$f" 2>/dev/null; then note "    A11Y_BOUND: no"
  else note "    A11Y_BOUND: unknown (no Bound services line in the dump)"; fi
  if grep -q 'Crashed services:{{.*SikkaAccessibilityService' "$f" 2>/dev/null; then note "    A11Y_IN_CRASHED_SERVICES: yes"; else note "    A11Y_IN_CRASHED_SERVICES: no"; fi
}
a11y_snap "0-before-launch"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 14
cap 01-launch
note "  focus: $(focus)"


note "=== the SYSTEM_ALERT_WINDOW permission must not exist on this build ==="
note "  dumpsys package grep SYSTEM_ALERT_WINDOW:"
adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -i 'SYSTEM_ALERT_WINDOW' > "$LOG/overlay-perm.txt" || true
if [ -s "$LOG/overlay-perm.txt" ]; then
  note "    PERMISSION_PRESENT_IN_DUMPSYS ($(wc -l < "$LOG/overlay-perm.txt") line(s))"
  sed 's/^/    /' "$LOG/overlay-perm.txt" >> "$NOTES" || true
else
  note "    PERMISSION_ABSENT_IN_DUMPSYS (0 lines) <- the number main asked for"
fi
note "  appops get SYSTEM_ALERT_WINDOW: $(adb shell appops get "$PKG" SYSTEM_ALERT_WINDOW 2>&1 | tr -d '\r' | head -2 | paste -sd' ' -)"
note "  requested permissions (requested=true only):"
adb shell dumpsys package "$PKG" 2>/dev/null | tr -d '\r' | grep -iE '^\s+android\.permission\.' | head -20 | sed 's/^/    /' >> "$NOTES" || true
note "  overlay granted state: $(adb shell cmd appops get "$PKG" SYSTEM_ALERT_WINDOW 2>/dev/null | tr -d '\r' | head -1)"

note "=== QA activation: the code is on the screen and in qa.txt (logcat is stripped by R8) ==="
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 2
adb shell logcat -c >/dev/null 2>&1 || true
adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true
sleep 12
cap 01b-activation
note "  android_id: $(adb shell settings get secure android_id 2>/dev/null | tr -d '\r')"
note "  ro.serialno: $(adb shell getprop ro.serialno 2>/dev/null | tr -d '\r')"

CODE=""
for p in files/qa.txt /sdcard/Android/data/$PKG/files/qa.txt /data/data/$PKG/files/qa.txt; do
  QF=$(adb shell run-as "$PKG" cat "$p" 2>/dev/null | tr -d '\r' || true)
  [ -z "$QF" ] && QF=$(adb shell cat "$p" 2>/dev/null | tr -d '\r' || true)
  if [ -n "$QF" ]; then
    echo "$QF" > "$LOG/qa-txt.txt"
    CODE=$(printf '%s' "$QF" | grep -oiE '[A-Z0-9]{8,40}' | head -1)
    note "  qa.txt found at $p (first token length ${#CODE})"
    break
  fi
done

if [ -z "$CODE" ]; then
  D=$(ls -t "$LOG"/ui-01b-activation.xml 2>/dev/null | head -1 || true)
  if [ -n "$D" ]; then
    CODE=$(python3 - "$D" <<'PYC'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
texts = [ (n.get('text') or '').strip() for n in root.iter('node') ]
for t in texts:
    m = re.findall(r'[A-F0-9]{30}(?![0-9A-Fa-f])', t)
    for c in m:
        flat = c.replace('-', '')
        if 20 <= len(flat) <= 40 and any(ch.isdigit() for ch in flat) and any(ch.isalpha() for ch in flat):
            print(flat); sys.exit(0)
PYC
)
    note "  code from the screen tree: length ${#CODE}"
  fi
fi

note "  code length: ${#CODE} chars, sha256(first 8)=$(printf '%s' "$CODE" | sha256sum | cut -c1-8)"
if [ -n "$CODE" ]; then
  D=$(ls -t "$LOG"/ui-01b-activation.xml 2>/dev/null | head -1 || true)
  CXY=$(python3 - "${D:-/dev/null}" "$CODE" <<'PYF'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
code = sys.argv[2].replace('-', '').upper()
def centre(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
# 1) the Compose TextField shows the XXXXX placeholder
for n in root.iter('node'):
    t = (n.get('text') or '').strip()
    if t and set(t.upper()) <= set('X ') and len(t) >= 8:
        p = centre(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
# 1b) the Compose TextField often reports the code itself as its text
for n in root.iter('node'):
    t = (n.get('text') or '').replace('-', '').upper()
    if code and code in t:
        p = centre(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
# 2) any EditText or a focusable node just under the label
lbl = None
for n in root.iter('node'):
    if 'كود التفعيل' in (n.get('text') or ''):
        lbl = centre(n.get('bounds')); break
if lbl:
    best = None
    for n in root.iter('node'):
        p = centre(n.get('bounds'))
        if not p: continue
        if lbl[1] < p[1] <= lbl[1] + 90 and (n.get('focusable') == 'true' or 'EditText' in (n.get('class') or '') or n.get('clickable') == 'true'):
            if best is None or p[1] < best[1]: best = p
    if best: print(best[0], best[1]); sys.exit(0)
# 3) classic EditText
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p = centre(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
PYF
)
  note "  code field at ${CXY:-NOT_FOUND}"
  if [ -n "$CXY" ]; then
    adb shell input tap $CXY >/dev/null 2>&1 || true; sleep 3
    adb shell input text "$CODE" >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 111 >/dev/null 2>&1 || true; sleep 2
    cap 01c-code-typed
    D2=$(ls -t "$LOG"/ui-01c-code-typed.xml 2>/dev/null | head -1 || true)
    AXY=$(btn_xy "${D2:-/dev/null}" "فعّل" || true)
    note "  activate button at ${AXY:-NOT_FOUND}"
    if [ -n "$AXY" ]; then
      adb shell input tap $AXY >/dev/null 2>&1 || true; sleep 12
      cap 01d-after-activate
      note "  focus after activate: $(focus)"
      sed 's/^/    /' "$LOG/lines-01d-after-activate.txt" 2>/dev/null | head -14 >> "$NOTES" || true
      grep -qiE 'غلط|غير صحيح|invalid|expired' "$LOG/lines-01d-after-activate.txt" 2>/dev/null && note "  ACTIVATION_REJECTED_ON_SCREEN" || note "  ACTIVATION_NO_ERROR_ON_SCREEN"
    else note "  ACTIVATE_BUTTON_NOT_FOUND"; fi
  else note "  CODE_FIELD_NOT_FOUND"; fi
else note "  QA_CODE_NOT_FOUND_ON_SCREEN_OR_QA_TXT"; fi


find_after_scroll(){ local pat="$1" max="${2:-5}" i XY n
  n=0
  for i in $(seq 1 "$max"); do
    n=$((n+1))
    dump "scroll-$pat-$n"
    XY=$(python3 - "$LOG/ui-scroll-$pat-$n.xml" "$pat" <<'PYSC'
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
    if pat in t or (pat == 'DEMO' and ('تجريب' in t or 'تجربة' in t or 'demo' in t.lower() or 'حقن' in t)):
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
PYSC
)
    if [ -n "$XY" ]; then note "  found '$pat' after $n dump(s), scrolled $((n-1)) time(s)"; printf '%s' "$XY"; return 0; fi
    adb shell input swipe 206 780 206 220 300 >/dev/null 2>&1 || true; sleep 2
  done
  note "  '$pat' NOT found after $n dumps and $((n-1)) scrolls to the bottom"
  return 1
}

switch_xy(){ python3 - "$1" <<'PYS'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
best=None
for n in r.iter('node'):
    cls=(n.get('class') or ''); chk=n.get('checkable') or ''; rid=(n.get('resource-id') or '')
    if chk=='true' or 'Switch' in cls or 'switch' in rid or 'Toggle' in cls:
        p=c(n.get('bounds'))
        if p: best=p; break
if best: print(best[0], best[1])
PYS
}

enable_service_via_settings(){ local tag="$1" force="${2:-0}" XY D
  note "  === enabling the service the way a real user does (Settings > Accessibility) ==="
  mark "step 1: opening the accessibility settings"
  adb shell am start -a android.settings.ACCESSIBILITY_SETTINGS >/dev/null 2>&1 || true; sleep 7
  dump "a11y-$tag-1"
  XY=$(btn_xy "$LOG/ui-a11y-$tag-1.xml" "عفريت التطبيقات" || true)
  if [ -z "$XY" ]; then
    XY=$(python3 - "$LOG/ui-a11y-$tag-1.xml" <<'PYA'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    t = (n.get('text') or '')
    if 'عفريت' in t or 'sikka' in t.lower():
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYA
)
  fi
  if [ -z "$XY" ]; then note "  A11Y_ROW_NOT_FOUND in the accessibility settings list"; return 1; fi
  mark "step 2: tapping the app row"
  note "  app row at $XY - tapping it"; adb shell input tap $XY >/dev/null 2>&1 || true; sleep 6
  cap "a11y-$tag-2"
  SWSTATE=$(python3 - "$LOG/ui-a11y-$tag-2.xml" <<'PYW'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    cls=(n.get('class') or ''); chk=n.get('checkable') or ''; rid=(n.get('resource-id') or '')
    if chk=='true' or 'Switch' in cls or 'switch' in rid or 'Toggle' in cls:
        p=c(n.get('bounds'))
        if p:
            print(p[0], p[1], (n.get('checked') or 'unknown')); sys.exit(0)
PYW
)
  mark "step 3: reading the switch state"
  note "  switch state BEFORE any tap (x y checked): ${SWSTATE:-NOT_FOUND}"
  XY=$(printf '%s' "$SWSTATE" | awk '{print $1, $2}')
  CHK=$(printf '%s' "$SWSTATE" | awk '{print $3}')
  if [ -z "$XY" ]; then note "  A11Y_SWITCH_NOT_FOUND on the service page"; return 1; fi
  if [ "$CHK" = "true" ] && [ "$force" != "1" ]; then
    note "  the switch already reads checked=true - NOT tapping it (tapping would turn the service off)"
  elif [ "$CHK" = "true" ]; then
    note "  force re-enable: switching it OFF at $XY"; adb shell input tap $XY >/dev/null 2>&1 || true; sleep 3
    note "  switching it back ON at $XY"; adb shell input tap $XY >/dev/null 2>&1 || true; sleep 4
  else
    note "  the switch reads checked=${CHK:-unknown} - turning it on at $XY"
    mark "step 4: tapping the switch"
    adb shell input tap $XY >/dev/null 2>&1 || true; sleep 4
  fi
  mark "step 5: capturing the confirm dialog"
  cap "a11y-$tag-3"
  local ok=""
  for lbl in "Allow" "موافق" "السماح" "OK" "حسنًا" "تفعيل"; do
    mark "step 6: tapping the Allow dialog"
    ok=$(btn_xy "$LOG/ui-a11y-$tag-3.xml" "$lbl" || true); [ -n "$ok" ] && { note "  confirm '$lbl' at $ok"; adb shell input tap $ok >/dev/null 2>&1 || true; sleep 4; break; }
  done
  [ -z "$ok" ] && note "  no confirmation dialog on this build"
  mark "step 7: capturing after the toggle (no shell writes until here)"
  cap "a11y-$tag-4"
  mark "step 8: leaving Settings (BACK)"
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
  mark "step 9: BACK again"
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
  adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 8
  mark "step 10: starting the app activity"
  note "  back in the app: $(focus)"
  note "  === the crash, captured right after the toggle (not at the end of the run) ==="
  adb shell logcat -d -s SikkaCrash 2>/dev/null | tr -d '\r' > "$LOG/sikka-crash.txt" || true
  CR=$(grep -c 'died on' "$LOG/sikka-crash.txt" 2>/dev/null); CR=${CR:-0}; CR=${CR%%$'\n'*}
  note "    logcat -s SikkaCrash lines: $(wc -l < "$LOG/sikka-crash.txt" 2>/dev/null || echo 0) · 'died on' lines: $CR"
  note "    SikkaCrash, verbatim (first 40 lines):"
  sed 's/^/      /' "$LOG/sikka-crash.txt" 2>/dev/null | head -40 >> "$NOTES" || true
  adb shell run-as "$PKG" cat files/trace.log 2>/dev/null | tr -d '\r' > "$LOG/trace-log.txt" || true
  note "    files/trace.log lines: $(wc -l < "$LOG/trace-log.txt" 2>/dev/null || echo 0) · last 40, verbatim:"
  tail -40 "$LOG/trace-log.txt" 2>/dev/null | sed 's/^/      /' >> "$NOTES" || true
  if [ "$CR" = "0" ]; then
    note "    NO_SikkaCrash_LINE - falling back to the raw log around the toggle"
    adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL|lowmemory|ANR|sikka' | tail -20 > "$LOG/crash-fallback.txt" || true
    note "    fallback lines: $(wc -l < "$LOG/crash-fallback.txt" 2>/dev/null || echo 0) · verbatim:"
    sed 's/^/      /' "$LOG/crash-fallback.txt" 2>/dev/null | head -20 >> "$NOTES" || true
  fi
  adb shell dumpsys accessibility 2>/dev/null | tr -d '\r' > "$LOG/dumpsys-accessibility-after-toggle.txt" || true
  note "  after the toggle, BOUND services section:"
  sed -n '/Bound services/,/^$/p' "$LOG/dumpsys-accessibility-after-toggle.txt" 2>/dev/null | head -14 | sed 's/^/    /' >> "$NOTES" || true
}

running_lines(){ local tag="$1" n
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -E 'I/Sikka.*running ' > "$LOG/running-$tag.txt" || true
  n=$(wc -l < "$LOG/running-$tag.txt" 2>/dev/null || echo 0)
  note "  RUNNING lines at $tag: $n"
  sed 's/^/    /' "$LOG/running-$tag.txt" 2>/dev/null | tail -20 >> "$NOTES" || true
}
header_line(){ local tag="$1" f="$2"
  note "  HEADER at $tag, verbatim:"
  grep -E 'القارئ|الخدمة:|آخر قراية|مفيش قراية' "$f" 2>/dev/null | head -6 | sed 's/^/    /' >> "$NOTES" || true
  if grep -q 'القارئ شغال' "$f" 2>/dev/null; then note "    HEADER_SAYS: القارئ شغال"
  elif grep -q 'القارئ واقف' "$f" 2>/dev/null; then note "    HEADER_SAYS: القارئ واقف"
  elif grep -q 'الخدمة مقفولة' "$f" 2>/dev/null; then note "    HEADER_SAYS: الخدمة مقفولة"
  else note "    HEADER_SAYS: NONE_OF_THE_THREE (no reader-state text on screen)"; fi
}
header_shot(){ local tag="$1"
  mark "header shot: $tag"
  adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 6
  cap "3$tag"
  header_line "$tag" "$LOG/lines-3$tag.txt"
}

health_line(){ local tag="$1" f="$2" hit
  hit=$(grep -E 'الخدمة نفسها متصلة|من قائمة النظام|من إعدادات أندرويد|مش متلقية|مش مفعّلة|غير مفعّلة' "$f" 2>/dev/null | head -3)
  if [ -n "$hit" ]; then
    note "  HEALTH SOURCE LINE ($tag frame), verbatim:"
    printf '%s\n' "$hit" | sed 's/^/    /' >> "$NOTES"
  else
    note "  HEALTH SOURCE LINE ($tag frame): NOT_ON_SCREEN (no source line in the tree)"
  fi
}

unlock_if_locked(){ local tag="$1" XY d
  dump "unlock-$tag"
  if ! grep -qE 'ببصمتك|افتح بصمتك' "$LOG/lines-unlock-$tag.txt" 2>/dev/null; then note "  not locked ($tag)"; return 0; fi
  note "  LOCKED before $tag - typing the six PIN digits again"
  for d in 1 2 3 4 5 6; do
    XY=$(btn_xy "$LOG/ui-unlock-$tag.xml" "$d" || true)
    if [ -n "$XY" ]; then adb shell input tap $XY >/dev/null 2>&1 || true; sleep 1; else note "  digit $d missing on the lock screen"; fi
  done
  sleep 5
  dump "unlock-$tag-after"
  if grep -qE 'ببصمتك|افتح بصمتك' "$LOG/lines-unlock-$tag-after.txt" 2>/dev/null; then note "  STILL_LOCKED after the six digits"; else note "  UNLOCKED after the six digits"; fi
}

note "=== the 6-digit PIN screen, if the build asks for one ==="
PINS=$(ls -t "$LOG"/ui-01d-after-activate.xml 2>/dev/null | head -1 || true)
HASPIN=no
[ -n "$PINS" ] && grep -qE 'رقم سري|PIN|6 أرقام' "$LOG/lines-01d-after-activate.txt" 2>/dev/null && HASPIN=yes
note "  PIN screen detected: $HASPIN"
if [ "$HASPIN" = "yes" ]; then
  for d in 1 2 3 4 5 6; do
    XY=$(btn_xy "$PINS" "$d" || true)
    if [ -n "$XY" ]; then adb shell input tap $XY >/dev/null 2>&1 || true; sleep 1; else note "  digit $d not found"; fi
  done
  sleep 3
  cap 01e-after-pin
  if grep -qE 'أكد|تأكيد الرقم|confirm' "$LOG/lines-01e-after-pin.txt" 2>/dev/null; then
    note "  the app asks to confirm the PIN - typing the same six digits again"
    for d in 1 2 3 4 5 6; do
      XY=$(btn_xy "$LOG/ui-01e-after-pin.xml" "$d" || true)
      if [ -n "$XY" ]; then adb shell input tap $XY >/dev/null 2>&1 || true; sleep 1; else note "  digit $d not found on the confirm screen"; fi
    done
    sleep 4
    cap 01e2-after-pin-confirm
    note "  focus after the confirm digits: $(focus)"
  fi
  CXY2=""
  for lbl in "تأكيد" "متابعة" "حفظ" "تم" "التالي" "Confirm" "Next" "Save"; do
    CXY2=$(btn_xy "$LOG/ui-01e-after-pin.xml" "$lbl" || true); [ -n "$CXY2" ] && { CL="$lbl"; break; }
  done
  if [ -n "$CXY2" ]; then
    note "  confirm '$CL' at $CXY2"; adb shell input tap $CXY2 >/dev/null 2>&1 || true; sleep 6
  else note "  NO_CONFIRM_BUTTON (the PIN may advance on the sixth digit)"; sleep 4; fi
  cap 01f-after-pin-confirm
  note "  focus after the PIN: $(focus)"
  note "  screen after the PIN:"; sed 's/^/    /' "$LOG/lines-01f-after-pin-confirm.txt" 2>/dev/null | head -16 >> "$NOTES" || true
  health_line "first" "$LOG/lines-01f-after-pin-confirm.txt"
  note "=== accessibility: enable through the Settings UI, then prove it is BOUND (run-77 fix) ==="
  enable_service_via_settings "t1" || note "  the Settings route did not complete"
  unlock_if_locked "after-a11y" 2>/dev/null || true
  cap "01g-after-a11y-toggle"
  health_line "after-toggle" "$LOG/lines-01g-after-a11y-toggle.txt"
  a11y_snap "after-toggle"
  AB=no
  grep -q 'Bound services:{Service' "$LOG/dumpsys-a11y-after-toggle.txt" 2>/dev/null && AB=yes
  if [ "$AB" = "no" ]; then
    note "  A11Y_NOT_BOUND on the first read - waiting 10s and reading the dump again"
    sleep 10; a11y_snap "after-toggle-10s"
    grep -q 'Bound services:{Service' "$LOG/dumpsys-a11y-after-toggle-10s.txt" 2>/dev/null && AB=yes
  fi
  if [ "$AB" = "no" ]; then
    note "  A11Y_NOT_BOUND - doing what the app's own card says: close Settings and enable it again"
    enable_service_via_settings "t2" 1 || note "  the second Settings route did not complete"
    sleep 6; a11y_snap "after-retoggle"
    grep -q 'Bound services:{Service' "$LOG/dumpsys-a11y-after-retoggle.txt" 2>/dev/null && AB=yes
  fi
  a11y_proof_shot(){ local tag="proof" XY SW
    note "  === proof shot: Settings > Accessibility again, with the switch state read from the tree ==="
    adb shell am start -a android.settings.ACCESSIBILITY_SETTINGS >/dev/null 2>&1 || true; sleep 6
    dump "a11y-$tag"
    XY=$(btn_xy "$LOG/ui-a11y-$tag.xml" "عفريت التطبيقات" || true)
    if [ -n "$XY" ]; then adb shell input tap $XY >/dev/null 2>&1 || true; sleep 5; fi
    cap "a11y-$tag-switch"
    SW=$(python3 - "$LOG/ui-a11y-$tag-switch.xml" <<'PYW'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    cls=(n.get('class') or ''); chk=n.get('checkable') or ''; rid=(n.get('resource-id') or '')
    if chk=='true' or 'Switch' in cls or 'switch' in rid or 'Toggle' in cls:
        p=c(n.get('bounds'))
        if p:
            print(p[0], p[1], (n.get('checked') or 'unknown')); sys.exit(0)
PYW
)
    note "  proof shot: Settings switch (x y checked): ${SW:-NOT_FOUND}"
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
    adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 6
  }
  a11y_proof_shot
  note "  A11Y_BOUND_BEFORE_START: $AB"
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'FATAL|AndroidRuntime|SikkaAccessibilityService|AccessibilityManagerService|sikka' | tail -25 > "$LOG/crash-broad.txt" || true
  adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -iE 'Fatal signal|tombstone|libc  |DEBUG   |SIGSEGV|SIGABRT|libtesseract' | tail -40 > "$LOG/crash-native.txt" || true
  note "  NATIVE crash grep at the enable (Fatal signal|tombstone|libc|DEBUG|SIGSEGV|SIGABRT|libtesseract): $(wc -l < "$LOG/crash-native.txt" 2>/dev/null || echo 0) line(s)"
  if [ -s "$LOG/crash-native.txt" ]; then note "    verbatim:"; sed 's/^/      /' "$LOG/crash-native.txt" | head -40 >> "$NOTES"; else note "    NONE - no native crash line in the whole log at this point"; fi
  note "  crash evidence around the enable: $(wc -l < "$LOG/crash-broad.txt" 2>/dev/null || echo 0) line(s), verbatim:"
  sed 's/^/      /' "$LOG/crash-broad.txt" 2>/dev/null | head -25 >> "$NOTES" || true
fi

note "=== A0) the reader does NOT start by itself: press the app's own «ابدأ» button ==="
header_shot "prestart"
SXY=$(btn_xy "$LOG/ui-3prestart.xml" "ابدأ" || true)
if [ -z "$SXY" ]; then
  note "  START_BUTTON_NOT_FOUND - main's instruction: stop here"
  note "  every text on the screen, verbatim:"
  sed 's/^/    /' "$LOG/lines-3prestart.txt" 2>/dev/null | head -20 >> "$NOTES" || true
  note "  frames recorded: $(wc -l < "$MAN")"
  exit 0
fi
mark "pressing the start button"
note "  pressing «ابدأ» at $SXY"
adb shell input tap $SXY >/dev/null 2>&1 || true; sleep 10
cap 29-after-start
header_line "after-start" "$LOG/lines-29-after-start.txt"
running_lines "after-start"
if grep -q 'القارئ شغال' "$LOG/lines-29-after-start.txt" 2>/dev/null; then
  note "  START_WORKS: the header says القارئ شغال after the press"
else
  note "  VERDICT_START_DOES_NOT_START - the header does not say القارئ شغال after pressing ابدأ"
  note "  the press LANDED - the app answered with its own words, so this is not a missing button:"
  grep -E 'مقدرتش|لسه بتبدأ|الخدمة|ابدأ' "$LOG/lines-29-after-start.txt" 2>/dev/null | head -8 | sed 's/^/    /' >> "$NOTES" || true
  a11y_snap "after-start-press"
  note "  A11Y_BOUND_AT_PRESS: $(grep -q 'Bound services:{Service' "$LOG/dumpsys-a11y-after-start-press.txt" 2>/dev/null && echo yes || echo no)"
  note "  frames recorded: $(wc -l < "$MAN")"
  exit 0
fi

note "=== A) before any lock: the header must say the reader is running ==="
cap 30-header-pre
header_line "pre" "$LOG/lines-30-header-pre.txt"
running_lines "pre"

note "=== B) lock it (5 minutes idle), unlock, and check running is STILL true ==="
adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 4
cap 31-before-idle
note "  idling 330s"
sleep 330
cap 32-after-idle
LOCKED=$(grep -cE 'ببصمتك' "$LOG/lines-32-after-idle.txt" 2>/dev/null); LOCKED=${LOCKED:-0}; LOCKED=${LOCKED%%$'\n'*}
note "  lock screen after the idle: $LOCKED (1 = locked)"
unlock_if_locked "phaseB" 2>/dev/null || true
cap 33-header-after-unlock
header_line "after-unlock" "$LOG/lines-33-header-after-unlock.txt"
running_lines "after-unlock"
TRUEN=$(grep -c 'running true' "$LOG/running-after-unlock.txt" 2>/dev/null); TRUEN=${TRUEN:-0}; TRUEN=${TRUEN%%$'\n'*}
FALSEN=$(grep -c 'running false' "$LOG/running-after-unlock.txt" 2>/dev/null); FALSEN=${FALSEN:-0}; FALSEN=${FALSEN%%$'\n'*}
note "  running true lines: $TRUEN · running false lines: $FALSEN"
if [ "$TRUEN" = "0" ] && [ "$FALSEN" = "0" ]; then
  note "  RUNNING_LOG_MISSING - no running line at all, so the lock check cannot be judged from the log"
  note "  the header decides instead; see HEADER_SAYS above"
elif grep -q 'running false' "$LOG/running-after-unlock.txt" 2>/dev/null; then
  note "  RUNNING_WENT_FALSE_AFTER_LOCK - the build fails this check"
  note "VERDICT_LOCK_STOPS_ENGINE"
  note "  stopping here on main's instruction: a build that fails this check does not get the rest of the run"
  note "  frames recorded: $(wc -l < "$MAN")"
  exit 0
elif [ "$TRUEN" -ge 1 ]; then
  note "  RUNNING_STAYED_TRUE_AFTER_LOCK (at least one running true line, no running false line)"
fi

note "=== A2) close the app from recents, reopen it: the reader must still be running (0.6.95 chain) ==="
adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 4
adb shell input keyevent 187 >/dev/null 2>&1 || true; sleep 4
cap 34-recents
adb shell input swipe 206 420 206 60 250 >/dev/null 2>&1 || true; sleep 4
PID1=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r')
note "  process after the recents swipe: ${PID1:-GONE}"
if [ -n "$PID1" ]; then
  adb shell input swipe 206 420 206 60 250 >/dev/null 2>&1 || true; sleep 3
  PID1=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r'); note "  process after the second swipe: ${PID1:-GONE}"
fi
if [ -n "$PID1" ]; then
  note "  RECENTS_CLOSE_FAILED - falling back to a plain kill, and saying so (a kill is not a user close)"
  adb shell am kill "$PKG" >/dev/null 2>&1 || true; sleep 3
  PID1=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r'); note "  process after the fallback kill: ${PID1:-GONE}"
fi
adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 10
cap 35-after-recents-reopen
header_line "after-recents" "$LOG/lines-35-after-recents-reopen.txt"
running_lines "after-recents"
RT2=$(grep -c 'running true' "$LOG/running-after-recents.txt" 2>/dev/null); RT2=${RT2:-0}; RT2=${RT2%%$'\n'*}
RF2=$(grep -c 'running false' "$LOG/running-after-recents.txt" 2>/dev/null); RF2=${RF2:-0}; RF2=${RF2%%$'\n'*}
note "  running true lines: $RT2 · running false lines: $RF2"
if grep -q 'القارئ شغال' "$LOG/lines-35-after-recents-reopen.txt" 2>/dev/null; then
  note "  RUNNING_SURVIVED_RECENTS"
elif [ "$RT2" = "0" ] && [ "$RF2" = "0" ]; then
  note "  RUNNING_LOG_MISSING_AFTER_RECENTS - no running line at all, so the log cannot judge this"
else
  note "  RUNNING_LOST_AFTER_RECENTS - the header does not say القارئ شغال after reopening"
fi

note "=== A3) adb reboot, open the app, the reader must be running with no press (0.6.95 chain) ==="
mark "step A3: rebooting"
adb reboot >/dev/null 2>&1 || true
sleep 20
adb wait-for-device >/dev/null 2>&1 || true
BC=""
for i in $(seq 1 40); do
  BC=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
  [ "$BC" = "1" ] && break
  sleep 5
done
note "  sys.boot_completed: ${BC:-NOT_1} after the wait"
sleep 15
adb shell wm size 412x915 >/dev/null 2>&1 || true
unlock_if_locked "after-reboot" 2>/dev/null || true
a11y_snap "after-reboot"
adb shell logcat -c >/dev/null 2>&1 || true
adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 14
cap 36-after-reboot-open
header_line "after-reboot" "$LOG/lines-36-after-reboot-open.txt"
running_lines "after-reboot"
RT3=$(grep -c 'running true' "$LOG/running-after-reboot.txt" 2>/dev/null); RT3=${RT3:-0}; RT3=${RT3%%$'\n'*}
RF3=$(grep -c 'running false' "$LOG/running-after-reboot.txt" 2>/dev/null); RF3=${RF3:-0}; RF3=${RF3%%$'\n'*}
note "  running true lines: $RT3 · running false lines: $RF3"
if grep -q 'القارئ شغال' "$LOG/lines-36-after-reboot-open.txt" 2>/dev/null; then
  note "  RUNNING_SURVIVED_REBOOT (the header says القارئ شغال with no press)"
else
  note "  RUNNING_LOST_AFTER_REBOOT - the header does not say القارئ شغال after the reboot"
  note "  continuing on main's instruction: the fixture and the four states are independent information"
fi

note "=== walk whatever onboarding shows, capturing every step ==="
STEP=0
while [ "$STEP" -lt 10 ]; do
  STEP=$((STEP+1))
  D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
  [ -z "$D" ] && { note "  NO_TREE at step $STEP"; break; }
  T=""; LBL=""
  for lbl in "التالي" "متابعة" "فهمت" "السماح" "Allow" "While using the app" "موافق" "تخطّي" "لاحقًا" "ابدأ" "حسنًا"; do
    T=$(btn_xy "$D" "$lbl" || true); if [ -n "$T" ]; then LBL="$lbl"; break; fi
  done
  [ -z "$T" ] && break
  note "  tap '$LBL' at $T"
  adb shell input tap $T >/dev/null 2>&1 || true; sleep 5
  cap "02-step-$STEP"
done
note "  onboarding stopped at step $STEP, focus: $(focus)"

note "=== screen inventory: every text line on the current screen ==="
D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
note "  tree: ${D:-none}"
sed 's/^/    /' "$LOG/lines-$(basename "${D:-ui-none.xml}" .xml | sed 's/^ui-//').txt" 2>/dev/null >> "$NOTES" || true


note "=== tab tour: capture every bottom tab, so the map and reading screens are not guessed ==="
TABN=0
for TAB in "الرئيسية" "المناطق" "السلوك" "السجل" "الفلاتر" "الأمان"; do
  TABN=$((TABN+1))
  unlock_if_locked "tab-$TABN" 2>/dev/null || true
  DT=$(ls -t "$LOG"/ui-unlock-tab-$TABN-after.xml "$LOG"/ui-unlock-tab-$TABN.xml 2>/dev/null | head -1 || true)
  XY=$(btn_xy "${DT:-/dev/null}" "$TAB" || true)
  if [ -z "$XY" ]; then note "  tab $TABN '$TAB': NOT_FOUND on this screen"; continue; fi
  note "  tab $TABN '$TAB' at $XY"
  adb shell input tap $XY >/dev/null 2>&1 || true; sleep 6
  cap "03-tab-$TABN"
  note "    screen after '$TAB':"
  sed 's/^/      /' "$LOG/lines-03-tab-$TABN.txt" 2>/dev/null | head -22 >> "$NOTES" || true
done

note "=== the app's own reading log: distance view / raw screen text ==="
LOGD=0
for round in 1 2; do
  adb shell logcat -d -v time 2>/dev/null | tr -d '\r' > "$LOG/logcat-$round.txt" || true
  LOGD=$(wc -l < "$LOG/logcat-$round.txt" 2>/dev/null || echo 0)
  note "  round $round: logcat lines=$LOGD"
  grep -iE 'distance view|نص الشاشة|raw screen|شاشة خام' "$LOG/logcat-$round.txt" > "$LOG/distance-$round.txt" 2>/dev/null || true
  note "  distance-view lines: $(wc -l < "$LOG/distance-$round.txt" 2>/dev/null || echo 0)"
  sed 's/^/    VERBATIM: /' "$LOG/distance-$round.txt" 2>/dev/null | head -10 >> "$NOTES" || true
  LAT=$(grep -c 'latitude must be between' "$LOG/logcat-$round.txt" 2>/dev/null); LAT=${LAT:-0}; LAT=${LAT%%$'\n'*}
  note "  latitude exception lines: $LAT"
  sleep 10
done

note "=== A) the row price text, straight from the accessibility tree ==="
rowtext(){ python3 - "$1" <<'PYR'
import sys
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("NO_TREE"); raise SystemExit
hit = 0
for n in r.iter('node'):
    t = (n.get('text') or '').strip() or (n.get('content-desc') or '').strip()
    if not t: continue
    if ('ج/كم' in t) or ('قبل العمولة' in t) or ('/كم' in t) or t.strip() == '—':
        b = n.get('bounds') or ''
        print("ROW_TEXT %s  bounds=%s" % (t.replace('\n', ' ')[:120], b)); hit += 1
if not hit:
    for n in r.iter('node'):
        t = (n.get('text') or '').strip()
        if t and ('ج' in t or 'ريال' in t) and any(ch.isdigit() for ch in t):
            print("ROW_CANDIDATE %s  bounds=%s" % (t.replace('\n',' ')[:120], n.get('bounds') or '')); hit += 1
if not hit: print("ROW_PRICE_NOT_IN_TREE")
PYR
}
if [ -n "$D" ]; then rowtext "$D" | sed 's/^/    /' >> "$NOTES"; fi
note "  ALL TEXTS ON THIS SCREEN (verbatim):"
grep -E '^\s+y=' "$LOG/lines-$(basename "${D:-ui-none.xml}" .xml | sed 's/^ui-//').txt" 2>/dev/null | head -40 | sed 's/^/    /' >> "$NOTES" || true

note "=== B) the diagnostic screen ==="
DIAG=""
for lbl in "تشخيص" "وضع التشخيص" "Diagnostics" "التشخيص" "سجل" "logs"; do
  DIAG=$(btn_xy "${D:-/dev/null}" "$lbl" || true); [ -n "$DIAG" ] && { DL="$lbl"; break; }
done
if [ -n "$DIAG" ]; then
  note "  tap '$DL' at $DIAG"
  adb shell input tap $DIAG >/dev/null 2>&1 || true; sleep 6
  cap 03-diagnostics
  DT=$(ls -t "$LOG"/ui-03-diagnostics.xml 2>/dev/null | head -1 || true)
  [ -n "$DT" ] && { note "  diagnostic lines:"; sed 's/^/    /' "$LOG/lines-03-diagnostics.txt" 2>/dev/null >> "$NOTES"; grep -oE 'الصورة اتاخدت[^"]*' "$LOG/ui-03-diagnostics.xml" 2>/dev/null | head -3 | sed 's/^/    SNAP_LINE: /' >> "$NOTES" || true; }
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3
else
  note "  DIAG_ENTRY_NOT_FOUND on this screen"
fi

note "=== the Android settings permissions screen, as an eye-witness shot ==="
adb shell am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d "package:$PKG" >/dev/null 2>&1 || true
sleep 6
cap 04b-app-info
adb shell am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d "package:$PKG" >/dev/null 2>&1 || true
sleep 5
PX=$(python3 - "$LOG/ui-04b-app-info.xml" <<'PYP2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if t in ('Permissions','الصلاحيات','صلاحيات','Permissions '):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYP2
)
note "  Permissions row at ${PX:-NOT_FOUND}"
[ -n "$PX" ] && { adb shell input tap $PX >/dev/null 2>&1 || true; sleep 4; }
cap 04c-app-permissions
note "  settings screen focus: $(focus)"
PYX=$(python3 - "$LOG/ui-04b-app-info.xml" <<'PYP'
import sys
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if t: print(t[:60])
PYP
)
note "  app info texts: $(printf '%s' "$PYX" | paste -sd' | ' - | head -c 300)"
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true
sleep 6
cap 04d-back-in-app
note "  focus back in app: $(focus)"

note "=== C) there is no floating bubble or circle any more: prove it from the window list ==="
cap 04-overlay-check
adb shell dumpsys window windows 2>/dev/null | tr -d '\r' > "$LOG/windows.txt" || true
OV=$(grep -ciE 'sikka.*(OVERLAY|SYSTEM_ALERT)|(OVERLAY|SYSTEM_ALERT).*sikka' "$LOG/windows.txt" 2>/dev/null); OV=${OV:-0}; OV=${OV##*$'\n'}
note "  overlay windows for the package: $OV"
grep -iE 'sikka' "$LOG/windows.txt" 2>/dev/null | grep -iE 'overlay|system_alert|floating' | head -5 | sed 's/^/    WINDOW: /' >> "$NOTES" || true
adb shell dumpsys activity services "$PKG" 2>/dev/null | tr -d '\r' | grep -oE '[A-Za-z0-9_.]*Service[A-Za-z0-9_.]*' | sort -u > "$LOG/services-list.txt" || true
note "  services declared on the device: $(tr '\n' ' ' < "$LOG/services-list.txt" 2>/dev/null | head -c 200)"
if [ "$OV" = "0" ]; then note "  NO_OVERLAY_WINDOW"; else note "  OVERLAY_WINDOW_PRESENT"; fi

note "=== D) stop / start the service ==="
cap 06-before-stop
ST=$(ls -t "$LOG"/ui-06-before-stop.xml 2>/dev/null | head -1 || true)
OFF=""; ON=""
for lbl in "إيقاف" "ايقاف" "إيقاف التشغيل" "Stop"; do OFF=$(btn_xy "${ST:-/dev/null}" "$lbl" || true); [ -n "$OFF" ] && { OL="$lbl"; break; }; done
for lbl in "تشغيل" "بدء" "Start"; do ON=$(btn_xy "${ST:-/dev/null}" "$lbl" || true); [ -n "$ON" ] && { NL="$lbl"; break; }; done
note "  stop control: ${OFF:-NOT_FOUND} (${OL:-}) · start control: ${ON:-NOT_FOUND} (${NL:-})"
if [ -n "$OFF" ]; then
  adb shell input tap $OFF >/dev/null 2>&1 || true; sleep 12
  cap 07-after-stop
  adb shell dumpsys activity services "$PKG" 2>/dev/null | tr -d '\r' > "$LOG/services-after-stop.txt" || true
  note "  services after stop: $(grep -cE 'ServiceRecord' "$LOG/services-after-stop.txt" 2>/dev/null || echo 0) record(s)"
  sleep 15
  cap 08-still-stopped
  if [ -n "$ON" ]; then
    adb shell input tap $ON >/dev/null 2>&1 || true; sleep 12
    cap 09-after-start
    adb shell dumpsys activity services "$PKG" 2>/dev/null | tr -d '\r' > "$LOG/services-after-start.txt" || true
    note "  services after start: $(grep -cE 'ServiceRecord' "$LOG/services-after-start.txt" 2>/dev/null || echo 0) record(s)"
  else note "  START_CONTROL_NOT_FOUND - cannot prove the restart"; fi
else note "  STOP_CONTROL_NOT_FOUND"; fi

note "=== D2) the demo offer card: the build's own fake offer, so the reading can be judged without a company app ==="
unlock_if_locked "demo" 2>/dev/null || true
DT=$(ls -t "$LOG"/ui-unlock-demo-after.xml "$LOG"/ui-unlock-demo.xml 2>/dev/null | head -1 || true)
DXY=$(btn_xy "${DT:-/dev/null}" "الأمان" || true)
if [ -n "$DXY" ]; then note "  tab 'الأمان' at $DXY"; adb shell input tap $DXY >/dev/null 2>&1 || true; sleep 6; fi
cap 09-security-tab
DXY=$(find_after_scroll DEMO 5 | tail -1)
if [ -z "$DXY" ]; then
  note "  not on الأمان - searching every other tab before declaring it missing"
  for LBL in "الرئيسية" "المناطق" "السلوك" "السجل" "الفلاتر"; do
    TXY=$(btn_xy "$LOG/ui-09-security-tab.xml" "$LBL" || true)
    [ -z "$TXY" ] && continue
    note "    looking for the card on '$LBL'"; adb shell input tap $TXY >/dev/null 2>&1 || true; sleep 5
    cap "09-scan-$LBL"
    DXY=$(python3 - "$LOG/ui-09-scan-$LBL.xml" <<'PYD2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t = (n.get('text') or '') + ' ' + (n.get('content-desc') or '')
    if 'تجريب' in t or 'تجربة' in t or 'demo' in t.lower() or 'حقن' in t:
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
PYD2
)
    [ -n "$DXY" ] && { note "    found it on '$LBL' at $DXY"; break; }
  done
fi
if [ -z "$DXY" ]; then
  note "  DEMO_CARD_NOT_FOUND on ALL SIX TABS - the reading is NOT judged in this build"
  note "  all texts on the الأمان tab, verbatim:"
  sed 's/^/    /' "$LOG/lines-09-security-tab.txt" 2>/dev/null | head -30 >> "$NOTES" || true
else
  note "  demo card at $DXY"
  DXY=$(btn_xy "$LOG/ui-scroll-DEMO-1.xml" "تجربة" || true)
  if [ -n "$DXY" ]; then
    note "  pressing the card's own 'تجربة' button at $DXY"
  else
    note "  DEMO_BUTTON_NOT_FOUND by label - falling back to the card body at $DXY"
    DXY=$(find_after_scroll DEMO 2 | tail -1)
  fi
  adb shell input tap $DXY >/dev/null 2>&1 || true; sleep 10
  cap 09-demo-offer
  note "  screen after pressing تجربة, verbatim:"
  sed 's/^/    /' "$LOG/lines-09-demo-offer.txt" 2>/dev/null | head -34 >> "$NOTES" || true
  adb shell logcat -d -s SIKKA-DEMO 2>/dev/null | tr -d '\r' > "$LOG/sikka-demo-after.txt" || true
  note "  SIKKA-DEMO after pressing تجربة, verbatim:"
  sed 's/^/    /' "$LOG/sikka-demo-after.txt" 2>/dev/null | head -20 >> "$NOTES" || true
  DEMON=$(grep -c 'source=DEMO_INPUT' "$LOG/sikka-demo-after.txt" 2>/dev/null); DEMON=${DEMON:-0}; DEMON=${DEMON%%$'\n'*}
  SCRN=$(grep -c 'source=SCREEN' "$LOG/sikka-demo-after.txt" 2>/dev/null); SCRN=${SCRN:-0}; SCRN=${SCRN%%$'\n'*}
  note "  === where the numbers came from ==="
  note "    source=DEMO_INPUT lines: $DEMON"
  note "    source=SCREEN lines: $SCRN"
  if [ "$SCRN" != "0" ]; then note "    VERDICT_READING: the reader produced numbers from a SCREEN (a real read happened)"
  else note "    VERDICT_READING: NOT MEASURED - every line is DEMO_INPUT, so nothing was read from a screen"; fi
  note "    every line that carries source=, verbatim:"
  grep 'source=' "$LOG/sikka-demo-after.txt" 2>/dev/null | head -10 | sed 's/^/      /' >> "$NOTES" || true
  note "  screen after the demo card, verbatim:"
  sed 's/^/    /' "$LOG/lines-09-demo-offer.txt" 2>/dev/null | head -30 >> "$NOTES" || true
  adb shell logcat -d -s SIKKA-DEMO 2>/dev/null | tr -d '\r' > "$LOG/sikka-demo.txt" || true
  note "  SIKKA-DEMO log lines: $(wc -l < "$LOG/sikka-demo.txt" 2>/dev/null || echo 0)"
  note "  every SIKKA-DEMO line, verbatim:"
  sed 's/^/    /' "$LOG/sikka-demo.txt" 2>/dev/null | head -20 >> "$NOTES" || true
  note "  'card composed' occurrences: $(grep -c 'card composed' "$LOG/sikka-demo.txt" 2>/dev/null | head -1)"
  adb shell logcat -d -v time 2>/dev/null | tr -d '\r' > "$LOG/logcat-demo.txt" || true
  note "  connect-step lines (the service crash path), verbatim:"
  grep -iE 'connect step' "$LOG/logcat-demo.txt" 2>/dev/null | tail -10 | sed 's/^/    /' >> "$NOTES" || true
  note "  reading lines in the log, verbatim:"
  grep -iE 'distance|مسافة|سعر الكيلو|ج/كم|الحكم|verdict|عرض تجريبي' "$LOG/logcat-demo.txt" 2>/dev/null | tail -20 | sed 's/^/    /' >> "$NOTES" || true
  note "  count of such lines: $(grep -ciE 'distance|مسافة|سعر الكيلو|ج/كم|الحكم|verdict|عرض تجريبي' "$LOG/logcat-demo.txt" 2>/dev/null | head -1)"
  note "  === the numbers main expects on the demo offer, checked one by one against the screen ==="
  note "    expected: price 42 · minutes 9 · trip 6.4 km · arrival 1.8 km · total 8.2 km · per-km 5.12 EGP before commission"
  for tok in "42" "9" "6.4" "1.8" "8.2" "5.12"; do
    if grep -qF -- "$tok" "$LOG/lines-09-demo-offer.txt" 2>/dev/null; then note "    FOUND $tok"; else note "    NOT_ON_SCREEN $tok"; fi
  done
  note "    arithmetic check: 42 / 8.2 = $(awk 'BEGIN{printf "%.4f", 42/8.2}') EGP per km"
  DXY=$(btn_xy "$LOG/ui-09-security-tab.xml" "السجل" || true)
  [ -n "$DXY" ] && { adb shell input tap $DXY >/dev/null 2>&1 || true; sleep 6; cap 09-demo-log; note "  log tab after the demo offer, verbatim:"; sed 's/^/    /' "$LOG/lines-09-demo-log.txt" 2>/dev/null | head -20 >> "$NOTES" || true; }
fi

note "=== F) the fixture: four offer states, each one read from a real screen ==="
if [ -z "$FIXTURE_URL" ]; then
  note "  FIXTURE_NOT_CONFIGURED: no FIXTURE_URL baked into this script - the source=SCREEN test cannot run"
else
  note "  downloading the fixture: $FIXTURE_URL"
  if curl -fsSL -o out/fixture.apk "$FIXTURE_URL" 2>"$LOG/fixture-curl.err"; then
    FSHA=$(sha256sum out/fixture.apk | cut -d' ' -f1)
    note "  fixture sha256: $FSHA (expected ${FIXTURE_SHA:-<not given>}) · bytes: $(wc -c < out/fixture.apk)"
    if [ -n "$FIXTURE_SHA" ] && [ "$FSHA" != "$FIXTURE_SHA" ]; then
      note "  FIXTURE_SHA_MISMATCH: refusing to install the fixture"
    else
      note "  installing the fixture: $(adb install -r -g out/fixture.apk 2>&1 | tr -d '\r' | tail -1)"
      note "  fixture version: $(adb shell dumpsys package "$FIXTURE_PKG" 2>/dev/null | grep -m1 versionName | tr -d '\r')"
      note "  fixture permissions on the device, verbatim:"
      adb shell dumpsys package "$FIXTURE_PKG" 2>/dev/null | tr -d '\r' | grep -iE 'permission' | head -10 | sed 's/^/    /' >> "$NOTES" || true
      note "  fixture permission line count: $(adb shell dumpsys package "$FIXTURE_PKG" 2>/dev/null | tr -d '\r' | grep -ci permission)"
      mark "step F1: opening the fixture activity"
      adb shell am start -n "$FIXTURE_PKG/com.sikka.fixture.FixtureActivity" >/dev/null 2>&1 || adb shell monkey -p "$FIXTURE_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
      cap 20-fixture-open
      note "  fixture screen on open, verbatim:"
      sed 's/^/    /' "$LOG/lines-20-fixture-open.txt" 2>/dev/null | head -24 >> "$NOTES" || true
      note "  every log tag the fixture writes:"
      adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -oE '[A-Z]-[A-Za-z0-9_-]+ *\( *[0-9]+\)' | sort -u | head -10 | sed 's/^/    /' >> "$NOTES" || true
      ST=0
      while [ "$ST" -lt 4 ]; do
        ST=$((ST+1))
        note "  --- fixture state $ST ---"
        cap "21-fixture-state-$ST"
        note "    fixture screen, verbatim:"
        sed 's/^/      /' "$LOG/lines-21-fixture-state-$ST.txt" 2>/dev/null | head -24 >> "$NOTES" || true
        sleep 6
        adb shell logcat -d -s SIKKA-FIXTURE 2>/dev/null | tr -d '\r' > "$LOG/sikka-fixture-state-$ST.txt" || true
        note "    SIKKA-FIXTURE lines, verbatim (last 5):"
        grep 'state=' "$LOG/sikka-fixture-state-$ST.txt" 2>/dev/null | tail -5 | sed 's/^/      /' >> "$NOTES" || true
        adb shell logcat -d -s SIKKA-DEMO 2>/dev/null | tr -d '\r' > "$LOG/sikka-demo-state-$ST.txt" || true
        SC=$(grep -c 'source=SCREEN' "$LOG/sikka-demo-state-$ST.txt" 2>/dev/null); SC=${SC:-0}; SC=${SC%%$'\n'*}
        DI=$(grep -c 'source=DEMO_INPUT' "$LOG/sikka-demo-state-$ST.txt" 2>/dev/null); DI=${DI:-0}; DI=${DI%%$'\n'*}
        note "    source=SCREEN lines so far: $SC · source=DEMO_INPUT lines so far: $DI"
        THISST=$(grep 'state=' "$LOG/sikka-fixture-state-$ST.txt" 2>/dev/null | tail -1 | grep -oE 'state=[0-9]+')
        note "    the fixture's own state now: ${THISST:-NOT_LOGGED} (expected state=$ST)"
        if [ -n "$THISST" ] && [ "$THISST" != "state=$ST" ]; then note "    STATE_DID_NOT_CHANGE - this state was not exercised"; fi
        note "    the newest reader cycle line, verbatim:"
        adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -E 'I/Sikka' | tail -2 | sed 's/^/      /' >> "$NOTES" || true
        note "    the newest SIKKA-DEMO line, verbatim:"
        grep 'source=' "$LOG/sikka-demo-state-$ST.txt" 2>/dev/null | tail -1 | sed 's/^/      /' >> "$NOTES" || true
        header_shot "$ST"
        adb shell am start -n "$FIXTURE_PKG/com.sikka.fixture.FixtureActivity" >/dev/null 2>&1 || true; sleep 4
        NXY=$(python3 - "$LOG/ui-21-fixture-state-$ST.xml" <<'PYN'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t = (n.get('text') or '') + ' ' + (n.get('content-desc') or '')
    if 'من 4' in t or 'من ٤' in t: continue
    if any(k in t for k in ['اللي بعدها', 'بعدها', 'التالية', 'بدّل', 'التالي', 'next', 'Next']):
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); sys.exit(0)
PYN
)
        if [ -z "$NXY" ]; then note "    NEXT_STATE_BUTTON_NOT_FOUND - stopping the cycle here"; break; fi
        note "    switching to the next state at $NXY"
        adb shell input tap $NXY >/dev/null 2>&1 || true; sleep 6
      done
      adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true; sleep 6
    fi
  else
    note "  FIXTURE_DOWNLOAD_FAILED: $(head -1 "$LOG/fixture-curl.err" 2>/dev/null)"
  fi
fi

note "=== F2) is the reading engine even running? ==="
adb shell logcat -d 2>/dev/null | tr -d '\r' | grep -E 'I/Sikka' > "$LOG/reader-log.txt" || true
note "  reader log lines in total: $(wc -l < "$LOG/reader-log.txt" 2>/dev/null || echo 0)"
note "  the newest cycle line, verbatim:"
grep 'cycle:' "$LOG/reader-log.txt" 2>/dev/null | tail -1 | sed 's/^/    /' >> "$NOTES" || true
CYC=$(grep -c 'cycle:' "$LOG/reader-log.txt" 2>/dev/null); CYC=${CYC:-0}; CYC=${CYC%%$'\n'*}
note "  cycle lines: $CYC"
if [ "$CYC" = "0" ]; then
  note "  VERDICT_ENGINE: NO_CYCLE_LINES - the reader never logged a cycle, so nothing could have been read"
elif grep 'cycle:' "$LOG/reader-log.txt" 2>/dev/null | tail -1 | grep -q 'engine=stopped'; then
  note "  VERDICT_ENGINE: STOPPED - the engine was stopped at the last cycle, so source=SCREEN=0 is NOT a reading failure"
else
  note "  VERDICT_ENGINE: RUNNING (the last cycle line does not say engine=stopped)"
fi

note "=== E) the lock rule was already exercised in phase B (5 minutes idle) - no second 7-minute wait here ==="
note "  phase B result: lock screen seen = $LOCKED · running after unlock = $(grep -c 'running true' "$LOG/running-after-unlock.txt" 2>/dev/null | head -1) true line(s)"
note "  phase A2 (recents) result: see RUNNING_SURVIVED_RECENTS / RUNNING_LOST_AFTER_RECENTS above"
note "  phase A3 (reboot) result: see RUNNING_SURVIVED_REBOOT / RUNNING_LOST_AFTER_REBOOT above"
note "  a11y bound before the start press: ${AB:-not measured}"
note "  focus at the end: $(focus)"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: SIKKA_UI_CAPTURED"
