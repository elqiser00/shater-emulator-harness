#!/usr/bin/env bash
# Ticket 17856665 - does the app show the reply, or only receive it?
# shmap4: the SAME path as shmap3, but on the release build shater-teacher-qa-290-live.apk,
# whose base_url is the live host. The debug build is pinned to the QA stub by design
# (app/src/debug/java/.../ShQa.java ON=true), so it can never reach the live server.
# This build is NOT debuggable: run-as is unavailable, so prefs are not readable and every
# proof comes from sha256, uiautomator dumps, frames and logcat.
# shmap5 adds the real watchdog test: block ONLY tiles.openfreemap.org (adb root + /etc/hosts)
# so the API stays up, take a baseline dump with the map working, then pan and compare.
# A dump that fails is never a missing banner: it is BANNER_NOT_VERIFIED.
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
# order matters: kill the backup/restore path BEFORE the install, so nothing can come back after the wipe
adb shell settings put secure backup_enabled 0 >/dev/null 2>&1 || true
adb shell bmgr disable >/dev/null 2>&1 || true
adb shell bmgr wipe android/"$PKG" >/dev/null 2>&1 || true
note "  backup_enabled=$(adb shell settings get secure backup_enabled 2>/dev/null | tr -d '\r') bmgr=$(adb shell bmgr enabled 2>&1 | tr -d '\r' | head -1)"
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
# main's rule: prove the base URL inside the APK before any login, and stop if it is the stub
note "=== pre-login proof: which base URL is inside the APK we just installed ==="
note "  downloaded: $(stat -c%s out/app.apk 2>/dev/null || echo 0) bytes"
SHA=$(sha256sum out/app.apk 2>/dev/null | cut -d' ' -f1)
# the sha comes from this run's own apk.txt, so a rebuilt APK needs no new script
EXPECT=$(grep -m1 '^expected=' "$LOG/apk.txt" 2>/dev/null | cut -d= -f2)
GOT=$(grep -m1 '^got=' "$LOG/apk.txt" 2>/dev/null | cut -d= -f2)
note "  sha256 of the downloaded file: $SHA"
note "  sha256 given at dispatch time:  ${EXPECT:-NOT_IN_APK_TXT}"
note "  sha256 the workflow measured:    ${GOT:-NOT_IN_APK_TXT}"
if [ -n "$EXPECT" ] && [ "$SHA" = "$EXPECT" ] && [ "$GOT" = "$EXPECT" ]; then
  note "  APK_SHA_OK: the file we installed is the one that was published, and the workflow measured the same bytes"
else
  note "  APK_SHA_MISMATCH: expected=$EXPECT got=$GOT downloaded=$SHA - not testing this file"
  note "VERDICT: BLOCKED_APK_SHA_MISMATCH"
  exit 3
fi
APKSCAN=$(python3 - out/app.apk <<'PYAPK'
import sys, zipfile, base64, re
z = zipfile.ZipFile(sys.argv[1])
plain = []
decoded = set()
for n in z.namelist():
    try:
        d = z.read(n)
    except Exception:
        continue
    if b'qa-4d7c' in d:
        plain.append(n)
    for m in re.finditer(rb'[A-Za-z0-9+/]{20,}={0,2}\x00', d):
        t = m.group(0)[:-1]
        if len(t) % 4:
            continue
        try:
            s = base64.b64decode(t).decode('utf-8')
        except Exception:
            continue
        if ('http://' in s or 'https://' in s) and s.isprintable():
            decoded.add(s[:200])
print("  plain qa-4d7c entries: %s" % (plain if plain else "NONE"))
for u in sorted(decoded):
    print("  base64-decoded url: %s" % u)
if not decoded:
    print("  base64-decoded urls: NONE")
bad = list(plain) + [u for u in decoded if 'qa-' in u]
if bad:
    print("  APK_POINTS_AT_STUB: %s" % (bad[:3],))
    print("  BLOCKED_STUB_BASE_IN_APK")
else:
    print("  APK_POINTS_AT_LIVE: no qa- path anywhere in the apk, plain or base64")
PYAPK
)
printf '%s\n' "$APKSCAN" | tee -a "$NOTES" >/dev/null
case "$APKSCAN" in
  *BLOCKED_STUB_BASE_IN_APK*) note "  STOP: this APK still points at the QA stub - no login attempted"; note "VERDICT: BLOCKED_STUB_BASE_IN_APK"; exit 3 ;;
