#!/bin/sh
# Writes the parsers of the layouts: layouts/NAME/ir.c, the C hbnf makes of layouts/NAME/ir.hbnf (a grammar over the text of the Parser IR,
# hbnf-ir(5), with the rewrites of the layout).  They are kept in the tree, so that a build needs no hbnf; run this again after a change to
# a layout or to grammars/irops.hbnf.  tests/layout-ir.sh checks that the files in the tree are what the grammars make.
#   HBNF=/path/to/hbnf sh scripts/gen-layouts.sh [DIR]      (default ./hbnf; DIR default layouts)
set -eu
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
OUT=${1:-layouts}
mkdir -p tmp
for g in layouts/*/ir.hbnf; do
	n=$(basename "$(dirname "$g")")
	W=$(mktemp -d "$(pwd)/tmp/gen.XXXXXX")
	"$CLI" "$g" --backend=c > "$W/ir.c"
	mkdir -p "$OUT/$n"
	cp "$W/ir.c" "$OUT/$n/ir.c"
	rm -rf "$W"
done
