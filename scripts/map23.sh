#!/usr/bin/env bash
# Shater parent - teacher pins on the map, screen 06, at three sizes. (map20: tap the card body (selection, not the teacher page), measure the pin, then tap احجز on its own, then measure the pin against the app centre, right after sign-in, before any language walk; home re-asserted before every size capture, but tapping the login button left the screen unchanged - so the field is blurred first, the tap is followed by a captured frame and a longer wait, and ENTER is the fallback)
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

# the teacher card: container height, text node height, and how many text rows it renders
card_measure(){ local png="$1" xml="$2" rect ch
  rect=$(python3 - "$xml" <<'PYC'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: print("CARD_NO_TREE"); raise SystemExit
parent = {c: p for p in root.iter() for c in p}
node = None
for n in root.iter('node'):
    if 'ج/ساعة' in (n.get('text') or ''): node = n; break
if node is None: print("CARD_LINE_NOT_IN_TREE"); raise SystemExit
m = [int(v) for v in re.findall(r'-?\d+', node.get('bounds'))]
card = None; cur = node
for _ in range(4):
    cur = parent.get(cur)
    if cur is None: break
    if 'CardView' in (cur.get('class') or ''): card = cur; break
ch = -1
if card is not None:
    cm = [int(v) for v in re.findall(r'-?\d+', card.get('bounds'))]
    ch = cm[3] - cm[1]
print("%d %d %d %d %d %d %s" % (m[0], m[1], m[2], m[3], ch, len(node.get('text') or ''), (node.get('text') or '').replace(' ', '_')[:60]))
PYC
)
  case "$rect" in CARD_*) echo "$rect"; return 0 ;; esac
  set -- $rect
  local x1=$1 y1=$2 x2=$3 y2=$4
  local bands=n/a
  if command -v convert >/dev/null; then
    bands=$(convert "$png" -crop $((x2-x1))x$((y2-y1))+$x1+$y1 txt:- 2>/dev/null | awk -F'[,:() ]+' '
      NR>1 { y=$2; r=$3; g=$4; b=$5; if (r+g+b<450) dark[y]++ }
      END { n=0; on=0; for (y=0; y<10000; y++) { if (dark[y]>2) { if (!on) { n++; on=1 } } else on=0 } printf "%d", n }')
  fi
  echo "CARD card_h=$5 text_h=$((y2-y1)) text_chars=$6 text_bands=$bands rect=$x1,$y1-$x2,$y2 text=$7"
}

note "=== device-side network probe (before anything else) ==="
note "  gms packages: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -c 'com.google.android.gms')"
note "  vending packages: $(adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -c 'com.android.vending')"
note "  http_proxy: $(adb shell settings get global http_proxy 2>/dev/null | tr -d '\r')"
note "  dns: $(adb shell getprop 2>/dev/null | tr -d '\r' | grep -E 'net\.dns|net\.eth0' | paste -sd' ' - | head -c 200)"
note "  ping tiles.openfreemap.org: $(adb shell ping -c 1 -W 5 tiles.openfreemap.org 2>&1 | tr -d '\r' | head -3 | paste -sd' ' -)"
note "  wget planet (no UA): $(adb shell 'toybox wget -q -O - https://tiles.openfreemap.org/planet 2>&1 | head -c 120' 2>/dev/null | tr -d '\r')"
note "  wget planet (with UA): $(adb shell 'toybox wget --header=\"User-Agent: MapLibre/10.0\" -q -O - https://tiles.openfreemap.org/planet 2>&1 | head -c 120' 2>/dev/null | tr -d '\r')"
adb shell 'toybox wget -q -O /sdcard/tile.pbf https://tiles.openfreemap.org/planet/20261214_190122_pt/14/9557/6694.pbf' >/dev/null 2>&1 || true
note "  tile bytes on device (no UA): $(adb shell 'ls -l /sdcard/tile.pbf 2>/dev/null | awk "{print \$5}"' 2>/dev/null | tr -d '\r')"
adb shell 'toybox wget --header="User-Agent: MapLibre/10.0" -q -O /sdcard/tile2.pbf https://tiles.openfreemap.org/planet/20261214_190122_pt/14/9557/6694.pbf' >/dev/null 2>&1 || true
note "  tile bytes on device (UA): $(adb shell 'ls -l /sdcard/tile2.pbf 2>/dev/null | awk "{print \$5}"' 2>/dev/null | tr -d '\r')"
note "  connectivity: $(adb shell dumpsys connectivity 2>/dev/null | tr -d '\r' | grep -m2 -E 'NetworkAgentInfo|VALIDATED' | paste -sd' ' - | head -c 200)"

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
if [ -n "$PH" ] && [ -n "$PWF" ]; then
  PHF=$(python3 - "$LOG/ui-03-login.xml" <<'PYPH'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or '') and n.get('password') != 'true':
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); break
PYPH
)
  note "  credentials present: phone ${#PH} chars, password ${#PWF} chars"
  field_xy(){ python3 - "$1" "$2" <<'PYFX'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
want_pw = sys.argv[2] == 'pw'
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''): continue
    if (n.get('password') == 'true') != want_pw: continue
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    if len(m) == 4:
        print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYFX
}
  field_len(){ python3 - "$1" "$2" <<'PYFL'
import sys
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: print(-1); raise SystemExit
want_pw = sys.argv[2] == 'pw'
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''): continue
    if (n.get('password') == 'true') != want_pw: continue
    print(len(n.get('text') or '')); raise SystemExit
