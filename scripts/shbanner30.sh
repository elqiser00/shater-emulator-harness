#!/usr/bin/env bash
# Shater teacher 290 - log in, open the profile, upload a real picture from inside the app,
# and prove it shows. One run, one purpose: put a real image on a QA teacher the way the app does it,
# so the parent app's image cache can be measured afterwards.
# No activation code, no booking, nothing else written.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RED="$LOG/redact.txt"; : > "$RED"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.shater.teacher}"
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
dump(){ local tag="$1"
  # uiautomator can fail and leave the PREVIOUS dump on the device; pulling that is how a
  # stale screen got reported as the current one. So: delete first, require the "dumped to"
  # line, retry, and only then pull.
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
  local ok=0 out try
  for try in 1 2 3; do
    out=$(adb shell uiautomator dump /sdcard/ui.xml 2>&1 | tr -d '\r')
    if printf '%s' "$out" | grep -qi 'dumped to'; then ok=1; break; fi
    sleep 2
  done
  if [ "$ok" != "1" ]; then
    note "  DUMP_FAILED[$tag]: uiautomator never reported a dump in 3 tries: $(printf '%s' "$out" | head -1)"
  fi
  adb pull /sdcard/ui.xml "/tmp/ui-raw-$tag.xml" >/dev/null 2>&1 || true
  python3 - "/tmp/ui-raw-$tag.xml" "$LOG/ui-$tag.xml" "$PH" "$PW" <<'PYX' >/dev/null 2>&1
import sys
raw,out,ph,pw=sys.argv[1:5]
try: s=open(raw,encoding='utf-8').read()
except Exception: s=''
for v,rep in ((pw,'[PW]'),(ph,'[PH]'),('01000000055','[PH]'),('01000000057','[PH]')):
    if v and len(v)>3: s=s.replace(v,rep)
open(out,'w',encoding='utf-8').write(s)
PYX
}
show(){ local tag="$1"
  note "  [$tag] text, verbatim:"
  python3 - "$LOG/ui-$tag.xml" <<'PYS' | head -28 | sed 's/^/    /' >> "$NOTES"
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip(); d=(n.get('content-desc') or '').strip()
    for x in (t,d):
        if x:
            p=c(n.get('bounds'))
            if p: print("y=%-4d x=%-4d %s" % (p[1],p[0],x))
PYS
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

note "=== Shater teacher profile picture upload ==="
note "package: $PKG  role: $ROLE"
note "run timestamp: $RUNTS"
note "credentials present: phone=$([ -n "${PH:-}" ] && echo yes || echo NO) password=$([ -n "${PW:-}" ] && echo yes || echo NO)"
note "  size=$(adb shell wm size 2>/dev/null | tr -d '\r') density=$(adb shell wm density 2>/dev/null | tr -d '\r')"
PANEL=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
case "$PANEL" in
  1080x2400) note "  PANEL_OK: 1080x2400" ;;
  *) note "  PANEL_REFUSED: $PANEL is not 1080x2400"; note "VERDICT: LOW_RES_PANEL_REFUSED"; exit 3 ;;
esac

# a real picture for the picker to offer: written by hand, no tools needed on the runner
python3 - <<'PYG' > /tmp/qa-teacher.png
import zlib, struct
W=H=800
rows=b''
for y in range(H):
    row=bytearray()
    for x in range(W):
        r=(x*255)//(W-1); g=(y*255)//(H-1); b=((x+y)*255)//(W+H-2)
        row += bytes((r,g,b))
    rows += b'\x00' + bytes(row)
def chunk(t,d):
    c=struct.pack('>I',len(d))+t+d
    return c+struct.pack('>I', zlib.crc32(t+d)&0xffffffff)
png=b'\x89PNG\r\n\x1a\n'
png+=chunk(b'IHDR', struct.pack('>IIBBBBB', W,H,8,2,0,0,0))
png+=chunk(b'IDAT', zlib.compress(rows,6))
png+=chunk(b'IEND', b'')
import sys
sys.stdout.buffer.write(png)
PYG
adb shell mkdir -p /sdcard/Pictures >/dev/null 2>&1 || true
PUSHOUT=$(adb push /tmp/qa-teacher.png /sdcard/Pictures/qa-teacher.png 2>&1 | tr -d '\r')
if printf '%s' "$PUSHOUT" | grep -qi 'pushed\|1 file'; then note "  pushed a real 800x800 png to /sdcard/Pictures/qa-teacher.png"; else note "  PUSH_FAILED: $(printf '%s' "$PUSHOUT" | head -2 | paste -sd' ')"; fi
note "  on device: $(adb shell ls -l /sdcard/Pictures/qa-teacher.png 2>/dev/null | tr -d '\r')"
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Pictures/qa-teacher.png >/dev/null 2>&1 || true
note "  asked the media scanner to index it"

adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
printf '%s' "$INST" | grep -qi Success && note "  installed (clean)" || { note "  INSTALL_FAILED: $(printf '%s' "$INST" | head -2 | paste -sd' ')"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; }
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"

note "=== launch and log in ==="
adb logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8
note "  focus after launch: $(focus)"
step_tap(){ local pat="$1" tag="$2"
  dump "$tag"
  local xy
  xy=$(findxy "$LOG/ui-$tag.xml" "$pat")
  if [ -n "$xy" ]; then note "  tapping '$pat' at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; sleep 4; return 0; fi
  note "  '$pat' not on screen"
  return 1
}
for i in 1 2 3 4 5; do
  F=$(focus)
  case "$F" in
    *LanguageActivity*) note "  language screen (pass $i)"; step_tap "العربية" "ob-lang" || step_tap "English" "ob-lang" ;;
    *PermissionsActivity*) note "  permissions screen (pass $i)"
      step_tap "لاحقًا" "ob-perms" || step_tap "متابعة" "ob-perms" || step_tap "Continue" "ob-perms" || step_tap "إذن البطارية" "ob-perms" ;;
    *) note "  onboarding done, focus: $F"; break ;;
  esac
done
sleep 3
dump "04-login"
note "  focus at the login step: $(focus)"
show "04-login"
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
      note "  field $IDX: tap $XY then type"
      adb shell input tap $XY >/dev/null 2>&1 || true; sleep 2
      if [ "$IDX" = "1" ]; then adb shell input text "$PH" >/dev/null 2>&1 || true; else adb shell input text "$PW" >/dev/null 2>&1 || true; fi
      sleep 2
      if [ "$(adb shell dumpsys input_method 2>/dev/null | grep -c 'mInputShown=true' || true)" != "0" ]; then adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2; fi
    else
      note "  field $IDX: no bounds"
    fi
  done
  dump "04-login"
  # exact match only: a substring match once landed on the sentence "سجّل دخولك، خليك متاح..." instead of the button
  BTN=$(python3 - "$LOG/ui-04-login.xml" <<'PYB'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
want=('دخول','تسجيل الدخول','Login','Sign in','Log in')
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if t in want and n.get('clickable')=='true':
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if t in want:
        p=c(n.get('bounds'))
        if p: print(p[0],p[1]); sys.exit(0)
PYB
)
  if [ -n "$BTN" ]; then
    note "  login button: tapping $BTN"; adb shell input tap $BTN >/dev/null 2>&1 || true; sleep 8
  else
    note "  LOGIN_BUTTON_NOT_FOUND"
  fi
fi
note "  focus after login: $(focus)"
case "$(focus)" in
  *"$PKG"*) note "  IN_APP: the teacher app is in front" ;;
  *) note "  NOT_IN_APP: $(focus)"; note "VERDICT: TEACHER_LOGIN_FAILED"; cap "01-after-login"; exit 4 ;;
esac
# the login form can still be the last dump for a moment after HomeActivity comes forward,
# so wait until the dump itself stops showing the login form before looking for the profile
for i in 1 2 3 4 5; do
  sleep 3
  dump "01-teacher-home"
  if grep -q 'كلمة السر' "$LOG/ui-01-teacher-home.xml" 2>/dev/null; then
    note "  dump still shows the login form (pass $i), waiting"
  else
    note "  dump no longer shows the login form (pass $i)"
    break
  fi
done
cap "01-teacher-home"; dump "01-teacher-home"
show "01-teacher-home"

note "=== open the profile ==="
PROF=$(findxy "$LOG/ui-01-teacher-home.xml" 'حسابي' 'بروفايل' 'الملف الشخصي' 'Profile' 'My account' 'الإعدادات' 'Settings')
if [ -z "$PROF" ]; then
  MENU=$(findxy "$LOG/ui-01-teacher-home.xml" 'القائمة' 'Menu')
  if [ -n "$MENU" ]; then
    note "  tapping the menu at $MENU first"; adb shell input tap $MENU >/dev/null 2>&1 || true; sleep 4
    cap "02-menu"; dump "02-menu"; show "02-menu"
    PROF=$(findxy "$LOG/ui-02-menu.xml" 'حسابي' 'بروفايل' 'الملف الشخصي' 'Profile' 'My account' 'الإعدادات' 'Settings')
  fi
