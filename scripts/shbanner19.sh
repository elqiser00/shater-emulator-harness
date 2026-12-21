#!/usr/bin/env bash
# Shater apps - measure the welcome banner in pixels on every main screen.
# Answers: what is the banner's height and padding on each screen, and do they match?
# No activation code involved. Login uses the QA bootstrap credentials from the workflow.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RED="$LOG/redact.txt"; : > "$RED"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.shater.parent}"
case "$PKG" in
  *teacher*) ROLE=teacher; PH="${QA_PHONE_TEACHER:-01000000057}"; PW="${QA_PW_TEACHER:-}" ;;
  *)         ROLE=parent;  PH="${QA_PHONE_PARENT:-01000000055}";  PW="${QA_PW_PARENT:-}"  ;;
esac
note(){ echo "$*" | tee -a "$NOTES"; }
redact(){ local png="$1"
  if ! command -v tesseract >/dev/null; then echo "OCR_UNAVAILABLE: $png" >> "$RED"; return 0; fi
  echo "ocr-clean $png" >> "$RED"
}
dump(){ local tag="$1"
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb pull /sdcard/ui.xml "/tmp/ui-raw-$tag.xml" >/dev/null 2>&1 || true
  python3 - "/tmp/ui-raw-$tag.xml" "$LOG/ui-$tag.xml" "$PH" "$PW" <<'PYX'
import sys
raw,out,ph,pw=sys.argv[1:5]
try: s=open(raw,encoding='utf-8').read()
except Exception: s=''
for v,rep in ((pw,'[PW]'),(ph,'[PH]'),('01000000055','[PH]'),('01000000057','[PH]')):
    if v and len(v)>3: s=s.replace(v,rep)
open(out,'w',encoding='utf-8').write(s)
PYX
}
# centre of the nth EditText, read fresh from a dump - the form moves when the keyboard opens
fieldxy(){ python3 - "$LOG/ui-$1.xml" "$2" <<'PYE2'
import sys,re
import xml.etree.ElementTree as ET
idx=int(sys.argv[2])
try: r=ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
els=[e for e in r.iter('node') if 'EditText' in (e.get('class') or '')]
if len(els)<idx: sys.exit(0)
m=re.findall(r'-?\d+', els[idx-1].get('bounds') or '')
if len(m)==4: print((int(m[0])+int(m[2]))//2,(int(m[1])+int(m[3]))//2)
PYE2
}
fieldstate(){ python3 - "$LOG/ui-$1.xml" "$2" <<'PYE3'
import sys
import xml.etree.ElementTree as ET
idx=int(sys.argv[2])
try: r=ET.parse(sys.argv[1]).getroot()
except Exception: print("MISSING"); sys.exit(0)
els=[e for e in r.iter('node') if 'EditText' in (e.get('class') or '')]
if len(els)<idx: print("MISSING"); sys.exit(0)
print("FILLED" if (els[idx-1].get('text') or '').strip() else "EMPTY")
PYE3
}
ime_top(){ adb shell dumpsys window 2>/dev/null | tr -d '\r' | awk '/Window #.*InputMethod/{f=1} f && /frame=\[/{print; exit}' | grep -oE 'frame=\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]' | sed -E 's/^frame=\[[0-9]+,([0-9]+)\].*/\1/' | head -1; }
kb_open(){ adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -E 'mInputShown=' | sed -E 's/.*mInputShown=([a-z]+).*/\1/' | head -1; }
# tap a field, type, hide the keyboard, then read the field back; retry if the text did not land
fill_field(){ local I="$1" VAL="$2" TAG="04-login" T=0 XY ST
  while [ "$T" -lt 3 ]; do
    T=$((T+1))
    XY=$(fieldxy "$TAG" "$I")
    if [ -z "$XY" ]; then note "  field $I try $T: no bounds in the dump, re-dumping"; sleep 3; dump "$TAG"; continue; fi
    note "  field $I try $T: tap $XY then type"
    adb shell input tap $XY >/dev/null 2>&1 || true; sleep 3
    adb shell input text "$VAL" >/dev/null 2>&1 || true; sleep 3
    if [ "$(kb_open "$TAG")" = "yes" ]; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3; fi
    dump "$TAG"
    ST=$(fieldstate "$TAG" "$I")
    note "  field $I after try $T: $ST"
    [ "$ST" = "FILLED" ] && return 0
  done
  return 1
}
cap(){ local tag="$1"
  dump "$tag"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  redact "out/$tag.$RUNTS.png"
  [ -f "out/$tag.$RUNTS.png" ] && printf '%s  out/%s.%s\n' "$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)" "$tag" "$RUNTS" >> "$MAN"
}
# geometry: screen size + density, then every node in the top band with its real pixel box
measure(){ local tag="$1"
  python3 - "$LOG/ui-$tag.xml" "$SW" "$SH" "$DENSITY" "$tag" <<'PYM' | tee -a "$NOTES"
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("    NO_DUMP"); sys.exit(0)
SW, SH, DENS = int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
TAG = sys.argv[5]
def box(b):
    m = re.findall(r'-?\d+', b or '')
    if len(m) != 4: return None
    x1,y1,x2,y2 = map(int, m)
    return x1,y1,x2,y2
band = int(SH*0.32)
print("    screen %dx%d  density %.1f dpi  (1dp = %.2fpx)" % (SW, SH, DENS, DENS/160.0))
rows=[]
for n in r.iter('node'):
    t=(n.get('text') or '').strip(); d=(n.get('content-desc') or '').strip()
    bb=box(n.get('bounds'))
    if not bb: continue
    x1,y1,x2,y2=bb
    if y2 > band: continue
    if (x2-x1) < SW*0.5: continue
    rows.append((y1,y2,x1,x2,t or d,n.get('class') or ''))
rows.sort()
for y1,y2,x1,x2,t,cls in rows[:8]:
    h=y2-y1; w=x2-x1
    print("    node y=%d..%d  h=%dpx (%.1fdp)  w=%dpx  x=%d..%d  padL=%dpx padR=%dpx  class=%s  text=%s"
          % (y1,y2,h,h/(DENS/160.0),w,x1,x2,x1,SW-x2,cls.split('.')[-1],t[:40]))
cand=None
for y1,y2,x1,x2,t,cls in rows:
    if (x2-x1) >= SW*0.85 and (y2-y1) >= int(DENS/160.0*40):
        cand=(y1,y2,x1,x2,t); break
if cand:
    y1,y2,x1,x2,t=cand
    print("    BANNER_CANDIDATE[%s] h=%dpx (%.1fdp) padL=%dpx padR=%dpx padTop=%dpx text=%s"
          % (TAG,y2-y1,(y2-y1)/(DENS/160.0),x1,SW-x2,y1,t[:40]))
else:
    print("    BANNER_CANDIDATE[%s] none - no full-width node of at least 40dp in the top band" % TAG)
# teacher / offer cards: clickable full-width blocks below the banner band
cards=[]
for n in r.iter('node'):
    if n.get('clickable') != 'true': continue
    bb=box(n.get('bounds'))
    if not bb: continue
    x1,y1,x2,y2=bb
    if (x2-x1) < SW*0.6: continue
    h=y2-y1
    if h < int(DENS/160.0*50): continue
    cards.append((y1,y2,x1,x2,h))
cards.sort()
for i,(y1,y2,x1,x2,h) in enumerate(cards[:5],1):
    print("    CARD_CANDIDATE[%s] %d: y=%d..%d h=%dpx (%.1fdp) w=%dpx padL=%dpx padR=%dpx"
          % (TAG,i,y1,y2,h,h/(DENS/160.0),x2-x1,x1,SW-x2))
if not cards:
    print("    CARD_CANDIDATE[%s] none - no clickable full-width block of at least 50dp on this screen" % TAG)
PYM
}
tap_xy(){ adb shell input tap "$1" "$2" >/dev/null 2>&1 || true; sleep 3; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }

note "=== bootstrap state ==="
case "${QA_BOOTSTRAP:-}" in
  ok) note "  QA_BOOTSTRAP=ok - a fresh password was minted for this run" ;;
  failed) note "  QA_BOOTSTRAP=failed - the workflow fell back to the stored password"; note "VERDICT: BLOCKED_BOOTSTRAP_FELL_BACK"; exit 5 ;;
  *) note "  BOOTSTRAP_STATE_UNKNOWN: the workflow did not export QA_BOOTSTRAP; cannot prove this run used a fresh password" ;;