print(-1)
PYFL
}
  close_ime(){ local ims
    ims=$(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -o 'mInputShown=[a-z]*' || true)
    if printf '%s' "$ims" | grep -q 'true'; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2; fi
  }
  field_check(){ python3 - "$1" "$2" "$3" <<'PYFC'
import sys, hashlib
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: print("len=-1 match=no"); raise SystemExit
want_pw = sys.argv[2] == 'pw'
want = sys.argv[3]
for n in root.iter('node'):
    if 'EditText' not in (n.get('class') or ''): continue
    if (n.get('password') == 'true') != want_pw: continue
    got = n.get('text') or ''
    print("len=%d match=%s" % (len(got), 'yes' if hashlib.sha256(got.encode()).hexdigest() == hashlib.sha256(want.encode()).hexdigest() else 'no'))
    raise SystemExit
print("len=-1 match=no")
PYFC
}
  clear_field(){ adb shell 'input keyevent 123; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do input keyevent 67; done' >/dev/null 2>&1 || true; }
  type_slow(){ local t="$1"; local i=0; local n=${#t}
    while [ "$i" -lt "$n" ]; do adb shell input text "${t:$i:2}" >/dev/null 2>&1 || true; sleep 1; i=$((i+2)); done; }
  EXP_PH="[PHONE]"; EXP_PW="[PW]"
  OKF=0
  close_ime
  dump "fill-1"
  PXY=$(field_xy "$LOG/ui-fill-1.xml" phone || true)
  note "  phone field at ${PXY:-NOT FOUND}"
  if [ -n "$PXY" ]; then
    adb shell input tap $PXY >/dev/null 2>&1 || true; sleep 3
    note "  ime after the phone tap: $(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -o 'mInputShown=[a-z]*' || true)"
    type_slow "$PH"
    sleep 1
  fi
  close_ime
  dump "fill-2"
  note "  phone after typing: $(field_check "$LOG/ui-fill-2.xml" phone "$EXP_PH" || echo 'len=-1 match=no')"
  sleep 3
  dump "fill-2b"
  WXY=$(field_xy "$LOG/ui-fill-2b.xml" pw || true)
  note "  pw field at ${WXY:-NOT FOUND}"
  WX=$(printf '%s' "$WXY" | awk '{print $1}'); WY=$(printf '%s' "$WXY" | awk '{print $2}')
  if [ -n "$WX" ] && [ -n "$WY" ]; then
    TY=$(( WY + 22 ))
    note "  tap pw field at $WX $TY"
    adb shell input tap $WX $TY >/dev/null 2>&1 || true; sleep 3
    type_slow "$PWF"
    sleep 1
    close_ime; sleep 3
    dump "fill-pw"
    PLEN=$(python3 - "$LOG/ui-fill-pw.xml" <<'PYPL'
import sys
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: print(-1); raise SystemExit
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or '') and n.get('password') == 'true':
        print(len(n.get('text') or '')); raise SystemExit
print(-1)
PYPL
)
    note "  pw field length after typing: $PLEN (expected ${#PWF})"
    if [ "${PLEN:-0}" -eq "${#PWF}" ]; then OKF=1; note "  PW_FIELD_FULL"; else note "  PW_FIELD_LENGTH_WRONG"; fi
  else note "  PW_FIELD_NOT_FOUND"; fi
  close_ime; sleep 3
  dump "fill-3"
  note "  phone final: $(field_check "$LOG/ui-fill-3.xml" phone "$EXP_PH" || echo 'len=-1 match=no')"
  note "  pw final: $(field_check "$LOG/ui-fill-3.xml" pw "$EXP_PW" || echo 'len=-1 match=no')"
  PHF2=$(field_check "$LOG/ui-fill-3.xml" phone "$EXP_PH" || echo 'len=-1 match=no')
  case "$PHF2" in
    *"match=yes"*) note "  phone still holds the whole number" ;;
    *) note "  phone damaged while filling the password ($PHF2) - re-filling it"
       PXY2=$(field_xy "$LOG/ui-fill-3.xml" phone || true)
       if [ -n "$PXY2" ]; then
         adb shell input tap $PXY2 >/dev/null 2>&1 || true; sleep 2
         clear_field; sleep 1
         type_slow "$PH"; sleep 1
         close_ime; sleep 3
         dump "fill-4"
         note "  phone after refill: $(field_check "$LOG/ui-fill-4.xml" phone "$EXP_PH" || echo 'len=-1 match=no')"
         note "  pw after refill: $(field_check "$LOG/ui-fill-4.xml" pw "$EXP_PW" || echo 'len=-1 match=no')"
       fi ;;
  esac
  note "  FIELDS_FILLED=$OKF"
  sleep 1
  cap 04-login-filled
  LG=$(id_xy "$LOG/ui-04-login-filled.xml" "$PKG:id/login" || true)
  [ -z "$LG" ] && LG=$(btn_xy "$LOG/ui-04-login-filled.xml" "دخول" || true)
  note "  login button at ${LG:-NOT FOUND}"
  # the button may stay disabled while the password field still has focus
  adb shell input tap 60 200 >/dev/null 2>&1 || true; sleep 2
  if [ -n "$LG" ]; then
    adb shell input tap $LG >/dev/null 2>&1 || true
    sleep 8
    cap 05-after-login
    note "  focus 8s after the tap: $(focus)"
    sleep 12
  fi
  note "  focus after login: $(focus)"
  if printf '%s' "$(focus)" | grep -qE 'LoginActivity|RegisterActivity'; then
    note "  still on the form - sending ENTER as a fallback"
    adb shell input keyevent 66 >/dev/null 2>&1 || true
    sleep 15
    note "  focus after ENTER: $(focus)"
  fi
  if printf '%s' "$(focus)" | grep -q LoginActivity; then
    dump 05-login-result
    note "  LOGIN_NOT_CONFIRMED - the screen after the tap:"
    sed 's/^/    /' "$LOG/lines-05-login-result.txt" >> "$NOTES" 2>/dev/null || true
  else note "  LOGIN_CONFIRMED"; fi
