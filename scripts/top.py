#!/usr/bin/env python3
"""Parse `adb shell dumpsys activity top` view hierarchy into flat node lines.

Usage: python3 top.py <dumpsys-output-file>
Output: one line per node: <depth> <class> <id> <l,t-r,b> <w> <h>
Text is not available in this source; use OCR for strings.
"""
import re, sys

NODE = re.compile(r'^(?P<indent>\s*)(?P<cls>[A-Za-z_$][\w.$]*)\{(?P<hash>[0-9a-f]+)\s+(?P<flags>\S*)\s+(?P<rest>.*)$')
BOUNDS = re.compile(r'(?P<l>-?\d+),(?P<t>-?\d+)-(?P<r>-?\d+),(?P<b>-?\d+)')
IDRE = re.compile(r'(?:\s#\S+\s)?(?:app|[\w.]+):id/(?P<id>[\w]+)')

def main(path):
    try:
        lines = open(path, encoding='utf-8', errors='replace').read().split('\n')
    except OSError:
        return
    started = False
    for raw in lines:
        if not started:
            if 'View Hierarchy:' in raw:
                started = True
            continue
        m = NODE.match(raw)
        if not m:
            continue
        rest = m.group('rest')
        b = BOUNDS.search(rest)
        if not b:
            continue
        l, t, r, bo = (int(b.group(k)) for k in ('l', 't', 'r', 'b'))
        idm = IDRE.search(rest)
        rid = idm.group('id') if idm else '-'
        depth = len(m.group('indent')) // 2
        print(f"{depth}\t{m.group('cls').split('.')[-1]}\t{rid}\t{l},{t}-{r},{bo}\t{r-l}\t{bo-t}")

if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(2)
    main(sys.argv[1])
