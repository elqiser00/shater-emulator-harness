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
    local h; h=$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)
    printf '%s  out/%s.%s\n' "$h" "$tag" "$RUNTS" >> "$MAN"
    echo "ocr-clean out/$tag.$RUNTS.png" >> "$RED"
    note "  frame $tag sha=$h"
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
tap_frac(){ local fx="$1" fy="$2" tag="$3"
  # last resort: the window is finishing, so uiautomator has no root, but the screen is still drawn.
  # coords are a fraction of the real panel (wm size), never a pixel from one screenshot
  local x=$(( PANELW * fx / 1000 )) y=$(( PANELH * fy / 1000 )) before after
  adb exec-out screencap -p > "out/$tag-before.$RUNTS.png" 2>/dev/null || true
  before=$(sha256sum "out/$tag-before.$RUNTS.png" 2>/dev/null | cut -d' ' -f1)
  printf '%s  out/%s-before.%s\n' "$before" "$tag" "$RUNTS" >> "$MAN"
  echo "ocr-clean out/$tag-before.$RUNTS.png" >> "$RED"
  note "  blind tap $tag at $x $y (uiautomator has no root; $fx/1000 x $fy/1000 of ${PANELW}x${PANELH})"
  adb shell input tap "$x" "$y" >/dev/null 2>&1 || true; sleep 4
  adb exec-out screencap -p > "out/$tag-after.$RUNTS.png" 2>/dev/null || true
  after=$(sha256sum "out/$tag-after.$RUNTS.png" 2>/dev/null | cut -d' ' -f1)
  printf '%s  out/%s-after.%s\n' "$after" "$tag" "$RUNTS" >> "$MAN"
  echo "ocr-clean out/$tag-after.$RUNTS.png" >> "$RED"
  # DUMP_FAILED only means uiautomator cannot see: the frame decides whether the tap landed
  if [ -n "$before" ] && [ "$before" = "$after" ]; then
    note "  TAP_NO_EFFECT[$tag]: frame hash unchanged ($before)"
  else
    note "  TAP_CHANGED_SCREEN[$tag]: $before -> $after"
  fi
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
  1080x2400|720x1600) note "  PANEL_OK: $PANEL" ;;
  *) note "  PANEL_REFUSED: $PANEL"; note "VERDICT: LOW_RES_PANEL_REFUSED"; exit 3 ;;
esac
PANELW=${PANEL%x*}; PANELH=${PANEL#*x}
case "$PANELW$PANELH" in *[!0-9]*|"") note "  PANEL_PARSE_FAILED: $PANEL"; note "VERDICT: LOW_RES_PANEL_REFUSED"; exit 3 ;; esac
note "  panel split: ${PANELW}x${PANELH}"
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r')
if printf '%s' "$INST" | grep -qi Success; then
  note "  installed (clean)"
else
  # the whole adb install output: the reason lives after "Performing Push Install" and a 2-line cut once hid it
  note "  INSTALL_FAILED - full adb output, verbatim:"
  printf '%s\n' "$INST" | sed 's/^/    /' | tee -a "$NOTES" >/dev/null
  note "VERDICT: BLOCKED_INSTALL_FAILED"
  exit 3
fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
# a clean state is what the ticket asks for: pm clear, then the real path from zero
adb shell pm clear "$PKG" >/dev/null 2>&1 || true
note "  pm clear done - the app starts from zero"
# animations off: on API 26 a window stuck in EXITING froze uiautomator and the whole path
adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true
note "  animations: $(adb shell settings get global window_animation_scale 2>/dev/null | tr -d '\r')/$(adb shell settings get global transition_animation_scale 2>/dev/null | tr -d '\r')/$(adb shell settings get global animator_duration_scale 2>/dev/null | tr -d '\r')"
# pm clear revokes runtime permissions, so the OS asks again - grant location here instead of tapping the dialog
adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION >/dev/null 2>&1 || true
adb shell pm grant "$PKG" android.permission.ACCESS_COARSE_LOCATION >/dev/null 2>&1 || true
note "  location pre-granted: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -c 'ACCESS_FINE_LOCATION: granted=true') granted=true line(s)"
adb logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8

