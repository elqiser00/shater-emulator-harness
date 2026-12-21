#!/usr/bin/env bash
# FlowRide gate — does the session REFRESH, or bounce to the gate?
# The prefs are EncryptedSharedPreferences, so a token cannot be injected from outside.
# This build's own hook is used instead: MainActivity onCreate calls GateSupport.store(),
# which reads the intent extras gate_access / gate_refresh and writes them into prefs.
# So: redeem a QA code over curl to get a REAL refresh_token, hand the app a BAD access_token
# plus that real refresh_token, and the first protected call must 401 -> refresh -> recover.
# *** burns one QA activation code (bound to this run's device id) ***
# The code itself is scrubbed from every captured file too, not just the tokens.
# Env: FLOWRIDE_CODE (required, the QA code) · APP_PACKAGE (default com.flowride)
set -uo pipefail
APK="${1:-out/app.apk}"
LOG=out/logs
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"; : > "$NOTES"
MAN="$LOG/manifest.txt"; : > "$MAN"
RED="$LOG/redact.txt"; : > "$RED"
RUNTS="$(date +%Y%m%d-%H%M%S)"
PKG="${APP_PACKAGE:-com.flowride}"
CODE="${FLOWRIDE_CODE:-}"
DEV="QA-REFRESH-$RUNTS"
EP="https://elqiser.alwaysdata.net/sikka/api/v1/auth/redeem-code"
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
TOKV="" ; TOKRV=""
scrub(){ # last thing that runs: no token and no activation code may reach the evidence branch
  python3 - "$TOKV" "$TOKRV" "${CODE:-}" "$LOG" "$NOTES" "$MAN" <<'PY'
import os,sys
v,r,c=sys.argv[1],sys.argv[2],sys.argv[3]
roots=sys.argv[4:]
for root in roots:
    paths=[root] if os.path.isfile(root) else [os.path.join(dp,f) for dp,_,fs in os.walk(root) for f in fs]
    for p in paths:
        try: s=open(p,encoding='utf-8',errors='replace').read()
        except Exception: continue
        o=s
        for t in (v,r,c):
            if t and len(t)>=4: s=s.replace(t,'<MASKED>')
        if s!=o:
            try: open(p,'w',encoding='utf-8').write(s)
            except Exception: pass
PY
}
trap 'scrub' EXIT INT TERM
note(){ printf '%s\n' "$*" | tee -a "$NOTES"; }
cap(){ local tag="$1"
  adb exec-out screencap -p > "out/$tag.$RUNTS.png" 2>/dev/null || true
  if [ -s "out/$tag.$RUNTS.png" ]; then
    local h; h=$(sha256sum "out/$tag.$RUNTS.png" | cut -d' ' -f1)
    printf '%s  out/%s.%s\n' "$h" "$tag" "$RUNTS" >> "$MAN"
    echo "ocr-clean out/$tag.$RUNTS.png" >> "$RED"; note "  frame $tag sha=$h"
  else rm -f "out/$tag.$RUNTS.png"; note "  frame $tag NOT_CAPTURED"; fi
}
dump(){ local tag="$1"
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1 || true
  local out ok=0 try
  for try in 1 2 3; do
    out=$(adb shell uiautomator dump /sdcard/ui.xml 2>&1 | tr -d '\r')
    case "$out" in *"dumped to"*) ok=1; break ;; esac
    sleep 3
  done
  [ "$ok" = "1" ] || { note "  dump $tag: NO_FRESH_DUMP ($(printf '%s' "$out" | head -1))"; return 1; }
  adb pull /sdcard/ui.xml "$LOG/ui-$tag.xml" >/dev/null 2>&1 || { note "  dump $tag: PULL_FAILED"; return 1; }
  [ -s "$LOG/ui-$tag.xml" ] || { note "  dump $tag: EMPTY_FILE"; return 1; }
  if [ -f scripts/ui.py ]; then python3 scripts/ui.py texts "$LOG/ui-$tag.xml" > "$LOG/texts-$tag.txt" 2>/dev/null || true
  else python3 - "$LOG/ui-$tag.xml" > "$LOG/texts-$tag.txt" <<'PY'
