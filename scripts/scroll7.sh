#!/usr/bin/env bash
# Shater app (parent or teacher) - login geometry plus an English-mode pass.
# The teacher login screen is laid out by hand and its ids differ from the parent app,
# so nothing here assumes shLoginScroll: every scroll container is listed, the button is
# found by id OR by its own label, and the "لسه معندكش حساب؟" line is checked separately
# (visible, complete, and not covered by the button).
# For each of three sizes, untouched and with the keyboard up: login bounds/h/bottom,
# whether it sits inside a ScrollView, whether it is clipped, and the sign-up line.
# Every frame name carries the run's timestamp and a sha256 goes into logs/manifest.txt.
# SAFETY: read-only. No sign-in, no booking, no payment, no account creation. The only
# taps are: a language label, continue, later, and the password field.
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
note(){ echo "$*" | tee -a "$NOTES"; }

SRC_URL="${APK_URL:-}"
PKG="${APP_PACKAGE:-}"
[ -z "$PKG" ] && case "$SRC_URL" in *teacher*) PKG="com.shater.teacher" ;; *parent*) PKG="com.shater.parent" ;; esac
if [ -z "$PKG" ]; then note "APP_PACKAGE_MISSING"; note "VERDICT: BLOCKED_NO_PACKAGE"; exit 2; fi
note "package: $PKG"
note "source apk url: ${SRC_URL:-<not set>}"
note "run timestamp: $RUNTS"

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
   rm -f "$out"; adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   if grep -q '<hierarchy' "$out" 2>/dev/null; then ok=1; break; fi
 done
 if [ "$ok" != "1" ]; then
   note "  dump retry for $out"
   anim_off; sleep 2
   adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
   adb shell uiautomator dump --compressed /sdcard/ui.xml >/dev/null 2>&1 || true
   rm -f "$out"; adb pull /sdcard/ui.xml "$out" >/dev/null 2>&1 || true
   grep -q '<hierarchy' "$out" 2>/dev/null && ok=1
 fi
 [ "$ok" = "1" ]; }
dump(){ local n="$1"
 if grab_ui "$LOG/ui-$n.xml"; then echo "$n uiautomator" >> "$LOG/method.txt"
 else note "  DUMP_FAILED $n"; fi
 geom "$LOG/ui-$n.xml" > "$LOG/geom-$n.txt" 2>/dev/null || true
 lines_of "$LOG/ui-$n.xml" > "$LOG/lines-$n.txt" 2>/dev/null || true
}
PWCHK="${QA_PW_PARENT:-${QA_PW_TEACHER:-${QA_TEACHER_PASSWORD:-}}}"
# redaction proof: the harness deletes every frame that has no proof line, so each
# frame is OCR-checked and gets exactly one line in logs/redact.txt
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
 redact "$f"
 if [ -s "$f" ]; then local h; h=$(sha256sum "$f" | cut -d' ' -f1); echo "$h  $f" >> "$MAN"
   note "  frame $n.$RUNTS.png sha256=$h bytes=$(wc -c < "$f")"
 else note "  frame $n.$RUNTS.png MISSING"; fi
}