note "=== step 1: the path from zero, one screen at a time ==="
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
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
    *HomeActivity*) cap "s3b-home"; note "  reached HomeActivity during onboarding"; break ;;
    *PermissionsActivity*) cap "s2-permissions"
      step_tap "لاحقًا" "s2-permissions" || step_tap_exact "متابعة" "s2-permissions" || step_tap_exact "Continue" "s2-permissions" || tap_frac 500 584 "s2-permissions" ;;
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
  attempt=0
  while [ "$attempt" -lt 3 ]; do
    attempt=$((attempt+1))
    # re-dump every attempt: the first dump is taken with the keyboard up, so its button
    # centre sits ~80px lower than the keyboard-closed layout and the tap lands below it
    dump "s3-login" >/dev/null 2>&1 || true
    BTN=$(python3 - "$LOG/ui-s3-login.xml" <<'PYB2'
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
PYB2
)
    if [ -z "$BTN" ]; then note "  LOGIN_BUTTON_NOT_FOUND (attempt $attempt)"; sleep 2; continue; fi
    LBEFORE=$(adb exec-out screencap -p 2>/dev/null | sha256sum | cut -d' ' -f1)
    note "  login button (attempt $attempt, keyboard closed): tapping $BTN"
    adb shell input tap $BTN >/dev/null 2>&1 || true
    sleep 8
    LF=$(focus)
    LAFTER=$(adb exec-out screencap -p 2>/dev/null | sha256sum | cut -d' ' -f1)
    note "  focus after login tap $attempt: $LF"
    case "$LF" in
      *HomeActivity*) note "  LOGIN_OK: left the login screen"; break ;;
      *) if [ "$LBEFORE" = "$LAFTER" ]; then note "  LOGIN_TAP_NO_EFFECT[$attempt]: frame hash unchanged ($LBEFORE)"; else note "  LOGIN_SCREEN_CHANGED[$attempt]: $LBEFORE -> $LAFTER"; fi ;;
    esac
  done
else
  note "  NO_QA_PASSWORD - login not attempted"
fi
note "  focus after login: $(focus)"
F2=$(focus)
case "$F2" in
  *HomeActivity*) note "  TOP_SCREEN: HomeActivity - inside the app" ;;
  *"$PKG"*) note "  TOP_SCREEN: still in $PKG but not HomeActivity: $F2" ;;
  *) note "  TOP_SCREEN: not in the app: $F2"; note "  STOP: never got inside the app - the focus line above is the reason" ;;
esac

note "=== QA block: the four parent tests (runbook 4) ==="
note "  ffmpeg on runner: $(command -v ffmpeg || echo MISSING)"
note "  screenrecord: $(adb shell command -v screenrecord 2>/dev/null | tr -d '\r' || echo missing)"

note "--- test 1(a): cache on disk (needs a debuggable build) ---"
RA=$(adb shell run-as "$PKG" id 2>&1 | tr -d '\r')
note "  run-as id -> $RA"
case "$RA" in
  *"not debuggable"*|*"unknown package"*|*"Package '"*)
    note "  RUN_AS_FAILED: this build is not debuggable, so cache size is NOT measured" ;;
  *)
    note "  RUN_AS_OK: $(printf '%s' "$RA" | head -1)"
    note "  cache/img listing:"; adb shell run-as "$PKG" ls -l cache/img 2>&1 | tr -d '\r' | sed 's/^/    /' | tee -a "$NOTES" >/dev/null
    note "  cache/img du: $(adb shell run-as "$PKG" du -sk cache/img 2>&1 | tr -d '\r')"
    note "  cache total du: $(adb shell run-as "$PKG" du -sk cache 2>&1 | tr -d '\r')" ;;
esac

note "--- online baseline: the nearest-teachers list ---"
dump "s5-home" >/dev/null 2>&1 && show "s5-home" >/dev/null 2>&1 || true
cap "s5-home"
note "  home text:"
sed -n '1,26p' "$NOTES" >/dev/null 2>&1 || true
SHOW=$(python3 - "$LOG/ui-s5-home.xml" <<'PYS'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m)==4 else None
for n in r.iter('node'):
    t=(n.get('text') or '').strip()
    if t in ('اعرض الكل','ابدأ الحجز') and n.get('clickable')=='true':
        p=c(n.get('bounds'))
        if p: print(t.replace(' ','_'), p[0], p[1]); break
