#!/bin/sh
# Writes ir/hbnf-ir.c, the reader of the Parser IR's text form: the C parser hbnf makes of grammars/irops.hbnf, kept in the source tree
# (a generated parser is committed, so that a build needs no hbnf).  Run it again after a change to the grammar; tests/ir.sh checks that the
# file in the tree is what the grammar makes.
#   HBNF=/path/to/hbnf sh scripts/gen-ir.sh [DIR]      (default ./hbnf; DIR default ir)
set -eu
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
OUT=${1:-ir}
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/gen.XXXXXX")
trap 'rm -rf "$W"' EXIT
"$CLI" grammars/irops.hbnf --backend=c > "$W/hbnf-ir.c"
mkdir -p "$OUT"
cp "$W/hbnf-ir.c" "$OUT/hbnf-ir.c"