fi
note "  profile entry at ${PROF:-none}"
if [ -n "$PROF" ]; then
  adb shell input tap $PROF >/dev/null 2>&1 || true; sleep 5
  cap "03-profile"; dump "03-profile"; show "03-profile"
  note "  focus on the profile: $(focus)"
else
  note "  PROFILE_ENTRY_NOT_FOUND"; note "VERDICT: PROFILE_ENTRY_NOT_FOUND"; cap "03-profile-missing"; exit 5
fi

note "=== look for the picture control ==="
PIC=$(findxy "$LOG/ui-03-profile.xml" 'تغيير الصورة' 'صورة' 'رفع صورة' 'كاميرا' 'Change photo' 'Upload' 'Edit')
if [ -z "$PIC" ]; then
  PIC=$(python3 - "$LOG/ui-03-profile.xml" <<'PYP'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
best=None
for n in r.iter('node'):
    if n.get('clickable')=='true':
        cls=n.get('class') or ''
        if 'ImageView' in cls or 'ImageButton' in cls:
            p=c(n.get('bounds'))
            if p: print(p[0],p[1]); sys.exit(0)
PYP
)
fi
note "  picture control at ${PIC:-none}"
if [ -z "$PIC" ]; then note "  PICTURE_CONTROL_NOT_FOUND"; note "VERDICT: PICTURE_CONTROL_NOT_FOUND"; exit 6; fi
adb shell input tap $PIC >/dev/null 2>&1 || true; sleep 5
cap "04-after-picture-tap"; dump "04-after-picture-tap"; show "04-after-picture-tap"
note "  focus after the picture tap: $(focus)"

note "=== pick the pushed picture ==="
PICK=$(python3 - "$LOG/ui-04-after-picture-tap.xml" <<'PYQ'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
cands=[]
for n in r.iter('node'):
    cls=n.get('class') or ''
    if 'ImageView' in cls and n.get('clickable')=='true':
        p=c(n.get('bounds'))
        if p: cands.append(p)
if cands:
    print(cands[0][0], cands[0][1])
PYQ
)
if [ -z "$PICK" ]; then
  PICK=$(findxy "$LOG/ui-04-after-picture-tap.xml" 'Pictures' 'Recent' 'الصور' 'qa-teacher')
fi
note "  first picture candidate at ${PICK:-none}"
if [ -n "$PICK" ]; then
  adb shell input tap $PICK >/dev/null 2>&1 || true; sleep 5
  cap "05-after-pick"; dump "05-after-pick"; show "05-after-pick"
  note "  focus after the pick: $(focus)"
  SAVE=$(findxy "$LOG/ui-05-after-pick.xml" 'حفظ' 'تم' 'موافق' 'Save' 'OK' 'Done' 'Upload')
  if [ -n "$SAVE" ]; then
    note "  saving with $SAVE"; adb shell input tap $SAVE >/dev/null 2>&1 || true; sleep 6
  else
    note "  SAVE_BUTTON_NOT_FOUND: nothing to confirm after the pick"
  fi
fi
cap "06-final"; dump "06-final"; show "06-final"
note "  focus at the end: $(focus)"
note "=== logcat: upload evidence ==="
adb logcat -d -v time > "$LOG/logcat.txt" 2>/dev/null || true
LC=$(wc -l < "$LOG/logcat.txt" 2>/dev/null || echo 0)
note "  logcat lines captured: $LC"
note "  upload/image lines:"
grep -iE 'upload|avatar|photo|image|multipart|shimg|r=teacher|profile' "$LOG/logcat.txt" 2>/dev/null | tail -20 | cut -c1-200 | sed 's/^/    /' >> "$NOTES"
note "  any elqiser path lines:"
grep -oE 'elqiser\.alwaysdata\.net[^ "]*' "$LOG/logcat.txt" 2>/dev/null | sort -u | head -10 | sed 's/^/    /' >> "$NOTES"
note "  FATAL lines:"
grep -m2 -iE 'FATAL EXCEPTION' "$LOG/logcat.txt" 2>/dev/null | cut -c1-200 | sed 's/^/    /' >> "$NOTES"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: TEACHER_UPLOAD_ATTEMPTED"
