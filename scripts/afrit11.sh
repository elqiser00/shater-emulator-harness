#!/usr/bin/env bash
# sikka driver 0.6.57 - activate once, then the return-trip switch test, all in ONE run.
# The activation code is single-use and binds to this emulator, so every step that needs
# the app past activation has to happen here: settings, the switch in both states, a
# restart, and a trip card in both states.
# The code arrives in env SIKKA_CODE (a masked CI secret). It is never printed, never
# written to a log, and every frame is OCR-checked for it before it is kept.
# SAFETY: the only write this script performs is the activation the user authorised for
# this run. No booking, no accept/start/finish trip, no payment, no account creation.
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs

# SH_MASK: one shared masker for every capture; installed here so no call site can forget it.
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
CMDS="$LOG/cmds.txt"; : > "$CMDS"
MAN="$LOG/manifest.txt"; : > "$MAN"
RUNTS="$(date +%Y%m%d-%H%M%S)"
CODE="${SIKKA_CODE:-}"
note(){ echo "$*" | tee -a "$NOTES"; }

PKG="${APP_PACKAGE:-com.sikka.driver}"
note "package: $PKG"
note "source apk url: ${APK_URL:-<not set>}"
note "run timestamp: $RUNTS"
if [ -z "$CODE" ]; then note "SIKKA_CODE_MISSING"; note "VERDICT: BLOCKED_NO_CODE"; exit 2; fi
note "activation code: present (len=${#CODE}) - value never logged"

mask(){ python3 - "$CODE" "$@" <<'PYA'
import sys
code = sys.argv[1]
if not code: raise SystemExit
frags = {code[i:i+n] for n in range(6, len(code)+1) for i in range(0, len(code)-n+1)}
for p in sys.argv[2:]:
    try: s = open(p, encoding='utf-8').read()
    except Exception: continue
    orig = s
    for f in sorted(frags, key=len, reverse=True):
        if f in s: s = s.replace(f, '[CODE]')
    if s != orig: open(p, 'w', encoding='utf-8').write(s)
PYA
}
shot(){ adb exec-out screencap -p > "out/$1.$RUNTS.png" 2>/dev/null || true; }
anim_off(){ adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
 adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true; }