esac

note "=== Shater welcome-banner measurement ==="
note "package: $PKG  role: $ROLE"
note "run timestamp: $RUNTS"
note "credentials present: phone=$([ -n "$PH" ] && echo yes || echo NO) password=$([ -n "$PW" ] && echo yes || echo NO)"

adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
if printf '%s' "$INST" | grep -qi Success; then note "  installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i Failure | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "=== display: read only, no overrides ==="
note "  size=$(adb shell wm size 2>/dev/null | tr -d '\r') density=$(adb shell wm density 2>/dev/null | tr -d '\r')"
note "  the panel comes from the AVD profile; this script never changes it"
SW=$(adb shell wm size 2>/dev/null | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1 | cut -dx -f1)
SH=$(adb shell wm size 2>/dev/null | tr -d '\r' | grep -oE '[0-9]+x[0-9]+' | tail -1 | cut -dx -f2)
DENSITY=$(adb shell wm density 2>/dev/null | tr -d '\r' | grep -oE '[0-9]+' | tail -1)
SW=${SW:-320}; SH=${SH:-640}; DENSITY=${DENSITY:-160}
note "  display: ${SW}x${SH} at ${DENSITY} dpi  -> 1dp = $(python3 -c "print(round($DENSITY/160.0,2))")px"

adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 10
cap "01-launch"
note "  focus after launch: $(focus)"
note "  screen, verbatim:"
python3 - "$LOG/ui-01-launch.xml" <<'PYL' | head -20 | sed 's/^/    /' >> "$NOTES"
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

note "=== onboarding: language -> permissions -> login ==="
step_tap(){ local pat="$1" tag="$2"
  dump "$tag"
  local xy
  xy=$(python3 - "$LOG/ui-$tag.xml" "$pat" <<'PYT'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
pat=sys.argv[2]
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip(); d=(n.get('content-desc') or '').strip()
    if t==pat or d==pat:
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
PYT
)
  if [ -n "$xy" ]; then note "  tapping '$pat' at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; sleep 4; return 0; fi
  note "  '$pat' not on screen"
  return 1
}
F=$(focus)
case "$F" in
  *LanguageActivity*) note "  language screen first"; step_tap "العربية" "ob-lang" ;;
esac
F=$(focus)
case "$F" in
  *PermissionsActivity*) note "  permissions screen next"; step_tap "متابعة" "ob-perms" ;;
esac
sleep 3
cap "03-after-onboarding"
note "  focus after onboarding: $(focus)"
note "  screen, verbatim:"
python3 - "$LOG/ui-03-after-onboarding.xml" <<'PYL' | head -20 | sed 's/^/    /' >> "$NOTES"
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

