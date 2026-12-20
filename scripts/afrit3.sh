#!/usr/bin/env bash
# sikka driver (com.sikka.driver) - return-trip switch test, evidence only.
# Six states, one frame each, every frame name carries the run's own timestamp so a
# stale file can never be mistaken for a fresh capture:
#   01-launch                 app just opened
#   02-settings-default       price-per-km field + "احسب مشوار الرجوع" switch OFF + caption
#   03-settings-toggled       same screen after tapping the switch (caption must change)
#   04-settings-after-restart app force-stopped, reopened, settings again (switch still on?)
#   05-trip-switch-on         a trip card with the expected price while the switch is ON
#   06-trip-switch-off        the same card after turning the switch OFF (distance/price drop)
# SAFETY: read-only walk. No booking, no accept-trip, no start/finish trip, no payment,
# no account creation. Taps on such labels are refused by tap_g().
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs

# SH_MASK: one shared masker for every capture; installed here so no call site can forget it.
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"
: > "$NOTES"
CMDS="$LOG/cmds.txt"
: > "$CMDS"
MAN="$LOG/manifest.txt"
: > "$MAN"
RUNTS="$(date +%Y%m%d-%H%M%S)"
note(){ echo "$*" | tee -a "$NOTES"; }

SRC_URL="${APK_URL:-}"
PKG="${APP_PACKAGE:-}"
[ -z "$PKG" ] && case "$SRC_URL" in *afrit*|*sikka*) PKG="com.sikka.driver" ;; esac
if [ -z "$PKG" ]; then note "APP_PACKAGE_MISSING"; note "VERDICT: BLOCKED_NO_PACKAGE"; exit 2; fi
note "package: $PKG"
note "source apk url: ${SRC_URL:-<not set>}"
note "run timestamp: $RUNTS (every frame name carries it)"
note "no login needed for this test: the driver app opens straight to its home screen"

shot(){ adb exec-out screencap -p > "out/$1.$RUNTS.png" 2>/dev/null || true; }
anim_off(){ adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }
grab_ui(){ local out="$1" ok=0
 anim_off; sleep 1
 for mode in "--compressed" ""; do
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   DOUT=$(adb shell uiautomator dump $mode /sdcard/ui.xml 2>&1 | tr -d '\r' | head -3)
   DRC=$?
   echo "  dump[$mode] rc=$DRC out=$DOUT" >> "$LOG/dump-diag.txt"
   rm -f "$out"
   adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   if grep -q '<hierarchy' "$out" 2>/dev/null; then ok=1; break; fi
 done
 if [ "$ok" != "1" ]; then
   note "  uiautomator gave no idle state; retrying once"
   anim_off; sleep 2
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   adb shell uiautomator dump --compressed /sdcard/ui.xml >/dev/null 2>&1 || true
   rm -f "$out"
   adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   grep -q '<hierarchy' "$out" 2>/dev/null && ok=1
 fi
 [ "$ok" = "1" ]; }
dump(){ local n="$1"
 if grab_ui "$LOG/ui-$n.xml"; then echo "$n uiautomator" >> "$LOG/method.txt"
 else note "  DUMP_FAILED $n (no idle state) - no numbers from this screen"; fi
 lines_of "$LOG/ui-$n.xml" > "$LOG/lines-$n.txt" 2>/dev/null || true
 state_of "$LOG/ui-$n.xml" > "$LOG/state-$n.txt" 2>/dev/null || true
}
cap(){ local n="$1"
 shot "$n"
 dump "$n"
 local f="out/$n.$RUNTS.png"
 if [ -s "$f" ]; then
   local h; h=$(sha256sum "$f" | cut -d' ' -f1)
   echo "$h  $f" >> "$MAN"
   note "  frame $n.$RUNTS.png sha256=$h bytes=$(wc -c < "$f")"
 else
   note "  frame $n.$RUNTS.png MISSING"
 fi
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
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
    b = bb(n)
    if (t or d) and b:
        rows.append((b[1], b[0], (t or d), (n.get('class') or '').split('.')[-1]))
for y, x, t, c in sorted(rows):
    print("    y=%-4d x=%-4d %-20s %s" % (y, x, c[:20], t))
PYL
}