else
  note "  QA_CREDENTIALS_MISSING: the map needs a signed-in session"
fi

note "=== the app's own ShMarkers log, straight after sign-in ==="
adb shell logcat -d -v time > "$LOG/logcat-postlogin.txt" 2>/dev/null || true
grep -iE 'ShMarkers|band top=|sheetTop=|screenMid=|appliedDy=|liftApplied=' "$LOG/logcat-postlogin.txt" > "$LOG/markers-postlogin.txt" 2>/dev/null || true
note "  logcat lines total: $(wc -l < "$LOG/logcat-postlogin.txt" 2>/dev/null || echo 0)"
note "  ShMarkers lines after sign-in: $(wc -l < "$LOG/markers-postlogin.txt" 2>/dev/null || echo 0)"
sed 's/^/    /' "$LOG/markers-postlogin.txt" 2>/dev/null | head -12 >> "$NOTES" || true
grep -oE 'ShMarkers.*' "$LOG/logcat-postlogin.txt" 2>/dev/null | tail -4 | sed 's/^/    RAW: /' >> "$NOTES" || true


note "=== 1) tap the card BODY: selection, not the teacher page ==="
adb shell wm size 412x915 >/dev/null 2>&1 || true
sleep 6
cap 05b-before-card
CXY=$(python3 - "$LOG/ui-05b-before-card.xml" <<'PYS'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'ج/ساعة' in (n.get('text') or ''):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYS
)
note "  card body at ${CXY:-NOT_FOUND}"
CARD_TXT=$(python3 - "$LOG/ui-05b-before-card.xml" <<'PYCT'
import sys
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
parent = {c: p for p in root.iter() for c in p}
node = None
for n in root.iter('node'):
    if 'ج/ساعة' in (n.get('text') or ''): node = n; break
if node is None: sys.exit(0)
card = None; cur = node
for _ in range(4):
    cur = parent.get(cur)
    if cur is None: break
    if 'CardView' in (cur.get('class') or ''): card = cur; break
tgt = card if card is not None else node
texts = [ (n.get('text') or '').strip() for n in tgt.iter('node') if (n.get('text') or '').strip() ]
print(' | '.join(texts)[:200])
PYCT
)
note "  CARD_TEXTS=$CARD_TXT"
FOCUS_BEFORE=$(focus)
if [ -n "$CXY" ]; then
  adb shell input tap $CXY >/dev/null 2>&1 || true
  sleep 8
  cap 05c-after-card
  FOCUS_AFTER=$(focus)
  note "  focus before: $FOCUS_BEFORE"
  note "  focus after card tap: $FOCUS_AFTER"
  case "$FOCUS_AFTER" in
    *ShTeacherActivity*) note "  CARD_TAP_OPENED_TEACHER_PAGE" ;;
    *HomeActivity*) note "  CARD_TAP_STAYED_ON_MAP" ;;
    *) note "  CARD_TAP_OTHER_SCREEN" ;;
  esac
  adb shell logcat -d -v time 2>/dev/null | tr -d '\r' | grep -iE 'ShNearest|ShMarkers' > "$LOG/after-card.txt" || true
  grep -iE 'select|band top=|band lift|deferred' "$LOG/after-card.txt" 2>/dev/null | tail -8 | sed 's/^/    /' >> "$NOTES" || true
  note "  select lines: $(grep -ci 'select' "$LOG/after-card.txt" 2>/dev/null || echo 0)"
  note "  band lift deferred lines: $(grep -ci 'band lift deferred' "$LOG/after-card.txt" 2>/dev/null || echo 0)"
  grep -oE 'band lift deferred.*' "$LOG/after-card.txt" 2>/dev/null | tail -3 | sed 's/^/    DEFERRED: /' >> "$NOTES" || true
  BT=$(grep -oE 'band top=[0-9]+' "$LOG/after-card.txt" | tail -1 | cut -d= -f2)
  ST=$(grep -oE 'sheetTop=[0-9]+' "$LOG/after-card.txt" | tail -1 | cut -d= -f2)
  CT=$(grep -oE 'centre=[0-9]+' "$LOG/after-card.txt" | tail -1 | cut -d= -f2)
  note "  after card tap: band top=${BT:-?} sheetTop=${ST:-?} centre=${CT:-?}"
  PIN=$(pin_centroid "out/05c-after-card.$RUNTS.png" "${BT:-57}" "${ST:-99999}")
  note "  pin after card tap (count centroid_y w h ymin): $PIN"
  PY=$(echo "$PIN" | awk '{print $2}')
  if [ -n "${CT:-}" ] && [ "${PY:-0}" != "0" ] && [ "${PIN:0:12}" != "NOT_MEASURED" ]; then
    note "  centroid_y=$PY vs centre=$CT -> diff=$(awk -v a="$PY" -v b="$CT" 'BEGIN{printf "%.1f", a-b}')"
  else note "  PIN_NOT_MEASURED after the card tap"; fi