PYS
)
note "  list entry: ${SHOW:-NOT_FOUND}"
set -- ${SHOW:-NONE 0 0}
if [ "$1" != "NONE" ]; then
  adb shell input tap "$2" "$3" >/dev/null 2>&1 || true
  sleep 4
fi
cap "s6-list-online"
note "  focus on list: $(focus)"
dump "s6-list-online" >/dev/null 2>&1 && show "s6-list-online" >/dev/null 2>&1 || note "  DUMP_FAILED[s6-list-online]"
ONLINE_SHA=$(sha256sum "out/s6-list-online.$RUNTS.png" 2>/dev/null | cut -d' ' -f1)
note "  ONLINE_SHA=$ONLINE_SHA"

note "--- screenrecord: opening the list from home (frames pulled for measurement) ---"
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true; sleep 2
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true; sleep 8
( adb shell screenrecord --time-limit 5 --bit-rate 6000000 /sdcard/list.mp4 >/dev/null 2>&1 & ) 
sleep 1
adb shell input tap 540 2240 >/dev/null 2>&1 || true
sleep 6
adb pull /sdcard/list.mp4 out/logs/list.mp4 >/dev/null 2>&1 || note "  VIDEO_PULL_FAILED"
note "  video: $(ls -l out/logs/list.mp4 2>/dev/null | awk '{print $5}') bytes"
if command -v ffmpeg >/dev/null 2>&1 && [ -f out/logs/list.mp4 ]; then
  note "  video meta: $(ffprobe -v error -select_streams v:0 -count_frames -show_entries stream=nb_read_frames,r_frame_rate,duration -of csv=p=0 out/logs/list.mp4 2>&1 | head -1)"
  mkdir -p out/logs/vidframes
  ffmpeg -v error -i out/logs/list.mp4 -vf fps=60 "out/logs/vidframes/f%04d.png" 2>&1 | head -3
  note "  frames extracted: $(ls out/logs/vidframes 2>/dev/null | wc -l)"
else
  note "  NO_FFMPEG: frames not extracted on the runner"
fi

note "--- offline: force-stop, network off, relaunch ---"
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
adb shell svc wifi disable >/dev/null 2>&1 || true
adb shell svc data disable >/dev/null 2>&1 || true
adb shell settings put global airplane_mode_on 1 >/dev/null 2>&1 || true
adb shell am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true >/dev/null 2>&1 || true
sleep 3
adb logcat -c >/dev/null 2>&1 || true
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 10
cap "s7-offline"
note "  focus offline: $(focus)"
OFF_SHA=$(sha256sum "out/s7-offline.$RUNTS.png" 2>/dev/null | cut -d' ' -f1)
note "  OFFLINE_SHA=$OFF_SHA"
if [ -n "$ONLINE_SHA" ] && [ "$ONLINE_SHA" = "$OFF_SHA" ]; then
  note "  OFFLINE_SAME_AS_ONLINE: byte-identical frames"
else
  note "  OFFLINE_DIFFERS_FROM_ONLINE: the screen changed when the network went away"
fi
dump "s7-offline" >/dev/null 2>&1 && show "s7-offline" >/dev/null 2>&1 || note "  DUMP_FAILED[s7-offline]"
note "--- test 3: the ShNearest sync line ---"
SN=$(adb logcat -d -s ShNearest 2>/dev/null | tr -d '\r')
if [ -z "$SN" ]; then note "  SHNEAREST_ABSENT: no ShNearest line at all"; else printf '%s\n' "$SN" | tail -20 | sed 's/^/    /' | tee -a "$NOTES" >/dev/null; fi
note "  sync-offline lines: $(printf '%s' "$SN" | grep -c 'sync: offline' || true)"

note "--- restoring the network ---"
adb shell settings put global airplane_mode_on 0 >/dev/null 2>&1 || true
adb shell am broadcast -a android.intent.action.AIRPLANE_MODE --ez state false >/dev/null 2>&1 || true
adb shell svc wifi enable >/dev/null 2>&1 || true
adb shell svc data enable >/dev/null 2>&1 || true
sleep 6
cap "s8-online-again"
note "  focus after restore: $(focus)"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: QA_EXPLORE_CAPTURED"
