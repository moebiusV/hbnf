#!/bin/sh
# Do two hbnf binaries write the same parsers?  Every grammar of the repository, the four backends, with and without the common options: the
# output, the diagnostics and the status must be the same.  The gate for moving a code generator's decisions into the IR.
#   sh scripts/ident.sh OLD-HBNF NEW-HBNF      (IDENT_SETS="--backend=c --no-compact;--backend=rust --no-compact" for other option sets)
set -u
[ $# = 2 ] || { echo "usage: sh scripts/ident.sh OLD-HBNF NEW-HBNF" >&2; exit 2; }
old=$(realpath "$1"); new=$(realpath "$2")
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
# one grammar under one set of options: a line when the two differ
export OLD="$old" NEW="$new"
one='w=$(mktemp -d); "$OLD" "$0" $1 > "$w/a" 2> "$w/ae"; a=$?; "$NEW" "$0" $1 > "$w/b" 2> "$w/be"; b=$?
	[ $a = $b ] && cmp -s "$w/a" "$w/b" && cmp -s "$w/ae" "$w/be" || echo "ident: DIFFERS $0 $1"; rm -rf "$w"'
# the option sets, separated by `;`: IDENT_SETS, or by default the four backends and three of the common options
SETS=${IDENT_SETS:-"--backend=c;--backend=rust;--backend=zig;--backend=ada;--backend=c --ast;--backend=c --writer;--backend=rust --ast"}
# the largest grammars first, so that the slow ones do not run alone at the end
for g in $(ls -S tests/*/*.hbnf grammars/*.hbnf grammars/*/*.hbnf corpus/*/*.hbnf corpus/*/*/*.hbnf); do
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