esac
# a clean state is what the ticket asks for: pm clear, then the real path from zero
adb shell pm clear "$PKG" >/dev/null 2>&1 || true
# a restored backup can put the old base URL back after install, so kill restore and prove the prefs
adb shell settings put secure backup_enabled 0 >/dev/null 2>&1 || true
adb shell bmgr disable >/dev/null 2>&1 || true
adb shell bmgr wipe android/"$PKG" >/dev/null 2>&1 || true
note "  package state: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -E 'versionCode=|firstInstallTime|lastUpdateTime' | tr -d '\r' | paste -sd' | ' -)"
# this build is release: run-as is refused by the OS, so prefs cannot be read here.
# that is expected, not a failure - the clean-start proof is pm clear + firstInstallTime.
RA=$(adb shell run-as "$PKG" ls shared_prefs 2>&1 | tr -d '\r' | head -2)
note "  PREFS_UNREADABLE_RELEASE: run-as on a release build says: $(printf '%s' "$RA" | paste -sd' ' -)"
note "  backup path killed: backup_enabled=$(adb shell settings get secure backup_enabled 2>/dev/null | tr -d '\r')"
note "  pm clear done - the app starts from zero"
note "  PM_CLEAR_DONE: yes (this run started with a cold cache, so a cached map style cannot explain a missing banner)"
note "  firstInstallTime: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 firstInstallTime | tr -d '\r' | sed 's/^ *//')"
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
note "  prefs after onboarding: $(adb shell run-as "$PKG" cat shared_prefs/*.xml 2>&1 | tr -d '\r' | grep -iE 'http|base|k4' | head -5 | paste -sd' | ' -)"
note "  focus after onboarding: $(focus)"
dump "s3-login" && show "s3-login"

note "=== step 2: login with the QA account ==="
# main's reading of the patch: shArmMapWatch fires 6s after Home opens and only if !shStyleLoaded,
# so the tile host must be blocked BEFORE the map ever loads - not after.
note "  arming the tile block before login, so the style cannot load"
ROOTED=0
adb root >/dev/null 2>&1 && { sleep 2; adb wait-for-device >/dev/null 2>&1; ROOTED=1; }
note "  adb root: $([ "$ROOTED" = "1" ] && echo ok || echo failed) | whoami=$(adb shell whoami 2>/dev/null | tr -d '\r')"
SNI_OK=0
if [ "$ROOTED" = "1" ]; then
  adb shell 'iptables -I OUTPUT -p tcp --dport 443 -m string --algo bm --string "openfreemap" -j REJECT' >/dev/null 2>&1 || true
  C=$(adb shell 'iptables -L OUTPUT -n 2>/dev/null | grep -c openfreemap' 2>/dev/null | tr -d '\r')
  case "$C" in ''|0) SNI_OK=0 ;; *) SNI_OK=1 ;; esac
fi
TILEIPS=$(getent hosts tiles.openfreemap.org 2>/dev/null | awk '{print $1}' | sort -u | paste -sd' ' -)
[ -z "$TILEIPS" ] && TILEIPS=$(python3 -c 'import socket;print(" ".join(sorted({r[4][0] for r in socket.getaddrinfo("tiles.openfreemap.org",443)})))' 2>/dev/null)
note "  SNI rule: $([ "$SNI_OK" = "1" ] && echo ACTIVE || echo NOT_AVAILABLE) | tiles.openfreemap.org -> ${TILEIPS:-NONE}"
IP_OK=0
if [ "$ROOTED" = "1" ] && [ -n "$TILEIPS" ]; then
  for ip in $TILEIPS; do adb shell "iptables -I OUTPUT -d $ip -j REJECT" >/dev/null 2>&1 || true; done
  C=$(adb shell 'iptables -L OUTPUT -n 2>/dev/null | grep -c REJECT' 2>/dev/null | tr -d '\r')
  case "$C" in ''|0) IP_OK=0 ;; *) IP_OK=1 ;; esac
fi
if [ "$SNI_OK" = "1" ]; then
  note "  CUT_MODE: SNI_ONLY - TLS to any host whose ClientHello carries openfreemap is rejected; the API is untouched"
