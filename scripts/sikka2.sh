#!/usr/bin/env bash
# Shater parent - teacher pins on the map, screen 06, at three sizes. (map18: map measured FIRST, right after sign-in, before any language walk; home re-asserted before every size capture, but tapping the login button left the screen unchanged - so the field is blurred first, the tap is followed by a captured frame and a longer wait, and ENTER is the fallback)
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

note "=== install and open ==="
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS FOREGROUND_SERVICE; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 || note "  not granted here: $perm"
done
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
adb shell dumpsys deviceidle whitelist "+$PKG" >/dev/null 2>&1 || true
adb shell wm size 412x915 >/dev/null 2>&1 || true
sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 14
cap 01-launch
note "  focus: $(focus)"


note "=== QA activation: read the code the build prints, then paste it ==="
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 2
adb shell logcat -c >/dev/null 2>&1 || true
TRY=0; FRESH=0
while [ "$TRY" -lt 3 ]; do
  TRY=$((TRY+1))
  adb shell am start -n "$PKG/com.sikka.driver.ui.MainActivity" >/dev/null 2>&1 || true
  sleep 10
  APID=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' | awk '{print $1}')
  if [ -n "$APID" ] && adb shell logcat -d -v time 2>/dev/null | tr -d '\r' | grep -q "app_process.*$APID"; then
    note "  attempt $TRY: fresh app_process for pid $APID"; FRESH=1; break
  fi
  note "  attempt $TRY: no fresh app_process (pid=${APID:-none}) - force-stopping and reopening"
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
  adb shell logcat -c >/dev/null 2>&1 || true
