#!/bin/sh
# parse_text_n: the generated C parser reads a text of a given length, so a NUL is a byte like another (a list of strings is `a\0b\0`),
# and parse_text, the call every grammar had, is parse_text_n with strlen.  tests/parsen/words.hbnf reads words each ended by NUL.
#   HBNF=/path/to/hbnf sh tests/parsen.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "parsen: SKIP (no C compiler)"; exit 0; }
"$CLI" tests/parsen/words.hbnf --backend=c > "$W/p.c" 2> "$W/err" || { echo "parsen: FAIL (does not generate: $(head -c 300 "$W/err"))"; exit 1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
cat "$W/p.c" tests/parsen/main.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/m.c" -o "$W/m" 2> "$W/cc" || { echo "parsen: FAIL (the C does not compile: $(head -c 300 "$W/cc"))"; exit 1; }
fail=0; n=0
# c N-RESULT TEXT-RESULT BYTES: parse_text_n, then parse_text, of the bytes (printf %b)
c() {
	n=$((n + 1)); printf '%b' "$3" > "$W/in"
	got=$("$W/m" "$W/in" | sed "s|^$W/in ||" | tr '\n' ' ')
	[ "$got" = "n $1 text $2 " ] || { echo "parsen: FAIL ($3: want n $1 text $2, got $got)"; fail=1; }
}
c ok ok ''
c ok bad 'ab\0cd\0'
c bad bad 'ab\0cd'
c bad bad 'ab\0\0'
c ok bad 'a\0b\0c\0'
c ok bad 'abc\0'
# a rewrite that reads the text again (`=>>`) makes a new text, and a NUL in it is a byte like another: it is read to its end, and an error is placed in it
"$CLI" tests/parsen/rewind.hbnf --backend=c > "$W/r.c" 2> "$W/err" || { echo "parsen: FAIL (the rewrite grammar does not generate: $(head -c 300 "$W/err"))"; exit 1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/r.c")
cat "$W/r.c" tests/parsen/main.c > "$W/rm.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/rm.c" -o "$W/rm" 2> "$W/cc" || { echo "parsen: FAIL (the rewrite C does not compile: $(head -c 300 "$W/cc"))"; exit 1; }
r() {   # N-RESULT BYTES
	n=$((n + 1)); printf '%b' "$2" > "$W/in"
	got=$("$W/rm" "$W/in" | sed -n "s|^$W/in n ||p")
	[ "$got" = "$1" ] || { echo "parsen: FAIL (rewrite, $2: want $1, got $got)"; fail=1; }
}
r ok 'ab\0cd\0'
r ok 'axb\0cxd\0'
r ok 'x\0xx\0'
r bad 'axb\0cxd'
r bad 'a\0b1\0'
[ $fail = 0 ] && echo "parsen: ok ($n cases)"
exit $fail