elif [ "$IP_OK" = "1" ]; then
  note "  CUT_MODE: TILE_IPS_ONLY - REJECT on ${TILEIPS}; the API is untouched"
else
  note "  CUT_MODE: NONE - the tile block did not take, so the map will load and no banner is expected"
  note "  CUT_MODE_WARNING: nothing is being measured in this run"
fi
API_BEFORE=$(adb logcat -d 2>/dev/null | grep -c 'ShHttp')
note "  api calls before login (blocked already): $API_BEFORE"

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
ROUTEME=$(adb logcat -d 2>/dev/null | tr -d '\r' | grep -c 'route=me')
note "  login evidence: route=me lines in logcat = $ROUTEME"
adb logcat -d 2>/dev/null | tr -d '\r' | grep -E 'ShHttp' | grep -E 'route=|login' | tail -4 | sed 's/^/    /' | tee -a "$NOTES" >/dev/null
if [ "$ROUTEME" -eq 0 ]; then
  note "  BANNER_NOT_MEASURED: zero route=me lines - the login did not reach the live server"
  note "VERDICT: BLOCKED_NO_LOGIN"
  exit 3
fi
note "  LOGIN_CONFIRMED: route=me seen $ROUTEME time(s) - the banner measurement below counts"
note "  prefs after login: PREFS_UNREADABLE_RELEASE (release build, run-as refused by the OS)"
F2=$(focus)
case "$F2" in
  *HomeActivity*) note "  TOP_SCREEN: HomeActivity - inside the app" ;;
  *"$PKG"*) note "  TOP_SCREEN: still in $PKG but not HomeActivity: $F2" ;;
  *) note "  TOP_SCREEN: not in the app: $F2"; note "  STOP: never got inside the app - the focus line above is the reason" ;;