state_of(){ python3 - "$1" <<'PYL2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("  (no tree)"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
print("  EDIT FIELDS:")
found = False
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        b = bb(n); found = True
        print("    value=%r hint=%r bounds=%s" % ((n.get('text') or ''), (n.get('content-desc') or ''), b))
if not found: print("    none")
print("  SWITCHES / CHECKABLES:")
sw = []
for n in r.iter('node'):
    cls = n.get('class') or ''; rid = (n.get('resource-id') or '').split('/')[-1]
    if n.get('checkable') == 'true' or 'Switch' in cls or 'CheckBox' in cls or 'ToggleButton' in cls:
        b = bb(n); sw.append((b, rid, cls.split('.')[-1], n.get('checked')))
        print("    id=%-22s class=%-14s checked=%-6s bounds=%s" % (rid, cls.split('.')[-1], n.get('checked'), b))
if not sw: print("    none")
print("  CAPTION LINES AROUND EACH SWITCH:")
for b, rid, cls, ch in sw:
    if not b: continue
    print("    --- near %s (checked=%s) ---" % (rid or cls, ch))
    near = []
    for n in r.iter('node'):
        t = (n.get('text') or '').strip()
        nb = bb(n)
        if t and nb and nb[1] >= b[1] - 80 and nb[1] <= b[3] + 160:
            near.append((nb[1], t))
    for y, t in sorted(near)[:8]:
        print("      y=%-4d %s" % (y, t))
PYL2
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
            if cur.get('clickable') == 'true':
                best = cur; break
            cur = parent.get(cur)
        m = re.findall(r'\d+', best.get('bounds') or n.get('bounds') or '')
        if len(m) == 4:
            print((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2); break
PYB
}

# tap with a refusal list: nothing that books, accepts, starts, ends or pays for a trip
tap_g(){ local label="$1" xy="$2"
 case "$label" in
   *تأكيد*|*احجز*|*قبول*|*ابدأ*|*بدء*|*إنهاء*|*انهاء*|*تسليم*|*دفع*|*سحب*|*تحويل*|*حذف*|*شراء*|*Confirm*|*Accept*|*Start*|*Finish*|*Pay*|*Delete*)
     note "  REFUSED tap '$label' (write/commit action) at ${xy:-?}"; return 1 ;;
 esac
 [ -z "$xy" ] && return 1
 note "  tap '$label' at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; return 0
}

MENU_TAP(){ python3 - "$1" <<'PYM'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'ImageButton' in (n.get('class') or '') or 'Button' in (n.get('class') or ''):
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4:
            x1, y1, x2, y2 = map(int, m)
            if y1 < 120 and (x2 - x1) <= 70:
                print((x1 + x2)//2, (y1 + y2)//2); break
PYM
}

open_settings(){ local base="$1" out="$2"
 for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات" "حسابي" "الملف الشخصي"; do
   T=$(btn_xy "$LOG/ui-$base.xml" "$lbl" || true)
   if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 5; cap "$out"; return 0; fi
 done
 local MB; MB=$(MENU_TAP "$LOG/ui-$base.xml" || true)
 note "  no settings label on $base; menu button at ${MB:-none}"
 if [ -n "$MB" ]; then
   adb shell input tap $MB >/dev/null 2>&1 || true; sleep 4; cap "${base}-menu"
   for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات"; do
     T=$(btn_xy "$LOG/ui-${base}-menu.xml" "$lbl" || true)
     if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 5; cap "$out"; return 0; fi
   done
 fi
 return 1
}

SWITCH_XY(){ python3 - "$1" <<'PYSW2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2) if len(m) == 4 else None
cands = []
for n in r.iter('node'):
    cls = n.get('class') or ''
    if n.get('checkable') == 'true' or 'Switch' in cls or 'CheckBox' in cls or 'ToggleButton' in cls:
        p = c(n.get('bounds'))
        if p: cands.append(p)
if cands:
    print(cands[0][0], cands[0][1])
PYSW2
}

note "=== install 0.6.57 (fresh, so the switch default is genuine) ==="
adb uninstall "$PKG" >/dev/null 2>&1 || true
note "  old build before install: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' - || echo none)"
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true)
echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"
  note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3
fi
note "  installed: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256 on device side: $(sha256sum out/app.apk | cut -d' ' -f1)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 && note "  granted $perm" || note "  not granted here: $perm"
done

note "=== 01: launch ==="
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
note "  focus: $(focus)"
cap 01-launch
adb logcat -d 2>/dev/null | grep -E 'ANR in |not responding|FATAL EXCEPTION' | tail -5 | sed 's/^/    anr: /' >> "$NOTES" || true

note "=== 02: settings, switch untouched ==="
if open_settings 01-launch 02-settings-default; then
  note "  focus on settings: $(focus)"
  sed 's/^/  /' "$LOG/state-02-settings-default.txt" >> "$NOTES" 2>/dev/null || true
  SW=$(SWITCH_XY "$LOG/ui-02-settings-default.xml" || true)
  note "  switch centre: ${SW:-NOT FOUND}"
else
  note "  SETTINGS_NOT_REACHED"
fi

note "=== 03: tap the switch ==="
if [ -n "${SW:-}" ]; then
  tap_g "return-trip switch" "$SW" || true
  sleep 3
  cap 03-settings-toggled
  sed 's/^/  /' "$LOG/state-03-settings-toggled.txt" >> "$NOTES" 2>/dev/null || true
else
  note "  SWITCH_NOT_FOUND: nothing to tap; the caption comparison cannot run"
fi

