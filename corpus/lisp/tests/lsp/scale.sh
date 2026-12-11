#!/bin/sh
# scale.sh LISPFMT: one buffer of 4000 functions (16000 definitions with the inner ones and the let), opened and its outline asked for, must be answered in
# seconds: the time of the index and of the positions grows with the size of the file, not with its square (17 s before it was mended, 1.4 s after).
set -u
lf=$(realpath "$1")
python3 -I - "$lf" << 'PY'
import json, subprocess, sys, time
text = "".join('(define (f%d a b)\n  "doc %d"\n  (define (inner%d x) (+ x a))\n  (let ((t (+ a b))) (inner%d (f%d t b))))\n' % (i, i, i, i, i // 2) for i in range(4000))
msgs = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"rootUri": "file:///nonexistent-scale"}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {"uri": "file:///nonexistent-scale/big.scm", "languageId": "scheme", "version": 1, "text": text}}},
        {"jsonrpc": "2.0", "id": 2, "method": "textDocument/documentSymbol", "params": {"textDocument": {"uri": "file:///nonexistent-scale/big.scm"}}},
        {"jsonrpc": "2.0", "id": 3, "method": "shutdown"}, {"jsonrpc": "2.0", "method": "exit"}]
data = b"".join(b"Content-Length: %d\r\n\r\n" % len(json.dumps(m).encode()) + json.dumps(m).encode() for m in msgs)
t = time.time()
try:
    r = subprocess.run([sys.argv[1], "lsp"], input=data, capture_output=True, timeout=10)
except subprocess.TimeoutExpired:
    print("scale: FAIL (4000 functions took more than 10 s)"); sys.exit(1)
dt = time.time() - t
out = r.stdout; n = 0
while out:
    h, _, rest = out.partition(b"\r\n\r\n"); k = int(h.split(b":")[1]); m = json.loads(rest[:k]); out = rest[k:]
    if m.get("id") == 2: n = len(m["result"])
if n != 4000: print("scale: FAIL (%d outline entries, wanted 4000)" % n); sys.exit(1)
print("scale: ok (4000 functions, %.1f s)" % dt)
PY
