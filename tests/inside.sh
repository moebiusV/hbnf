#!/bin/sh
# A bounded island, `g.rule in $R`: the guest's rule reads the text kept as R, all of it, and consumes nothing of the host's
# text; an error in it is placed in the host text (the same buffer, so line and column are the host's).  C only; the other
# backends refuse it by rule name.
#   HBNF=/path/to/hbnf sh tests/inside.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "inside: SKIP (no C compiler)"; exit 0; }
fail=0; n=0
# build GRAMMAR TAG: the parser of GRAMMAR in $W/TAG
build() {
	"$CLI" "$1" --backend=c > "$W/$2.c" 2> "$W/err" || { echo "inside: FAIL ($1 does not generate: $(head -c 300 "$W/err"))"; fail=1; return 1; }
	root=$(grep -m1 '^bool parse_text(' "$W/$2.c" | sed 's/^bool parse_text(const char \*text, \(.*\) \*out,.*/\1/')
	cat "$W/$2.c" corpus/c/check.c > "$W/$2m.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/$2m.c" -o "$W/$2" 2> "$W/cc" || { echo "inside: FAIL ($1: the C does not compile: $(head -c 300 "$W/cc"))"; fail=1; return 1; }
}
# t TAG TEXT WANT: the verdict and, for bad, the line:col:offset and what was expected
t() {
	n=$((n + 1)); printf '%s' "$2" > "$W/in"
	got=$("$W/$1" "$W/in" 2>&1 | head -1 | sed "s|$W/in||; s/^ok.*/ok/; s/^bad : //" | cut -c1-120)
	[ "$got" = "$3" ] || { echo "inside: FAIL ($1 [$2]: want [$3], got [$got])"; fail=1; }
}
if build tests/inside/host.hbnf host; then
	t host 'a=1+2;' ok
	t host 'a=1+2;b=3;' ok
	t host 'a=1+;' '1:4:3: expected the end of the text kept as `V`, found +'
	t host 'a=1+2x;' '1:6:5: expected the end of the text kept as `V`, found x'
	t host 'a=1 + 2;' '1:4:3: expected the end of the text kept as `V`, found  '
	t host 'a=12;b=1+2+3;c=9+;' '1:17:16: expected the end of the text kept as `V`, found +'
	t host 'a=x;' '1:3:2: expected g--expr, found x'
	t host 'a=;' '1:3:2: expected value, found ;'
fi
if build tests/inside/nested.hbnf nested; then
	t nested '[1+2]!' ok
	t nested '[1+2]?' ok
	t nested '[7]' '1:4:3: expected one of `!`, `?`, found end of input'
	t nested '[x]?' '1:4:3: expected `!`, found ?'
fi
# the other backends refuse it, naming the rule
for b in rust zig ada; do
	n=$((n + 1))
	"$CLI" tests/inside/host.hbnf --backend=$b 2>&1 > /dev/null | grep -q 'rule `entry` has `in \$R`.*only the C backend' \
		|| { echo "inside: FAIL ($b does not refuse it by rule name)"; fail=1; }
done
# the reader: `in $R` follows a rule, takes a capture of its own sequence or one around it, and not an up reference
r() {
	n=$((n + 1)); printf '%s\n' "$2" > "$W/g.hbnf"
	"$CLI" "$W/g.hbnf" --backend=c 2>&1 > /dev/null | grep -q -F "$3" || { echo "inside: FAIL ($1: not refused with [$3])"; fail=1; }
}
mkdir -p "$W/d"; cp tests/inside/guest.hbnf "$W/guest.hbnf"
r literal-before 'include "guest.hbnf" as g
top = "a" as R "b" "x" in $R' '`in $R` follows a rule'
r no-capture 'include "guest.hbnf" as g
top = "a" g.expr in $R' 'no `x as R` stands earlier'
r up-reference 'include "guest.hbnf" as g
top = x as R g.expr in $R^
x = "a"' 'not `$R^`'
[ $fail = 0 ] && echo "inside: ok ($n checks: the host and the nested grammar in C, the refusals)"
exit $fail