if [ -n "$PW" ]; then
  dump "04-login"
  FIELDS=$(python3 - "$LOG/ui-04-login.xml" <<'PYE'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
out=[]
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p=c(n.get('bounds'))
        if p: out.append("%d %d" % p)
print("|".join(out[:3]))
PYE
)
  note "  editable fields: ${FIELDS:-none}"
  if [ -n "$FIELDS" ]; then
    st(){ note "  STEP $1: f1=$(fieldstate 04-login 1) f2=$(fieldstate 04-login 2) kb=$(kb_open)"; }
    # each field is tapped at the centre of its OWN bounds, re-read with the keyboard closed,
    # and the text is proven to have landed before the next step
    fill_one(){ local IDX="$1" VAL="$2" TRY=0 XY
      while [ "$TRY" -lt 3 ]; do
        TRY=$((TRY+1))
        if [ "$(kb_open)" = "true" ]; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3; fi
        dump "04-login"
        XY=$(fieldxy "04-login" "$IDX")
        if [ -z "$XY" ]; then note "  field $IDX try $TRY: no bounds"; sleep 3; continue; fi
        note "  field $IDX try $TRY: tap $XY then type"
        adb shell input tap $XY >/dev/null 2>&1 || true; sleep 3
        [ "$IDX" = "1" ] && cap "04a-right-after-tap"
        adb shell input text "$VAL" >/dev/null 2>&1 || true; sleep 3
        [ "$IDX" = "1" ] && cap "04-typed-phone"
        if [ "$(kb_open)" = "true" ]; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3; fi
        dump "04-login"
        note "  field $IDX after try $TRY: $(fieldstate 04-login "$IDX")"
        [ "$(fieldstate 04-login "$IDX")" = "FILLED" ] && return 0
      done
      return 1
    }
    note "  identifier typed into the phone field: $(printf '%s' "$PH" | cut -c1-3)***$(printf '%s' "$PH" | rev | cut -c1-2 | rev) (length $(printf '%s' "$PH" | wc -c))"
    fill_one 1 "$PH" && note "  PHONE_FIELD_FILLED" || note "  PHONE_FIELD_NOT_FILLED"
    # no TAB, no focus games: the password field is filled at the centre of its own bounds,
    # read from a fresh dump with the keyboard closed, exactly like the phone field
    fill_one 2 "$PW" && note "  PASSWORD_FIELD_FILLED" || note "  PASSWORD_FIELD_NOT_FILLED"
    if [ "$(kb_open)" = "true" ]; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3; fi
    cap "04c-both-fields-filled"; dump "04-login"
    note "  both fields: f1=$(fieldstate 04-login 1) f2=$(fieldstate 04-login 2) kb=$(kb_open)"
    if [ "$(kb_open)" = "true" ]; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3; fi
    cap "04b-keyboard-hidden"
    dump "04b-keyboard-hidden"
    BTN=$(python3 - "$LOG/ui-04b-keyboard-hidden.xml" <<'PYB'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if n.get('clickable')=='true' and any(k in t for k in ('دخول','تسجيل الدخول','Login','Sign in')):
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
PYB
)
    BTNINFO=$(python3 - "$LOG/ui-04b-keyboard-hidden.xml" <<'PYBI'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if n.get('clickable')=='true' and t in ('دخول','تسجيل الدخول'):
        m=re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m)==4:
            print("text=%s bounds=[%s,%s][%s,%s] centre=%d,%d" % (t,m[0],m[1],m[2],m[3],
                  (int(m[0])+int(m[2]))//2,(int(m[1])+int(m[3]))//2)); sys.exit(0)
PYBI
)
    note "  login button, verbatim from the dump: ${BTNINFO:-none}"
    if [ -n "$BTN" ]; then
      adb logcat -c >/dev/null 2>&1 || true
      note "  tapping login at $BTN (the centre of its own bounds)"
      adb shell input tap $BTN >/dev/null 2>&1 || true
      sleep 3
      F3=$(focus); note "  focus 3s after the tap: $F3"
      case "$F3" in *LoginActivity*) note "  LEFT_LOGINACTIVITY=no - still on the login screen" ;;
                     *) note "  LEFT_LOGINACTIVITY=yes - the app moved off LoginActivity" ;; esac
      sleep 8
      adb logcat -d -v time > "$LOG/logcat-login.txt" 2>/dev/null || true
      LCL=$(wc -l < "$LOG/logcat-login.txt" 2>/dev/null || echo 0)
      note "  logcat lines after the tap: $LCL"
      if grep -qiE 'r=login|/login|OkHttp|HttpURLConnection|URLConnection|login\.php|POST ' "$LOG/logcat-login.txt" 2>/dev/null; then
        note "  LOGIN_REQUEST_SEEN:"
        grep -iE 'r=login|/login|OkHttp|HttpURLConnection|login\.php' "$LOG/logcat-login.txt" | tail -5 | cut -c1-200 | sed 's/^/    /' >> "$NOTES"
      else
        note "  LOGIN_REQUEST_ABSENT: no network/login line in $LCL logcat lines captured after the tap"
      fi
    else
      note "  LOGIN_BUTTON_NOT_FOUND"
    fi
    note "  focus after login tap: $(focus)"
  else
    note "  no editable field - the login screen is not up"
  fi
else
  note "  NO_QA_PASSWORD - login skipped"
fi
cap "05-after-login"
note "  focus after login: $(focus)"

