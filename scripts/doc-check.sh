#!/bin/sh
# The documents' references hold: every relative link in a tracked .md file names a file that is there, and every `file:line` cited in
# ROADMAP.md, IMPLEMENTED.md and REFERENCE.md names a tracked file that has that many lines.
#   sh scripts/doc-check.sh
set -u
cd "$(dirname "$0")/.." || exit 2
command -v python3 > /dev/null 2>&1 || { echo "doc-check: SKIP (no python3)"; exit 0; }
python3 -I - <<'EOF'
import os, re, subprocess, sys

tracked = subprocess.run(['git', 'ls-files'], capture_output=True, text=True, check=True).stdout.split('\n')
have = set(tracked)
by_name = {}
for f in tracked:
    by_name.setdefault(os.path.basename(f), []).append(f)
bad = []

def lines(path):
    with open(path, 'rb') as f:
        return f.read().count(b'\n')

for doc in (f for f in tracked if f.endswith('.md') and '/tests/' not in '/' + f):   # tests hold sample documents
    text = open(doc, encoding='utf-8', errors='replace').read()
    text = re.sub(r'(?ms)^```.*?^```', '', text)       # code blocks hold examples, not references
    for m in re.finditer(r'\]\(([^)\s]+)\)', re.sub(r'`[^`\n]*`', '', text)):
        target = m.group(1).split('#')[0]
        if not target or re.match(r'[a-z]+:', target):
            continue
        path = os.path.normpath(os.path.join(os.path.dirname(doc), target))
        if not os.path.exists(path):
            bad.append('%s: link to %s, which is not there' % (doc, m.group(1)))

for doc in ('ROADMAP.md', 'IMPLEMENTED.md', 'REFERENCE.md'):
    if doc not in have:
        continue
    text = open(doc, encoding='utf-8', errors='replace').read()
    for m in re.finditer(r'`([A-Za-z0-9_./-]+\.(?:adb|ads|hbnf|c|h|sh|tmpl|py|md)):(\d+)(?:-(\d+))?`', text):
        name, last = m.group(1), int(m.group(3) or m.group(2))
        found = [name] if name in have else by_name.get(os.path.basename(name), []) if '/' not in name else []
        if not found:
            bad.append('%s: cites %s, which is not a tracked file' % (doc, name))
        elif all(lines(f) < last for f in found):
            bad.append('%s: cites %s:%d, past the end of the file' % (doc, name, last))

for b in bad:
    print('doc-check: FAIL (%s)' % b)
if not bad:
    print('doc-check: ok')
sys.exit(1 if bad else 0)
EOF
