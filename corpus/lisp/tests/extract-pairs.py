#!/usr/bin/env python3
"""Extract the input/expected pairs of sift's formatter unit tests (MIT, https://github.com/jjba23/sift).

    python3 -I extract-pairs.py /path/to/sift-checkout

reads tests/*.scm for `#:expect "..." #:got (format-string "..." [#:dialect 'x])` with no other option (the default
dialect is scheme, and `#:brackets 'square` is its default) and writes pairs/DIALECT/NNN.in and NNN.out.  The pairs are
checked in; this is how they were made."""
import glob, os, re, sys

root = sys.argv[1]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "pairs")
ESC = {'n': '\n', 't': '\t', 'r': '\r', '"': '"', '\\': '\\', 'a': '\a', '0': '\0'}

def read_str(t, i):
    i += 1; b = []
    while t[i] != '"':
        if t[i] == '\\':
            c = t[i + 1]; i += 2
            if c == 'x':
                j = t.index(';', i); b.append(chr(int(t[i:j], 16))); i = j + 1
            else: b.append(ESC.get(c, '\\' + c))
        else: b.append(t[i]); i += 1
    return ''.join(b), i + 1

def skip(t, i):
    while True:
        while t[i] in ' \t\n': i += 1
        if t[i] == ';':
            while t[i] != '\n': i += 1
        else: return i

count = {}
for f in sorted(glob.glob(root + "/tests/*.scm")):
    t = open(f, encoding='utf-8').read()
    for m in re.finditer(r'#:expect\s', t):
        try:
            i = skip(t, m.end())
            if t[i] != '"': continue
            exp, i = read_str(t, i); i = skip(t, i)
            if not t.startswith('#:got', i): continue
            i = skip(t, i + 5)
            if not t.startswith('(format-string', i): continue
            i = skip(t, i + len('(format-string'))
            if t[i] != '"': continue
            src, i = read_str(t, i); i = skip(t, i)
            j = i; d = 1
            while d:
                ch = t[j]
                if ch == '(': d += 1
                elif ch == ')': d -= 1
                elif ch == '"': _, j = read_str(t, j); continue
                j += 1
            rest = re.sub(r'\s+', ' ', t[i:j - 1].strip())
            if rest in ('', "#:brackets 'square"): dialect = 'scheme'
            else:
                mm = re.fullmatch(r"#:dialect '(\w+)", rest)
                if not mm or mm.group(1) not in ('scheme', 'racket', 'elisp', 'cl'): continue
                dialect = mm.group(1)
            n = count.get(dialect, 0) + 1; count[dialect] = n
            os.makedirs(os.path.join(out, dialect), exist_ok=True)
            open("%s/%s/%03d.in" % (out, dialect, n), "w", encoding='utf-8', newline='').write(src)
            open("%s/%s/%03d.out" % (out, dialect, n), "w", encoding='utf-8', newline='').write(exp)
        except Exception:
            pass
print(count)
