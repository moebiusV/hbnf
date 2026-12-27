#!/bin/sh
# The tree-sitter backend (--backend=tree-sitter): the grammar.js it writes for a
# grammar is run through the real tree-sitter generator, which names the choices it
# cannot decide one at a time ("Add a conflict for these rules: `a`, `b`"); this loop
# adds each to --ts-conflicts and tries again.  Then the programs the hbnf parser
# accepts must parse with no ERROR in tree-sitter, and the ones it refuses must
# show one (or be listed, with the reason, in treesitter-allow.txt beside BAD_DIR).  Needs `node` and `tree-sitter` (the CLI): set TS_NODE_DIR (a node's bin
# directory) and TS_CLI (the tree-sitter binary), else the test is skipped.
#   HBNF=/path/to/hbnf TS_NODE_DIR=... TS_CLI=... sh tests/treesitter.sh GRAMMAR.hbnf GOOD_DIR BAD_DIR
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
GRAMMAR=${1:-corpus/algol60/algol60.hbnf}
GOOD=${2:-corpus/algol60/tests/good}
BAD=${3:-corpus/algol60/tests/bad}
# absolute, since tree-sitter runs in the parser's directory
GOOD=$(cd "$GOOD" && pwd) || { echo "treesitter: FAIL (no GOOD directory)"; exit 1; }
BAD=$(cd "$BAD" && pwd) || { echo "treesitter: FAIL (no BAD directory)"; exit 1; }
if [ -z "${TS_CLI:-}" ] || [ -z "${TS_NODE_DIR:-}" ]; then
	echo "treesitter: SKIP (no TS_CLI / TS_NODE_DIR: a tree-sitter binary and a node)"; exit 0
fi
export PATH="$TS_NODE_DIR:$PATH"
W=$(mktemp -d)
[ -n "${TS_KEEP:-}" ] || trap 'rm -rf "$W"' EXIT
TSDIR=${TS_DIR:-$W/ts}
conf=$(sh tests/ts-build.sh "$GRAMMAR" "$TSDIR") || { echo "treesitter: FAIL"; exit 1; }
n=$(echo "${conf#conflicts: }" | tr ';' '\n' | grep -c .)
bad=0; ok=0; no=0
# parse FILE: its tree in $W/out; a parser that failed without showing an error in the tree did not read the file
parse() {
	[ -f "$1" ] || { echo "treesitter: FAIL (no file: $1)"; exit 1; }
	( cd "$TSDIR" && "$TS_CLI" parse "$1" ) > "$W/out" 2>&1 || grep -q "ERROR\|MISSING" "$W/out" \
		|| { echo "treesitter: FAIL (tree-sitter did not parse $1: $(head -c 200 "$W/out"))"; exit 1; }
}
for f in "$GOOD"/*; do
	parse "$f"
	if grep -q "ERROR\|MISSING" "$W/out"; then echo "FAIL good (tree-sitter errors): $f"; bad=1; else ok=$((ok+1)); fi
done
# a refused program that tree-sitter takes is a failure, unless BAD/../treesitter-allow.txt names it, one a line as `FILE  why`
ALLOW=$(dirname "$BAD")/treesitter-allow.txt
al=0
for f in "$BAD"/*; do
	parse "$f"
	why=""
	[ -f "$ALLOW" ] && why=$(awk -v n="${f##*/}" '$1 == n { $1 = ""; print; exit }' "$ALLOW")
	if grep -q "ERROR\|MISSING" "$W/out"; then
		no=$((no+1))
		[ -z "$why" ] || { echo "FAIL allowed but refused (take it out of $ALLOW): $f"; bad=1; }
	elif [ -n "$why" ]; then al=$((al+1))
	else echo "FAIL bad parses in tree-sitter: $f"; bad=1; fi
done
[ $bad = 0 ] || exit 1
echo "treesitter: OK ($n conflicts declared: ${conf#conflicts: }; $ok programs parse, $no of the refused ones show errors, $al allowed)"
