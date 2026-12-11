#!/bin/sh
# real.sh LISPFMT: the language server against the REAL guile, emacs, sbcl and racket (whichever are installed; a dialect whose program is missing is
# reported as skipped, never faked): hover, signatureHelp and completion on names every installation has, with a fresh cache, twice (the second run is
# answered from the cache the first wrote and asks no implementation).  Exit status 0 when every answer holds.
set -u
lf=$(realpath "$1")
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W/home" "$W/proj" "$W/cache"
export HOME="$W/home" XDG_CACHE_HOME="$W/cache" XDG_CONFIG_HOME="$W/xdg" XDG_DATA_HOME="$W/home/.local/share"
have() { command -v "$1" > /dev/null 2>&1; }
python3 -I - "$W" "$lf" "$(have guile && echo 1)" "$(have emacs && echo 1)" "$(have sbcl && echo 1)" "$(have racket && echo 1)" << 'PY'
import json, subprocess, sys, os, time, hashlib
W, lf, hg, he, hs, hr = sys.argv[1:7]
P = "file://" + W + "/proj/"
cases = []      # (dialect, file, language, text, hover (line, ch, must contain), completion (line, ch, label), signature (line, ch, label prefix))
if hg: cases.append(("guile", "a.scm", "scheme", "(display (string-append \"a\" \"b\"))\n(string-ap", (0, 10, "string-append"), (1, 10, "string-append"), (0, 26, "(string-append")))
if he: cases.append(("emacs", "b.el", "elisp", "(mapcar #'car x)\n(string-j", (0, 3, "(defun mapcar (function sequence)"), (1, 9, "string-join"), None))
if hs: cases.append(("sbcl", "c.lisp", "commonlisp", "(mapcar #'car x)\n(string-up", (0, 3, "mapcar"), (1, 10, "string-upcase"), None))
if hr: cases.append(("racket", "d.rkt", "racket", "#lang racket\n(string-ap\n(map car x)", (2, 2, "map"), (1, 10, "string-append"), None))
def frame(m):
    b = json.dumps(m).encode(); return b"Content-Length: %d\r\n\r\n" % len(b) + b
msgs = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"rootUri": P[:-1]}}]
want = {}
i = 10
for d, f, lang, text, hv, co, sg in cases:
    msgs.append({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {"textDocument": {"uri": P + f, "languageId": lang, "version": 1, "text": text}}})
    for kind, spec, meth in (("hover", hv, "textDocument/hover"), ("completion", co, "textDocument/completion"), ("signature", sg, "textDocument/signatureHelp")):
        if not spec: continue
        i += 1
        msgs.append({"jsonrpc": "2.0", "id": i, "method": meth, "params": {"textDocument": {"uri": P + f}, "position": {"line": spec[0], "character": spec[1]}}})
        want[i] = (d, kind, spec[2])
msgs += [{"jsonrpc": "2.0", "id": 99, "method": "shutdown"}, {"jsonrpc": "2.0", "method": "exit"}]
data = b"".join(frame(m) for m in msgs)
def run():
    t = time.time()
    r = subprocess.run([lf, "lsp"], input=data, capture_output=True, cwd=W, timeout=900)
    out = r.stdout; res = {}
    while out:
        h, _, rest = out.partition(b"\r\n\r\n"); n = int(h.split(b":")[1]); res_msg = json.loads(rest[:n]); out = rest[n:]
        if "id" in res_msg and "result" in res_msg: res[res_msg["id"]] = res_msg["result"]
    return res, time.time() - t, r.stderr
bad = 0
def check(res, tag):
    global bad
    for k, (d, kind, need) in want.items():
        r = res.get(k)
        text = json.dumps(r, ensure_ascii=False) if kind != "completion" else " ".join(x["label"] for x in (r or []))
        if need not in text.replace("\\u2014", "-") and need not in text:
            print("real: FAIL (%s, %s %s: no `%s' in %s)" % (tag, d, kind, need, text[:200])); bad += 1
r1, t1, e1 = run(); check(r1, "first run")
r2, t2, e2 = run(); check(r2, "cached run")
if e1 or e2: print("real: FAIL (the server wrote to standard error: %s)" % (e1 + e2)[:200]); bad += 1
if cases and t2 > 20: print("real: FAIL (the cached run took %.1f s: the cache is not used)" % t2); bad += 1
for d in ("guile", "emacs", "sbcl", "racket"):
    if not any(c[0] == d for c in cases): print("real: %s is not installed: skipped" % d)
print("real: %d dialects, first run %.0f s, cached run %.1f s" % (len(cases), t1, t2))
sys.exit(1 if bad else 0)
PY
