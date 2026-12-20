import sys, re, xml.etree.ElementTree as ET

def nodes(path):
    root = ET.parse(path).getroot()
    out = []
    for n in root.iter('node'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m:
            continue
        x1, y1, x2, y2 = map(int, m.groups())
        out.append({
            'text': n.get('text') or '', 'desc': n.get('content-desc') or '',
            'b': (x1, y1, x2, y2), 'cls': n.get('class') or '',
            'click': n.get('clickable') or '', 'id': n.get('resource-id') or '',
            'scroll': n.get('scrollable') or '',
        })
    return out

cmd, path = sys.argv[1], sys.argv[2]
ns = nodes(path)
if cmd == 'texts':
    for n in ns:
        if n['text'] or n['desc']:
            print(f"{n['b']}\t{n['cls'].split('.')[-1]}\tclick={n['click']}\tscroll={n['scroll']}\t{n['id']}\t{n['text']!r}\t{n['desc']!r}")
elif cmd == 'edittexts':
    e = [n for n in ns if n['cls'].endswith('EditText')]
    e.sort(key=lambda n: n['b'][1])
    for n in e:
        print(f"{(n['b'][0]+n['b'][2])//2} {(n['b'][1]+n['b'][3])//2}", end=' ')
    print()
elif cmd == 'byid':
    q = sys.argv[3]
    # exact match first: a substring match on shRefCode also hits shRefCodeLabel,
    # which is a TextView above the field and cannot take focus.
    ex = [n for n in ns if n['id'] == q or n['id'].endswith('/' + q)]
    c = ex if ex else [n for n in ns if q in n['id']]
    if not c:
        print('NOTFOUND'); sys.exit(2)
    c.sort(key=lambda n: (n['cls'] != 'android.widget.EditText', n['b'][1]))
    n = c[0]
    print(f"{(n['b'][0]+n['b'][2])//2} {(n['b'][1]+n['b'][3])//2}")
elif cmd in ('find', 'tap'):
    q = sys.argv[3]
    c = [n for n in ns if q in n['text'] or q in n['desc'] or q in n['id']]
    if not c:
        print('NOTFOUND'); sys.exit(2)
    c.sort(key=lambda n: (n['click'] != 'true', (n['b'][2]-n['b'][0])*(n['b'][3]-n['b'][1])))
    n = c[0]
    print(f"{(n['b'][0]+n['b'][2])//2} {(n['b'][1]+n['b'][3])//2}")
