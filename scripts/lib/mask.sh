#!/usr/bin/env bash
# scripts/lib/mask.sh - one place that removes credentials from anything the harness captures.
#
# Why this file exists: a run wrote the typed QA password into out/logs/lines-06-home-360x800.txt,
# the workflow committed out/ and force-pushed it to a public branch, and the password sat on GitHub.
# The per-script mask() that some scripts carried only knew QA_TEACHER_PASSWORD, was copied into 15
# files, and the whole map*.sh family never called it at all.
#
# Rules:
#   * mask by value, not by field name: every secret in the environment is replaced wherever it appears;
#   * then mask by shape, so a value the environment does not know about still goes:
#       password=..., pass=..., pwd=..., pin=..., code=...      -> key=<MASKED>
#       Egyptian mobile numbers (01xxxxxxxxx)                    -> 01*********
#       30-character activation codes                            -> <CODE>
#   * idempotent: masking twice changes nothing the second time.
#
# Usage:
#   source scripts/lib/mask.sh && sh_mask_install     # in a script: masks $LOG on exit, always
#   bash scripts/lib/mask.sh --tree out/logs          # in a workflow: one sweep before commit/upload
#   sh_mask_file a.txt b.xml                          # explicit, for a single capture

sh_mask_file() {
  python3 - "$@" <<'PY'
import os, re, sys

# 1) every secret the environment knows about, by value
env_names = (
    'QA_PW_PARENT', 'QA_PW_TEACHER', 'QA_TEACHER_PASSWORD', 'QA_PARENT_PASSWORD',
    'QA_PHONE_PARENT', 'QA_PHONE_TEACHER', 'QA_TEAM_KEY',
    'SIKKA_CODE', 'SIKKA_ACTIVATION_CODE', 'QA_CODE', 'QA_PIN',
)
secrets = []
for n in env_names:
    v = os.environ.get(n, '')
    if v and len(v) >= 4:
        secrets.append(v)

# 2) shapes that are a credential whatever the environment says
patterns = [
    (re.compile(r'(?i)\b(password|passwd|pass|pwd|pin)\s*=\s*[^\s,&"\'<>]{3,}'), r'\1=<MASKED>'),
    (re.compile(r'(?i)\b(code|activation_code|ref_code)\s*=\s*[^\s,&"\'<>]{4,}'), r'\1=<MASKED>'),
    (re.compile(r'\b01\d{9}\b'), '01*********'),
    (re.compile(r'\b[A-Z0-9]{30}\b'), '<CODE>'),
]

changed = 0
for path in sys.argv[1:]:
    if not os.path.isfile(path):
        continue
    try:
        s = open(path, encoding='utf-8', errors='replace').read()
    except Exception:
        continue
    o = s
    for v in secrets:
        if v in s:
            s = s.replace(v, '<MASKED>')
    for rx, rep in patterns:
        s = rx.sub(rep, s)
    if s != o:
        open(path, 'w', encoding='utf-8').write(s)
        changed += 1
sys.exit(0)
PY
}

sh_mask_tree() {
  local dir="${1:-}"
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  # every capture and every note the harness can publish
  find "$dir" -type f \( -name '*.txt' -o -name '*.xml' -o -name '*.log' -o -name '*.json' \) -print0 \
    | xargs -0 -r -n 50 bash -c 'sh_mask_file "$@"' _ 2>/dev/null || true
}

# One line in a script makes the mask automatic: nothing has to remember to call it.
sh_mask_install() {
  [ -n "${LOG:-}" ] || return 0
  trap 'sh_mask_tree "$LOG"; [ -n "${NOTES:-}" ] && sh_mask_file "$NOTES"' EXIT INT TERM
}

# Command line: bash scripts/lib/mask.sh --tree <dir>
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    --tree) shift; sh_mask_tree "$1";;
    *) for f in "$@"; do sh_mask_file "$f"; done;;
  esac
fi
