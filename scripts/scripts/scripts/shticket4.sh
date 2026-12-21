#!/usr/bin/env bash
# Ticket 17856665 - does the app show the reply, or only receive it?
# One run: a clean path from pm clear through the battery sheet to login, then the whole
# ShHttp call table after login, with a frame for every screen.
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
# every dump proves it is fresh: delete, require "dumped to", retry, and fail loudly
dump(){ local tag="$1"
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
  local ok=0 out try
  for try in 1 2 3; do
    out=$(adb shell uiautomator dump /sdcard/ui.xml 2>&1 | tr -d '\r')
    if printf '%s' "$out" | grep -qi 'dumped to'; then ok=1; break; fi
    sleep 2
  done
  if [ "$ok" != "1" ]; then
    note "  DUMP_FAILED[$tag]: $(printf '%s' "$out" | head -1)"
    : > "$LOG/ui-$tag.xml"
    return 1
  fi
  adb pull /sdcard/ui.xml "/tmp/ui-raw-$tag.xml" >/dev/null 2>&1 || { note "  DUMP_PULL_FAILED[$tag]"; : > "$LOG/ui-$tag.xml"; return 1; }
  python3 - "/tmp/ui-raw-$tag.xml" "$LOG/ui-$tag.xml" "$PH" "$PW" <<'PYX' >/dev/null 2>&1
import sys
raw,out,ph,pw=sys.argv[1:5]
try: s=open(raw,encoding='utf-8').read()
except Exception: s=''
for v,rep in ((pw,'[PW]'),(ph,'[PH]'),('01000000055','[PH]'),('01000000057','[PH]')):
    if v and len(v)>3: s=s.replace(v,rep)
open(out,'w',encoding='utf-8').write(s)
PYX
  return 0
}
show(){ local tag="$1"
  note "  [$tag] text, verbatim:"
  python3 - "$LOG/ui-$tag.xml" <<'PYS' | head -26 | sed 's/^/    /' >> "$NOTES"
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
findxy_exact(){ local f="$1"; shift; python3 - "$f" "$@" <<'PYE'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
keys=[k.casefold() for k in sys.argv[2:] if k]
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
def texts(n):
    return [((n.get('text') or '').strip()).casefold(), ((n.get('content-desc') or '').strip()).casefold()]
# exact equality only: a substring match once tapped the dialog title instead of its button
for want_click in ('true','false'):
    for n in r.iter('node'):
        if (n.get('clickable') or '') != want_click: continue
        for x in texts(n):
            if x and x in keys:
                p=c(n.get('bounds'))
                if p: print(p[0],p[1]); sys.exit(0)
PYE
}
step_tap_exact(){ local pat="$1" tag="$2"
  dump "$tag" || return 1
  local xy
  xy=$(findxy_exact "$LOG/ui-$tag.xml" "$pat")
  if [ -n "$xy" ]; then note "  tapping exact '$pat' at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; sleep 4; return 0; fi
  note "  exact '$pat' not on screen"
  return 1
}
step_tap(){ local pat="$1" tag="$2"
  dump "$tag" || return 1
  local xy
  xy=$(findxy "$LOG/ui-$tag.xml" "$pat")
  if [ -n "$xy" ]; then note "  tapping '$pat' at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; sleep 4; return 0; fi
  note "  '$pat' not on screen"
  return 1
}
shhttp(){ adb logcat -d -v time 2>/dev/null | grep -E 'ShHttp' | sed 's/^.*ShHttp *([^)]*): //' | sort | uniq -c | sort -rn; }

note "=== ticket 17856665: does the reply reach the screen? ==="
note "package: $PKG  role: $ROLE"
note "run timestamp: $RUNTS"
note "  size=$(adb shell wm size 2>/dev/null | tr -d '\r') density=$(adb shell wm density 2>/dev/null | tr -d '\r')"
PANEL=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
case "$PANEL" in
  1080x2400) note "  PANEL_OK: 1080x2400" ;;
  *) note "  PANEL_REFUSED: $PANEL"; note "VERDICT: LOW_RES_PANEL_REFUSED"; exit 3 ;;
esac
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
printf '%s' "$INST" | grep -qi Success && note "  installed (clean)" || { note "  INSTALL_FAILED: $(printf '%s' "$INST" | head -2 | paste -sd' ')"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; }
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
# a clean state is what the ticket asks for: pm clear, then the real path from zero
adb shell pm clear "$PKG" >/dev/null 2>&1 || true
note "  pm clear done - the app starts from zero"
adb logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8

