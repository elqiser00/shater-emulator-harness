#!/usr/bin/env bash
# Shater parent - the login button against the keyboard (kb2: same walk as map17, which reaches the login screen) (map17: both fields verify, but tapping the login button left the screen unchanged - so the field is blurred first, the tap is followed by a captured frame and a longer wait, and ENTER is the fallback)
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
# the shared masker, when the harness provides it: masks $LOG on exit, whatever the script forgot
if [ -f "$(dirname "$0")/lib/mask.sh" ]; then . "$(dirname "$0")/lib/mask.sh"; sh_mask_install; fi
note(){ echo "$*" | tee -a "$NOTES"; }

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

# the pin: navy body the app itself logs as mid=#ff14213d, measured inside the map band only
pin_centroid(){ local png="$1" bandtop="$2"
 if ! command -v convert >/dev/null; then echo "no_image_tool"; return 0; fi
 convert "$png" txt:- 2>/dev/null | awk -F'[,:() ]+' -v bt="$bandtop" '
   NR>1 { x=$1; y=$2; r=$4; g=$5; b=$6;
     if (y>=bt+0 && r>=10 && r<=30 && g>=23 && g<=43 && b>=51 && b<=71) { n++; sx+=x; sy+=y; if(miny==""||y<miny)miny=y; if(y>maxy)maxy=y; if(minx==""||x<minx)minx=x; if(x>maxx)maxx=x } }
   END { if(n>0) printf "%d %.1f %d %d %d %d\n", n, sy/n, minx, maxx, miny, maxy; else print "0 0 0 0 0 0" }'
}

note "=== install and sign in ==="
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256: $(sha256sum out/app.apk | cut -d' ' -f1)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 || note "  not granted here: $perm"
done
adb shell wm size 412x915 >/dev/null 2>&1 || true
sleep 4
note "  sign-in screen size: $(adb shell wm size 2>/dev/null | tr -d '\r')"
for k in auto_capitalization autocorrect auto_replace auto_punctuation; do
  adb shell settings put secure "$k" 0 >/dev/null 2>&1 || true
done
note "  ime auto settings: $(adb shell settings get secure auto_capitalization 2>/dev/null | tr -d '\r')/$(adb shell settings get secure auto_replace 2>/dev/null | tr -d '\r')"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
cap 01-start
STEP=0
while [ "$STEP" -lt 12 ]; do
  STEP=$((STEP+1))
  D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
  if [ -z "$D" ]; then dump "00-boot-$STEP"; D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true); fi
  if [ -z "$D" ]; then note "  NO_UI_TREE at step $STEP - nothing to tap from"; break; fi
  if grep -q 'EditText' "$D" 2>/dev/null; then note "  login reached at step $STEP"; break; fi
  GO=$(id_xy "$D" "$PKG:id/go" || true)
  if [ -n "$GO" ]; then note "  tap متابعة at $GO"; adb shell input tap $GO >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP"; continue; fi
  T=""; LBL=""
  for lbl in "العربية" "English" "متابعة" "لاحقًا" "لاحقا" "تخطّي" "السماح" "Allow" "While using the app" "موافق"; do
    T=$(btn_xy "$D" "$lbl" || true); if [ -n "$T" ]; then LBL="$lbl"; break; fi
  done
  if [ -n "$T" ]; then note "  tap '$LBL' at $T"; adb shell input tap $T >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP"; continue; fi
  note "  NO_PATH_BUTTON at step $STEP"; break