note "=== 04: force-stop, reopen, settings again (does it persist?) ==="
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 10
cap 04-after-restart
if open_settings 04-after-restart 05-settings-again; then
  sed 's/^/  /' "$LOG/state-05-settings-again.txt" >> "$NOTES" 2>/dev/null || true
else
  note "  SETTINGS_NOT_REACHED_AFTER_RESTART"
fi

note "=== 06: a trip card while the switch is ON ==="
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
cap 06-home-before-trip
TRIP=""
for lbl in "رحلات" "الرحلات" "رحلاتي" "الطلبات" "طلبات" "Trips"; do
  T=$(btn_xy "$LOG/ui-06-home-before-trip.xml" "$lbl" || true)
  if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 4; cap 07-trips-tab; TRIP="$lbl"; break; fi
done
[ -z "$TRIP" ] && note "  no trips tab label found on the home screen"
# the first tappable row that looks like a trip: a distance ("كم") or a price ("ج.م" / "ج/")
CARD=$(python3 - "$LOG/ui-07-trips-tab.xml" <<'PYC'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2) if len(m) == 4 else None
best = None
for n in r.iter('node'):
    t = (n.get('text') or '')
    if ('كم' in t or 'ج/' in t or 'ج.م' in t) and n.get('clickable') == 'true':
        p = c(n.get('bounds'))
        if p: best = p; break
if best is None:
    for n in r.iter('node'):
        if n.get('clickable') == 'true':
            p = c(n.get('bounds'))
            b = re.findall(r'-?\d+', n.get('bounds') or '')
            if p and len(b) == 4 and (int(b[3]) - int(b[1])) > 90:
                best = p; break
if best: print(best[0], best[1])
PYC
)
note "  first trip row at ${CARD:-NOT FOUND}"
if [ -n "$CARD" ]; then
  adb shell input tap $CARD >/dev/null 2>&1 || true
  sleep 5
  cap 08-trip-card-switch-on
  sed 's/^/  /' "$LOG/lines-08-trip-card-switch-on.txt" >> "$NOTES" 2>/dev/null || true
else
  note "  TRIP_NOT_FOUND: no trip row on this screen, so no price can be read"
fi

note "=== 09: switch OFF, same card again ==="
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
cap 09-home-for-settings
if open_settings 09-home-for-settings 10-settings-off; then
  SW2=$(SWITCH_XY "$LOG/ui-10-settings-off.xml" || true)
  note "  switch centre now: ${SW2:-NOT FOUND}"
  if [ -n "${SW2:-}" ]; then
    tap_g "return-trip switch off" "$SW2" || true; sleep 3; cap 11-settings-off-after-tap
    sed 's/^/  /' "$LOG/state-11-settings-off-after-tap.txt" >> "$NOTES" 2>/dev/null || true
  fi
else
  note "  SETTINGS_NOT_REACHED_FOR_OFF"
fi
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
cap 12-home-after-off
CARD2=$(python3 - "$LOG/ui-12-home-after-off.xml" <<'PYC2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0]) + int(m[2])) // 2, (int(m[1]) + int(m[3])) // 2) if len(m) == 4 else None
best = None
for n in r.iter('node'):
    t = (n.get('text') or '')
    if ('كم' in t or 'ج/' in t or 'ج.م' in t) and n.get('clickable') == 'true':
        p = c(n.get('bounds'))
        if p: best = p; break
if best: print(best[0], best[1])
PYC2
)
if [ -n "$CARD2" ]; then
  adb shell input tap $CARD2 >/dev/null 2>&1 || true; sleep 5
  cap 13-trip-card-switch-off
  sed 's/^/  /' "$LOG/lines-13-trip-card-switch-off.txt" >> "$NOTES" 2>/dev/null || true
else
  note "  TRIP_NOT_FOUND_AFTER_OFF: the card cannot be re-read from this screen"
fi

note "=== price lines, side by side ==="
for f in 08-trip-card-switch-on 13-trip-card-switch-off; do
  note "  --- $f ---"
  if [ -f "$LOG/lines-$f.txt" ]; then
    grep -E 'كم|ج/|ج\.م|السعر|المتوقع|رايح|جاي' "$LOG/lines-$f.txt" | sed 's/^/  /' >> "$NOTES" || note "    (no price/distance line in this dump)"
  else
    note "    no dump for $f"
  fi
done
note "--- captions under the switch, all three states ---"
for f in 02-settings-default 03-settings-toggled 05-settings-again 11-settings-off-after-tap; do
  note "  --- $f ---"
  sed -n '/CAPTION/,$p' "$LOG/state-$f.txt" 2>/dev/null | sed 's/^/  /' >> "$NOTES" || note "    no state for $f"
done
note "=== device name the app could send ==="
note "  Build.MODEL=$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
note "  frames: $(wc -l < "$MAN") with a run timestamp of $RUNTS"
note "VERDICT: AFRIT_RETURN_TRIP_TEST_DONE"