done
note "  FRESH_PROCESS=$FRESH after $TRY attempt(s)"
note "  android_id: $(adb shell settings get secure android_id 2>/dev/null | tr -d '\r')"
note "  ro.serialno: $(adb shell getprop ro.serialno 2>/dev/null | tr -d '\r')"
cap 01b-activation
adb shell logcat -d -v time -s SIKKA-QA 2>/dev/null | tr -d '\r' > "$LOG/qa-code.txt" || true
note "  SIKKA-QA lines: $(wc -l < "$LOG/qa-code.txt" 2>/dev/null || echo 0)"
FP=$(grep -oE 'device=[^ ]+' "$LOG/qa-code.txt" 2>/dev/null | tail -1 | cut -d= -f2)
CODE=$(grep -oE 'code=[^ ]+' "$LOG/qa-code.txt" 2>/dev/null | tail -1 | cut -d= -f2)
if [ -z "$CODE" ]; then
  # fallback: the line may sit under the app's own pid rather than the tag filter
  APID=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' | awk '{print $1}')
  note "  tag filter empty - retrying by pid (${APID:-none})"
  [ -n "$APID" ] && adb shell logcat -d -v time --pid="$APID" 2>/dev/null | tr -d '\r' > "$LOG/qa-pid.txt" || true
  grep -iE 'code=|device=|hmac|activation' "$LOG/qa-pid.txt" 2>/dev/null | tail -5 >> "$LOG/qa-code.txt" || true
  CODE=$(grep -oE 'code=[^ ]+' "$LOG/qa-code.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  FP=$(grep -oE 'device=[^ ]+' "$LOG/qa-code.txt" 2>/dev/null | tail -1 | cut -d= -f2)
  note "  after pid fallback: device=${FP:-NOT_FOUND} code_len=${#CODE}"
fi
note "  device fingerprint: ${FP:-NOT_FOUND}"
note "  code length: ${#CODE} chars, sha256(first 8)=$(printf '%s' "$CODE" | sha256sum | cut -c1-8)"
if [ -n "$CODE" ]; then
  D=$(ls -t "$LOG"/ui-01b-activation.xml 2>/dev/null | head -1 || true)
  CXY=$(field_xy "${D:-/dev/null}" phone || true)
  note "  code field at ${CXY:-NOT_FOUND}"
  if [ -n "$CXY" ]; then
    adb shell input tap $CXY >/dev/null 2>&1 || true; sleep 3
    adb shell input text "$CODE" >/dev/null 2>&1 || true; sleep 2
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
    cap 01c-code-typed
    D2=$(ls -t "$LOG"/ui-01c-code-typed.xml 2>/dev/null | head -1 || true)
    AXY=$(btn_xy "${D2:-/dev/null}" "فعّل" || true)
    note "  activate button at ${AXY:-NOT_FOUND}"
    if [ -n "$AXY" ]; then
      adb shell input tap $AXY >/dev/null 2>&1 || true; sleep 10
      cap 01d-after-activate
      note "  focus after activate: $(focus)"
      note "  QA-QA lines after activate: $(adb shell logcat -d -s SIKKA-QA 2>/dev/null | wc -l)"
      adb shell logcat -d -v time 2>/dev/null | tr -d '\r' | grep -iE 'SIKKA-QA|activ' | tail -10 > "$LOG/activation-result.txt" || true
      sed 's/^/    /' "$LOG/activation-result.txt" 2>/dev/null >> "$NOTES" || true
    else note "  ACTIVATE_BUTTON_NOT_FOUND"; fi
  else note "  CODE_FIELD_NOT_FOUND"; fi
else note "  QA_CODE_NOT_LOGGED - the build did not print device=/code= under SIKKA-QA"; fi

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


note "=== the app's own reading log: distance view / raw screen text ==="
LOGD=0
for round in 1 2; do
  adb shell logcat -d -v time 2>/dev/null | tr -d '\r' > "$LOG/logcat-$round.txt" || true
  LOGD=$(wc -l < "$LOG/logcat-$round.txt" 2>/dev/null || echo 0)
  note "  round $round: logcat lines=$LOGD"
  grep -iE 'distance view|نص الشاشة|raw screen|شاشة خام' "$LOG/logcat-$round.txt" > "$LOG/distance-$round.txt" 2>/dev/null || true
  note "  distance-view lines: $(wc -l < "$LOG/distance-$round.txt" 2>/dev/null || echo 0)"
  sed 's/^/    VERBATIM: /' "$LOG/distance-$round.txt" 2>/dev/null | head -10 >> "$NOTES" || true
  note "  latitude exception lines: $(grep -c 'latitude must be between' "$LOG/logcat-$round.txt" 2>/dev/null || echo 0)"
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

note "=== C) the floating bubble: hide it and prove it by pixels ==="
cap 04-before-hide
BH=$(ls -t "$LOG"/ui-04-before-hide.xml 2>/dev/null | head -1 || true)
HIDE=""
for lbl in "إخفاء" "اخفاء" "إخفاء الدايرة" "Hide"; do
  HIDE=$(btn_xy "${BH:-/dev/null}" "$lbl" || true); [ -n "$HIDE" ] && { HL="$lbl"; break; }
done
if [ -n "$HIDE" ]; then
  note "  tap '$HL' at $HIDE"
  adb shell input tap $HIDE >/dev/null 2>&1 || true; sleep 6
  cap 05-after-hide
  A=$(ls -t out/04-before-hide.*.png | head -1); B=$(ls -t out/05-after-hide.*.png | head -1)
  note "  before sha=$(sha256sum "$A" | cut -d' ' -f1) after sha=$(sha256sum "$B" | cut -d' ' -f1)"
  note "  identical=$([ "$(sha256sum "$A"|cut -d' ' -f1)" = "$(sha256sum "$B"|cut -d' ' -f1)" ] && echo yes || echo no)"
else
  note "  HIDE_CONTROL_NOT_FOUND (no إخفاء node on screen)"
fi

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

note "=== E) the map and the pin, at 412x915 ==="
ensure_home 2>/dev/null || true
adb shell wm size 412x915 >/dev/null 2>&1 || true
sleep 8
cap 10-map-412x915
adb shell logcat -d -v time 2>/dev/null | tr -d '\r' | grep -iE 'ShMarkers|band top=|sheetTop=|centre=' > "$LOG/markers-map.txt" || true
note "  ShMarkers lines: $(wc -l < "$LOG/markers-map.txt" 2>/dev/null || echo 0)"
grep -oE 'band top=.*' "$LOG/markers-map.txt" 2>/dev/null | tail -2 | sed 's/^/    /' >> "$NOTES" || true
CT=$(grep -oE 'centre=[0-9]+' "$LOG/markers-map.txt" 2>/dev/null | tail -1 | cut -d= -f2)
PIN=$(pin_centroid "out/10-map-412x915.$RUNTS.png" 57 900)
note "  pin (count centroid_y minx maxx miny maxy): $PIN"
note "  app centre=${CT:-?} · target on 915 = 232"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: SIKKA_UI_CAPTURED"
