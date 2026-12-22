#!/usr/bin/env bash
# FlowRide gate — refresh survival, with the rotation trap handled.
# Order matters: if auth/refresh ROTATES the refresh_token, a curl test consumes the token the app
# was going to use, and the app then fails for a perfectly valid reason. So:
#   1 redeem a QA code over curl -> original access_token + refresh_token
#   2 curl auth/refresh with the ORIGINAL refresh_token and record the FULL answer
#   3 if the answer carries a NEW refresh_token, inject THAT one into the app; else inject the original
#   4 the app's protected call must pass without the code screen
# *** burns one QA activation code (bound to this run's device id) ***
# Env: FLOWRIDE_CODE (required) · APP_PACKAGE (default com.flowride)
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
RP="https://elqiser.alwaysdata.net/sikka/api/v1/auth/refresh"
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
TOKV=""; TOKRV=""; RT_USE=""; HRT=""; HAT=""; NEW_AT=""
scrub(){
  python3 - "$TOKV" "$TOKRV" "$RT_USE" "$NEW_AT" "$HRT" "$HAT" "${CODE:-}" "$LOG" "$NOTES" "$MAN" <<'PY'
import os,sys
vals=sys.argv[1:8]; roots=sys.argv[8:]
for root in roots:
    paths=[root] if os.path.isfile(root) else [os.path.join(dp,f) for dp,_,fs in os.walk(root) for f in fs]
    for p in paths:
        try: s=open(p,encoding='utf-8',errors='replace').read()
        except Exception: continue
        o=s
        for t in vals:
            if t and len(t)>=8: s=s.replace(t,'<MASKED>')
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
  [ "$ok" = "1" ] || { note "  dump $tag: NO_FRESH_DUMP"; return 1; }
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
hexs(){ printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }

note "== FlowRide gate: real-token bootstrap + session persistence (v15) =="
note "package: $PKG  device id: $DEV  code present: $([ -n "$CODE" ] && echo yes || echo no)"
[ -n "$CODE" ] || { note "VERDICT: BLOCKED_NO_CODE"; exit 2; }

note "-- 1) redeem over curl --"
python3 -c "import json,sys;open('/tmp/rq.json','w').write(json.dumps({'code':sys.argv[1],'device_id':sys.argv[2]}))" "$CODE" "$DEV"
HTTP=$(curl -sS -o "$LOG/redeem.json" -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data @/tmp/rq.json "$EP" 2>/dev/null || echo 000)
note "redeem http: $HTTP"
note "redeem summary: $(python3 - "$LOG/redeem.json" <<'PY'
import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: print("UNPARSEABLE"); raise SystemExit
data=d.get("data") or {}
out={"success":d.get("success"),"data_keys":sorted(data.keys()) if isinstance(data,dict) else []}
e=d.get("error") or {}
if isinstance(e,dict) and e.get("code"): out["error"]=e.get("code")
print(json.dumps(out,ensure_ascii=False))
PY
)"
TOKV=$(python3 -c "import json,sys;print(((json.load(open(sys.argv[1])).get('data') or {}).get('access_token') or ''))" "$LOG/redeem.json" 2>/dev/null || true)
TOKRV=$(python3 -c "import json,sys;print(((json.load(open(sys.argv[1])).get('data') or {}).get('refresh_token') or ''))" "$LOG/redeem.json" 2>/dev/null || true)
note "original access_token: $([ -n "$TOKV" ] && echo "present len=${#TOKV}" || echo MISSING)"
note "original refresh_token: $([ -n "$TOKRV" ] && echo "present len=${#TOKRV}" || echo MISSING)"
[ -n "$TOKRV" ] || { note "VERDICT: NO_REFRESH_TOKEN_FROM_SERVER"; exit 0; }

note "-- 2) curl auth/refresh with the ORIGINAL refresh_token (full answer recorded) --"
python3 -c "import json,sys;open('/tmp/rfq.json','w').write(json.dumps({'refresh_token':sys.argv[1]}))" "$TOKRV"
RHTTP=$(curl -sS -o "$LOG/refresh-curl.json" -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data @/tmp/rfq.json "$RP" 2>/dev/null || echo 000)
note "refresh curl http: $RHTTP"
python3 - "$LOG/refresh-curl.json" > "$LOG/refresh-shape.txt" <<'PY'
import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: print("UNPARSEABLE"); raise SystemExit
print("top_keys:", sorted(d.keys()))
print("success:", d.get("success"))
e=d.get("error")
if isinstance(e,dict): print("error_code:", e.get("code"))
data=d.get("data")
if isinstance(data,dict):
    print("data_keys:", sorted(data.keys()))
    for k in sorted(data.keys()):
        v=data.get(k)
        if isinstance(v,str): print("  %s: str len=%d" % (k, len(v)))
        elif isinstance(v,dict): print("  %s: dict keys=%s" % (k, sorted(v.keys())))
        else: print("  %s: %r" % (k, v))
else:
    print("data:", repr(data))
PY
sed 's/^/  SHAPE /' "$LOG/refresh-shape.txt" | tee -a "$NOTES"
NEW_AT=$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]));data=d.get('data') or {};print((data.get('access_token') or '') if isinstance(data,dict) else '')" "$LOG/refresh-curl.json" 2>/dev/null || true)
NEW_RT=$(python3 -c "import json,sys;d=json.load(open(sys.argv[1]));data=d.get('data') or {};print((data.get('refresh_token') or '') if isinstance(data,dict) else '')" "$LOG/refresh-curl.json" 2>/dev/null || true)
ROTATED=no; [ -n "$NEW_RT" ] && ROTATED=yes
CURL_OK=no; [ -n "$NEW_AT" ] && CURL_OK=yes
note "curl issued new access_token: $CURL_OK"
note "curl issued new refresh_token (ROTATION): $ROTATED"
rm -f /tmp/rq.json /tmp/rfq.json