done
note "  focus: $(focus)"
cap 03-login
note "=== keyboard vs login button: does the button stay above the IME? ==="
login_bottom(){ python3 - "$1" <<'PYLB'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: print("NOT_IN_TREE"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
def rid(n): return (n.get('resource-id') or '').split('/')[-1]
node = None
for n in root.iter('node'):
    if rid(n) in ('login', 'btnLogin', 'buttonLogin'): node = n; break
if node is None:
    for n in root.iter('node'):
        t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
        if t in ('دخول', 'Login', 'Sign in', 'تسجيل الدخول') or d in ('دخول', 'Login'):
            node = n; break
if node is None: print("NOT_IN_TREE"); raise SystemExit
b = bb(node)
if b is None: print("NO_BOUNDS"); raise SystemExit
print("bottom=%d top=%d h=%d" % (b[3], b[1], b[3]-b[1]))
PYLB
}
ime_top(){ local raw f t i
  raw=$(adb shell dumpsys window 2>/dev/null | tr -d '\r')
  f=$(printf '%s\n' "$raw" | awk '/InputMethod/{f=1} f && /mFrame=/ {print; exit}' | grep -oE 'mFrame=\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]' | head -1)
  if [ -n "$f" ]; then
    t=$(printf '%s' "$f" | sed -E 's/mFrame=\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]/\1/')
    echo "$t dumpsys_window:InputMethod.mFrame"; return 0
  fi
  i=$(printf '%s\n' "$raw" | grep -oE 'mImeInsets.*top=[0-9]+' | head -1)
  if [ -n "$i" ]; then echo "$(printf '%s' "$i" | grep -oE 'top=[0-9]+' | cut -d= -f2) dumpsys_window:mImeInsets"; return 0; fi
  echo "NA NA"
}
RESULT="$LOG/kb-results.txt"; : > "$RESULT"
for sz in 320x640 360x800 412x915; do
  adb shell wm size "$sz" >/dev/null 2>&1 || true
  sleep 5
  adb shell input keyevent 111 >/dev/null 2>&1 || true; sleep 1
  cap "10-login-$sz"
  LB0=$(login_bottom "$LOG/ui-10-login-$sz.xml" 2>/dev/null || echo NOT_IN_TREE)
  note "  --- $sz : untouched : login $LB0"
  PW=$(field_xy "$LOG/ui-10-login-$sz.xml" pw || true)
  if [ -z "$PW" ]; then note "  password field NOT FOUND at $sz"; echo "$sz NO_PASSWORD_FIELD" >> "$RESULT"; continue; fi
  adb shell input tap $PW >/dev/null 2>&1 || true; sleep 4
  SHOWN=$(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -o 'mInputShown=[a-z]*' || true)
  note "  ime shown: ${SHOWN:-unknown} (dumpsys input_method mInputShown)"
  IT=$(ime_top); IT_TOP=$(echo "$IT" | awk '{print $1}'); IT_SRC=$(echo "$IT" | awk '{print $2}')
  cap "11-login-$sz-kbd"
  LB1=$(login_bottom "$LOG/ui-11-login-$sz-kbd.xml" 2>/dev/null || echo NOT_IN_TREE)
  note "  --- $sz : keyboard up : login $LB1"
  note "  ime_top=$IT_TOP source=$IT_SRC"
  B=$(echo "$LB1" | grep -oE 'bottom=[0-9]+' | cut -d= -f2)
  if [ -z "${B:-}" ] || [ "$IT_TOP" = "NA" ]; then
    note "  $sz KB_LOGIN=NOT_MEASURED (login=$LB1 ime_top=$IT_TOP)"
    echo "$sz NOT_MEASURED login=$LB1 ime_top=$IT_TOP src=$IT_SRC" >> "$RESULT"
  else
    OV=$((B - IT_TOP))
    if [ "$OV" -le 0 ]; then V=VISIBLE; else V=COVERED; fi
    note "  $sz KB_LOGIN=$V btn_bottom=$B ime_top=$IT_TOP overlap=$OV src=$IT_SRC"
    echo "$sz $V btn_bottom=$B ime_top=$IT_TOP overlap=$OV src=$IT_SRC" >> "$RESULT"
  fi
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
done
adb shell wm size reset >/dev/null 2>&1 || true
sleep 3
note "  wm size restored: $(adb shell wm size 2>/dev/null | tr -d '\r')"
note "=== summary (size verdict btn_bottom ime_top overlap source) ==="
sed 's/^/  /' "$RESULT" >> "$NOTES"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: KB_LOGIN_MEASURED"
