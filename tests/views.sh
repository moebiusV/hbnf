#!/bin/sh
# --views: a string in the tree is a slice of the input (hbnf_sp, hbnf_sn), copied only when an
# escape has to be undone (with -DHBNF_PACKED_STR also when it is 65535 bytes or more).
#   HBNF=/path/to/hbnf sh tests/views.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
"$CLI" tests/views/pair.hbnf --backend=c --views > "$W/parser.c" 2> "$W/err" \
    || { echo "views: FAIL (generate: $(head -c 200 "$W/err"))"; exit 1; }
for def in "" -DHBNF_PACKED_STR; do
    cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function $def -I"$W" tests/views/main.c -o "$W/t" 2> "$W/cc" \
        || { echo "views: FAIL (compile $def)"; head -5 "$W/cc"; exit 1; }
    "$W/t" > "$W/out" || { echo "views: FAIL ($def)"; cat "$W/out"; exit 1; }
done
echo "views: OK"
