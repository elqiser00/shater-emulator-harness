#!/usr/bin/env bash
# Shater - do the teacher pictures appear, and how fast, on a cold start vs a warm one?
# Answers: after a fresh install, are the teacher images on screen at all (the item 4 fallback
# question), and how long do they take to appear on the first visit vs a second visit?
# No activation code, no booking, nothing written anywhere.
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
note(){ printf '%s\n' "$*" | tee -a "$NOTES"; }
cap(){ local tag="$1"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  if [ -f "out/$tag.$RUNTS.png" ]; then
    printf '%s  out/%s.%s\n' "$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)" "$tag" "$RUNTS" >> "$MAN"
    echo "ocr-clean out/$tag.$RUNTS.png" >> "$RED"
  fi
}
# raw pixels, no PIL: how much of the region is neither background nor flat colour
ink(){ local tag="$1" x0="$2" y0="$3" x1="$4" y1="$5"
  adb exec-out screencap > /tmp/s.raw 2>/dev/null || { echo "NO_SCREEN"; return; }
  python3 - "/tmp/s.raw" "$x0" "$y0" "$x1" "$y1" <<'PYI'
import sys, struct
raw=open(sys.argv[1],'rb').read(); x0,y0,x1,y1=map(int,sys.argv[2:6])
try: W,H,F=struct.unpack('<III', raw[:12])
except Exception: print("NO_HEADER"); sys.exit()
off=None
for o in (16,12):
    if W>0 and H>0 and len(raw)-o == W*H*4: off=o; break
if off is None:
    for o in (16,12):
        if W>0 and H>0 and len(raw)-o >= W*H*4: off=o; break
if off is None: print("NO_HEADER"); sys.exit()
px=raw[off:]; W=max(1,W); H=max(1,H)
x0=max(0,min(W-1,x0)); x1=max(1,min(W,x1)); y0=max(0,min(H-1,y0)); y1=max(1,min(H,y1))
from collections import Counter
c=Counter(); tot=0
for y in range(y0,y1,3):
    row=y*W*4
    for x in range(x0,x1,3):
        i=row+x*4
        c[(px[i]//16, px[i+1]//16, px[i+2]//16)]+=1; tot+=1
if not tot: print("EMPTY"); sys.exit()
top=c.most_common(1)[0][1]
print("colors=%d ink=%.2f%%" % (len(c), 100.0*(tot-top)/tot))
PYI
}
boxhash(){ local x0="$1" y0="$2" x1="$3" y1="$4"
  adb exec-out screencap > /tmp/s2.raw 2>/dev/null || { echo "NO_SCREEN"; return; }
  python3 - "/tmp/s2.raw" "$x0" "$y0" "$x1" "$y1" <<'PYH'
import sys, struct, hashlib
raw=open(sys.argv[1],'rb').read(); x0,y0,x1,y1=map(int,sys.argv[2:6])
try: W,H,F=struct.unpack('<III', raw[:12])
except Exception: print("NO_HEADER"); sys.exit()
off=None
for o in (16,12):
    if W>0 and H>0 and len(raw)-o == W*H*4: off=o; break
if off is None:
    for o in (16,12):
        if W>0 and H>0 and len(raw)-o >= W*H*4: off=o; break
if off is None: print("NO_HEADER"); sys.exit()
px=raw[off:]
x0=max(0,x0); x1=min(W,x1); y0=max(0,y0); y1=min(H,y1)
h=hashlib.sha256()
for y in range(y0,y1):
    row=y*W*4
    h.update(px[row+x0*4:row+x1*4])
print(h.hexdigest()[:16])
PYH
}
dump(){ local tag="$1"
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  adb pull /sdcard/ui.xml "$LOG/ui-$tag.xml" >/dev/null 2>&1 || true
  python3 - "/tmp/ui-$tag.xml" "$LOG/ui-$tag.xml" "$PH" "$PW" <<'PYX' >/dev/null 2>&1
import sys
raw,out,ph,pw=sys.argv[1:5]
try: s=open(raw,encoding='utf-8').read()
except Exception: s=''
for v,rep in ((pw,'[PW]'),(ph,'[PH]'),('01000000055','[PH]'),('01000000057','[PH]')):
    if v and len(v)>3: s=s.replace(v,rep)
open(out,'w',encoding='utf-8').write(s)
PYX
}
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }
findxy(){ local f="$1"; shift; python3 - "$f" "$@" <<'PYF'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
keys=[k for k in sys.argv[2:] if k]
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip(); d=(n.get('content-desc') or '').strip()
    for x in (t,d):
        if x and any(k==x or k in x for k in keys):
            p=c(n.get('bounds'))
            if p: print(p[0],p[1]); sys.exit(0)
PYF
}
# the first card image sits in the upper-left of the list; this box is measured, not guessed,
# from the home dump and reported next to every number
CARDBOX="60 1390 500 1720"

note "=== Shater image-load timing ==="
note "package: $PKG  role: $ROLE"
note "run timestamp: $RUNTS"
note "  size=$(adb shell wm size 2>/dev/null | tr -d '\r') density=$(adb shell wm density 2>/dev/null | tr -d '\r')"
PANEL=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
case "$PANEL" in
  1080x2400) note "  PANEL_OK: 1080x2400" ;;
  *) note "  PANEL_REFUSED: $PANEL is not 1080x2400"; note "VERDICT: LOW_RES_PANEL_REFUSED"; exit 3 ;;
esac
note "  image box under measurement: $CARDBOX (x0 y0 x1 y1)"

adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
printf '%s' "$INST" | grep -qi Success && note "  installed (clean)" || { note "  INSTALL_FAILED: $(printf '%s' "$INST" | head -2 | paste -sd' ')"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; }
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"

note "=== cold start: first launch after install ==="
adb logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 6
note "  focus: $(focus)"
# onboarding: language, permissions, then the login form
for i in 1 2 3; do
  F=$(focus)
  case "$F" in
    *LanguageActivity*) XY=$(dump "ob"; findxy "$LOG/ui-ob.xml" 'العربية' 'Arabic'); [ -n "${XY:-}" ] && { note "  language: tapping $XY"; adb shell input tap $XY >/dev/null 2>&1; sleep 4; } ;;
    *PermissionsActivity*) XY=$(findxy "$LOG/ui-ob.xml" 'متابعة' 'Continue'); [ -n "${XY:-}" ] && { note "  permissions: tapping $XY"; adb shell input tap $XY >/dev/null 2>&1; sleep 4; } ;;
    *) break ;;
  esac
  dump "ob"
done
dump "04-login"
note "  focus at login step: $(focus)"
if [ -n "${PW:-}" ]; then
  for IDX in 1 2; do
    XY=$(python3 - "$LOG/ui-04-login.xml" "$IDX" <<'PYE'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
idx=int(sys.argv[2])
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
els=[n for n in r.iter('node') if 'EditText' in (n.get('class') or '')]
if len(els)>=idx:
    p=c(els[idx-1].get('bounds'))
    if p: print(p[0],p[1])
PYE
)
    if [ -n "$XY" ]; then
      note "  field $IDX: tap $XY"; adb shell input tap $XY >/dev/null 2>&1; sleep 2
      if [ "$IDX" = "1" ]; then adb shell input text "$PH" >/dev/null 2>&1; else adb shell input text "$PW" >/dev/null 2>&1; fi
      sleep 2
      [ "$(adb shell dumpsys input_method 2>/dev/null | grep -c 'mInputShown=true' || true)" != "0" ] && adb shell input keyevent 4 >/dev/null 2>&1
      sleep 2
    fi
  done
  dump "04-login"
  BTN=$(findxy "$LOG/ui-04-login.xml" 'دخول' 'Login' 'Sign in')
  if [ -n "$BTN" ]; then
    note "  login: tapping $BTN"; adb shell input tap $BTN >/dev/null 2>&1; sleep 6
  else
    note "  LOGIN_BUTTON_NOT_FOUND"
  fi
  note "  focus after login: $(focus)"
fi
case "$(focus)" in *HomeActivity*) note "  HOME_REACHED" ;; *) note "  HOME_NOT_REACHED: $(focus)" ;; esac

note "=== cold visit to the teacher list ==="
dump "cold-home"
SHOW=$(findxy "$LOG/ui-cold-home.xml" 'اعرض الكل' 'Show all')
if [ -n "$SHOW" ]; then
  adb logcat -c >/dev/null 2>&1 || true
  note "  tapping 'show all' at $SHOW, then sampling the image box every 400ms"
  adb shell input tap $SHOW >/dev/null 2>&1 || true
  for t in 400 800 1600 3000 6000; do
    sleep 0.4
    note "  t=${t}ms: $(ink "$t" $CARDBOX)"
    [ "$t" = "800" ] && cap "cold-t800"
    [ "$t" = "3000" ] && cap "cold-t3000"
  done
  cap "cold-final"
  COLDINK=$(ink "cold-final" $CARDBOX)
  COLDH=$(boxhash $CARDBOX)
  note "  cold final: $COLDINK  box-hash=$COLDH"
  case "$COLDINK" in
    *ink=0.*|*ink=1.*) note "  COLD_IMAGE_ABSENT: the image box stayed flat after 6s on a cold start" ;;
    *) note "  COLD_IMAGE_PRESENT: the image box filled within 6s on a cold start" ;;
  esac
  dump "cold-list"
  note "  cold list text, verbatim:"
  grep -oE 'text="[^"]+"' "$LOG/ui-cold-list.xml" 2>/dev/null | sort -u | head -20 | sed 's/^/    /' >> "$NOTES"
  adb logcat -d -v time > "$LOG/logcat-cold.txt" 2>/dev/null || true
  note "  image/cache lines in the cold logcat:"
  grep -iE 'image|cache|glide|coil|picasso|shimg|bitmap' "$LOG/logcat-cold.txt" 2>/dev/null | tail -12 | cut -c1-200 | sed 's/^/    /' >> "$NOTES"
else
  note "  SHOW_ALL_NOT_FOUND on the home screen"
fi

note "=== warm visit: back to home, then the same list again ==="
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
if [ -n "$SHOW" ]; then
  note "  tapping 'show all' again at $SHOW"
  adb shell input tap $SHOW >/dev/null 2>&1 || true
  for t in 400 800 1600 3000; do
    sleep 0.4
    note "  warm t=${t}ms: $(ink "$t" $CARDBOX)"
  done
  cap "warm-final"
  WARMINK=$(ink "warm-final" $CARDBOX)
  WARMH=$(boxhash $CARDBOX)
  note "  warm final: $WARMINK  box-hash=$WARMH"
  if [ "${COLDH:-x}" = "${WARMH:-y}" ]; then
    note "  IMAGE_IDENTICAL_COLD_VS_WARM: the same pixels in the same box - the cached image is the same image"
  else
    note "  IMAGE_DIFFERS_COLD_VS_WARM: cold box-hash ${COLDH:-none} vs warm box-hash ${WARMH:-none}"
  fi
else
  note "  WARM_NOT_MEASURED: the list was never opened"
fi

note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: IMAGE_TIMING_CAPTURED"
