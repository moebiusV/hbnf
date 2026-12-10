#!/usr/bin/env python3
"""Extract the cases of sift's scope checkers (MIT, https://github.com/jjba23/sift): unused-binding, unused-argument
and duplicate-binding, from tests/checkers/*.scm.

    python3 -I extract-scope.py /path/to/sift-checkout

writes scope/NNN.scm (the source) and scope/NNN.expect: a first line `rule: NAME` and then `LINE COLUMN` for each warning
of that rule the test expects.  Cases that look at a message or a count, not a position, are left out.  The cases are
checked in; this is how they were made."""
import os, re, sys

root = sys.argv[1]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "scope")
os.makedirs(out, exist_ok=True)
ESC = {'n': '\n', 't': '\t', 'r': '\r', '"': '"', '\\': '\\'}

def read_str(t, i):
    i += 1; b = []
    while t[i] != '"':
        if t[i] == '\\': b.append(ESC.get(t[i + 1], '\\' + t[i + 1])); i += 2
        else: b.append(t[i]); i += 1
    return ''.join(b), i + 1

def positions(text):
    return re.findall(r'\((\d+) (\d+)\)', text)

cases = []
for rule in ('unused-binding', 'unused-argument', 'duplicate-binding'):
    t = open(os.path.join(root, 'tests/checkers', rule + '.scm'), encoding='utf-8').read()
    # (assert-warnings #:source "..." [#:dialect 'x] #:checker 'rule #:expect '((l c) ...))
    for m in re.finditer(r'\(assert-warnings\s+#:source\s+"', t):
        src, i = read_str(t, m.end() - 1)
        j = t.index('#:expect', i)
        k = j
        d = 0
        # the quoted list after #:expect
        k = t.index("'", j)
        depth = 0
        e = k + 1
        while True:
            if t[e] == '(': depth += 1
            elif t[e] == ')':
                depth -= 1
                if depth == 0: break
            e += 1
        cases.append((rule, src, positions(t[k:e + 1])))
    # the for-each over dialect examples: ((elisp "src" ((1 8))) ...)
    for m in re.finditer(r"\((elisp|racket|cl|scheme) \"", t):
        src, i = read_str(t, m.end() - 1)
        mm = re.match(r"\s*(\(\(.*?\)\)|\(\))", t[i:], re.S)
        if mm: cases.append((rule, src, positions(mm.group(1))))
n = 0
for rule, src, pos in cases:
    n += 1
    open("%s/%03d.scm" % (out, n), "w", encoding='utf-8', newline='').write(src)
    open("%s/%03d.expect" % (out, n), "w").write("rule: %s\n" % rule + ''.join("%s %s\n" % p for p in pos))
print(n, "cases")
