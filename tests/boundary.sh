#!/bin/sh
# A letter-led literal of a phrase rule is a whole word (`§26/34 & 51`, the author's option c): it matches only where no letter, digit or
# `_` follows it.  tests/boundary/words.hbnf (an enum, a lookahead, the case ignored, a literal of one letter), tokens.hbnf (a rule of only
# text keeps its gluing), word.hbnf (a grammar with `word`: as it was) and none.hbnf (no white space skipped: as it was),
# glue.hbnf (a literal that ends in no letter, digit or `_` glues to what follows) and root.hbnf (the `root` directive), each with its
# cases (a verdict, ok or bad, a tab and an input), in every backend installed.
#   HBNF=/path/to/hbnf sh tests/boundary.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
n=0; fail=0
prepare() {   # CASES-FILE: one file per case, in $W/cases
	rm -rf "$W/cases"; mkdir -p "$W/cases"; i=0
	while IFS="$(printf '\t')" read -r want input; do
		i=$((i + 1)); printf '%b' "$input" > "$W/cases/c$i.txt"; echo "$want" > "$W/cases/c$i.want"
	done < "$1"
	nc=$i
}
verdicts() {   # BACKEND OUTPUT: every case has the verdict written for it
	k=1
	while [ $k -le $nc ]; do
		want=$(cat "$W/cases/c$k.want")
		got=$(grep -F "c$k.txt" "$2" | head -1 | cut -d' ' -f1)
		[ -n "$got" ] || got=none
		[ "$got" = "$want" ] || { echo "boundary: FAIL ($1: \`$(cat "$W/cases/c$k.txt")\` should be $want and is $got)"; fail=1; }
		k=$((k + 1))
	done
	n=$((n + 1))
}
run_backends() {   # GRAMMAR CASES-FILE
	H=$1; prepare "$2"
	"$CLI" $H --backend=c > "$W/p.c" 2> "$W/err" || { echo "boundary: FAIL ($H does not generate for C: $(head -c 300 "$W/err"))"; exit 1; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
	cat "$W/p.c" corpus/c/check.c > "$W/pm.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$root" "$W/pm.c" -o "$W/pcheck" 2> "$W/cc.err" || { echo "boundary: FAIL (C: $(head -c 300 "$W/cc.err"))"; exit 1; }
	"$W/pcheck" "$W"/cases/c*.txt > "$W/p.out" 2>&1; verdicts c "$W/p.out"
	if have rustc; then
		d=$W/rs; rm -rf "$d"; mkdir -p "$d"
		"$CLI" $H --backend=rust > "$d/l.rs" 2> "$d/err" || { echo "boundary: FAIL (does not generate for Rust: $(head -c 300 "$d/err"))"; fail=1; }
		sed "s/MODULE/l/g" corpus/c/check.rs > "$d/m.rs"
		if (cd "$d" && rustc --edition 2021 -D warnings -O -o m m.rs > cc.txt 2>&1); then
			"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1; verdicts rust "$d/out"
		else echo "boundary: FAIL (Rust does not compile: $(head -c 300 "$d/cc.txt"))"; fail=1; fi
	fi
	if have zig; then
		d=$W/zg; rm -rf "$d"; mkdir -p "$d"
		"$CLI" $H --backend=zig > "$d/l.zig" 2> "$d/err" || { echo "boundary: FAIL (does not generate for Zig: $(head -c 300 "$d/err"))"; fail=1; }
		: > "$d/files.txt"; k=1
		while [ $k -le $nc ]; do
			cp "$W/cases/c$k.txt" "$d/f$k.dat"
			printf '    .{ .name = "c%d.txt", .data = @embedFile("f%d.dat") },\n' $k $k >> "$d/files.txt"
			k=$((k + 1))
		done
		sed "s/MODULE/l.zig/g" corpus/c/check.zig | awk -v f="$d/files.txt" '$0 == "FILES" { while ((getline l < f) > 0) print l; next } { print }' > "$d/m.zig"
		if (cd "$d" && zig build-exe m.zig -O ReleaseFast -femit-bin=m > cc.txt 2>&1); then
			"$d/m" > "$d/out" 2>&1; verdicts zig "$d/out"
		else echo "boundary: FAIL (Zig does not compile: $(head -c 300 "$d/cc.txt"))"; fail=1; fi
	fi
	if have gnatmake; then
		d=$W/ad; rm -rf "$d"; mkdir -p "$d"
		"$CLI" $H --backend=ada --package=Bd > "$d/all.ada" 2> "$d/err" || { echo "boundary: FAIL (does not generate for Ada: $(head -c 300 "$d/err"))"; fail=1; }
		root=$(grep -o "return [A-Za-z0-9_]*_Type" "$d/all.ada" | head -1 | sed 's/return \(.*\)_Type/\1/')
		sed "s/MODULE/Bd/g; s/ROOT/$root/g" corpus/posix/check.adb > "$d/check.adb"
		if (cd "$d" && gnatchop -w all.ada > /dev/null 2>&1 && gnatmake -q -O2 -gnat2022 -gnatws check.adb -o m > cc.txt 2>&1); then
			"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1; verdicts ada "$d/out"
		else echo "boundary: FAIL (Ada does not compile: $(grep -m2 error "$d/cc.txt" | head -c 300))"; fail=1; fi
	fi
}
for g in words tokens word none glue root; do
	run_backends tests/boundary/$g.hbnf tests/boundary/$g-cases.txt
done
[ $fail = 0 ] || exit 1
echo "boundary: OK (a letter-led literal of a phrase rule is a whole word; $n runs: six grammars in each backend installed)"