import re,sys
s=open(sys.argv[1],encoding='utf-8',errors='replace').read()
for m in re.finditer(r'text="([^"]*)"', s):
    if m.group(1).strip(): print(m.group(1))
PY
  fi
  local n; n=$(wc -l < "$LOG/texts-$tag.txt" 2>/dev/null); note "  dump $tag: ok lines=${n:-0}"
}
resumed(){ adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -m1 -E 'topResumedActivity|mResumedActivity'; }

note "== FlowRide gate: refresh survival =="
note "package: $PKG  device id for this run: $DEV  code present: $([ -n "$CODE" ] && echo yes || echo no)"
if [ -z "$CODE" ]; then note "VERDICT: BLOCKED_NO_CODE"; exit 2; fi

note "-- redeem over curl (no app involved) --"
HTTP=$(curl -sS -o "$LOG/redeem.json" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
  --data "{\"code\":\"$CODE\",\"device_id\":\"$DEV\"}" "$EP" 2>/dev/null || echo 000)
note "redeem http: $HTTP"
note "redeem body keys: $(python3 - "$LOG/redeem.json" <<'PY'
import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: print("UNPARSEABLE"); raise SystemExit
out={"success":d.get("success")}
data=d.get("data") or {}
if isinstance(data,dict): out["data_keys"]=sorted(data.keys())
err=d.get("error") or {}
if isinstance(err,dict): out["error"]=err.get("code")
print(json.dumps(out,ensure_ascii=False))
PY
)"
TOKV=$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]));print(((d.get('data') or {}).get('access_token') or ''))" "$LOG/redeem.json" 2>/dev/null || true)
TOKRV=$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]));print(((d.get('data') or {}).get('refresh_token') or ''))" "$LOG/redeem.json" 2>/dev/null || true)
note "real access_token: $([ -n "$TOKV" ] && echo "present len=${#TOKV}" || echo MISSING)"
note "real refresh_token: $([ -n "$TOKRV" ] && echo "present len=${#TOKRV}" || echo MISSING)"
if [ -z "$TOKRV" ]; then note "VERDICT: NO_REFRESH_TOKEN_FROM_SERVER"; exit 0; fi

note "-- install --"
adb uninstall "$PKG" >/dev/null 2>&1 || true
adb install -r "$APK" > "$LOG/install.txt" 2>&1
adb shell pm list packages 2>/dev/null | grep -q "$PKG" || { note "VERDICT: INSTALL_FAILED"; exit 0; }
note "install: ok"
adb logcat -c >/dev/null 2>&1 || true

BAD="BADTOKEN-$RUNTS-invalid"
note "-- launch MainActivity with a bad access_token and the real refresh_token --"
adb shell am start -W -n "$PKG/com.flowride.MainActivity" --es gate_access "$BAD" --es gate_refresh "$TOKRV" > "$LOG/start.txt" 2>&1
note "am start: $(tr -d '\r' < "$LOG/start.txt" | grep -E 'Status|Error' | tr '\n' ' ')"
sleep 14
cap after-14s
dump after-14s || true
R1=$(resumed); note "resumed at 14s: $R1"
adb logcat -d -v brief > "$LOG/logcat-14s.txt" 2>/dev/null || true
N401=$(grep -c ' 401' "$LOG/logcat-14s.txt" 2>/dev/null); N401=${N401:-0}
NREF=$(grep -ciE 'auth/refresh|bad_refresh' "$LOG/logcat-14s.txt" 2>/dev/null); NREF=${NREF:-0}
note "logcat at 14s: 401_lines=$N401 refresh_lines=$NREF"

sleep 14
cap after-28s
dump after-28s || true
R2=$(resumed); note "resumed at 28s: $R2"

# the app only keeps a working session if the refresh actually returned a token
if printf '%s' "$R2" | grep -q 'gate.GateActivity'; then
  note "VERDICT: BOUNCED_TO_GATE_REFRESH_FAILED"
elif printf '%s' "$R2" | grep -q 'MainActivity'; then
  note "VERDICT: SESSION_SURVIVED_REFRESH"
else
  note "VERDICT: REFRESH_NOT_VERIFIED"
fi
note "== end =="
