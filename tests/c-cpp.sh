#!/bin/sh
# GNU C99 with its preprocessor in one parse (corpus/c/gnu99-cpp.hbnf).  Every tests/c-cpp/*.c is read, and what the C rules
# read has the tokens `gcc -E` gives.  A program with an error is refused at the line and column of the error.
#   HBNF=/path/to/hbnf sh tests/c-cpp.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
CLI=${HBNF:-./hbnf}
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
GCC=${GCC:-gcc}
command -v "$GCC" > /dev/null || { echo "c-cpp: SKIP (no gcc to compare with, and no system headers)"; exit 0; }
GCCINC=$("$GCC" -print-file-name=include)
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/c-cpp.XXXXXX")
trap 'rm -rf "$W"' EXIT
"$CLI" corpus/c/gnu99-cpp.hbnf --backend=c > "$W/p.c" 2> "$W/err" || { echo "c-cpp: FAIL (generate: $(grep -v warning "$W/err" | head -c 300))"; exit 1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
cat "$W/p.c" - > "$W/m.c" <<END
#include <stdio.h>
/* FILE [TEXT]: parse FILE; write what was read, with the macros expanded, to TEXT */
int main(int argc, char **argv) {
    static char in[1 << 20]; static $root t; char e[2048]; size_t l, c, k;
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 2;
    k = fread(in, 1, sizeof in - 1, f);  in[k] = 0;  fclose(f);
    cpp_file = argv[1];
    cpp_add_incdir(GCC_INCLUDE);   /* <stddef.h> and the other headers that are the compiler's */
    if (!parse_text(in, &t, e, sizeof e, &l, &c)) { printf("%zu:%zu\n", l, c); return 1; }
    if (argc > 2 && (f = fopen(argv[2], "wb")) != NULL) { fputs(parse_ctx()->rw.rr_buf ? parse_ctx()->rw.rr_buf : in, f); fclose(f); }
    puts("ok");
    return 0;
}
END
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -Wno-misleading-indentation -I runtime "-DGCC_INCLUDE=\"$GCCINC\"" "$W/m.c" -o "$W/p" 2> "$W/err" || { echo "c-cpp: FAIL (compile: $(grep -m1 error "$W/err"))"; exit 1; }
# the tokens of a C text, its comments and `#` lines aside
cat > "$W/tok.py" <<'PY'
import re, sys
STR = r'"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\''
def toks(path):
    s = open(path).read().replace('\\\n', '')
    s = re.sub('(' + STR + r')|/\*.*?\*/|//[^\n]*', lambda m: m[1] or ' ', s, flags=re.S)
    s = re.sub(r'(?m)^[ \t]*#[^\n]*', '', s)
    return re.findall(STR + r'|[A-Za-z_]\w*|\.?\d(?:[eEpP][+-]|[\w.])*|<<=|>>=|\.\.\.|->|\+\+|--|<<|>>|<=|>=|==|!=|&&|\|\||[-+*/%&^|]=|\S', s)
a, b = toks(sys.argv[1]), toks(sys.argv[2])
if a != b:
    i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    print('token %d: read %s, gcc %s' % (i, a[i:i+8], b[i:i+8]))
    sys.exit(1)
PY
fail=0 n=0
for f in tests/c-cpp/*.c; do
	n=$((n + 1))
	got=$("$W/p" "$f" "$W/read.c" 2> "$W/err")
	[ "$got" = ok ] || { echo "c-cpp: FAIL ($f: $got $(head -c 300 "$W/err"))"; fail=1; continue; }
	"$GCC" -std=gnu99 -E -P "$f" > "$W/gcc.i" 2> "$W/err" || { echo "c-cpp: FAIL ($f: gcc refuses it: $(head -c 300 "$W/err"))"; fail=1; continue; }
	python3 -I "$W/tok.py" "$W/read.c" "$W/gcc.i" > "$W/diff" || { echo "c-cpp: FAIL ($f: $(head -c 400 "$W/diff"))"; fail=1; }
done
# an error is reported where it is: after a macro use, after an include, inside a taken conditional
bad() {
	n=$((n + 1))
	printf "$2" > "$W/bad.c"
	got=$("$W/p" "$W/bad.c" 2> "$W/err")
	[ "$got" = "$1" ] || { echo "c-cpp: FAIL ($2: $got, want $1 $(head -c 300 "$W/err"))"; fail=1; }
}
bad 2:9 'int x = 1;\nint y = @;\n'
bad 3:9 '#define V 3\nint a = V;\nint b = @;\n'
bad 2:9 '#include <stddef.h>\nint b = @;\n'
bad 4:9 '#define V 1\n#if V\nint a;\nint b = @;\n#endif\n'
bad 4:9 '#if 0\nint a;\n#elif 1\nint b = @;\n#endif\n'
bad 6:9 '#define V 3\n#if V == 1\n#elif V == 2\n#elif V == 3\nint a;\nint b = @;\n#else\n#endif\n'
bad 4:9 '#ifdef NOPE\n#elif 1\nint a;\nint b = @;\n#endif\n'
# Written back (corpus/c/pp-cpp.c), a program has its own tokens, comments and # lines: nothing is expanded, what a header
# brought in is not there, and what is written prints the same again
"$CLI" corpus/c/gnu99-cpp.hbnf --backend=c --writer --ast > "$W/w.c" 2> "$W/err" || { echo "c-cpp: FAIL (generate the writer)"; exit 1; }
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -Wno-misleading-indentation -I runtime -include "$W/w.c" -o "$W/pp" corpus/c/pp-cpp.c 2> "$W/err" \
	|| { echo "c-cpp: FAIL (compile pp-cpp.c: $(grep -m1 error "$W/err"))"; exit 1; }
cat > "$W/same.py" <<'PY'
import re, sys
STR = r'"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\''
def toks(path):
    s = re.sub('(' + STR + r')|/\*.*?\*/|//[^\n]*', lambda m: m[1] or ' ', open(path).read(), flags=re.S)
    return re.findall(STR + r'|[A-Za-z_]\w*|\.?\d(?:[eEpP][+-]|[\w.])*|<<=|>>=|\.\.\.|->|\+\+|--|<<|>>|<=|>=|==|!=|&&|\|\||[-+*/%&^|]=|\S', s)
def kept(path):
    s = re.findall(STR + r'|(/\*.*?\*/|//[^\n]*|^[ \t]*#(?:\\\n|[^\n])*)', open(path).read(), flags=re.S | re.M)
    return [c.strip() for c in s if c.startswith(('/', '#', ' ', '\t'))]
sys.exit(toks(sys.argv[1]) != toks(sys.argv[2]) or kept(sys.argv[1]) != kept(sys.argv[2]))
PY
roundtrip() {
	n=$((n + 1))
	f=$1; shift
	"$W/pp" -c -I "$GCCINC" "$@" "$f" > "$W/out.c" 2> "$W/err" || { echo "c-cpp: FAIL (written: $f: $(head -c 300 "$W/err"))"; fail=1; return; }
	python3 -I "$W/same.py" "$f" "$W/out.c" || { echo "c-cpp: FAIL (written: $f is not its own tokens and lines)"; fail=1; }
}
for f in tests/c-cpp/*.c tests/c-pp/*.c corpus/c/tests99/good/*.c languages/rust/items.c; do roundtrip "$f"; done
roundtrip corpus/c/check.c -D OUT_T=int -DWRITE=write_x
for t in macros elif; do
	"$W/pp" tests/c-cpp/layout/$t.c > "$W/out.c" 2> "$W/err" && cmp -s "$W/out.c" tests/c-cpp/layout/$t.expected \
		|| { echo "c-cpp: FAIL (tests/c-cpp/layout/$t.c is not laid out as expected)"; diff tests/c-cpp/layout/$t.expected "$W/out.c" | head; fail=1; }
done
[ "$fail" = 0 ] && echo "c-cpp: PASS ($n)"
exit "$fail"