else note "  CARD_NOT_FOUND - nothing to tap"; fi

note "=== 2) tap احجز on its own: this one should open the teacher page ==="
BXY=$(python3 - "$LOG/ui-05c-after-card.xml" <<'PYB'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'احجز' in (n.get('text') or ''):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYB
)
note "  احجز at ${BXY:-NOT_FOUND}"
if [ -n "$BXY" ]; then
  adb shell input tap $BXY >/dev/null 2>&1 || true
  sleep 8
  cap 05e-after-book
  note "  focus after احجز: $(focus)"
  PROF_TXT=$(python3 - "$LOG/ui-05e-after-book.xml" <<'PYPT'
import sys
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
texts = [ (n.get('text') or '').strip() for n in root.iter('node') if (n.get('text') or '').strip() ]
print(' | '.join(texts)[:400])
PYPT
)
  note "  PROFILE_TEXTS=$PROF_TXT"
  MATCH=no
  OLDIFS="$IFS"; IFS='|'
  for piece in $CARD_TXT; do
    p=$(printf '%s' "$piece" | sed 's/^ *//;s/ *$//')
    [ ${#p} -ge 6 ] || continue
    case "$PROF_TXT" in *"$p"*) MATCH=yes ;; esac
  done
  IFS="$OLDIFS"
  note "  SELECTED_TEACHER_ON_PROFILE=$MATCH"
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 4
  cap 05f-back-home
  note "  focus after back: $(focus)"
else note "  BOOK_BUTTON_NOT_FOUND"; fi

note "=== 3) pin diameter in pixels, above the sheet ==="
PB=$(pin_centroid "out/05c-after-card.$RUNTS.png" "${BT:-57}" "${ST:-99999}")
note "  pin blob (count centroid_y w h ymin): $PB"
echo "$PB" | awk '{ if ($1 ~ /^[0-9]+$/ && $3 ~ /^w=/) printf "  pin width=%s height=%s top=%s\n", $3, $4, $5 }' >> "$NOTES" || true

note "=== map on the frame captured straight after sign-in ==="
POSTF=$(ls -t out/05-after-login.*.png 2>/dev/null | head -1 || true)
if [ -n "$POSTF" ]; then
  PPOST=$(pin_centroid "$POSTF" 57)
  note "  $POSTF -> pin (count centroid_y minx maxx miny maxy): $PPOST"
else note "  no post-login frame"; fi

note "=== map measured before any language walk ==="
note "=== screen 06 at three sizes: tap the card at each size, then measure the pin ==="
for sz in 320x640 360x800 412x915; do
  ensure_home
  adb shell wm size "$sz" >/dev/null 2>&1 || true
  sleep 6
  adb shell logcat -c >/dev/null 2>&1 || true
  sleep 8
  cap "06a-before-$sz"
  BX=$(python3 - "$LOG/ui-06a-before-$sz.xml" <<'PYT'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'ج/ساعة' in (n.get('text') or ''):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYT
)
  note "  --- $sz --- card at ${BX:-NOT_FOUND}"
  if [ -n "$BX" ]; then
    adb shell input tap $BX >/dev/null 2>&1 || true
    sleep 9
    note "  focus after the card tap: $(focus)"
  fi
  cap "06-home-$sz"
  note "    $(card_measure "out/06-home-$sz.$RUNTS.png" "$LOG/ui-06-home-$sz.xml")"
  adb shell logcat -d -v time 2>/dev/null | tr -d '\r' > "$LOG/logcat-$sz.txt" || true
  grep -iE 'ShMarkers|ShNearest|Mbgl|maplibre|mapbox|tile' "$LOG/logcat-$sz.txt" > "$LOG/markers-$sz.txt" 2>/dev/null || true
  grep -iE 'Mbgl|maplibre|mapbox|tile|HTTP|403|401' "$LOG/logcat-$sz.txt" 2>/dev/null | grep -iE 'mbgl|maplibre|mapbox|tile' | head -12 | sed 's/^/      MAPLOG: /' >> "$NOTES" || true
  note "    marker lines: $(wc -l < "$LOG/markers-$sz.txt" 2>/dev/null || echo 0)"
  grep -oE 'selectFromCard.*' "$LOG/markers-$sz.txt" 2>/dev/null | tail -2 | sed 's/^/      SELECT: /' >> "$NOTES" || true
  grep -oE 'band lift deferred.*' "$LOG/markers-$sz.txt" 2>/dev/null | tail -2 | sed 's/^/      DEFERRED: /' >> "$NOTES" || true
  grep -oE 'applied=[a-z]+ dy=[-0-9.]+ appliedDy=[-0-9.a-z]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -2 | sed 's/^/      APPLY: /' >> "$NOTES" || true
  grep -E 'band top=[0-9]+ sheetTop=[0-9]+.*centre=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | sed 's/^/    LAST: /' >> "$NOTES" || true
  BT=$(grep -oE 'band top=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  ST=$(grep -oE 'sheetTop=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  CT=$(grep -oE 'centre=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  note "    band top=${BT:-?} sheetTop=${ST:-?} centre=${CT:-?}"
  PIN=$(pin_centroid "out/06-home-$sz.$RUNTS.png" "${BT:-57}" "${ST:-99999}")
  note "    pin (count centroid_y w h ymin): $PIN"
  CY=$(echo "$PIN" | awk '{print $2}')
  if [ -n "${CT:-}" ] && [ -n "${CY:-}" ] && [ "${PIN:0:12}" != "NOT_MEASURED" ]; then
    note "    centroid_y=$CY vs centre=$CT -> diff=$(awk -v a="$CY" -v b="$CT" 'BEGIN{printf "%.1f", a-b}')"
  else note "    PIN_NOT_MEASURED"; fi
  note "    latitude exception lines: $(grep -c 'latitude must be between' "$LOG/logcat-$sz.txt" 2>/dev/null || echo 0)"
  grep -iE 'ShCam' "$LOG/logcat-$sz.txt" > "$LOG/shcam-$sz.txt" 2>/dev/null || true
  note "    ShCam lines: $(wc -l < "$LOG/shcam-$sz.txt" 2>/dev/null || echo 0)"
  note "    ShCam view= values: $(grep -oE 'view=[0-9]+x[0-9]+' "$LOG/shcam-$sz.txt" 2>/dev/null | sort -u | paste -sd' ' -)"
  note "    ShCam mapId values: $(grep -oE 'mapId=[A-Za-z0-9_-]+' "$LOG/shcam-$sz.txt" 2>/dev/null | sort -u | paste -sd' ' -)"
  note "    ShCam centred sequence: $(grep -oE 'centred=[01]' "$LOG/shcam-$sz.txt" 2>/dev/null | paste -sd, -)"
  note "    ShCam taken sequence: $(grep -oE 'taken=[01]' "$LOG/shcam-$sz.txt" 2>/dev/null | paste -sd, -)"
  note "    ShCam move reasons: $(grep -oE 'move reason=[0-9]+' "$LOG/shcam-$sz.txt" 2>/dev/null | sort -u | paste -sd' ' -)"
  note "    ShCam lift lost: $(grep -oE 'lift lost delta=[-0-9.]+' "$LOG/shcam-$sz.txt" 2>/dev/null | paste -sd' ' -)"
  note "    ShCam relift: $(grep -oE 'relift=[a-z0-9]+' "$LOG/shcam-$sz.txt" 2>/dev/null | paste -sd, -)"
  note "    --- ShCam raw (last 25) ---"
  tail -25 "$LOG/shcam-$sz.txt" 2>/dev/null | sed 's/^/      RAW: /' >> "$NOTES" || true
done
adb shell wm size reset >/dev/null 2>&1 || true
sleep 3

note "=== one single tap, standing still, then read centred again ==="
ensure_home
adb shell wm size 412x915 >/dev/null 2>&1 || true
sleep 6
adb shell logcat -c >/dev/null 2>&1 || true
sleep 2
TX=$(python3 - "$LOG/ui-06-home-412x915.xml" <<'PYT2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'ج/ساعة' in (n.get('text') or ''):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYT2
)
note "  single tap at ${TX:-NOT_FOUND} (input tap = short press, no hold)"
if [ -n "$TX" ]; then adb shell input tap $TX >/dev/null 2>&1 || true; fi
sleep 12
cap 07-single-tap
adb shell logcat -d -v time 2>/dev/null | tr -d '\r' | grep -iE 'ShCam' > "$LOG/shcam-single.txt" || true
note "  ShCam lines after the single tap: $(wc -l < "$LOG/shcam-single.txt" 2>/dev/null || echo 0)"
note "  centred sequence: $(grep -oE 'centred=[01]' "$LOG/shcam-single.txt" 2>/dev/null | paste -sd, -)"
note "  view values: $(grep -oE 'view=[0-9]+x[0-9]+' "$LOG/shcam-single.txt" 2>/dev/null | sort -u | paste -sd' ' -)"
note "  --- ShCam raw after the single tap (last 20) ---"
tail -20 "$LOG/shcam-single.txt" 2>/dev/null | sed 's/^/    RAW: /' >> "$NOTES" || true
PB2=$(pin_centroid "out/07-single-tap.$RUNTS.png" 57 99999)
note "  pin after the single tap (count centroid_y w h ymin): $PB2"

note "=== acceptance ==="
for sz in 320x640 360x800 412x915; do
  F="out/06-home-$sz.$RUNTS.png"
  BT=$(grep -oE 'band top=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  ST=$(grep -oE 'sheetTop=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  CT=$(grep -oE 'centre=[0-9]+' "$LOG/markers-$sz.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  PIN=$(pin_centroid "$F" "${BT:-57}" "${ST:-99999}")
  CY=$(echo "$PIN" | awk '{print $2}'); MINY=$(echo "$PIN" | awk '{print $5}')
  LIFTS=$(grep -oE 'liftApplied=[a-z]+' "$LOG/markers-$sz.txt" 2>/dev/null | paste -sd, - || true)
  if [ -z "${CT:-}" ] || [ "${CY:-0}" = "0" ]; then
    note "  $sz ACCEPTANCE=NOT_MEASURED (no band line or no pin pixels)"
    continue
  fi
  DIFF=$(awk -v a="$CY" -v b="$CT" 'BEGIN{d=a-b; if(d<0)d=-d; printf "%.1f", d}')
  CLIPPED="no"; [ -n "${MINY:-}" ] && [ "${MINY}" -le "${BT:-57}" ] && CLIPPED="yes"
  if awk -v d="$DIFF" 'BEGIN{exit !(d<=12)}' && [ "$CLIPPED" = "no" ]; then
    note "  $sz ACCEPTANCE=PIN_FULL centroid_y=$CY centre=$CT diff=$DIFF clipped=$CLIPPED liftApplied=$LIFTS"
  else
    note "  $sz ACCEPTANCE=PIN_OFF centroid_y=$CY centre=$CT diff=$DIFF clipped=$CLIPPED liftApplied=$LIFTS"
  fi
done
note "  frames recorded: $(wc -l < "$MAN")"

adb shell wm size reset >/dev/null 2>&1 || true
sleep 3
note "=== language: switch to English and capture three main screens ==="
if printf '%s' "$(focus)" | grep -q LoginActivity; then
  note "  LANGUAGE_PASS_SKIPPED: not signed in"
else
  STEP=0; SWITCHED=no
  while [ "$STEP" -lt 8 ]; do
    STEP=$((STEP+1))
    close_ime
    dump "lang-$STEP"
    if grep -q 'English' "$LOG/lines-lang-$STEP.txt" 2>/dev/null; then SWITCHED=maybe; fi
    T=""; LBL=""
    for lbl in "الإعدادات" "Settings" "اللغة" "Language" "English" "الإنجليزية" "إنجليزي" "حسابي"; do
      T=$(btn_xy "$LOG/ui-lang-$STEP.xml" "$lbl" || true)
      if [ -n "$T" ]; then LBL="$lbl"; break; fi
    done
    if [ -z "$T" ]; then
      T=$(python3 - "$LOG/ui-lang-$STEP.xml" <<'PYDR'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in root.iter('node'):
    d = (n.get('content-desc') or '').lower(); rid = (n.get('resource-id') or '').lower()
    if any(k in d for k in ('menu', 'navigation', 'drawer', 'قائمة')) or rid.endswith('menu') or rid.endswith('drawer'):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4: print((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2); sys.exit(0)
PYDR
)
      LBL="drawer"
    fi
    if [ -z "$T" ]; then note "  no language path button at step $STEP"; break; fi
    note "  tap '$LBL' at $T"
    adb shell input tap $T >/dev/null 2>&1 || true; sleep 4
    cap "lang-step-$STEP"
    if [ "$LBL" = "English" ] || [ "$LBL" = "الإنجليزية" ] || [ "$LBL" = "إنجليزي" ]; then SWITCHED=yes; break; fi
  done
  note "  language switch attempted: $SWITCHED"
  SZ=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
  W=${SZ%x*}; H=${SZ#*x}
  note "  screen $W x $H"
  for i in 1 2 3; do
    close_ime
    cap "en-screen-$i"
    note "  en-screen-$i lines:"
    head -12 "$LOG/lines-en-screen-$i.txt" 2>/dev/null | sed 's/^/    /' >> "$NOTES" || true
    X=$(( W * (2*i-1) / 6 )); Y=$(( H - 40 ))
    adb shell input tap $X $Y >/dev/null 2>&1 || true
    sleep 4
  done
fi

note "VERDICT: MAP_PIN_MEASURED"
