#!/bin/sh
# The C99 pretty-printer (corpus/c/pp.c): every program in corpus/c/tests99/good is laid out, the layout reads again and
# prints the same, and it has the program's tokens (comments are not written back).
#   HBNF=/path/to/hbnf sh tests/c-pp.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
CLI=${HBNF:-./hbnf}
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/c-pp.XXXXXX")
trap 'rm -rf "$W"' EXIT
"$CLI" corpus/c/c99.hbnf --backend=c --writer --ast > "$W/c99.c" || { echo "c-pp: FAIL (generate)"; exit 1; }
cc -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime -include "$W/c99.c" -o "$W/pp" corpus/c/pp.c 2> "$W/cc" \
	|| { echo "c-pp: FAIL (compile: $(head -c 300 "$W/cc"))"; exit 1; }
cat > "$W/tok.py" <<'PY'
import re, sys
def toks(path):
    s = re.sub(r'("(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\')|/\*.*?\*/|//[^\n]*', lambda m: m[1] or ' ', open(path).read(), flags=re.S)
    return re.findall(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[A-Za-z_]\w*|\.?\d(?:[eEpP][+-]|[\w.])*|<<=|>>=|\.\.\.|->|\+\+|--|<<|>>|<=|>=|==|!=|&&|\|\||[-+*/%&^|]=|\S', s)
sys.exit(toks(sys.argv[1]) != toks(sys.argv[2]))
PY
fail=0 n=0
for f in corpus/c/tests99/good/*.c; do
	n=$((n + 1))
	"$W/pp" -c "$f" > "$W/out.c" 2> "$W/err" || { echo "c-pp: FAIL ($f: $(head -c 300 "$W/err"))"; fail=1; continue; }
	python3 -I "$W/tok.py" "$f" "$W/out.c" || { echo "c-pp: FAIL ($f: the tokens differ)"; fail=1; }
done
# the layout itself, on a program with the constructs whose spacing depends on the rule
"$W/pp" tests/c-pp/layout.c > "$W/out.c" && cmp -s "$W/out.c" tests/c-pp/layout.expected \
	|| { echo "c-pp: FAIL (tests/c-pp/layout.c is not laid out as layout.expected)"; diff tests/c-pp/layout.expected "$W/out.c" | head; fail=1; }
[ "$fail" = 0 ] && echo "c-pp: PASS ($n programs and the layout)"
exit "$fail"