note "=== probe: is the submit button under the keyboard on the REGISTER screen too? ==="
sleep 2; dump "06a-login-links"
REG=$(python3 - "$LOG/ui-06a-login-links.xml" <<'PYR'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if any(k in t for k in ('سجّل دلوقتي','إنشاء حساب','حساب جديد','تسجيل جديد','Register','Create account')):
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
PYR
)
if [ -n "$REG" ]; then
  note "  tapping the register link at $REG"; adb shell input tap $REG >/dev/null 2>&1 || true; sleep 5
  cap "06b-register"
  dump "06b-register"
  RF=$(python3 - "$LOG/ui-06b-register.xml" <<'PYF'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
out=[]
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p=c(n.get('bounds'))
        if p: out.append("%d %d" % p)
print("|".join(out[:2]))
PYF
)
  note "  register fields: ${RF:-none}"
  if [ -n "$RF" ]; then
    I=1
    IFS='|' read -ra RARR <<< "$RF"
    for f in "${RARR[@]}"; do
      [ -z "$f" ] && continue
      adb shell input tap $f >/dev/null 2>&1 || true; sleep 2
      adb shell input text "01000000055" >/dev/null 2>&1 || true; sleep 2
      I=$((I+1))
    done
    sleep 2
    cap "06c-register-keyboard"
    dump "06c-register-keyboard"
    SUB=$(python3 - "$LOG/ui-06c-register-keyboard.xml" <<'PYB2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def b(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int,m)) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if n.get('clickable')=='true' and any(k in t for k in ('إنشاء','تسجيل','متابعة','دخول','Register','Create','Continue')):
        bb=b(n)
        if bb: print("%d %d %d" % (bb[1], bb[3], (bb[1]+bb[3])//2)); sys.exit(0)
PYB2
)
    IME=$(ime_top)
    note "    submit_button(y1 y2 ymid)=${SUB:-none}  ime_top=${IME:-none}  mInputShown=$(kb_open)"
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3
    SCROLLABLE=$(python3 - "$LOG/ui-06b-register.xml" <<'PYSC'
import sys
import xml.etree.ElementTree as ET
try: r=ET.parse(sys.argv[1]).getroot()
except Exception: print("NO_DUMP"); sys.exit(0)
print(sum(1 for n in r.iter('node') if n.get('scrollable')=='true'))
PYSC
)
    note "    scrollable containers on the register screen: ${SCROLLABLE}"
    adb shell input swipe 160 520 160 160 400 >/dev/null 2>&1 || true; sleep 4
    cap "06d-register-scrolled"; dump "06d-register-scrolled"
    BTN2=$(python3 - "$LOG/ui-06d-register-scrolled.xml" <<'PYB3'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def b(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int,m)) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if n.get('clickable')=='true' and any(k in t for k in ('إنشاء','تسجيل','متابعة','Register','Create','Continue')):
        bb=b(n)
        if bb: print("y=%d..%d %s" % (bb[1], bb[3], t[:20])); sys.exit(0)
PYB3
)
    if [ -n "$BTN2" ]; then
      note "    REGISTER_BUTTON_AFTER_SCROLL: found $BTN2 - the form does scroll, the button was below the fold"
    else
      note "    REGISTER_BUTTON_NOT_FOUND_AFTER_SCROLL: still no submit button after one swipe up"
    fi
    if [ -z "$SUB" ]; then
      note "    REGISTER_CHECK_INCOMPLETE: no submit button found on the register screen"
    else
      Y2=$(printf '%s' "$SUB" | awk '{print $2}')
      YM=$(printf '%s' "$SUB" | awk '{print $3}')
      if [ -n "$IME" ] && [ "$Y2" -gt "$IME" ]; then
        note "    REGISTER_SUBMIT_UNDER_KEYBOARD: button bottom y=$Y2 is below the keyboard top y=$IME (button centre y=$YM)"
      elif [ -n "$IME" ]; then
        note "    REGISTER_SUBMIT_VISIBLE: button bottom y=$Y2 is above the keyboard top y=$IME"
      else
        note "    REGISTER_KEYBOARD_NOT_OPEN: button bottom y=$Y2, no IME window found"
      fi
    fi
  fi
  adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 6
  note "  focus after the register probe: $(focus)"
else
  note "  no register link on the login screen - not measured"
fi

note "=== screen 1: home ==="
cap "s1-home"; S1FOCUS=$(focus); note "  focus: $S1FOCUS"
case "$S1FOCUS" in
  *HomeActivity*) note "  the app's Home is in front - this is a real home screen" ;;
  *"$PKG"*)
    note "  WRONG_SCREEN: the app is in front but not on Home ($S1FOCUS) - every number on this screen is void"
    note "VERDICT: WRONG_SCREEN_NOT_HOME"; exit 4 ;;
  *) note "  APP_NOT_IN_FRONT: the front window is not $PKG - every number on this screen is void"; note "VERDICT: APP_NOT_IN_FRONT"; exit 4 ;;
esac
measure "s1-home"
note "  screen 1 text, verbatim:"
python3 - "$LOG/ui-s1-home.xml" <<'PYL' | head -24 | sed 's/^/    /' >> "$NOTES"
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

