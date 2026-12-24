#!/bin/sh
# The passes of the languages (ROADMAP 3.3, languages/NAME/PASS.hbnf): languages/NAME/PASS.c in the tree is what
# scripts/gen-languages.sh makes from the grammar.  What the passes write is tested with the backend (tests/enumval.sh).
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
for g in languages/*/*.hbnf; do
	n=$(basename "$(dirname "$g")")/$(basename "$g" .hbnf)
	cmp -s "$W/gen/$n.c" "languages/$n.c" || { echo "lang-ir: FAIL (languages/$n.c is not what $g makes: sh scripts/gen-languages.sh)"; fail=1; }
done
[ "$fail" = 0 ] && echo "lang-ir: OK (the passes in the tree are what the grammars make)"
exit $fail