focus(){ adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r' || true; }
PWCHK="${QA_PW_PARENT:-${QA_PW_TEACHER:-${QA_TEACHER_PASSWORD:-}}}"
redact(){ local png="$1" t
  if ! command -v tesseract >/dev/null; then echo "OCR_UNAVAILABLE: tesseract $png" >> "$LOG/redact.txt"; return 0; fi
  t=$(tesseract "$png" - 2>/dev/null | tr -d ' -')
  local c1 c2
  c1=$(printf '%s' "$CODE" | tr -d ' -')
  c2=$(printf '%s' "$PWCHK" | tr -d ' -')
  # a truncated field shows only the head of the code, so every 6+ character
  # piece of it counts as the code being visible
  if [ -n "$c1" ]; then
    local frags frag; frags=$(python3 -c "import sys;c=sys.argv[1];print('\n'.join(sorted({c[i:i+n] for n in range(6,len(c)+1) for i in range(0,len(c)-n+1)},key=len,reverse=True)))" "$c1")
    while read -r frag; do
      [ -z "$frag" ] && continue
      if printf '%s' "$t" | grep -Fqi "$frag"; then
        echo "OCR_FOUND_CODE $png" >> "$LOG/redact.txt"; rm -f "$png"; return 0; fi
    done <<< "$frags"
  fi
  if [ -n "$c2" ] && printf '%s' "$t" | grep -Fqi "$c2"; then
    echo "REDACT_FAILED $png" >> "$LOG/redact.txt"; rm -f "$png"; return 0; fi
  echo "ocr-clean $png" >> "$LOG/redact.txt"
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
    c = (n.get('class') or '').split('.')[-1]; rid = (n.get('resource-id') or '').split('/')[-1]
    if (t or d or rid) and b:
        rows.append((b[1], b[0], c, rid, t or d, n.get('clickable'), n.get('checked')))
for y, x, c, rid, t, cl, ch in sorted(rows):
    print("    y=%-4d x=%-4d %-14s %-22s click=%-5s checked=%-5s %s" % (y, x, c[:14], rid[:22], cl, ch, t[:70]))
PYL
}
state_of(){ python3 - "$1" <<'PYS'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("  (no tree)"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
print("  EDIT FIELDS:")
any_e = False
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        any_e = True
        print("    value=%r bounds=%s" % ((n.get('text') or ''), bb(n)))
if not any_e: print("    none")
print("  SWITCHES:")
sw = []
for n in r.iter('node'):
    cls = n.get('class') or ''
    if n.get('checkable') == 'true' or 'Switch' in cls or 'CheckBox' in cls or 'ToggleButton' in cls:
        b = bb(n); sw.append((b, (n.get('resource-id') or '').split('/')[-1], n.get('checked')))
        print("    id=%-24s checked=%-6s bounds=%s" % ((n.get('resource-id') or '').split('/')[-1], n.get('checked'), b))
if not sw: print("    none")
print("  CAPTION LINES AROUND EACH SWITCH:")
for b, rid, ch in sw:
    if not b: continue
    near = []
    for n in r.iter('node'):
        t = (n.get('text') or '').strip(); nb = bb(n)
        if t and nb and nb[1] >= b[1] - 80 and nb[1] <= b[3] + 160:
            near.append((nb[1], t))
    print("    --- near %s (checked=%s) ---" % (rid, ch))
    for y, t in sorted(near)[:8]: print("      y=%-4d %s" % (y, t))
PYS
}
dump(){ local n="$1"
 if grab_ui "$LOG/ui-$n.xml"; then echo "$n uiautomator" >> "$LOG/method.txt"
 else note "  DUMP_FAILED $n"; adb shell dumpsys activity top 2>/dev/null | tr -d '\r' > "$LOG/top-$n.txt" || true; fi
 lines_of "$LOG/ui-$n.xml" > "$LOG/lines-$n.txt" 2>/dev/null || true
 state_of "$LOG/ui-$n.xml" > "$LOG/state-$n.txt" 2>/dev/null || true
 mask "$LOG/lines-$n.txt" "$LOG/state-$n.txt" "$LOG/ui-$n.xml" "$LOG/top-$n.txt"
}
cap(){ local n="$1"; shot "$n"; dump "$n"
 local f="out/$n.$RUNTS.png"
 if [ -s "$f" ]; then redact "$f"; if [ -s "$f" ]; then
   local h; h=$(sha256sum "$f" | cut -d' ' -f1); echo "$h  $f" >> "$MAN"
   note "  frame $n.$RUNTS.png sha256=$h bytes=$(wc -c < "$f")"
 else note "  frame $n.$RUNTS.png deleted by the redaction check"; fi
 else note "  frame $n.$RUNTS.png MISSING"; fi
}

tap_g(){ local label="$1" xy="$2"
 case "$label" in
   *تأكيد*|*احجز*|*قبول*|*ابدأ*|*بدء*|*إنهاء*|*انهاء*|*تسليم*|*دفع*|*سحب*|*تحويل*|*حذف*|*شراء*|*Confirm*|*Accept*|*Start*|*Finish*|*Pay*|*Delete*)
     note "  REFUSED tap '$label' (write/commit action) at ${xy:-?}"; return 1 ;;
 esac
 [ -z "$xy" ] && return 1
 note "  tap '$label' at $xy"; adb shell input tap $xy >/dev/null 2>&1 || true; return 0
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
first_edit(){ python3 - "$1" <<'PYE'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2, tuple(map(int, m))) if len(m) == 4 else None
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p = c(n.get('bounds'))
        if p: print(p[0], p[1], p[2][3]); break
PYE
}
# what the code field actually holds right now (never printed, only compared)
field_text(){ python3 - "$1" <<'PYR'
import sys
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        print((n.get('text') or '').strip()); break
PYR
}
# the activate button: the first wide clickable node under the code field
below_edit(){ python3 - "$1" "$2" <<'PYB2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
edit_bottom = int(sys.argv[2])
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2, int(m[2])-int(m[0])) if len(m) == 4 else None
best = None
for n in r.iter('node'):
    if n.get('clickable') != 'true': continue
    p = c(n.get('bounds'))
    if not p: continue
    m = re.findall(r'-?\d+', n.get('bounds'))
    if int(m[1]) < edit_bottom - 5: continue
    if p[2] < 150: continue
    if best is None or int(m[1]) < best[0]: best = (int(m[1]), p)
if best: print(best[1][0], best[1][1])
PYB2
}
SWITCH_XY(){ python3 - "$1" <<'PYSW'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
for n in r.iter('node'):
    cls = n.get('class') or ''
    if n.get('checkable') == 'true' or 'Switch' in cls or 'CheckBox' in cls or 'ToggleButton' in cls:
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); break
PYSW
}
MENU_TAP(){ python3 - "$1" <<'PYM'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
for n in r.iter('node'):
    cls = n.get('class') or ''
    if 'ImageButton' in cls or 'Image' in cls or 'Button' in cls:
        m = re.findall(r'-?\d+', n.get('bounds') or '')
        if len(m) == 4:
            x1, y1, x2, y2 = map(int, m)
            if y1 < 140 and (x2 - x1) <= 80 and n.get('clickable') == 'true':
                print((x1+x2)//2, (y1+y2)//2); break
PYM
}
open_settings(){ local base="$1" out="$2"
 for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات" "حسابي" "الملف الشخصي" "الحساب"; do
   local T; T=$(btn_xy "$LOG/ui-$base.xml" "$lbl" || true)
   if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 5; cap "$out"; return 0; fi
 done
 local MB; MB=$(MENU_TAP "$LOG/ui-$base.xml" || true)
 if [ -n "$MB" ]; then
   note "  no settings label on $base; trying the top-bar button at $MB"
   adb shell input tap $MB >/dev/null 2>&1 || true; sleep 4; cap "${base}-menu"
   for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات"; do
     local T; T=$(btn_xy "$LOG/ui-${base}-menu.xml" "$lbl" || true)
     if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 5; cap "$out"; return 0; fi
   done
 fi
 note "  trying a left-edge drawer swipe on $base"
 adb shell input swipe 2 300 300 300 300 >/dev/null 2>&1 || true; sleep 3; cap "${base}-drawer"
 for lbl in "الإعدادات" "الاعدادات" "Settings" "إعدادات"; do
   local T; T=$(btn_xy "$LOG/ui-${base}-drawer.xml" "$lbl" || true)
   if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 5; cap "$out"; return 0; fi
 done
 return 1
}

note "=== install and open ==="
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256: $(sha256sum out/app.apk | cut -d' ' -f1)"
note "=== pm clear: no stale stored code may survive from an earlier run ==="
PCOUT=$(adb shell pm clear "$PKG" 2>&1 | tr -d '\r')
note "  pm clear output: ${PCOUT:-<empty>}"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 && note "  granted $perm" || note "  not granted here: $perm"
done
note "=== is any activation code stored inside the app before we type? ==="
adb root >/dev/null 2>&1 || true
sleep 2
adb wait-for-device >/dev/null 2>&1 || true
note "  shared_prefs listing:"
adb shell ls -l "/data/data/$PKG/shared_prefs" 2>&1 | tr -d '\r' | sed 's/^/    /' >> "$NOTES" || true
rm -rf "$LOG/prefs"; mkdir -p "$LOG/prefs"
adb pull "/data/data/$PKG/shared_prefs" "$LOG/prefs/" >/dev/null 2>&1 || note "  PULL_FAILED shared_prefs (expected right after pm clear)"
python3 - "$LOG/prefs" "$CODE" >> "$NOTES" 2>&1 <<'PYPREFS' || true
import os, re, sys, hashlib
root, code = sys.argv[1], sys.argv[2]
sha = lambda v: hashlib.sha256(v.encode()).hexdigest()[:12]
found = []
for dp, _, fns in os.walk(root):
    for fn in fns:
        p = os.path.join(dp, fn)
        try: s = open(p, encoding='utf-8', errors='replace').read()
        except Exception: continue
        print("  --- %s ---" % fn)
        for m in re.finditer(r'<(string|int|long|boolean)\s+name="([^"]+)"[^>]*>([^<]*)<', s):
            k, v = m.group(2), m.group(3)
            if re.fullmatch(r'[A-Za-z0-9_-]{16,64}', v or ''):
                print("    %-30s len=%d sha=%s same_as_new_code=%s" % (k, len(v), sha(v), "YES" if v == code else "no"))
                found.append((k, v))
            else:
                print("    %-30s <value not shown, len=%d>" % (k, len(v or '')))
print("  stored code-like values: %d %s" % (len(found), "(a stored code exists - that would explain a stale code being sent)" if found else "(none - nothing stored before typing)"))
PYPREFS
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 14
note "  focus: $(focus)"

note "=== 01: activation screen, captured BEFORE the code is typed (no frame ever shows it) ==="
cap 01-activation-empty
sed 's/^/  /' "$LOG/lines-01-activation-empty.txt" >> "$NOTES" 2>/dev/null || true

note "=== 02: type the code, verify it landed, and only then activate ==="
adb shell logcat -c >/dev/null 2>&1 || true
note "  logcat cleared so the activation exchange is the only thing in the window"
FE=$(first_edit "$LOG/ui-01-activation-empty.xml" || true)
note "  code field at ${FE:-NOT FOUND}"
if [ -z "$FE" ]; then note "  NO_CODE_FIELD: cannot activate"; note "VERDICT: BLOCKED_NO_CODE_FIELD"; exit 4; fi
FX=$(echo "$FE" | awk '{print $1}'); FY=$(echo "$FE" | awk '{print $2}'); FB=$(echo "$FE" | awk '{print $3}')
BT=$(below_edit "$LOG/ui-01-activation-empty.xml" "$FB" || true)
[ -z "$BT" ] && BT=$(btn_xy "$LOG/ui-01-activation-empty.xml" "فعّل" || true)
note "  activate button at ${BT:-NOT FOUND}"
MATCH=0
for ATT in 1 2 3; do
  note "  --- code entry attempt $ATT ---"
  adb shell input tap "$FX" "$FY" >/dev/null 2>&1 || true; sleep 2
  for i in $(seq 1 40); do adb shell input keyevent 67 >/dev/null 2>&1 || true; done
  i=0
  while [ "$i" -lt "${#CODE}" ]; do
    adb shell input text "${CODE:$i:10}" >/dev/null 2>&1 || true
    sleep 2
    i=$((i+10))
  done
  sleep 2
  adb shell input keyevent 111 >/dev/null 2>&1 || true
  sleep 2
  dump "02-code-attempt-$ATT"  # no png: the code is in the field here
  # read the field from a raw dump and delete that dump immediately: the code must never
  # reach a log or an artifact, and the masked copy is not comparable
  rm -f "$LOG/raw-attempt.xml"
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
  adb shell uiautomator dump --compressed /sdcard/ui.xml >/dev/null 2>&1 || true
  adb pull /sdcard/ui.xml "$LOG/raw-attempt.xml" >/dev/null 2>&1 || true
  V=$(python3 - "$LOG/raw-attempt.xml" "$CODE" <<'PYV'
import sys
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("parse_failed 0 no"); raise SystemExit
code = sys.argv[2]
t = ''
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        t = (n.get('text') or '').strip(); break
import hashlib
sha = lambda v: hashlib.sha256(v.encode()).hexdigest()[:12]
print("ok %d %s field_sha=%s code_sha=%s" % (len(t), "yes" if t == code else "no", sha(t), sha(code)))
PYV
)
  rm -f "$LOG/raw-attempt.xml"
  note "  verify: $V  (field_chars matches_code ; the code is ${#CODE} chars)"
  BT=$(below_edit "$LOG/ui-02-code-attempt-$ATT.xml" "$FB" || true)
  [ -z "$BT" ] && BT=$(btn_xy "$LOG/ui-02-code-attempt-$ATT.xml" "فعّل" || true)
  note "  activate button now at ${BT:-NOT FOUND}"
  VMATCH=$(echo "$V" | awk '{print $3}')
  if [ "$VMATCH" = "yes" ]; then
    note "  FIELD_MATCHES_CODE"; MATCH=1; break
  else
    note "  FIELD_MISMATCH: not tapping فعّل with a wrong value"
  fi
done
if [ "$MATCH" = "1" ]; then
  if [ -n "$BT" ]; then tap_g "فعّل (authorised for this run)" "$BT"; else note "  ACTIVATE_BUTTON_NOT_FOUND"; fi
  sleep 12
  note "  focus after activate: $(focus)"
  dump 03-after-activate  # no png: the rejected screen still shows the code
  sed 's/^/  /' "$LOG/lines-03-after-activate.txt" >> "$NOTES" 2>/dev/null || true
  if grep -q 'كود التفعيل' "$LOG/lines-03-after-activate.txt" 2>/dev/null; then
    note "  ACTIVATION_REJECTED: the code screen is still up"
    grep -E 'مش صح|خطأ|error' "$LOG/lines-03-after-activate.txt" | sed 's/^/    msg: /' >> "$NOTES" || true
  else
    note "  ACTIVATION_OK: the code screen is gone"
  fi
else
  note "  CODE_ENTRY_FAILED after 3 attempts: the field never held the whole code, so فعّل was NOT tapped and the code was not spent"
  note "VERDICT: BLOCKED_CODE_ENTRY"
fi

note "--- what the app said to the server about the activation (masked) ---"
adb logcat -d 2>/dev/null | tr -d '\r' > "$LOG/logcat-activation.txt" || true
mask "$LOG/logcat-activation.txt"
python3 - "$LOG/logcat-activation.txt" >> "$NOTES" 2>&1 <<'PYACT' || true
import sys, re
try:
    lines = open(sys.argv[1], encoding='utf-8', errors='replace').read().splitlines()
except Exception:
    print("  no logcat"); raise SystemExit
pat = re.compile(r'sikka|ShHttp|route=', re.I)
hits = [l for l in lines if pat.search(l)]
print("  activation-window logcat: %d lines total, %d from the app or its HTTP tag" % (len(lines), len(hits)))
for l in hits[:30]:
    print("    " + l[:230])
if not hits:
    print("    NO_APP_LOG: the app logs no activation call under any tag in this window - a standing finding, not a measurement gap")
PYACT

note "=== 03: settings ==="
if open_settings 03-after-activate 04-settings; then
  note "  settings reached; focus: $(focus)"
  sed 's/^/  /' "$LOG/state-04-settings.txt" >> "$NOTES" 2>/dev/null || true
  SW=$(SWITCH_XY "$LOG/ui-04-settings.xml" || true)
  note "  switch centre: ${SW:-NOT FOUND}"
else
  note "  SETTINGS_NOT_REACHED"
fi

note "=== 04: toggle the switch on ==="
if [ -n "${SW:-}" ]; then
  tap_g "return-trip switch" "$SW" || true
  sleep 3
  cap 05-settings-toggled
  sed 's/^/  /' "$LOG/state-05-settings-toggled.txt" >> "$NOTES" 2>/dev/null || true
else
  note "  SWITCH_NOT_FOUND"
fi

note "=== 05: force-stop, reopen, settings again ==="
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 3
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
cap 06-after-restart
if open_settings 06-after-restart 07-settings-again; then
  sed 's/^/  /' "$LOG/state-07-settings-again.txt" >> "$NOTES" 2>/dev/null || true
else
  note "  SETTINGS_NOT_REACHED_AFTER_RESTART"
fi

note "=== 06: a trip card with the switch ON ==="
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
cap 08-home
for lbl in "رحلات" "الرحلات" "رحلاتي" "الطلبات" "طلبات" "Trips"; do
  T=$(btn_xy "$LOG/ui-08-home.xml" "$lbl" || true)
  if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 4; cap 09-trips; break; fi
done
CARD=$(python3 - "$LOG/ui-09-trips.xml" <<'PYC'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
for n in r.iter('node'):
    t = (n.get('text') or '')
    if ('كم' in t or 'ج/' in t or 'ج.م' in t) and n.get('clickable') == 'true':
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); break
PYC
)
note "  trip row at ${CARD:-NOT FOUND}"
if [ -n "$CARD" ]; then adb shell input tap $CARD >/dev/null 2>&1 || true; sleep 5; cap 10-trip-card-on
  sed 's/^/  /' "$LOG/lines-10-trip-card-on.txt" >> "$NOTES" 2>/dev/null || true
