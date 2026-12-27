#!/bin/sh
# The C99 pretty-printer (corpus/c/pp.c): every program in corpus/c/tests99/good and tests/c-pp is laid out, the layout reads again and
# prints the same, and it has the program's tokens, comments and # lines.
#   HBNF=/path/to/hbnf sh tests/c-pp.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
CLI=${HBNF:-./hbnf}
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/c-pp.XXXXXX")
trap 'rm -rf "$W"' EXIT
"$CLI" corpus/c/c99.hbnf --backend=c --writer --ast > "$W/c99.c" || { echo "c-pp: FAIL (generate)"; exit 1; }
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime -include "$W/c99.c" -o "$W/pp" corpus/c/pp.c 2> "$W/cc" \
	|| { echo "c-pp: FAIL (compile: $(head -c 300 "$W/cc"))"; exit 1; }
cat > "$W/tok.py" <<'PY'
import re, sys
def toks(path):
    s = re.sub(r'("(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\')|/\*.*?\*/|//[^\n]*', lambda m: m[1] or ' ', open(path).read(), flags=re.S)
    return re.findall(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[A-Za-z_]\w*|\.?\d(?:[eEpP][+-]|[\w.])*|<<=|>>=|\.\.\.|->|\+\+|--|<<|>>|<=|>=|==|!=|&&|\|\||[-+*/%&^|]=|\S', s)
def kept(path):
    s = re.findall(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|(/\*.*?\*/|//[^\n]*|^[ \t]*#(?:\\\n|[^\n])*)', open(path).read(), flags=re.S | re.M)
    return [c.strip() for c in s if c]
sys.exit(toks(sys.argv[1]) != toks(sys.argv[2]) or kept(sys.argv[1]) != kept(sys.argv[2]))
PY
fail=0 n=0
for f in corpus/c/tests99/good/*.c tests/c-pp/*.c; do
	n=$((n + 1))
	"$W/pp" -c "$f" > "$W/out.c" 2> "$W/err" || { echo "c-pp: FAIL ($f: $(head -c 300 "$W/err"))"; fail=1; continue; }
	python3 -I "$W/tok.py" "$f" "$W/out.c" || { echo "c-pp: FAIL ($f: the tokens differ)"; fail=1; }
done
# the layout itself: constructs whose spacing depends on the rule, and comments in each kind of place
for t in layout comments; do
	"$W/pp" tests/c-pp/$t.c > "$W/out.c" && cmp -s "$W/out.c" tests/c-pp/$t.expected \
		|| { echo "c-pp: FAIL (tests/c-pp/$t.c is not laid out as $t.expected)"; diff tests/c-pp/$t.expected "$W/out.c" | head; fail=1; }
done
# a header's type name is known, another one only with -T; the line of an error is the program's
printf '#include <stdio.h>\nsize_t n(FILE *f, my_t m)\n{\n    return (size_t)m;\n}\n' > "$W/h.c"
"$W/pp" -c -T my_t "$W/h.c" > "$W/out.c" 2> "$W/err" && cmp -s "$W/h.c" "$W/out.c" \
	|| { echo "c-pp: FAIL (header type names: $(head -c 300 "$W/err"))"; fail=1; }
if "$W/pp" "$W/h.c" > "$W/out.c" 2> "$W/err" || ! grep -q ' 2:' "$W/err" || [ -s "$W/out.c" ]; then
	echo "c-pp: FAIL (an unknown type name is not refused at its line: $(head -c 200 "$W/err"))"; fail=1
fi
[ "$fail" = 0 ] && echo "c-pp: PASS ($n programs and the layout)"
exit "$fail"
