#!/bin/sh
# Context (RFCPLAN.md decision 13): `? types` asks a set of names, `%bind` adds
# to it, `%scope` ends what is added with a region, and a branch that gives up
# puts the set back.  tests/context/ctx.hbnf is C's `(A) * 0`: a cast when A is
# a typedef name, a product when it is not.  The output must be
# tests/context/expected.txt.
#   HBNF=/path/to/hbnf sh tests/context.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
"$CLI" tests/context/ctx.hbnf --backend=c --ast > "$W/c.c" 2> "$W/err" \
    || { echo "context: FAIL (generate: $(head -c 300 "$W/err"))"; exit 1; }
cat "$W/c.c" tests/context/main.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Wno-unused-function -Werror -Itests/bsdinc "$W/m.c" -o "$W/ctx" \
    2> "$W/cc.txt" || { echo "context: FAIL (compile)"; head -8 "$W/cc.txt"; exit 1; }
"$W/ctx" > "$W/got.txt"
if ! cmp -s "$W/got.txt" tests/context/expected.txt; then
	echo "context: FAIL"; diff -u tests/context/expected.txt "$W/got.txt" | head -30; exit 1
fi
# the set does not trust the bytes of the name last asked about: a block that overwrites its buffer and adds
# (tests/context/ctxhash.hbnf) must find what it added
"$CLI" tests/context/ctxhash.hbnf --backend=c > "$W/h.c" 2> "$W/err" \
    || { echo "context: FAIL (ctxhash generate: $(head -c 300 "$W/err"))"; exit 1; }
cat "$W/h.c" corpus/c/check.c > "$W/hm.c"
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/h.c")
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/hm.c" -o "$W/hash" 2> "$W/cc.txt" \
    || { echo "context: FAIL (ctxhash compile)"; head -8 "$W/cc.txt"; exit 1; }
printf 'xyz' > "$W/in.txt"
"$W/hash" "$W/in.txt" > "$W/hash.out" 2>&1 \
    || { echo "context: FAIL (a name added from a buffer that was overwritten is not found: $(head -c 200 "$W/hash.out"))"; exit 1; }

# a `%where { }` with no context declared (tests/context/wherenoctx.hbnf): it compiles, and the test decides
"$CLI" tests/context/wherenoctx.hbnf --backend=c > "$W/n.c" 2> "$W/err" \
    || { echo "context: FAIL (wherenoctx generate: $(head -c 300 "$W/err"))"; exit 1; }
cat > "$W/n_main.c" <<'END'
#include <string.h>
#include "n.c"
int main(void) {
    doc_t t;
    char err[256];
    size_t l, c;
    if (!parse_text("aaab", &t, err, sizeof err, &l, &c)) return 1;
    if (parse_text("aab", &t, err, sizeof err, &l, &c)) return 2;
    return parse_text("aaabbb", &t, err, sizeof err, &l, &c) ? 3 : 0;
}
END
cc $HBNF_RT -Wall -Werror=implicit-function-declaration -o "$W/n" "$W/n_main.c" 2> "$W/cc.txt" \
    || { echo "context: FAIL (wherenoctx compile)"; head -8 "$W/cc.txt"; exit 1; }
"$W/n" || { echo "context: FAIL (wherenoctx: the %where did not decide, status $?)"; exit 1; }
"$CLI" tests/context/wherealt.hbnf --backend=c > "$W/a.c" 2> "$W/err" \
    || { echo "context: FAIL (wherealt generate: $(head -c 300 "$W/err"))"; exit 1; }
cat > "$W/a_main.c" <<'END'
#include <string.h>
#include "a.c"
int main(void) {
    static struct doc_list t;
    char err[256];
    size_t l, c;
    if (!parse_text("(ax)(by)", &t, err, sizeof err, &l, &c)) return 1;
    return parse_text("(ay)", &t, err, sizeof err, &l, &c) ? 2 : 0;
}
END
cc $HBNF_RT -std=gnu11 -Wall -Werror=implicit-function-declaration -D_GNU_SOURCE -I runtime -o "$W/a" "$W/a_main.c" 2> "$W/cc.txt" \
    || { echo "context: FAIL (wherealt compile)"; head -8 "$W/cc.txt"; exit 1; }
"$W/a" || { echo "context: FAIL (wherealt: a %where of alternatives that begin alike was not given the whole alternative, status $?)"; exit 1; }
echo "context: OK (cast or product by what A is)"