esac
note "=== map watchdog probe v6: pixel test of the retry pill, blocked first then unblocked ==="
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
# the pill from the patch: 0xCC0F1B3D background, white text, bottom-centre, 24dp above the root's bottom.
# measured as pixels, not as text: a dark navy block, wider than it is tall, centred horizontally.
detect_banner(){ local png="$1" tag="$2"
  local conv="convert"; command -v convert >/dev/null 2>&1 || conv="magick convert"
  local H W
  H=$(identify -format '%h' "$png" 2>/dev/null); W=$(identify -format '%w' "$png" 2>/dev/null)
  if [ -z "$H" ] || [ -z "$W" ]; then note "  PIXEL_READ_FAILED[$tag]: identify gave no size"; return 2; fi
  note "  [$tag] frame ${W}x${H} - scanning the WHOLE frame: any navy block holding white text counts"
  # the program goes in a FILE and the pixels go down the pipe: a heredoc on python3 would eat stdin
  # and the detector would then "measure" zero pixels and answer ABSENT - that bug is why run 50897637290
  # and run 50900078211 printed PILL_ABSENT without reading a single pixel.
  cat > /tmp/det.py <<'PYD'
import sys, re
tag, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rows = {}
whites = []
seen = 0
for line in sys.stdin:
    m = re.match(r'(\d+),(\d+): \((\d+),(\d+),(\d+)', line)
    if not m:
        continue
    seen += 1
    x, y, r, g, b = (int(v) for v in m.groups())
    if b > r + 18 and b > g + 8 and r < 125 and g < 125 and b < 175:
        rows.setdefault(y, []).append(x)
    elif r > 235 and g > 235 and b > 235:
        whites.append((x, y))
print("  PIXELS_SEEN[%s]: %d of %d (%.1f%%)" % (tag, seen, W * H, 100.0 * seen / (W * H)))
if seen < W * H * 0.90:
    print("  PIXEL_READ_INCOMPLETE[%s]: the frame was not fully read, so there is no verdict" % tag)
    sys.exit(2)
long_rows = []
for y, xs in rows.items():
    xs.sort()
    run = best = 1
    for i in range(1, len(xs)):
        run = run + 1 if xs[i] == xs[i - 1] + 1 else 1
        best = max(best, run)
    if best >= 150:
        long_rows.append((y, min(xs), max(xs), best))
long_rows.sort()
if not long_rows:
    print("  PIXELS[%s]: rows_with_run>=150 = 0 -> PILL_ABSENT" % tag)
    sys.exit(1)
y0, y1 = long_rows[0][0], long_rows[-1][0]
x0 = min(r[1] for r in long_rows); x1 = max(r[2] for r in long_rows)
widest = max(r[3] for r in long_rows)
inside = sum(1 for (x, y) in whites if x0 <= x <= x1 and y0 <= y <= y1)
height = y1 - y0
centred = abs(((x0 + x1) // 2) - (W // 2)) <= 90
print("  PIXELS[%s]: rows_with_run>=150 = %d, bbox x=%d..%d y=%d..%d (%dx%d), widest run=%d, white px inside=%d, centred=%s"
      % (tag, len(long_rows), x0, x1, y0, y1, x1 - x0, height, widest, inside, "yes" if centred else "no"))
print("  PILL_BBOX[%s]: %d,%d,%d,%d" % (tag, x0, y0, x1, y1))
ok = len(long_rows) >= 20 and height >= 30 and inside >= 60 and centred
# geometry of the pill: width share, text lines inside it, and how close the text runs to the edges
bw = x1 - x0
open('/tmp/bbox.txt', 'w').write("%d %d %d %d\n" % (x0, y0, x1, y1))
print("  BANNER_GEOM[%s]: block=%dx%d = %.0f%% of screen width, %.0f%% of height" % (tag, bw, height, 100.0 * bw / W, 100.0 * height / H))
if bw < 0.45 * W:
    print("  BANNER_BLOCK_NARROW[%s]: %d px of %d (%.0f%%), below the 45%% a readable message needs" % (tag, bw, W, 100.0 * bw / W))
wrows = {}
for (wx, wy) in whites:
    if x0 <= wx <= x1 and y0 <= wy <= y1:
        wrows.setdefault(wy, []).append(wx)
ys = sorted(wrows)
groups = []
cur = []
for y in ys:
    if cur and y - cur[-1] > 3:
        groups.append(cur); cur = [y]
    elif not cur:
        cur = [y]
    else:
        cur.append(y)
if cur:
    groups.append(cur)
print("  BANNER_TEXT_LINES[%s]: %d" % (tag, len(groups)))
for i, g in enumerate(groups, 1):
    tx0 = min(min(wrows[y]) for y in g); tx1 = max(max(wrows[y]) for y in g)
    lm = tx0 - x0; rm = x1 - tx1
    print("    line%d y=%d..%d width=%d (%.0f%% of block) left_margin=%d right_margin=%d"
          % (i, g[0], g[-1], tx1 - tx0, 100.0 * (tx1 - tx0) / bw, lm, rm))
    if lm <= 6 or rm <= 6:
        print("  BANNER_TEXT_EDGE_TOUCH[%s]: line%d runs into the pill edge (margins %d/%d) - likely truncated" % (tag, i, lm, rm))
if len(groups) < 2:
    print("  BANNER_SINGLE_LINE[%s]: only %d text line(s) inside the pill" % (tag, len(groups)))
print("  NOTE[%s]: geometry cannot prove a string is complete - a cut string can still leave wide margins, so read BANNER_TEXT below" % tag)
print("  PILL_VERDICT[%s]: %s" % (tag, "PILL_PRESENT" if ok else "PILL_ABSENT"))
sys.exit(0 if ok else 1)
PYD
  $conv "$png" -depth 8 txt:- 2>/dev/null | python3 /tmp/det.py "$tag" "$W" "$H"
  return $?
}
# ---- A) with the tiles blocked, the style cannot load, so the 6s watchdog must fire
note "  waiting 10s on Home with the tiles blocked (watchdog fires at 6s)"
sleep 10
cap "s21-blocked"
note "  focus: $(focus)"
API_AFTER=$(adb logcat -d 2>/dev/null | grep -c 'ShHttp')
note "  api calls before/after login with the block on: $API_BEFORE -> $API_AFTER (must increase: the app is online)"
detect_banner "out/s21-blocked.$RUNTS.png" "blocked"; BLOCKED_PILL=$?
# what the pill actually says: geometry cannot see a truncated string, so read it when arabic OCR exists
if [ -s /tmp/bbox.txt ] && tesseract --list-langs 2>/dev/null | grep -qi '^ara$'; then
  read -r BX0 BY0 BX1 BY1 < /tmp/bbox.txt
  convert "out/s21-blocked.$RUNTS.png" -crop "$((BX1-BX0+1))x$((BY1-BY0+1))+$BX0+$BY0" +repage /tmp/pill.png 2>/dev/null || true
  PILLTXT=$(tesseract /tmp/pill.png - -l ara 2>/dev/null | tr -s ' \n' ' ' | head -c 200)
  note "  BANNER_TEXT[blocked]: ${PILLTXT:-OCR_EMPTY}"
  note "  (compare this with sh_map_retry_msg + retry in values-ar: a shorter string means the text is clipped)"
else
  note "  BANNER_TEXT[blocked]: OCR_UNAVAILABLE (no arabic pack or no block found) - the text was not read"
fi
# ---- B) unblock, restart the app: same screen, map loading, the pill must NOT be there
note "  removing the block and restarting the app for the baseline"
adb shell 'iptables -D OUTPUT -p tcp --dport 443 -m string --algo bm --string "openfreemap" -j REJECT' >/dev/null 2>&1 || true
for ip in $TILEIPS; do adb shell "iptables -D OUTPUT -d $ip -j REJECT" >/dev/null 2>&1 || true; done
note "  rules left: $(adb shell 'iptables -L OUTPUT -n 2>/dev/null | grep -c REJECT' 2>/dev/null | tr -d '\r')"
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 2
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 10
cap "s22-baseline"
note "  focus: $(focus)"
detect_banner "out/s22-baseline.$RUNTS.png" "baseline"; BASE_PILL=$?
# ---- verdict: the difference between the two frames is the evidence
if [ "$BLOCKED_PILL" = "2" ] || [ "$BASE_PILL" = "2" ]; then
  note "  BANNER_NOT_VERIFIED: the frames could not be read as pixels"
  note "VERDICT: BANNER_NOT_VERIFIED"
elif [ "$SNI_OK" != "1" ] && [ "$IP_OK" != "1" ]; then
  note "  BANNER_NOT_VERIFIED: no tile block was in place, so nothing was made to fail"
  note "VERDICT: BANNER_NOT_VERIFIED"
elif [ "$API_AFTER" -le "$API_BEFORE" ]; then
  note "  BANNER_NOT_VERIFIED: the app stopped calling the API too, so the screen state is not the map alone"
  note "VERDICT: BANNER_NOT_VERIFIED"
elif [ "$BLOCKED_PILL" = "0" ] && [ "$BASE_PILL" != "0" ]; then
  note "  COMPARISON: blocked=PILL_PRESENT baseline=PILL_ABSENT -> the pill appears only when the style cannot load"
  note "VERDICT: BANNER_PRESENT"
elif [ "$BLOCKED_PILL" != "0" ] && [ "$BASE_PILL" != "0" ]; then
  note "  COMPARISON: blocked=PILL_ABSENT baseline=PILL_ABSENT, with the block on and the API alive"
  note "VERDICT: BANNER_ABSENT_CONFIRMED"
else
  note "  COMPARISON: blocked=$BLOCKED_PILL baseline=$BASE_PILL -> the pill shows even with the map working, so it is not the map watchdog"
  note "VERDICT: BANNER_NOT_VERIFIED"
fi
note "  maplibre log lines: $(adb logcat -d -v time 2>/dev/null | grep -ciE 'maplibre|tiles\.openfreemap|setStyle')"
adb logcat -d -v time 2>/dev/null | grep -iE 'maplibre|MapLibre|tiles\.openfreemap|setStyle|SSL|UnknownHost' | head -40 | sed 's/^/    /' | tee -a "$NOTES" >/dev/null
adb logcat -d -v time > "$LOG/logcat-map.txt" 2>/dev/null || true
note "  device-side grep skipped: PREFS_UNREADABLE_RELEASE (release build, run-as refused by the OS)"
note "  host evidence from logcat:"
adb logcat -d 2>/dev/null | grep -oiE 'https?://[A-Za-z0-9./_-]*(qa-[a-f0-9]+)?[A-Za-z0-9./_-]*' | sort | uniq -c | sort -rn | head -10 | sed 's/^/    /' | tee -a "$NOTES" >/dev/null
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: MAP_PROBE_FINISHED (the banner verdict is the BANNER_* line above)"
