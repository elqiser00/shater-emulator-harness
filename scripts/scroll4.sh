#!/usr/bin/env bash
# Shater parent - login button geometry, vc281+ (button moved out of the ScrollView
# into a fixed footer under it). For each of three sizes, untouched and with the
# keyboard up: login bounds, height, bottom, whether it is inside shLoginScroll, and
# which container holds it. Every frame name carries the run's own timestamp and a
# sha256 lands in logs/manifest.txt, so an old file cannot pass for a new capture.
# Also a static dex check for shTouched (presence only - it is not a behaviour test).
# SAFETY: read-only. No booking, no payment, no account creation, no tap on any
# confirm/book/submit control. Only the language, continue, later and password taps.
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
PHONE="${QA_PHONE:-}"
[ -z "$PHONE" ] && case "$PKG" in
  com.shater.teacher) PHONE="${QA_PHONE_TEACHER:-}" ;;
  com.shater.parent)  PHONE="${QA_PHONE_PARENT:-}" ;;
esac
if [ -z "$PKG" ]; then note "APP_PACKAGE_MISSING"; note "VERDICT: BLOCKED_NO_PACKAGE"; exit 2; fi
note "package: $PKG"
note "source apk url: ${SRC_URL:-<not set>}"
note "run timestamp: $RUNTS"
note "qa phone present: $([ -n "$PHONE" ] && echo yes || echo no) - no sign-in is attempted in this script"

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
 geom "$LOG/ui-$n.xml" "$n" > "$LOG/geom-$n.txt" 2>/dev/null || true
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

