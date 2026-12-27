#!/bin/sh
# §26/50: a rule of 700 ranges of code points (an identifier start of Unicode) followed by a repetition of the same class made 126 MB of C, a copy of
# the repetition for each range.  The C backend makes a run of 32 or more one-code-point alternatives one class (HBNF_Compilable.Set_Class_Merge), so the
# parser is a few hundred KB; the parser is run over the code points on both sides of every range (tests/unicode/main.c).
#   HBNF=/path/to/hbnf sh tests/unicode.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "unicode: SKIP (no C compiler)"; exit 0; }
awk 'BEGIN {
	printf "start = id\nid = first *cont\nfirst = "
	for (i = 0; i < 700; i++) printf "%s0x%X..0x%X", (i ? " | " : ""), 19968 + 3 * i, 19968 + 3 * i + 1
	printf "\ncont = first | 0x30..0x39\n"
}' > "$W/uni.hbnf"
"$CLI" "$W/uni.hbnf" --backend=c > "$W/p.c" 2> "$W/err" || { echo "unicode: FAIL (does not generate: $(head -c 300 "$W/err"))"; exit 1; }
size=$(wc -c < "$W/p.c")
[ "$size" -lt 1000000 ] || { echo "unicode: FAIL (the parser is $size bytes: a copy of the repetition for each range)"; exit 1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
cat "$W/p.c" tests/unicode/main.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/m.c" -o "$W/m" 2> "$W/cc" || { echo "unicode: FAIL (the C does not compile: $(head -c 300 "$W/cc"))"; exit 1; }
got=$("$W/m") || { echo "unicode: FAIL ($got)"; exit 1; }
case $got in "2457 cases, 0 wrong") echo "unicode: ok (700 ranges, $size bytes of C, $got)";; *) echo "unicode: FAIL ($got)"; exit 1;; esac