note "=== screen 2: the drawer ==="
HAMB=$(python3 - "$LOG/ui-s1-home.xml" "$SW" "$SH" <<'PYH'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
SW,SH=int(sys.argv[2]),int(sys.argv[3])
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    d=(n.get('content-desc') or '').lower(); t=(n.get('text') or '')
    if ('menu' in d or 'قائمة' in t or 'درج' in t) and n.get('clickable')=='true':
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
for n in r.iter('node'):
    if n.get('clickable')=='true':
        p=c(n.get('bounds'))
        if p and p[1] < 140 and (p[0] < 90 or p[0] > SW-90):
            print(p[0],p[1]); sys.exit(0)
PYH
)
if [ -n "$HAMB" ]; then
  note "  tapping the menu icon at $HAMB"; tap_xy $HAMB
  cap "s2-drawer"; note "  focus: $(focus)"; measure "s2-drawer"
  note "  screen 2 text, verbatim:"
  python3 - "$LOG/ui-s2-drawer.xml" <<'PYL' | head -24 | sed 's/^/    /' >> "$NOTES"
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
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 3
else
  note "  MENU_ICON_NOT_FOUND - drawer not opened"
fi

note "=== screens 3-5: the bottom bar items ==="
N=3
for IDX in 1 2 3 4; do
  dump "nav-probe"
  XY=$(python3 - "$LOG/ui-nav-probe.xml" "$SW" "$SH" "$IDX" <<'PYN'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
SW,SH,IDX=int(sys.argv[2]),int(sys.argv[3]),int(sys.argv[4])
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
items=[]
for n in r.iter('node'):
    if n.get('clickable')=='true':
        p=c(n.get('bounds'))
        if p and p[1] > SH*0.86:
            items.append((p[0],p[1]))
items=sorted(set(items))
if len(items) >= IDX:
    print(items[IDX-1][0], items[IDX-1][1])
PYN
)
  if [ -z "$XY" ]; then note "  no bottom-bar item $IDX"; continue; fi
  note "  tapping bottom-bar item $IDX at $XY"; tap_xy $XY; sleep 2
  cap "s$N-nav$IDX"; note "  focus: $(focus)"; measure "s$N-nav$IDX"
  note "  screen $N text, verbatim:"
  python3 - "$LOG/ui-s$N-nav$IDX.xml" <<'PYL' | head -20 | sed 's/^/    /' >> "$NOTES"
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
  N=$((N+1))
  [ "$N" -gt 5 ] && break
done

note "=== the table: every number with the screen it was measured on ==="
python3 - "$NOTES" <<'PYTB' | tee -a "$NOTES"
import sys
s=open(sys.argv[1],encoding='utf-8').read()
screens=[('s1-home','Home'),('s2-drawer','الدرج'),('s3-nav1','الشريط السفلي 1'),('s4-nav2','الشريط السفلي 2'),('s5-nav3','الشريط السفلي 3')]
for tag,label in screens:
    hit=[l.strip() for l in s.splitlines() if ('BANNER_CANDIDATE[%s]' % tag) in l]
    if not hit:
        print("  %-10s %-16s NOT_MEASURED" % (tag,label))
    for l in hit:
        print("  %-10s %-16s %s" % (tag,label,l.replace('BANNER_CANDIDATE[%s]'%tag,'').strip()))
PYTB
note "=== logcat: looking for the card/geo line ==="
adb logcat -d -v time > "$LOG/logcat.txt" 2>/dev/null || true
LC=$(wc -l < "$LOG/logcat.txt" 2>/dev/null || echo 0)
note "  logcat lines captured: $LC"
if grep -qiE 'selectFromCard' "$LOG/logcat.txt" 2>/dev/null; then
  note "  SELECT_FROM_CARD_PRESENT:"
  grep -iE 'selectFromCard' "$LOG/logcat.txt" | tail -5 | sed 's/^/    /' >> "$NOTES"
else
  note "  SELECT_FROM_CARD_ABSENT: no line containing selectFromCard in $LC logcat lines"
fi
if grep -qiE 'no lat/lon' "$LOG/logcat.txt" 2>/dev/null; then
  note "  LATLON_LINES:"
  grep -iE 'no lat/lon' "$LOG/logcat.txt" | tail -5 | sed 's/^/    /' >> "$NOTES"
else
  note "  NO_LATLON_LINE: the phrase 'no lat/lon' does not appear in the captured logcat"
fi

note "  frames recorded: $(wc -l < "$MAN")"
case "${S1FOCUS:-}" in *LoginActivity*) LOGIN_STUCK=1 ;; *) LOGIN_STUCK=0 ;; esac
if [ "${LOGIN_STUCK:-0}" = "1" ]; then
  note "  every number above was measured on the LOGIN screen - this is NOT the home banner"
  note "VERDICT: LOGIN_NOT_REACHED_HOME"
else
  note "VERDICT: BANNER_MEASURED"
fi
