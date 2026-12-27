#!/bin/sh
# Writes cli/hbnf-cli.c, the reader of hbnf's own command line: the C parser hbnf makes of grammars/hbnf-cli.hbnf, kept in the source tree because
# hbnf is built with it (hbnf cannot be built before it has been built); hbnf.adb links it.  Run it again after a change to the grammar or to
# grammars/optarg.hbnf; tests/cli.sh checks that the file in the tree is what the grammar makes.
#   HBNF=/path/to/hbnf sh scripts/gen-cli.sh [DIR]      (default ./hbnf; DIR default cli)
set -eu
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
OUT=${1:-cli}
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/gen.XXXXXX")
trap 'rm -rf "$W"' EXIT
"$CLI" grammars/hbnf-cli.hbnf --backend=c > "$W/hbnf-cli.c"
mkdir -p "$OUT"
cp "$W/hbnf-cli.c" "$OUT/hbnf-cli.c"