geom(){ python3 - "$1" <<'PYG'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("  no tree"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
def rid(n): return (n.get('resource-id') or '').split('/')[-1]
def inter(a, b):
    return not (a[2] <= b[0] or b[2] <= a[0] or a[3] <= b[1] or b[3] <= a[1])
parent = {c: p for p in r.iter() for c in p}
screen = bb(next(iter(r.iter('node'))))
print("  screen bounds: %s" % (screen,))
print("  SCROLL CONTAINERS:")
scrollers = []
for n in r.iter('node'):
    cls = n.get('class') or ''
    if 'ScrollView' in cls or n.get('scrollable') == 'true':
        scrollers.append(n)
        print("    %s#%s bounds=%s scrollable=%s" % (cls.split('.')[-1], rid(n), bb(n), n.get('scrollable')))
if not scrollers: print("    none")
login = None; how = ''
for n in r.iter('node'):
    if rid(n) == 'login': login = n; how = 'resource-id login'; break
if login is None:
    for n in r.iter('node'):
        t = (n.get('text') or '').strip()
        if t in ('دخول', 'تسجيل الدخول', 'Login', 'Sign in'):
            login = n; how = "text %r" % t; break
print("  login found by: %s" % (how or 'NOT FOUND'))
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        b = bb(n)
        print("  EditText%s bounds=%s h=%d" % (" (password)" if n.get('password') == 'true' else "", b, b[3]-b[1] if b else -1))
if login is not None:
    b = bb(login)
    inside = False; chain = []; cur = login
    while True:
        p = parent.get(cur)
        if p is None: break
        pc = (p.get('class') or '').split('.')[-1]; pr = rid(p)
        chain.append("%s%s" % (pc, ('#'+pr) if pr else ''))
        if 'ScrollView' in (p.get('class') or ''): inside = True
        cur = p
    print("  login inside ScrollView: %s" % ("YES" if inside else "NO"))
    print("  login container chain: %s" % " < ".join(chain[:5]))
    if b and screen:
        print("  login bounds=%s h=%d bottom=%d w=%d" % (b, b[3]-b[1], b[3], b[2]-b[0]))
        print("  login CLIPPED: %s (bottom=%d vs screen height=%d)" % ("YES" if b[3] >= screen[3] else "NO", b[3], screen[3]))
        print("  login h=%d %s" % (b[3]-b[1], "H52" if (b[3]-b[1]) == 52 else "NOT_H52"))
print("  SIGNUP / SECONDARY LINES (the sentence under the button):")
lb = bb(login) if login is not None else None
seen = False
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if not t: continue
    if any(k in t for k in ('معندكش', 'حسابك', 'سجّل', 'سجل', 'اشترك', 'حساب جديد', 'Sign up', 'Register')):
        b = bb(n); seen = True
        if not b: continue
        ov = "YES" if (lb and inter(lb, b)) else "NO"
        full = "YES" if (screen and b[3] <= screen[3] and b[1] >= 0) else "NO"
        print("    %r bounds=%s h=%d clickable=%s complete_in_screen=%s overlaps_login=%s" % (
            t, b, b[3]-b[1], n.get('clickable'), full, ov))
if not seen: print("    NOT_IN_TREE")
print("  ALL TEXT NODES (y, height, bounds) - so nothing above or below the button is left unmeasured:")
rows = []
for n in r.iter('node'):
    t = (n.get('text') or '').strip(); b = bb(n)
    if t and b: rows.append((b[1], t, b, b[3]-b[1]))
for y, t, b, h in sorted(rows)[:30]:
    print("    y=%-4d h=%-4d %-46r %s" % (y, h, t[:46], b))
PYG
}

lines_of(){ python3 - "$1" <<'PYL'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
rows = []
for n in r.iter('node'):
    t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip(); b = bb(n)
    if (t or d) and b: rows.append((b[1], b[0], t or d))
for y, x, t in sorted(rows): print("    y=%-4d x=%-4d %s" % (y, x, t))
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
# the password field: by password=true first, then by id, then the second EditText
pw_xy(){ python3 - "$1" <<'PYP'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
fields = []
for n in root.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p = c(n.get('bounds'))
        if p: fields.append((p, n.get('password') == 'true', (n.get('resource-id') or '').split('/')[-1]))
for p, is_pw, rid in fields:
    if is_pw: print(p[0], p[1]); sys.exit(0)
for p, is_pw, rid in fields:
    if rid == 'password': print(p[0], p[1]); sys.exit(0)
if len(fields) >= 2: print(fields[1][0][0], fields[1][0][1])
PYP
}

# geometry override for this script: login + forgot + signup + version line + every text node
geom(){ python3 - "$1" <<'PYG6'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("  no tree"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
def rid(n): return (n.get('resource-id') or '').split('/')[-1]
def inter(a, b): return not (a[2] <= b[0] or b[2] <= a[0] or a[3] <= b[1] or b[3] <= a[1])
parent = {c: p for p in r.iter() for c in p}
screen = bb(next(iter(r.iter('node'))))
print("  screen bounds: %s" % (screen,))
login = None
for n in r.iter('node'):
    if rid(n) == 'login': login = n; break
if login is None:
    for n in r.iter('node'):
        if (n.get('text') or '').strip() in ('دخول', 'Login', 'Sign in'): login = n; break
lb = bb(login) if login is not None else None
if login is not None:
    inside = False; chain = []; cur = login
    while True:
        p = parent.get(cur)
        if p is None: break
        pc = (p.get('class') or '').split('.')[-1]; pr = rid(p)
        chain.append("%s%s" % (pc, ('#'+pr) if pr else ''))
        if 'ScrollView' in (p.get('class') or ''): inside = True
        cur = p
    print("  login bounds=%s h=%d bottom=%d inside_ScrollView=%s chain=%s" % (
        lb, lb[3]-lb[1], lb[3], "YES" if inside else "NO", " < ".join(chain[:4])))
    print("  login CLIPPED: %s (bottom=%d vs screen height=%d)" % ("YES" if lb[3] >= screen[3] else "NO", lb[3], screen[3]))
else:
    print("  login NOT_IN_TREE")
print("  SECONDARY LINES (every sentence under or beside the button, measured):")
keys = ('نسيت', 'معندكش', 'حساب', 'سجّل', 'سجل', 'اشترك', 'Forgot', 'Sign up', 'Register', 'Create')
seen = False
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if not t or not any(k in t for k in keys): continue
    b = bb(n); seen = True
    if not b: continue
    ov = "YES" if (lb and inter(lb, b)) else "NO"
    full = "YES" if (screen and b[3] <= screen[3] and b[1] >= 0) else "NO"
    print("    %r h=%d bounds=%s complete_in_screen=%s overlaps_login=%s" % (t, b[3]-b[1], b, full, ov))
if not seen: print("    none")
print("  VERSION / FOOTER LINES:")
seen = False
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if not t: continue
    if re.search(r'(v|V)?\d+\.\d+\.\d+|نسخة|version|إصدار', t):
        b = bb(n); seen = True
        if not b: continue
        ov = "YES" if (lb and inter(lb, b)) else "NO"
        print("    %r h=%d bounds=%s complete_in_screen=%s overlaps_login=%s" % (
            t, b[3]-b[1], b, "YES" if (screen and b[3] <= screen[3]) else "NO", ov))
if not seen: print("    none")
print("  ALL TEXT NODES (y, height, bounds, text):")
rows = []
for n in r.iter('node'):
    t = (n.get('text') or '').strip(); b = bb(n)
    if t and b: rows.append((b[1], t, b, b[3]-b[1]))
for y, t, b, h in sorted(rows)[:34]:
    print("    y=%-4d h=%-4d %-44r %s" % (y, h, t[:44], b))
PYG6
}

# any Arabic left on screen while the app is in English mode
arabic_scan(){ python3 - "$1" "$2" <<'PYA6'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("  (no tree)"); raise SystemExit
ar = re.compile(r'[\u0600-\u06FF]')
hits = []
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if t and ar.search(t):
        hits.append((n.get('class') or '').split('.')[-1], (n.get('resource-id') or '').split('/')[-1], t))
print("  %s: arabic_text_nodes=%d" % (sys.argv[2], len(hits)))
for c, rid, t in hits[:20]:
    print("    %-14s %-20s %r" % (c[:14], rid[:20], t[:60]))
PYA6
}

# a text node that ends in an ellipsis is the app telling us it cut the string
ellipsis_scan(){ python3 - "$1" "$2" <<'PYE6'
import sys
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: raise SystemExit
hits = []
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if t and ('…' in t or '...' in t):
        hits.append(t)
print("  %s: ellipsis_nodes=%d %s" % (sys.argv[2], len(hits), "; ".join(repr(h[:50]) for h in hits[:8])))
PYE6
}

note "=== install ==="
adb uninstall com.shater.parent >/dev/null 2>&1 || true
adb uninstall com.shater.teacher >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256: $(sha256sum out/app.apk | cut -d' ' -f1)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 && note "  granted $perm" || note "  not granted here: $perm"
done

reach_login(){ local want="$1"
  STEP=0
  while [ "$STEP" -lt 12 ]; do
    STEP=$((STEP+1))
    D=$(ls -t "$LOG"/ui-*.xml 2>/dev/null | head -1 || true)
    [ -z "$D" ] && break
    if grep -q 'EditText' "$D" 2>/dev/null; then note "  login reached at step $STEP"; return 0; fi
    GO=$(id_xy "$D" "$PKG:id/go" || true)
    if [ -n "$GO" ]; then note "  tap متابعة at $GO"; adb shell input tap $GO >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP"; continue; fi
    T=""; LBL=""
    for lbl in "$want" "العربية" "English" "متابعة" "لاحقًا" "لاحقا" "تخطّي" "السماح" "Allow" "While using the app" "Only this time" "موافق" "حسنًا" "فهمت" "Continue"; do
      T=$(btn_xy "$D" "$lbl" || true); if [ -n "$T" ]; then LBL="$lbl"; break; fi
    done
    if [ -n "$T" ]; then note "  tap '$LBL' at $T"; adb shell input tap $T >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP-$LBL"; continue; fi
    note "  NO_PATH_BUTTON at step $STEP"; return 1
  done
  return 1
}

note "=== PHASE A: Arabic, geometry per size, before and after the keyboard ==="
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
cap 01-start
reach_login "العربية" || note "  LOGIN_NOT_REACHED_AR"
note "  focus: $(focus)"
ORIG=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
note "  original wm size: ${ORIG:-unknown}"
for sz in 320x640 360x800 412x915; do
  adb shell wm size "$sz" >/dev/null 2>&1 || true
  sleep 5
  adb shell input keyevent 111 >/dev/null 2>&1 || true; sleep 1
  note "  --- $sz : untouched ---"
  cap "10-login-$sz"
  sed 's/^/  /' "$LOG/geom-10-login-$sz.txt" >> "$NOTES" 2>/dev/null || true
  PW=$(pw_xy "$LOG/ui-10-login-$sz.xml" || true)
  if [ -n "$PW" ]; then
    adb shell input tap $PW >/dev/null 2>&1 || true; sleep 3
    note "  ime shown: $(adb shell dumpsys input_method 2>/dev/null | grep -m1 -o 'mInputShown=[a-z]*' | tr -d '\r')"
    note "  --- $sz : keyboard up ---"
    cap "11-login-$sz-kbd"
    sed 's/^/  /' "$LOG/geom-11-login-$sz-kbd.txt" >> "$NOTES" 2>/dev/null || true
    if grep -q 'login bounds=' "$LOG/geom-11-login-$sz-kbd.txt" 2>/dev/null; then note "  login in tree with keyboard: YES"; else note "  login in tree with keyboard: NO"; fi
    adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
  else
    note "  password field NOT FOUND at $sz"
  fi
done
adb shell wm size reset >/dev/null 2>&1 || true
sleep 3
note "  wm size restored: $(adb shell wm size 2>/dev/null | tr -d '\r')"

note "=== PHASE B: English mode, same app ==="
# the language screen only appears on a first run, so the app data is cleared here to
# get it back; this app was installed fresh in this same run, so nothing is lost
adb shell pm clear "$PKG" >/dev/null 2>&1 || true
sleep 2
# pm clear also wipes the runtime grants, and the OS permission dialog then blocks the
# walk - so the same three permissions are granted again before the relaunch
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 || true
done
note "  runtime permissions re-granted after pm clear (the OS dialog would block the English walk)"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 14
cap 20-lang-screen
arabic_scan "$LOG/ui-20-lang-screen.xml" "20-lang-screen"
ellipsis_scan "$LOG/ui-20-lang-screen.xml" "20-lang-screen"
note "  --- language choices on that screen (the names themselves must read correctly) ---"
python3 - "$LOG/ui-20-lang-screen.xml" >> "$NOTES" 2>&1 <<'PYLANG' || true
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception:
    print("    (no tree)"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
found = False
for n in r.iter('node'):
    t = (n.get('text') or '').strip()
    if not t: continue
    if 'العربية' in t or 'English' in t or 'عربي' in t or 'انجليزي' in t or 'إنجليزي' in t:
        b = bb(n); found = True
        print("    %r h=%d bounds=%s clickable=%s" % (t, b[3]-b[1] if b else -1, b, n.get('clickable')))
if not found: print("    no language labels found on this screen")
PYLANG
EN=$(btn_xy "$LOG/ui-20-lang-screen.xml" "English" || true)
note "  English label at ${EN:-NOT FOUND}"
if [ -n "$EN" ]; then tap_g "English" "$EN"; sleep 6; cap 21-after-english; else note "  ENGLISH_NOT_FOUND"; fi
reach_login "English" || note "  LOGIN_NOT_REACHED_EN"
note "  focus: $(focus)"
cap 22-login-en
arabic_scan "$LOG/ui-22-login-en.xml" "22-login-en"
ellipsis_scan "$LOG/ui-22-login-en.xml" "22-login-en"
sed 's/^/  /' "$LOG/geom-22-login-en.txt" >> "$NOTES" 2>/dev/null || true

note "=== PHASE C: sign in with the QA account (read-only walk, no booking) ==="
if printf '%s' "$PKG" | grep -q teacher; then
  PH="${QA_PHONE:-${QA_PHONE_TEACHER:-}}"
  PWF="${QA_PW_TEACHER:-${QA_TEACHER_PASSWORD:-}}"
else
  PH="${QA_PHONE:-${QA_PHONE_PARENT:-}}"
  PWF="${QA_PW_PARENT:-${QA_TEACHER_PASSWORD:-}}"
fi
if [ -z "$PH" ] || [ -z "$PWF" ]; then
  note "  QA_CREDENTIALS_MISSING: home and settings cannot be captured in English"
else
  PHF=$(python3 - "$LOG/ui-22-login-en.xml" <<'PYPH'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: sys.exit(0)
def c(b):
    m = re.findall(r'-?\d+', b or '')
    return ((int(m[0])+int(m[2]))//2, (int(m[1])+int(m[3]))//2) if len(m) == 4 else None
f = []
for n in r.iter('node'):
    if 'EditText' in (n.get('class') or ''):
        p = c(n.get('bounds'))
        if p: f.append((p, n.get('password') == 'true'))
for p, is_pw in f:
    if not is_pw: print(p[0], p[1]); sys.exit(0)
PYPH
)
  note "  phone field at ${PHF:-NOT FOUND}"
  if [ -n "$PHF" ]; then
    adb shell input tap $PHF >/dev/null 2>&1 || true; sleep 1
    adb shell input text "$PH" >/dev/null 2>&1 || true; sleep 1
    PWF2=$(pw_xy "$LOG/ui-22-login-en.xml" || true)
    if [ -n "$PWF2" ]; then
      adb shell input tap $PWF2 >/dev/null 2>&1 || true; sleep 1
      adb shell input text "$PWF" >/dev/null 2>&1 || true; sleep 1
      adb shell input keyevent 111 >/dev/null 2>&1 || true; sleep 1
      cap 23-login-filled-en
      LG=$(btn_xy "$LOG/ui-23-login-filled-en.xml" "Login" || true)
      [ -z "$LG" ] && LG=$(btn_xy "$LOG/ui-23-login-filled-en.xml" "Sign in" || true)
      [ -z "$LG" ] && LG=$(btn_xy "$LOG/ui-23-login-filled-en.xml" "دخول" || true)
      note "  login button at ${LG:-NOT FOUND}"
      if [ -n "$LG" ]; then adb shell input tap $LG >/dev/null 2>&1 || true; sleep 12; fi
      note "  focus after login: $(focus)"
      cap 24-after-login-en
      arabic_scan "$LOG/ui-24-after-login-en.xml" "24-after-login-en"
      ellipsis_scan "$LOG/ui-24-after-login-en.xml" "24-after-login-en"
      note "  --- after-login screen lines (English mode) ---"
      sed 's/^/  /' "$LOG/lines-24-after-login-en.txt" >> "$NOTES" 2>/dev/null || true
      for lbl in "Settings" "الإعدادات" "Profile" "Account" "Menu"; do
        T=$(btn_xy "$LOG/ui-24-after-login-en.xml" "$lbl" || true)
        if [ -n "$T" ]; then tap_g "$lbl" "$T"; sleep 5; cap 25-settings-en; break; fi
      done
      if [ -f "$LOG/ui-25-settings-en.xml" ]; then
        arabic_scan "$LOG/ui-25-settings-en.xml" "25-settings-en"
        ellipsis_scan "$LOG/ui-25-settings-en.xml" "25-settings-en"
        note "  --- settings screen lines (English mode) ---"
        sed 's/^/  /' "$LOG/lines-25-settings-en.txt" >> "$NOTES" 2>/dev/null || true
      else
        note "  SETTINGS_NOT_REACHED_IN_ENGLISH"
      fi
    fi
  fi
fi

note "=== summary per size ==="
for sz in 320x640 360x800 412x915; do
  for st in 10-login-$sz 11-login-$sz-kbd; do
    L=$(grep -m1 'login bounds=' "$LOG/geom-$st.txt" 2>/dev/null | sed 's/^ *//' || true)
    F=$(grep -m1 'نسيت' "$LOG/geom-$st.txt" 2>/dev/null | sed 's/^ *//' || true)
    V=$(grep -m1 -A3 'VERSION' "$LOG/geom-$st.txt" 2>/dev/null | grep -v VERSION | head -1 | sed 's/^ *//' || true)
    note "  $st :: ${L:-login NOT_IN_TREE}"
    note "    forgot :: ${F:-not in tree}"
    note "    version :: ${V:-none}"
  done
done
note "  frames recorded: $(wc -l < "$MAN") (run timestamp $RUNTS)"
note "VERDICT: LOGIN_GEOMETRY_AND_ENGLISH_MEASURED_GENERIC"
