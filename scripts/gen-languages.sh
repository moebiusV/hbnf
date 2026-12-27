#!/bin/sh
# Writes the parsers of the languages: languages/NAME/PASS.c, the C hbnf makes of languages/NAME/PASS.hbnf (a grammar over the text of the
# Parser IR, hbnf-ir(5), with the rewrites of the pass).  They are kept in the tree, so that a build needs no hbnf; run this again after a
# change to a pass or to grammars/irops.hbnf.  tests/lang-ir.sh checks that the files in the tree are what the grammars make.
#   HBNF=/path/to/hbnf sh scripts/gen-languages.sh [DIR]      (default ./hbnf; DIR default languages)
set -eu
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
OUT=${1:-languages}
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/gen.XXXXXX")
trap 'rm -rf "$W"' EXIT
for g in languages/*/*.hbnf; do
	n=$(basename "$(dirname "$g")")
	p=$(basename "$g" .hbnf)
	w=
	[ "$p" != items ] || w=--writer		# its trees are written back
	"$CLI" "$g" --backend=c --no-views $w > "$W/$p.c"
	mkdir -p "$OUT/$n"
	cp "$W/$p.c" "$OUT/$n/$p.c"
done
