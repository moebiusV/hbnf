#!/bin/sh
# The code page of the input (C backend): the grammar's `charset "NAME"`, else a byte order mark (UTF-8, UTF-16, UTF-32), else UTF-8; anything but
# plain UTF-8 is said once on stderr, as a diagnostic.  tests/charset/plain.hbnf has no charset, latin1.hbnf names ISO-8859-1, ebcdic.hbnf names
# CP037 (iconv(3): skipped where it does not know the name).
#   HBNF=/path/to/hbnf sh tests/charset.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "charset: SKIP (no C compiler)"; exit 0; }
fail=0; n=0
build() {
	"$CLI" "tests/charset/$1.hbnf" --backend=c > "$W/$1.c" 2> "$W/err" || { echo "charset: FAIL ($1 does not generate: $(head -c 300 "$W/err"))"; fail=1; return 1; }
	root=$(grep -m1 '^bool parse_text(' "$W/$1.c" | sed 's/^bool parse_text(const char \*text, \(.*\) \*out,.*/\1/')
	cat "$W/$1.c" tests/charset/main.c > "$W/$1m.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/$1m.c" -o "$W/$1" 2> "$W/cc" || { echo "charset: FAIL ($1: $(head -c 300 "$W/cc"))"; fail=1; return 1; }
}
# t TAG BYTES WANT SAID: the verdict (and message) and what stderr says
t() {
	n=$((n + 1)); printf "$2" > "$W/in"
	got=$("$W/$1" "$W/in" 2> "$W/said" | head -1); said=$(cat "$W/said")
	[ "$got" = "$3" ] || { echo "charset: FAIL ($1 [$2]: want [$3], got [$got])"; fail=1; }
	[ "$said" = "$4" ] || { echo "charset: FAIL ($1 [$2]: stderr want [$4], got [$said])"; fail=1; }
}
if build plain; then
	t plain 'caf\303\251x' ok ''
	t plain '\357\273\277caf\303\251x' ok 'hbnf: the input is UTF-8 (a byte order mark, skipped)'
	t plain '\377\376c\000a\000f\000\351\000x\000' ok 'hbnf: the input is UTF-16LE (from its byte order mark)'
	t plain '\376\377\000c\000a\000f\000\351\000x' ok 'hbnf: the input is UTF-16BE (from its byte order mark)'
	t plain '\377\376\000\000x\000\000\000' ok 'hbnf: the input is UTF-32LE (from its byte order mark)'
	t plain '\377\376\000\330' 'bad: byte 2 is not a character of the code page UTF-16LE 1:1' 'hbnf: the input is UTF-16LE (from its byte order mark)'
	t plain 'caf\351' 'bad: 1:1:0: expected top, found caf' ''
fi
if build latin1; then
	t latin1 'caf\351x' ok 'hbnf: the input is ISO-8859-1 (named by the grammar)'
	t latin1 'caf\303\251' 'bad: 1:1:0: expected top, found caf' 'hbnf: the input is ISO-8859-1 (named by the grammar)'
fi
if build ebcdic; then
	printf 'ab' | iconv -f UTF-8 -t CP037 > "$W/e" 2> /dev/null && [ -s "$W/e" ] && {
		t ebcdic '\201\202\361' ok 'hbnf: the input is CP037 (named by the grammar)'
		t ebcdic 'ab1' 'bad: 1:1:0: expected top, found /' 'hbnf: the input is CP037 (named by the grammar)'
	}
fi
# a name nothing knows
printf 'charset "NOSUCH-9"\nprefix none\nwhitespace none\ntop = "a"\n' > "$W/nosuch.hbnf"
"$CLI" "$W/nosuch.hbnf" --backend=c > "$W/nosuch.c" 2> /dev/null && {
	cat "$W/nosuch.c" tests/charset/main.c > "$W/nm.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$(grep -m1 '^bool parse_text(' "$W/nosuch.c" | sed 's/^bool parse_text(const char \*text, \(.*\) \*out,.*/\1/')" "$W/nm.c" -o "$W/nosuch" 2> /dev/null
	n=$((n + 1)); printf 'a' > "$W/in"; got=$("$W/nosuch" "$W/in" 2> /dev/null | head -1)
	[ "$got" = 'bad: the code page NOSUCH-9 is not known here 1:1' ] || { echo "charset: FAIL (an unknown code page: [$got])"; fail=1; }
}
# the other backends read UTF-8 only and say so
for b in rust zig ada; do
	n=$((n + 1))
	"$CLI" tests/charset/latin1.hbnf --backend=$b 2>&1 > /dev/null | grep -q 'the C backend only' || { echo "charset: FAIL ($b does not refuse a charset)"; fail=1; }
done
# a charset in an included file is refused: it is set once, where the parse starts
printf 'charset "CP037"\nx = "a"\n' > "$W/inc.hbnf"; printf 'include "inc.hbnf"\ntop = x\n' > "$W/host.hbnf"
n=$((n + 1)); "$CLI" "$W/host.hbnf" --backend=c 2>&1 > /dev/null | grep -q 'set in an included file' || { echo "charset: FAIL (a charset in an included file is not refused)"; fail=1; }
[ $fail = 0 ] && echo "charset: ok ($n checks: byte order marks, a named code page, EBCDIC, the diagnostics, the refusals)"
exit $fail
