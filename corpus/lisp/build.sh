#!/bin/sh
# build.sh GRAMMAR OUT: generate the C parser of a Lisp grammar and build the formatter driver fmt.c after it
#   HBNF=/path/to/hbnf sh corpus/lisp/build.sh corpus/lisp/scheme-fmt.hbnf /tmp/fmt
set -eu
cd "$(dirname "$0")/../.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
G=$1; OUT=$2; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
"$CLI" "$G" --backend=c > "$T/p.c"
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$T/p.c")
cat "$T/p.c" corpus/lisp/fmt.c > "$T/all.c"
cc -std=gnu11 -D_GNU_SOURCE -O2 -w -I runtime -I corpus/lisp "-DOUT_T=$root" "$T/all.c" -o "$OUT"
