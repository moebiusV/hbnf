#!/bin/sh
# `§26/52`: the Zig parser read a nested construct twice at each level of a rule that owns boxes, 2^depth.  tests/zignest/cond.hbnf
# nested 26 deep, valid and with a `)` missing, must be read in a few seconds (the unfactored parser needs about ten times that), give
# the verdict C gives, and tests/zignest/inputs.txt, under the leak-checking allocator, must leave nothing behind and free nothing twice
# (what a failed alternative boxed is freed one field at a time).  Skipped without zig.
#   HBNF=/path/to/hbnf sh tests/zignest.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
command -v zig > /dev/null 2>&1 || { echo "zignest: SKIP (no zig)"; exit 0; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0; n=0
"$CLI" tests/zignest/cond.hbnf --backend=zig > "$W/g.zig" 2> "$W/err" || { echo "zignest: FAIL (does not generate: $(head -c 300 "$W/err"))"; exit 1; }
"$CLI" tests/zignest/cond.hbnf --backend=c > "$W/c.c" 2> "$W/err" || { echo "zignest: FAIL (C does not generate)"; exit 1; }
cat "$W/c.c" corpus/c/check.c > "$W/cm.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/c.c")" "$W/cm.c" -o "$W/cchk" || { echo "zignest: FAIL (C does not compile)"; exit 1; }

# the memory: every input of inputs.txt, the verdicts as C gives them, and no LEAK
mkdir -p "$W/leak"; cp "$W/g.zig" tests/zignest/leak_main.zig tests/zignest/inputs.txt "$W/leak/"
(cd "$W/leak" && zig build-exe leak_main.zig -femit-bin=leak > zig.out 2>&1) || { echo "zignest: FAIL (the leak driver does not build: $(head -c 400 "$W/leak/zig.out"))"; exit 1; }
"$W/leak/leak" > "$W/leak.out" 2>&1
: > "$W/want"
while IFS= read -r line; do
	printf '%s' "$line" > "$W/l.txt"
	if "$W/cchk" "$W/l.txt" | grep -q '^ok'; then echo OK >> "$W/want"; else echo REJECT >> "$W/want"; fi
done < tests/zignest/inputs.txt
cmp -s "$W/leak.out" "$W/want" || { echo "zignest: FAIL (the leak driver: expected what C says, got:"; cat "$W/leak.out" | head -12; echo "  wanted:"; head -12 "$W/want"; echo ")"; fail=1; }
n=$((n + 1))

# the time: depth 26, valid and one `)` short; the verdict as C gives it
one() {   # TITLE INPUT WANT
	printf '%s' "$2" > "$W/in.dat"
	mkdir -p "$W/t"; cp "$W/g.zig" tests/zignest/time_main.zig "$W/in.dat" "$W/t/"
	(cd "$W/t" && zig build-exe time_main.zig -O ReleaseFast -femit-bin=tm > zig.out 2>&1) || { echo "zignest: FAIL ($1 does not build: $(head -c 300 "$W/t/zig.out"))"; fail=1; return; }
	t0=$(date +%s%N)
	got=$(timeout 6 "$W/t/tm" 2>&1 | head -1)
	rc=$?
	t1=$(date +%s%N)
	ms=$(( (t1 - t0) / 1000000 ))
	[ "$got" = "$3" ] || { echo "zignest: FAIL ($1: \`$got\` after $ms ms, expected \`$3\`: the parser is exponential again)"; fail=1; }
	last=$ms
	n=$((n + 1))
}
d=26
open=$(printf '(%.0s' $(seq 1 $d)); close=$(printf ')%.0s' $(seq 1 $d)); close1=$(printf ')%.0s' $(seq 1 $((d - 1))))
one "depth $d" "${open}1${close};" OK; ok_ms=$last
one "depth $d, one ) short" "${open}1${close1};" REJECT; bad_ms=$last
[ $fail = 0 ] || exit 1
echo "zignest: OK ($n results: depth $d read in $ok_ms ms and refused in $bad_ms ms, nothing leaked by $(wc -l < tests/zignest/inputs.txt | tr -d ' ') inputs)"
