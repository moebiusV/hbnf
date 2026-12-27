#!/bin/sh
# Local forks (RFCPLAN.md decision 14): with --forks a later failure in a sequence
# retries the next alternative of the rule before it.  Without --forks the grammar is
# refused (its  "x" "y"  can never match after  "x" ); the output is tests/forks/expected.txt.
#   HBNF=/path/to/hbnf sh tests/forks.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
# without --forks the shadowed alternative is an error
if "$CLI" tests/forks/forks.hbnf --backend=c > /dev/null 2> "$W/err"; then
	echo "forks: FAIL (accepted without --forks)"; exit 1
fi
grep -q "can never match" "$W/err" || { echo "forks: FAIL (no shadowing message)"; exit 1; }
"$CLI" tests/forks/forks.hbnf --backend=c --forks --quiet-forks > "$W/f.c" 2> "$W/err" \
    || { echo "forks: FAIL (generate: $(head -c 300 "$W/err"))"; exit 1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/f.c")
cat "$W/f.c" tests/forks/main.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE "-DROOT=$root" -Wall -Wno-unused-function -Werror -o "$W/f" "$W/m.c" 2> "$W/cc" \
    || { echo "forks: FAIL (compile)"; head -8 "$W/cc"; exit 1; }
"$W/f" > "$W/got.txt"
[ -z "${FORKS_UPDATE:-}" ] || cp "$W/got.txt" tests/forks/expected.txt
if ! cmp -s "$W/got.txt" tests/forks/expected.txt; then
	echo "forks: FAIL"; diff -u tests/forks/expected.txt "$W/got.txt" | head -30; exit 1
fi
# the forks are listed on stderr unless --quiet-forks
"$CLI" tests/forks/forks.hbnf --backend=c --forks 2>&1 >/dev/null | grep -q "fork: rule" \
    || { echo "forks: FAIL (no list of forks)"; exit 1; }
# a fork resumes through the blocks that follow the rule it retries (%bind, as, in, %scope): what the abandoned reading bound is gone
# (tests/forks/blocks.hbnf: each line of blocks-cases.txt is a verdict, ok or bad, a tab and an input)
if "$CLI" tests/forks/blocks.hbnf --backend=c > /dev/null 2> "$W/err"; then
	echo "forks: FAIL (blocks.hbnf accepted without --forks)"; exit 1
fi
grep -q "can never match" "$W/err" || { echo "forks: FAIL (blocks.hbnf: no shadowing message without --forks)"; exit 1; }
"$CLI" tests/forks/blocks.hbnf --backend=c --forks --quiet-forks > "$W/b.c" 2> "$W/err" \
    || { echo "forks: FAIL (blocks.hbnf: generate: $(head -c 300 "$W/err"))"; exit 1; }
cat "$W/b.c" corpus/c/check.c > "$W/bm.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Wno-unused-function -Wno-unused-but-set-variable -Werror \
    "-DOUT_T=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/b.c")" "$W/bm.c" -o "$W/blocks" 2> "$W/cc" \
    || { echo "forks: FAIL (blocks.hbnf: compile)"; head -8 "$W/cc"; exit 1; }
nb=0
while IFS="$(printf '\t')" read -r want input; do
	printf '%s' "$input" > "$W/bc.txt"
	got=$("$W/blocks" "$W/bc.txt" 2>&1 | cut -d' ' -f1)
	[ "$got" = "$want" ] || { echo "forks: FAIL (blocks: \`$input\` should be $want and is $got)"; exit 1; }
	nb=$((nb + 1))
done < tests/forks/blocks-cases.txt
echo "forks: OK (a later failure retries the next alternative, through the blocks that follow it: $nb cases)"
