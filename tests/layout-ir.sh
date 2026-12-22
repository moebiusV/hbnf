#!/bin/sh
# The layouts of the Parser IR (ROADMAP 3.2, layouts/NAME/ir.hbnf):
#   1. layouts/NAME/ir.c in the tree is what scripts/gen-layouts.sh makes from the grammar;
#   2. every layout with no rewrite in it is the identity: the IR text of every grammar of the repository, read through it and printed again,
#      is the same text (the blank line `hbnf --backend=ir` prints at the end is not part of the tree).
#   HBNF=/path/to/hbnf sh tests/layout-ir.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0

HBNF=$CLI sh scripts/gen-layouts.sh "$W/gen" > /dev/null 2>&1 || { echo "layout-ir: FAIL (scripts/gen-layouts.sh)"; exit 1; }
for g in layouts/*/ir.hbnf; do
	n=$(basename "$(dirname "$g")")
	cmp -s "$W/gen/$n/ir.c" "layouts/$n/ir.c" || { echo "layout-ir: FAIL (layouts/$n/ir.c is not what $g makes: sh scripts/gen-layouts.sh)"; fail=1; }
done

cc -std=gnu11 -w -D_GNU_SOURCE -Itests/bsdinc tests/layout/print.c -o "$W/print" 2> "$W/cc" || { echo "layout-ir: FAIL (cc)"; head -5 "$W/cc"; exit 1; }
total=0
same=0
names=
for g in layouts/*/ir.hbnf; do
	n=$(basename "$(dirname "$g")")
	grep -q '=>' "$g" && continue		# a layout with a rewrite is not the identity: it has tests of its own
	names="$names $n"
done
for f in $(git ls-files '*.hbnf' | sort); do
	"$CLI" "$f" --backend=ir > "$W/in" 2> /dev/null || continue
	for n in $names; do
		total=$((total+1))
		if "$W/print" "$n" < "$W/in" > "$W/out" 2> "$W/err" && [ "$(cat "$W/in")" = "$(cat "$W/out")" ]; then
			same=$((same+1))
		else
			echo "layout-ir: FAIL ($n changes the IR of $f: $(head -1 "$W/err"))"; fail=1
		fi
	done
done
[ "$fail" = 0 ] && echo "layout-ir: OK ($same of $total IR texts come through the identity layouts unchanged)"
exit $fail
