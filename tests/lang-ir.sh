#!/bin/sh
# The passes of the languages (ROADMAP 3.3, languages/NAME/PASS.hbnf):
#   1. languages/NAME/PASS.c in the tree is what scripts/gen-languages.sh makes from the grammar;
#   2. every pass with no rewrite in it is the identity on the IR text of every grammar of the repository.
#   HBNF=/path/to/hbnf sh tests/lang-ir.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0

HBNF=$CLI sh scripts/gen-languages.sh "$W/gen" > /dev/null 2>&1 || { echo "lang-ir: FAIL (scripts/gen-languages.sh)"; exit 1; }
names=
for g in languages/*/*.hbnf; do
	n=$(basename "$(dirname "$g")")/$(basename "$g" .hbnf)
	cmp -s "$W/gen/$n.c" "languages/$n.c" || { echo "lang-ir: FAIL (languages/$n.c is not what $g makes: sh scripts/gen-languages.sh)"; fail=1; }
	grep -q '=>' "$g" || names="$names $n"		# a pass with a rewrite is not the identity
done

cc -std=gnu11 -w -D_GNU_SOURCE -Itests/bsdinc tests/layout/print.c cli/hbnf-layout.c cli/hbnf-layout-*.c cli/hbnf-lang-*.c -o "$W/print" 2> "$W/cc" || { echo "lang-ir: FAIL (cc)"; head -5 "$W/cc"; exit 1; }
total=0
for f in $(git ls-files '*.hbnf' | sort); do
	"$CLI" "$f" --backend=ir > "$W/in" 2> /dev/null || continue
	for n in $names; do
		total=$((total+1))
		"$W/print" "$n" < "$W/in" > "$W/out" 2> "$W/err" && [ "$(cat "$W/in")" = "$(cat "$W/out")" ] \
		    || { echo "lang-ir: FAIL ($n changes the IR of $f: $(head -1 "$W/err"))"; fail=1; }
	done
done
[ "$fail" = 0 ] && echo "lang-ir: OK (the passes in the tree are what the grammars make; $total IR texts come through the identity passes unchanged)"
exit $fail