if [ "$ROTATED" = "yes" ]; then
  RT_USE="$NEW_RT"; note "injecting the ROTATED refresh_token (the original is now spent)"
else
  RT_USE="$TOKRV"; note "injecting the ORIGINAL refresh_token (no rotation seen)"
fi

note "-- 3) install and hand the app a REAL access_token + the fresh refresh_token (hex) --"
adb uninstall "$PKG" >/dev/null 2>&1 || true
adb install -r "$APK" > "$LOG/install.txt" 2>&1
adb shell pm list packages 2>/dev/null | grep -q "$PKG" || { note "VERDICT: INSTALL_FAILED"; exit 0; }
note "install: ok"
adb logcat -c >/dev/null 2>&1 || true
AT_USE="$NEW_AT"; [ -n "$AT_USE" ] || AT_USE="$TOKV"
HAT=$(hexs "$AT_USE"); HRT=$(hexs "$RT_USE")
note "injecting a REAL access_token (len=${#AT_USE}) — not the old BAD dummy"
note "hex lengths: access=${#HAT} refresh=${#HRT}"
adb shell am start -W -n "$PKG/com.flowride.MainActivity" --es gate_access_hex "$HAT" --es gate_refresh_hex "$HRT" > "$LOG/start.txt" 2>&1
note "am start: $(tr -d '\r' < "$LOG/start.txt" | grep -E 'Status|Error' | tr '\n' ' ')"
sleep 14; cap after-14s; dump after-14s || true; R1=$(resumed); note "resumed at 14s: $R1"
sleep 14; cap after-28s; dump after-28s || true; R2=$(resumed); note "resumed at 28s: $R2"
adb logcat -d -v brief > "$LOG/logcat.txt" 2>/dev/null || true
N401=$(grep -c ' 401' "$LOG/logcat.txt" 2>/dev/null); N401=${N401:-0}
NGATE=$(grep -c 'flg=0x10008000.*gate.GateActivity' "$LOG/logcat.txt" 2>/dev/null); NGATE=${NGATE:-0}
note "logcat 401 lines: $N401"
note "gate opened from the 401 path (goGateAny): $NGATE"

# three-way verdict: the curl tells us whether the token was good before the app touched it
if printf '%s' "$R2" | grep -q 'gate.GateActivity'; then
  if [ "$CURL_OK" = "yes" ]; then
    note "VERDICT: APP_REFRESH_FAILED_WITH_A_GOOD_TOKEN"
  else
    note "VERDICT: SERVER_REFUSED_THE_TOKEN"
  fi
elif printf '%s' "$R2" | grep -q 'MainActivity'; then
  if [ "$CURL_OK" = "yes" ]; then note "VERDICT: SESSION_PROVEN"; else note "VERDICT: APP_SURVIVED_BUT_CURL_REFUSED"; fi
else
  note "VERDICT: SESSION_NOT_VERIFIED"
fi
note "-- 4) RELAUNCH with NO extras and NO injection (the real product path) --"
adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
sleep 2
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/com.flowride.MainActivity" > "$LOG/start2.txt" 2>&1
note "relaunch: $(tr -d '\r' < "$LOG/start2.txt" | grep -E 'Status|Error' | tr '\n' ' ')"
note "relaunch Activity: $(tr -d '\r' < "$LOG/start2.txt" | grep -m1 '^Activity:' | sed 's/^Activity: *//')"
sleep 14; cap after-relaunch-14s; dump after-relaunch-14s || true; R3=$(resumed); note "resumed after relaunch 14s: $R3"
adb logcat -d -v brief > "$LOG/logcat2.txt" 2>/dev/null || true
NG2=$(grep -c 'flg=0x10008000.*gate.GateActivity' "$LOG/logcat2.txt" 2>/dev/null); NG2=${NG2:-0}
note "relaunch goGateAny count: $NG2"
if printf '%s' "$R3" | grep -q 'gate.GateActivity'; then
  note "VERDICT2: SESSION_NOT_PERSISTED"
elif printf '%s' "$R3" | grep -q 'MainActivity'; then
  note "VERDICT2: SESSION_PERSISTED"
else
  note "VERDICT2: RELAUNCH_NOT_VERIFIED"
fi

note "== end =="