# geometry: sizes, whether login sits inside the ScrollView, and its container chain
geom(){ python3 - "$1" "$2" <<'PYG'
import sys, re
import xml.etree.ElementTree as ET
try: r = ET.parse(sys.argv[1]).getroot()
except Exception: print("  no tree"); raise SystemExit
def bb(n):
    m = re.findall(r'-?\d+', n.get('bounds') or '')
    return tuple(map(int, m)) if len(m) == 4 else None
parent = {c: p for p in r.iter() for c in p}
screen = bb(next(iter(r.iter('node'))))
print("  screen bounds: %s" % (screen,))
sv = None; login = None; ids = {}
for n in r.iter('node'):
    rid = (n.get('resource-id') or '').split('/')[-1]
    if rid: ids.setdefault(rid, n)
    if rid == 'shLoginScroll': sv = n
    if rid == 'login': login = n
svb = bb(sv) if sv is not None else None
print("  shLoginScroll bounds=%s scrollable=%s" % (svb, sv.get('scrollable') if sv is not None else '?'))
for rid in ('phone', 'password', 'forgot', 'login'):
    n = ids.get(rid)
    if n is None: print("  %-9s NOT_IN_TREE" % rid); continue
    b = bb(n)
    if not b: print("  %-9s no bounds" % rid); continue
    print("  %-9s bounds=%s h=%d w=%d bottom=%d" % (rid, b, b[3]-b[1], b[2]-b[0], b[3]))
if login is not None:
    b = bb(login)
    inside = False; cur = login
    chain = []
    while cur is not None:
        p = parent.get(cur)
        if p is None: break
        pr = (p.get('resource-id') or '').split('/')[-1]
        chain.append("%s%s" % ((p.get('class') or '').split('.')[-1], ('#'+pr) if pr else ''))
        if pr == 'shLoginScroll': inside = True
        cur = p
    print("  login inside shLoginScroll: %s" % ("YES" if inside else "NO"))
    print("  login container chain: %s" % " < ".join(chain[:5]))
    if b and screen:
        print("  login CLIPPED: %s (bottom=%d vs screen height=%d)" % (
            "YES" if b[3] >= screen[3] else "NO", b[3], screen[3]))
        print("  login h=%d %s" % (b[3]-b[1], "H52" if (b[3]-b[1]) == 52 else "NOT_H52"))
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

note "=== static dex check: is shTouched still in the build? ==="
python3 - out/app.apk "$LOG/dex.txt" <<'PYD' >> "$NOTES" 2>&1 || true
import sys, zipfile
apk, out = sys.argv[1], sys.argv[2]
try: z = zipfile.ZipFile(apk)
except Exception as e:
    print("  DEX_CHECK_FAILED: %s" % e); raise SystemExit
names = [n for n in z.namelist() if n.endswith('.dex')]
print("  dex files: %d (%s)" % (len(names), ", ".join(names)))
hits = {}
for nm in names:
    try: blob = z.read(nm)
    except Exception: continue
    for token in (b'shTouched', b'shLoginScroll'):
        c = blob.count(token)
        if c: hits.setdefault(token.decode(), []).append("%s x%d" % (nm, c))
for k in ('shTouched', 'shLoginScroll'):
    print("  %-14s %s" % (k, ", ".join(hits.get(k, [])) or "NOT FOUND in any dex"))
print("  NOTE: presence in the dex is a static fact, not proof the guard runs at runtime")
PYD

note "=== install ==="
adb uninstall com.shater.parent >/dev/null 2>&1 || true
adb uninstall com.shater.teacher >/dev/null 2>&1 || true
INST=$(adb install -r -g out/app.apk 2>&1 | tr -d '\r' || true); echo "$INST" >> "$CMDS"
if printf '%s' "$INST" | grep -qi 'Success'; then note "  ok: app installed"; else
  note "  INSTALL_FAILED: $(printf '%s' "$INST" | grep -i 'Failure' | head -1)"; note "VERDICT: BLOCKED_INSTALL_FAILED"; exit 3; fi
note "  on device: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m2 -E 'versionCode|versionName' | tr -d '\r' | paste -sd' ' -)"
note "  apk sha256 (the file this run installed): $(sha256sum out/app.apk | cut -d' ' -f1)"
for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS; do
  adb shell pm grant "$PKG" "android.permission.$perm" >/dev/null 2>&1 && note "  granted $perm" || note "  not granted here: $perm"
done

note "=== reach the login screen ==="
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 12
cap 01-start
STEP=0
while [ "$STEP" -lt 12 ]; do
  STEP=$((STEP+1))
  D=$(ls -t "$LOG"/ui-0*.xml 2>/dev/null | head -1 || true)
  [ -z "$D" ] && break
  if grep -q 'EditText' "$D" 2>/dev/null; then note "  login reached at step $STEP"; break; fi
  GO=$(id_xy "$D" "$PKG:id/go" || true)
  if [ -n "$GO" ]; then note "  tap متابعة at $GO"; adb shell input tap $GO >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP"; continue; fi
  T=""; LBL=""
  for lbl in "العربية" "عربي" "English" "متابعة" "لاحقًا" "لاحقا" "تخطّي" "السماح" "Allow" "موافق" "حسنًا" "فهمت"; do
    T=$(btn_xy "$D" "$lbl" || true); if [ -n "$T" ]; then LBL="$lbl"; break; fi
  done
  if [ -n "$T" ]; then note "  tap '$LBL' at $T"; adb shell input tap $T >/dev/null 2>&1 || true; sleep 5; cap "02-step-$STEP-$LBL"; continue; fi
  note "  NO_PATH_BUTTON at step $STEP"; break
done
note "  focus: $(focus)"

note "=== geometry per size, untouched then with the keyboard ==="
ORIG=$(adb shell wm size 2>/dev/null | tr -d '\r' | awk '{print $NF}')
note "  original wm size: ${ORIG:-unknown}"
for sz in 320x640 360x800 412x915; do
  adb shell wm size "$sz" >/dev/null 2>&1 || true
  sleep 5
  adb shell input keyevent 111 >/dev/null 2>&1 || true   # make sure no keyboard is left over
  sleep 1
  note "  --- $sz : untouched ---"
  cap "10-login-$sz"
  sed 's/^/  /' "$LOG/geom-10-login-$sz.txt" >> "$NOTES" 2>/dev/null || true
  PW=$(id_xy "$LOG/ui-10-login-$sz.xml" "$PKG:id/password" || true)
  note "  password field at ${PW:-NOT FOUND}"
  if [ -n "$PW" ]; then
    adb shell input tap $PW >/dev/null 2>&1 || true
    sleep 3
    note "  ime shown: $(adb shell dumpsys input_method 2>/dev/null | grep -m1 -o 'mInputShown=[a-z]*' | tr -d '\r')"
    note "  --- $sz : keyboard up ---"
    cap "11-login-$sz-kbd"
    sed 's/^/  /' "$LOG/geom-11-login-$sz-kbd.txt" >> "$NOTES" 2>/dev/null || true
    if grep -q ':id/login' "$LOG/ui-11-login-$sz-kbd.xml" 2>/dev/null; then
      note "  login in tree with keyboard: YES"
    else
      note "  login in tree with keyboard: NO"
    fi
    adb shell input keyevent 4 >/dev/null 2>&1 || true
    sleep 2
  else
    note "  password field missing at $sz - the keyboard state cannot be measured"
  fi
done
adb shell wm size reset >/dev/null 2>&1 || true
sleep 3
note "  wm size restored: $(adb shell wm size 2>/dev/null | tr -d '\r')"

note "=== verdict lines per size ==="
for sz in 320x640 360x800 412x915; do
  for st in 10-login-$sz 11-login-$sz-kbd; do
    H=$(grep -m1 'login h=' "$LOG/geom-$st.txt" 2>/dev/null | sed 's/^ *//' || true)
    B=$(grep -m1 'login        bounds=' "$LOG/geom-$st.txt" 2>/dev/null | sed 's/^ *//' || true)
    C=$(grep -m1 'login CLIPPED' "$LOG/geom-$st.txt" 2>/dev/null | sed 's/^ *//' || true)
    note "  $st :: ${B:-login NOT_IN_TREE} :: ${H:-no height} :: ${C:-no clip line}"
  done
done
note "  frames recorded: $(wc -l < "$MAN") (all with run timestamp $RUNTS)"
note "VERDICT: LOGIN_GEOMETRY_MEASURED"
