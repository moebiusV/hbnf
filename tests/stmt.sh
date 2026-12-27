#!/bin/sh
# parse_config one statement at a time, through a toy binding
# (tests/stmt/count.hbnf): macros, include, -D, every error reported with
# its file and line, and actions only on the statements they belong to.
# The generated parser and runtime/hbnf_conf.c must build warning-free with the daemons' flags.
#   HBNF=/path/to/hbnf sh tests/stmt.sh     (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
"$CLI" tests/stmt/count.hbnf --backend=c > "$W/parse.c" || { echo "stmt: FAIL (generate)"; exit 1; }
flags="-Wall -Wstrict-prototypes -Wmissing-prototypes -Wmissing-declarations
       -Wshadow -Wpointer-arith -Wcast-qual -Wsign-compare -Werror"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Itests/bsdinc -I"$W" -Iruntime $flags "$W/parse.c" runtime/hbnf_conf.c tests/stmt/main.c \
    -o "$W/count" 2> "$W/cc.txt" || { echo "stmt: FAIL (compile)"; head -5 "$W/cc.txt"; exit 1; }
(cd tests/stmt && "$W/count" top.conf ok.conf -Dpref=DoT -Dfw=198.51.100.1 top.conf ok.conf) \
    > "$W/got.txt" 2>&1
if cmp -s "$W/got.txt" tests/stmt/expected.txt; then
    echo "stmt: OK"
else
    echo "stmt: FAIL"; diff -u tests/stmt/expected.txt "$W/got.txt" | head -30; exit 1
fi
