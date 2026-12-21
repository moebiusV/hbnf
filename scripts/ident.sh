#!/bin/sh
# Do two hbnf binaries write the same parsers?  Every grammar of the repository, the four backends, with and without the common options: the
# output, the diagnostics and the status must be the same.  The gate for moving a code generator's decisions into the IR.
#   sh scripts/ident.sh OLD-HBNF NEW-HBNF
set -u
[ $# = 2 ] || { echo "usage: sh scripts/ident.sh OLD-HBNF NEW-HBNF" >&2; exit 2; }
old=$(realpath "$1"); new=$(realpath "$2")
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
n=0; bad=0
for g in tests/*/*.hbnf grammars/*.hbnf grammars/*/*.hbnf corpus/*/*.hbnf corpus/*/*/*.hbnf; do
	for o in "--backend=c" "--backend=rust" "--backend=zig" "--backend=ada" "--backend=c --ast" "--backend=c --writer" "--backend=rust --ast"; do
		"$old" "$g" $o > "$W/a" 2> "$W/ae"; a=$?
		"$new" "$g" $o > "$W/b" 2> "$W/be"; b=$?
		n=$((n + 1))
		[ $a = $b ] && cmp -s "$W/a" "$W/b" && cmp -s "$W/ae" "$W/be" || { echo "ident: DIFFERS $g $o"; bad=$((bad + 1)); }
	done
done
echo "ident: $n runs, $bad different"
[ $bad = 0 ]
