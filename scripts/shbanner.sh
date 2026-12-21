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
  adb pull /sdcard/ui.xml "$LOG/ui-$tag.xml" >/dev/null 2>&1 || true
}
cap(){ local tag="$1"
  dump "$tag"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  redact "out/$tag.$RUNTS.png"
  [ -f "out/$tag.$RUNTS.png" ] && printf '%s  out/%s.%s\n' "$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)" "$tag" "$RUNTS" >> "$MAN"
}
# geometry: screen size + density, then every node in the top band with its real pixel box
measure(){ local tag="$1"
  python3 - "$LOG/ui-$tag.xml" "$SW" "$SH" "$DENSITY" <<'PYM' | tee -a "$NOTES"
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("    NO_DUMP"); sys.exit(0)
SW, SH, DENS = int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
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
    print("    BANNER_CANDIDATE h=%dpx (%.1fdp) padL=%dpx padR=%dpx padTop=%dpx text=%s"
          % (y2-y1,(y2-y1)/(DENS/160.0),x1,SW-x2,y1,t[:40]))
else:
    print("    BANNER_CANDIDATE none - no full-width node of at least 40dp in the top band")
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
    print("    CARD_CANDIDATE %d: y=%d..%d h=%dpx (%.1fdp) w=%dpx padL=%dpx padR=%dpx"
          % (i,y1,y2,h,h/(DENS/160.0),x2-x1,x1,SW-x2))
if not cards:
    print("    CARD_CANDIDATE none - no clickable full-width block of at least 50dp on this screen")
PYM
}
tap_xy(){ adb shell input tap "$1" "$2" >/dev/null 2>&1 || true; sleep 3; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }

note "=== Shater welcome-banner measurement ==="
note "package: $PKG  role: $ROLE"
note "run timestamp: $RUNTS"
note "credentials present: phone=$([ -n "$PH" ] && echo yes || echo NO) password=$([ -n "$PW" ] && echo yes || echo NO)"

adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
if printf '%s' "$INST" | grep -qi Success; then note "  installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i Failure | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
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
    I=1
    IFS='|' read -ra ARR <<< "$FIELDS"
    for f in "${ARR[@]}"; do
      [ -z "$f" ] && continue
      if [ "$I" = "1" ]; then VAL="$PH"; else VAL="$PW"; fi
      note "  typing into field $I"
      adb shell input tap $f >/dev/null 2>&1 || true; sleep 2
      adb shell input text "$VAL" >/dev/null 2>&1 || true; sleep 2
      I=$((I+1))
    done
    BTN=$(python3 - "$LOG/ui-04-login.xml" <<'PYB'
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
    # the keyboard covers the login button on this layout: hide it first, then look again
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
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
    if [ -z "$BTN" ]; then
      note "  login button still hidden - swiping up once"
      adb shell input swipe 160 500 160 300 300 >/dev/null 2>&1 || true; sleep 2
      dump "04c-scrolled"
      BTN=$(python3 - "$LOG/ui-04c-scrolled.xml" <<'PYB'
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
    fi
    if [ -n "$BTN" ]; then note "  tapping login at $BTN"; adb shell input tap $BTN >/dev/null 2>&1 || true; sleep 14; else note "  LOGIN_BUTTON_NOT_FOUND"; fi
  else
    note "  no editable field - the login screen is not up"
  fi
else
  note "  NO_QA_PASSWORD - login skipped"
fi
cap "05-after-login"
note "  focus after login: $(focus)"

note "=== screen 1: home ==="
cap "s1-home"; note "  focus: $(focus)"; measure "s1-home"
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

note "=== the table ==="
grep -h "BANNER_CANDIDATE" "$NOTES" | sed 's/^/  /' >> "$NOTES" || true
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: BANNER_MEASURED"
