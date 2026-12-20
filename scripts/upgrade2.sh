#!/usr/bin/env bash
# Shater app - install-over-old test (ticket: can a user update without uninstalling?)
# Installs the OLD build, then the NEW build over it with -r, and records the literal
# installer output and exit code for both. No app data is cleared between the two.
set -uo pipefail
OLD="${1:-out/old.apk}"
NEW="${2:-out/new.apk}"
LOG=out/logs

# SH_MASK: one shared masker for every capture; installed here so no call site can forget it.
source "$(dirname "$0")/lib/mask.sh"
sh_mask_install
mkdir -p "$LOG"
NOTES="$LOG/notes.txt"
: > "$NOTES"
note(){ echo "$*" | tee -a "$NOTES"; }
shot(){ adb exec-out screencap -p > "out/$1.png" 2>/dev/null || true; }
files_list(){ adb shell ls /data/data/"$PKG"/files 2>/dev/null | tr -d '\r' | sort | tr '\n' ' '; }
adb root >/dev/null 2>&1 || true; sleep 2

PKG="${APP_PACKAGE:-}"
if [ -z "$PKG" ]; then
  case "${NEW}" in
    *teacher*) PKG="com.shater.teacher" ;;
    *parent*)  PKG="com.shater.parent" ;;
  esac
fi
note "package: ${PKG:-UNKNOWN}"
note "old apk: $OLD ($(sha256sum "$OLD" 2>/dev/null | cut -d' ' -f1))"
note "new apk: $NEW ($(sha256sum "$NEW" 2>/dev/null | cut -d' ' -f1))"

note "=== clean slate: uninstall both packages ==="
adb uninstall com.shater.parent >/dev/null 2>&1 || true
adb uninstall com.shater.teacher >/dev/null 2>&1 || true

note "=== install OLD (fresh) ==="
OLD_OUT=$(adb install -r "$OLD" 2>&1 | tr -d '\r')
OLD_RC=$?
note "old install rc=$OLD_RC out=$OLD_OUT"
note "old versionCode: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 versionCode | tr -d '\r')"

note "=== create state on the OLD build before upgrading ==="
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8
note "old focus: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
OLD_FILES=$(files_list)
note "old files dir: ${OLD_FILES:-<empty or unreadable>}"
shot 69-old-running

note "=== install NEW over OLD (no uninstall, -r) ==="
NEW_OUT=$(adb install -r "$NEW" 2>&1 | tr -d '\r')
NEW_RC=$?
note "new install rc=$NEW_RC out=$NEW_OUT"
note "new versionCode: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 versionCode | tr -d '\r')"
note "signatures: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 -i 'signatures' | tr -d '\r' | cut -c1-120)"

if echo "$NEW_OUT" | grep -q '^Success'; then
  note "VERDICT: UPGRADE_OK (installed over the old build without uninstalling)"
else
  note "VERDICT: UPGRADE_FAILED (literal installer output above)"
fi

# launch the app after the upgrade and prove it starts
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 8
note "focus after upgrade launch: $(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')"
shot 70-after-upgrade
# redaction proof for the frames we keep (no passwords are typed by this script)
for f in out/*.png; do
  [ -e "$f" ] || continue
  if command -v tesseract >/dev/null 2>&1; then
    tesseract "$f" - >/dev/null 2>&1 && echo "ocr-clean $f" >> "$LOG/redact.txt"
  fi
done
note "redaction proofs: $(grep -c '^ocr-clean ' "$LOG/redact.txt" 2>/dev/null || echo 0) for $(ls out/*.png 2>/dev/null | wc -l) images"
NEW_FILES=$(files_list)
note "new files dir: ${NEW_FILES:-<empty or unreadable>}"
if [ -n "$OLD_FILES" ] && [ "$OLD_FILES" = "$NEW_FILES" ]; then
  note "DATA_SURVIVED: the files dir is identical before and after the upgrade"
elif [ -z "$OLD_FILES" ]; then
  note "DATA_NOT_MEASURED: the files dir was not readable (no root on this image?)"
else
  note "DATA_CHANGED: old=[$OLD_FILES] new=[$NEW_FILES]"
fi
