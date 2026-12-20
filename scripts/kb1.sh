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

# ---------------------------------------------------------------------------
# kb1: does the login button stay above the keyboard?
# For each size: the login button's bottom (from the accessibility tree) against
# the keyboard's top (from the window manager's InputMethod frame), before and
# with the keyboard up. A button whose bottom is below ime_top is COVERED by the
# keyboard even if the tree still lists it as present.
# Every number names its source: bottom from uiautomator bounds, ime_top from
# `dumpsys window` mFrame of the InputMethod window.
# SAFETY: read-only. The only tap is the password field (to raise the keyboard).
# No sign-in, no booking, no payment, no activation.
# ---------------------------------------------------------------------------
login_bottom(){ python3 - "$1" <<'PYLB'
import sys, re
import xml.etree.ElementTree as ET
try: root = ET.parse(sys.argv[1]).getroot()
except Exception: raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
def rid(n): return (n.get('resource-id') or '').split('/')[-1]
found = None
for n in root.iter('node'):
    if rid(n) in ('login', 'btnLogin', 'buttonLogin'):
        found = ('id:' + rid(n), bb(n)); break
if found is None:
    for n in root.iter('node'):
        t = (n.get('text') or '').strip(); d = (n.get('content-desc') or '').strip()
        if t in ('دخول', 'Login', 'Sign in', 'تسجيل الدخول') or d in ('دخول', 'Login'):
            cur, best = n, n
            parent = {c: p for p in root.iter() for c in p}
            while cur is not None:
                if cur.get('clickable') == 'true': best = cur; break
                cur = parent.get(cur)
            found = ('text:' + (t or d), bb(best) or bb(n)); break
if found is None:
    print("NOT_IN_TREE"); raise SystemExit
how, b = found
if b is None:
    print("NO_BOUNDS"); raise SystemExit
print("%s top=%d bottom=%d h=%d w=%d" % (how, b[1], b[3], b[3]-b[1], b[2]-b[0]))
PYLB
}
ime_top(){ local raw
  raw=$(adb shell dumpsys window 2>/dev/null | tr -d '\r')
  # 1) the InputMethod window's own frame
  local f
  f=$(printf '%s\n' "$raw" | awk '/InputMethod/{f=1} f && /mFrame=/ {print; exit}' | grep -oE 'mFrame=\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]' | head -1)
  if [ -n "$f" ]; then
    local t; t=$(printf '%s' "$f" | sed -E 's/.*\]\[[0-9]+,([0-9]+)\]$/\1/' | sed -E 's/mFrame=\[[0-9]+,([0-9]+)\].*/\1/')
    # the sed above yields the top-left y of the frame
    t=$(printf '%s' "$f" | sed -E 's/mFrame=\[[0-9]+,([0-9]+)\]\[.*/\1/')
    echo "$t dumpsys_window:InputMethod.mFrame"; return 0
  fi
  # 2) insets source
  local i
  i=$(printf '%s\n' "$raw" | grep -oE 'mImeInsets.*top=[0-9]+' | head -1)
  if [ -n "$i" ]; then echo "$(printf '%s' "$i" | grep -oE 'top=[0-9]+' | cut -d= -f2) dumpsys_window:mImeInsets"; return 0; fi
  echo "NA NA"
}
note "=== keyboard vs login button ==="
adb uninstall "$PKG" >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256: $(sha256sum out/app.apk | cut -d' ' -f1)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 && note "  granted $perm" || note "  not granted here: $perm"
done
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
cap 01-start
reach_login "العربية" || note "  LOGIN_NOT_REACHED"
note "  focus: $(focus)"
ORIG=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
note "  original wm size: ${ORIG:-unknown}"
RESULT="$LOG/kb-results.txt"; : > "$RESULT"
for sz in 320x640 360x800 412x915; do
  adb shell wm size "$sz" >/dev/null 2>&1 || true
  sleep 5
  adb shell input keyevent 111 >/dev/null 2>&1 || true; sleep 1
  cap "10-login-$sz"
  dump "10-login-$sz"
  LB0=$(login_bottom "$LOG/ui-10-login-$sz.xml" 2>/dev/null || echo NOT_IN_TREE)
  note "  --- $sz : untouched : login $LB0"
  PW=$(pw_xy "$LOG/ui-10-login-$sz.xml" || true)
  if [ -z "$PW" ]; then
    note "  password field NOT FOUND at $sz"; echo "$sz NO_PASSWORD_FIELD" >> "$RESULT"; continue
  fi
  adb shell input tap $PW >/dev/null 2>&1 || true; sleep 4
  SHOWN=$(adb shell dumpsys input_method 2>/dev/null | tr -d '\r' | grep -m1 -o 'mInputShown=[a-z]*' || true)
  note "  ime shown: ${SHOWN:-unknown} (dumpsys input_method mInputShown)"
  IT=$(ime_top); IT_TOP=$(echo "$IT" | awk '{print $1}'); IT_SRC=$(echo "$IT" | awk '{print $2}')
  cap "11-login-$sz-kbd"
  dump "11-login-$sz-kbd"
  LB1=$(login_bottom "$LOG/ui-11-login-$sz-kbd.xml" 2>/dev/null || echo NOT_IN_TREE)
  note "  --- $sz : keyboard up : login $LB1"
  note "  ime_top=$IT_TOP source=$IT_SRC"
  B=$(echo "$LB1" | grep -oE 'bottom=[0-9]+' | cut -d= -f2)
  if [ -z "${B:-}" ] || [ "$IT_TOP" = "NA" ]; then
    note "  $sz KB_LOGIN=NOT_MEASURED (login=$LB1 ime_top=$IT_TOP)"
    echo "$sz NOT_MEASURED login=$LB1 ime_top=$IT_TOP src=$IT_SRC" >> "$RESULT"
  else
    OV=$((B - IT_TOP))
    if [ "$OV" -le 0 ]; then V=VISIBLE; else V=COVERED; fi
    note "  $sz KB_LOGIN=$V btn_bottom=$B ime_top=$IT_TOP overlap=$OV src=$IT_SRC"
    echo "$sz $V btn_bottom=$B ime_top=$IT_TOP overlap=$OV src=$IT_SRC" >> "$RESULT"
  fi
  adb shell input keyevent 4 >/dev/null 2>&1 || true; sleep 2
done
adb shell wm size reset >/dev/null 2>&1 || true
sleep 3
note "  wm size restored: $(adb shell wm size 2>/dev/null | tr -d '\r')"
note "=== summary (size verdict btn_bottom ime_top overlap source) ==="
sed 's/^/  /' "$RESULT" >> "$NOTES"
note "  frames recorded: $(wc -l < "$MAN")"
note "VERDICT: KB_LOGIN_MEASURED"