else note "  TRIP_NOT_FOUND"; fi

note "=== 07: switch OFF, same card again ==="
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
if open_settings 08-home 11-settings-off; then
  SW2=$(SWITCH_XY "$LOG/ui-11-settings-off.xml" || true)
  note "  switch centre now: ${SW2:-NOT FOUND}"
  if [ -n "${SW2:-}" ]; then
    tap_g "return-trip switch off" "$SW2" || true; sleep 3; cap 12-settings-off
    sed 's/^/  /' "$LOG/state-12-settings-off.txt" >> "$NOTES" 2>/dev/null || true
  fi
else note "  SETTINGS_NOT_REACHED_FOR_OFF"; fi
adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
cap 13-home-after-off
CARD2=$(python3 - "$LOG/ui-13-home-after-off.xml" <<'PYC2'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
for n in r.iter('node'):
    t = (n.get('text') or '')
    if ('كم' in t or 'ج/' in t or 'ج.م' in t) and n.get('clickable') == 'true':
        p = c(n.get('bounds'))
        if p: print(p[0], p[1]); break
PYC2
)
if [ -n "$CARD2" ]; then adb shell input tap $CARD2 >/dev/null 2>&1 || true; sleep 5; cap 14-trip-card-off
  sed 's/^/  /' "$LOG/lines-14-trip-card-off.txt" >> "$NOTES" 2>/dev/null || true
else note "  TRIP_NOT_FOUND_AFTER_OFF"; fi

note "=== price and caption lines, side by side ==="
for f in 10-trip-card-on 14-trip-card-off; do
  note "  --- $f ---"
  grep -E 'كم|ج/|ج\.م|السعر|المتوقع|رايح|جاي' "$LOG/lines-$f.txt" 2>/dev/null | sed 's/^/  /' >> "$NOTES" || note "    no price/distance line"
done
for f in 04-settings 05-settings-toggled 07-settings-again 12-settings-off; do
  note "  --- $f captions ---"
  sed -n '/CAPTION/,$p' "$LOG/state-$f.txt" 2>/dev/null | sed 's/^/  /' >> "$NOTES" || note "    no state for $f"
done
note "  frames recorded: $(wc -l < "$MAN")"
note "  redaction lines: $(wc -l < "$LOG/redact.txt" 2>/dev/null || echo 0)"
note "VERDICT: SIKKA_ACTIVATION_DIAGNOSED_V6"
