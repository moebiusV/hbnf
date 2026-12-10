#!/usr/bin/env python3
"""Extract the cases of sift's practice checkers (MIT, https://github.com/jjba23/sift) from tests/checkers/*.scm for the Scheme dialect:

    python3 -I extract-practices.py /path/to/sift-checkout

writes practices/RULE-NNN.scm (the source) and either RULE-NNN.expect (`LINE COLUMN` of each warning of that rule) or RULE-NNN.fixed
(the text after the rule's fixes).  Cases with a dialect other than scheme, or with options, are left out.  The cases are checked in."""
import os, re, sys
root = sys.argv[1]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "practices")
os.makedirs(out, exist_ok=True)
for f in os.listdir(out): os.remove(os.path.join(out, f))
RULES = sys.argv[2:] or None
OLD = ['quote-of-constant', 'eq-on-literal', 'cond-else-not-last', 'duplicate-case-datum', 'apply-of-list', 'let-sibling',
                         'needless-let-star', 'eq-nil', 'append-nothing', 'case-literal-datum', 'too-many-arguments']
ESC = {'n': '\n', 't': '\t', 'r': '\r', '"': '"', '\\': '\\'}
def read_str(t, i):
    i += 1; b = []
    while t[i] != '"':
        if t[i] == '\\': b.append(ESC.get(t[i + 1], '\\' + t[i + 1])); i += 2
        else: b.append(t[i]); i += 1
    return ''.join(b), i + 1
def form_end(t, k):
    d = 0; e = k; ins = False
    while True:
        c = t[e]
        if ins:
            if c == '\\': e += 1
            elif c == '"': ins = False
        elif c == '"': ins = True
        elif c == '(': d += 1
        elif c == ')':
            d -= 1
            if d == 0: return e
        e += 1
n = 0
if RULES is None:
    RULES = sorted(f[:-4] for f in os.listdir(os.path.join(root, 'tests/checkers')) if f.endswith('.scm') and f != 'practices.scm')
    RULES = [r for r in RULES if r not in ('practices','unused-binding','unused-argument','duplicate-binding','eta-reduction','beta-reduction','let-simplification')] + OLD
for rule in RULES:
    t = ''
    for name in (rule, 'practices'):
        p = os.path.join(root, 'tests/checkers', name + '.scm')
        if os.path.exists(p): t += open(p, encoding='utf-8').read()
    checker = rule.replace('needless-let-star', 'needless-let*')
    for m in re.finditer(r'\((assert-warnings|assert-fix)\s', t):
        e = form_end(t, m.start()); body = t[m.start():e + 1]
        if '#:dialect' in body and "#:dialect 'scheme" not in body: continue
        if '#:options' in body: continue
        if "#:checker '" + checker + ")" not in body and "#:checker '" + checker + "\n" not in body and "#:checker '" + checker + " " not in body: continue
        sm = re.search(r'#:source\s+"', body)
        if not sm: continue
        src, _ = read_str(body, sm.end() - 1)
        n += 1
        base = "%s/%s-%02d" % (out, rule, n)
        open(base + ".scm", "w", encoding='utf-8', newline='').write(src)
        if m.group(1) == 'assert-warnings':
            ex = body[body.index('#:expect'):]
            open(base + ".expect", "w").write(''.join("%s %s\n" % q for q in re.findall(r'\((\d+) (\d+)\)', ex)))
        else:
            xm = re.search(r'#:expected\s+"', body)
            exp, _ = read_str(body, xm.end() - 1)
            open(base + ".fixed", "w", encoding='utf-8', newline='').write(exp)
print(n, "cases")