note "=== step 1: the path from zero, one screen at a time ==="
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  F=$(focus)
  note "  pass $i focus: $F"
  case "$F" in
    # API 26 throws its own full-screen notice over everything before the app's first screen
    *ImmersiveModeConfirmation*)
      cap "s0-immersive"
      step_tap "GOT IT" "s0-immersive" || step_tap "got it" "s0-immersive" || step_tap "OK" "s0-immersive" ;;
    *LanguageActivity*) cap "s1-language"; step_tap "العربية" "s1-language" || step_tap "English" "s1-language" ;;
    # the OS asks for location itself, and its activity name also ends in PermissionsActivity,
    # so it must be matched first or the app's own sheet is tapped instead
    *permissioncontroller*|*GrantPermissionsActivity*)
      cap "s1b-os-permission"
      # API 26/25/23 show the old two-button dialog: ALLOW / DENY in caps.
      # A substring match on "Allow" hits the dialog TITLE ("Allow ... to access your location?"),
      # which is not clickable - that is what stalled the API 26 run. Match the button exactly.
      step_tap_exact "ALLOW" "s1b-os-permission" || step_tap_exact "Allow" "s1b-os-permission" || step_tap_exact "While using the app" "s1b-os-permission" || step_tap_exact "أثناء استخدام التطبيق" "s1b-os-permission" || step_tap_exact "السماح" "s1b-os-permission" ;;
    *PermissionsActivity*) cap "s2-permissions"
      step_tap "لاحقًا" "s2-permissions" || step_tap "متابعة" "s2-permissions" || step_tap "Continue" "s2-permissions" || step_tap "إذن البطارية" "s2-permissions" ;;
    *LoginActivity*) cap "s3-login"; note "  reached the login screen"; break ;;
    *) cap "s1-other"; note "  not a known onboarding screen"; break ;;
  esac
done
note "  focus after onboarding: $(focus)"
dump "s3-login" && show "s3-login"

note "=== step 2: login with the QA account ==="
if [ -n "${PW:-}" ]; then
  for IDX in 1 2; do
    XY=$(python3 - "$LOG/ui-s3-login.xml" "$IDX" <<'PYE'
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
  BTN=$(python3 - "$LOG/ui-s3-login.xml" <<'PYB'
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
PYB
)
  if [ -n "$BTN" ]; then note "  login button: tapping $BTN"; adb shell input tap $BTN >/dev/null 2>&1 || true; sleep 9
  else note "  LOGIN_BUTTON_NOT_FOUND"; fi
else
  note "  NO_QA_PASSWORD - login not attempted"
fi
note "  focus after login: $(focus)"
case "$(focus)" in *"$PKG"*) note "  IN_APP after login" ;; *) note "  NOT_IN_APP after login: $(focus)" ;; esac
case "$(focus)" in *"$PKG"*) : ;; *) note "  STOP: never got inside the app - the focus line above is the reason" ;; esac
cap "s4-after-login"
note "  uiautomator on this screen: $(dump "s4-after-login" && echo DUMP_OK || echo DUMP_FAILED_EXPECTED_ON_LIVE_SCREEN)"

note "=== step 3: the ShHttp table after login ==="
adb logcat -d -v time > "$LOG/logcat-after-login.txt" 2>/dev/null || true
note "  every distinct ShHttp line after login:"
shhttp | sed 's/^/    /' >> "$NOTES"
note "  total ShHttp lines: $(grep -c 'ShHttp' "$LOG/logcat-after-login.txt" 2>/dev/null || echo 0)"
if grep -q 'qa-4d7c1b9ae2f60c58' "$LOG/logcat-after-login.txt" 2>/dev/null; then
  note "  QA_PREFIX_SEEN: a line contains qa-4d7c1b9ae2f60c58"
  grep -o 'qa-4d7c1b9ae2f60c58[^ "]*' "$LOG/logcat-after-login.txt" | sort -u | head -10 | sed 's/^/    /' >> "$NOTES"
else
  note "  QA_PREFIX_ABSENT: no line contains qa-4d7c1b9ae2f60c58"
fi

note "=== step 4: walk the four tabs by pixel, one frame each ==="
# frames of a screen we never left prove nothing, so skip the walk unless we are inside the app
INAPP=0; case "$(focus)" in *"$PKG"*) INAPP=1 ;; esac
if [ "$INAPP" = "0" ]; then
  note "  TAB_WALK_SKIPPED: focus is not $PKG - tab frames would prove nothing"
else
  # the live screen never goes idle, so uiautomator cannot dump it; these centres come from the frame
  for pair in "135 2173 tabs-account" "405 2173 tabs-earnings" "675 2173 tabs-orders" "945 2173 tabs-home"; do
    set -- $pair
    note "  tapping $3 at $1 $2"
    adb shell input tap "$1" "$2" >/dev/null 2>&1 || true; sleep 5
    cap "s5-$3"
    note "  [$3] focus: $(focus)"
    note "  [$3] ShHttp so far:"
    shhttp | head -8 | sed 's/^/    /' >> "$NOTES"
  done
fi
cap "s6-final"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: TICKET_RUN_CAPTURED"
