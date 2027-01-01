#!/bin/sh
# A rule that is only text except for a lookahead is scanned as one token, with no warning, by the C, Rust, Zig and Ada backends
# (tests/scanlook.sh).  One whose alternatives overlap cannot be scanned: it is read a character at a time, a tree node for
# each piece, and every backend says so.  The same rule without the lookahead is one token and draws no warning anywhere.
#   HBNF=/path/to/hbnf sh tests/textwarn.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
for b in c rust zig ada; do
	if "$CLI" tests/textwarn/lookahead.hbnf --backend=$b --package=Tw 2>&1 > /dev/null | grep -q 'lookahead'; then
		echo "textwarn: FAIL ($b warns about a text rule with a lookahead, which it scans)"; exit 1
	fi
	"$CLI" tests/scanlook/overlap.hbnf --backend=$b --package=Tw 2>&1 > /dev/null | grep -q 'only text, but its lookahead' \
	    || { echo "textwarn: FAIL (no warning for a text rule with a lookahead that cannot be scanned, $b)"; exit 1; }
	if "$CLI" tests/textwarn/plain.hbnf --backend=$b --package=Tw 2>&1 > /dev/null | grep -q 'lookahead'; then
		echo "textwarn: FAIL (a warning for a rule without one, $b)"; exit 1
	fi
done
# a rule with the name of a built-in value (`flag`, `bool`) is the grammar's own: it is renamed, with a warning, and read
for b in c rust zig ada; do
	"$CLI" tests/textwarn/flag.hbnf --backend=$b --package=Tw 2>&1 > /dev/null | grep -q 'called `flag-rule`' \
	    || { echo "textwarn: FAIL (no warning that a rule named flag is renamed, $b)"; exit 1; }
done
"$CLI" tests/textwarn/flag.hbnf --backend=c 2> /dev/null | grep -q 'flag_rule_t' \
    || { echo "textwarn: FAIL (a rule named flag is not read as the grammar's own)"; exit 1; }
# --lint names alternatives that read the same recursive rule again; a shared beginning that is factored is not one
printf 'whitespace ws\nprefix none\ndoc = e\ne = "(" e "!" | "(" f "?" | int\nf = e\nws = *" "\n' > "$W/again.hbnf"
printf 'whitespace ws\nprefix none\ndoc = e\ne = p "!" | p\np = "(" e ")" | int\nws = *" "\n' > "$W/once.hbnf"
"$CLI" "$W/again.hbnf" --backend=c --lint 2>&1 > /dev/null | grep -q 'read again' || { echo "textwarn: FAIL (--lint says nothing of a rule read twice at every level)"; exit 1; }
"$CLI" "$W/once.hbnf" --backend=c --lint 2>&1 > /dev/null | grep -q 'read again' && { echo "textwarn: FAIL (--lint warns of a shared beginning that is read once)"; exit 1; }
echo "textwarn: OK"
