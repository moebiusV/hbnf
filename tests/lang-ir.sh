#!/bin/sh
# The passes of the languages (ROADMAP 3.3, languages/NAME/PASS.hbnf): languages/NAME/PASS.c in the tree is what
# scripts/gen-languages.sh makes from the grammar.  What the passes write is tested with the backend (tests/enumval.sh).
#   HBNF=/path/to/hbnf sh tests/lang-ir.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
mkdir -p "$PWD/tmp"; W=$(mktemp -d "$PWD/tmp/lang-ir.XXXXXX")
trap 'rm -rf "$W"' EXIT
fail=0

HBNF=$CLI sh scripts/gen-languages.sh "$W/gen" > /dev/null 2>&1 || { echo "lang-ir: FAIL (scripts/gen-languages.sh)"; exit 1; }
for g in languages/*/*.hbnf; do
	n=$(basename "$(dirname "$g")")/$(basename "$g" .hbnf)
	cmp -s "$W/gen/$n.c" "languages/$n.c" || { echo "lang-ir: FAIL (languages/$n.c is not what $g makes: sh scripts/gen-languages.sh)"; fail=1; }
done
#  A rule's name must not be read as part of a node's own word.
if $CLI tests/lang/node-names.hbnf --backend=rust > "$W/names.rs" 2> "$W/names.err"; then
	if command -v rustc > /dev/null 2>&1; then
		rustc --edition 2021 --crate-type lib -A warnings -o "$W/names.rlib" "$W/names.rs" 2> "$W/names.err" ||
			{ echo "lang-ir: FAIL (the Rust of tests/lang/node-names.hbnf does not compile)"; head "$W/names.err"; fail=1; }
	fi
else
	echo "lang-ir: FAIL (hbnf --backend=rust on tests/lang/node-names.hbnf)"; tail -3 "$W/names.err"; fail=1
fi
#  The constructs of a sequence that few other grammars reach: their Rust must compile.
for g in tests/lang/elements-*.hbnf; do
	if ! $CLI "$g" --backend=rust > "$W/el.rs" 2> "$W/el.err"; then
		echo "lang-ir: FAIL (hbnf --backend=rust on $g)"; tail -3 "$W/el.err"; fail=1
	elif command -v rustc > /dev/null 2>&1 &&
	     ! rustc --edition 2021 --crate-type lib -A warnings -o "$W/el.rlib" "$W/el.rs" 2> "$W/el.err"; then
		echo "lang-ir: FAIL (the Rust of $g does not compile)"; head "$W/el.err"; fail=1
	fi
done
#  An exclusion rule names both rules in quotes.
if ! $CLI corpus/posix/shell-native.hbnf --backend=rust > "$W/excl.rs" 2> "$W/excl.err" ||
   ! grep -q '` that is not `reserved`"' "$W/excl.rs"; then
	echo "lang-ir: FAIL (the message of the exclusion rule in corpus/posix/shell-native.hbnf)"; fail=1
fi
[ "$fail" = 0 ] && echo "lang-ir: OK (the passes in the tree are what the grammars make)"
exit $fail
