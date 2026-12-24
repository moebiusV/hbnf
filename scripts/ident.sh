#!/bin/sh
# Do two hbnf binaries write the same parsers?  Every grammar of the repository, the four backends, with and without the common options: the
# output, the diagnostics and the status must be the same.  The gate for moving a code generator's decisions into the IR.
#   sh scripts/ident.sh OLD-HBNF NEW-HBNF
#   IDENT_SETS="--backend=c --no-compact;--backend=rust --no-compact"  (other option sets)
#   IDENT_GLOB="tests/*/*.hbnf"                                        (subset of grammars)
#   IDENT_TIMEOUT=60                                                   (per-run timeout in seconds)
set -u
[ $# = 2 ] || { echo "usage: sh scripts/ident.sh OLD-HBNF NEW-HBNF" >&2; exit 2; }
old=$(realpath "$1"); new=$(realpath "$2")
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
mkdir -p "$PWD/tmp"
export TMPDIR="$PWD/tmp"
W=$(mktemp -d "$TMPDIR/ident.XXXXXX")
trap 'rm -rf "$W"' EXIT
# one grammar under one set of options: a line when the two differ or time out
export OLD="$old" NEW="$new" IDENT_TIMEOUT="${IDENT_TIMEOUT:-60}"
one='w=$(mktemp -d "$TMPDIR/one.XXXXXX")
	timeout "$IDENT_TIMEOUT" "$OLD" "$0" $1 > "$w/a" 2> "$w/ae"; a=$?
	timeout "$IDENT_TIMEOUT" "$NEW" "$0" $1 > "$w/b" 2> "$w/be"; b=$?
	if [ "$a" = 124 ] || [ "$b" = 124 ]; then
		echo "ident: TIMEOUT $0 $1 (old=$a new=$b)"
	elif ! { [ "$a" = "$b" ] && cmp -s "$w/a" "$w/b" && cmp -s "$w/ae" "$w/be"; }; then
		echo "ident: DIFFERS $0 $1"
	fi
	rm -rf "$w"'
# the option sets, separated by `;`: IDENT_SETS, or by default the four backends and three of the common options
SETS=${IDENT_SETS:-"--backend=c;--backend=rust;--backend=zig;--backend=ada;--backend=c --ast;--backend=c --writer;--backend=rust --ast"}
if [ -n "${IDENT_GLOB:-}" ]; then
	GRAMMARS=$(ls -S $IDENT_GLOB)
else
	GRAMMARS=$(ls -S tests/*/*.hbnf grammars/*.hbnf grammars/*/*.hbnf corpus/*/*.hbnf corpus/*/*/*.hbnf)
fi
# the largest grammars first, so that the slow ones do not run alone at the end
for g in $GRAMMARS; do
	IFS=';'
	for o in $SETS; do
		printf '%s\0%s\0' "$g" "$o"
	done
	unset IFS
done > "$W/runs"
n=$(($(tr -cd '\0' < "$W/runs" | wc -c) / 2))
xargs -0 -n 2 -P "${JOBS:-$(nproc)}" sh -c "$one" < "$W/runs" 2>/dev/null > "$W/diffs" || true
sort "$W/diffs"
bad=$(grep -c . "$W/diffs")
echo "ident: $n runs, $bad different"
[ "$bad" = 0 ]
