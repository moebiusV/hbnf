#!/bin/sh
# Left recursion (tests/leftrec/leftrec.hbnf), which hbnf reads as a loop:
# a list with an empty base, parse.y's host_list, an operator rule folded to
# the left, and `string : string STRING | STRING`.  good.conf must parse as
# tests/leftrec/expected.txt says, each *.bad must fail, and a 100,000-term
# sum must parse with a 256 KB stack.  Then the left recursion hbnf refuses.
#   HBNF=/path/to/hbnf sh tests/leftrec.sh     (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
"$CLI" tests/leftrec/leftrec.hbnf --backend=c > "$W/l.c" || { echo "leftrec: FAIL (generate)"; exit 1; }
cat "$W/l.c" tests/leftrec/main.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Wno-unused-function -Werror -Itests/bsdinc "$W/m.c" -o "$W/leftrec" \
    2> "$W/cc.txt" || { echo "leftrec: FAIL (compile)"; head -5 "$W/cc.txt"; exit 1; }
(cd tests/leftrec && "$W/leftrec" good.conf *.bad) > "$W/got.txt"
if ! cmp -s "$W/got.txt" tests/leftrec/expected.txt; then
	echo "leftrec: FAIL"; diff -u tests/leftrec/expected.txt "$W/got.txt" | head -20; exit 1
fi
echo "leftrec: OK (good.conf and the .bad configs)"

awk 'BEGIN { printf "calc 1"; for (i = 1; i < 100000; i++) printf " + 1"; printf ";\n" }' > "$W/big.conf"
got=$(ulimit -s 256; "$W/leftrec" "$W/big.conf" | tail -1)
if [ "$got" != "  calc (100000 terms) = 100000" ]; then
	echo "leftrec: FAIL (100,000 terms with a 256 KB stack: $got)"; exit 1
fi
echo "leftrec: OK (100,000 terms with a 256 KB stack)"

# Schemas hbnf must refuse, with the reason it gives.  (Left recursion through another rule is no longer one of them: see below.)
refuse() {
	printf '%s\n' "$2" > "$W/bad.hbnf"
	if "$CLI" "$W/bad.hbnf" --backend=c > /dev/null 2> "$W/err.txt"; then
		echo "leftrec: FAIL (accepted: $2)"; exit 1
	fi
	grep -q "$1" "$W/err.txt" || { echo "leftrec: FAIL ($2: $(tail -1 "$W/err.txt"))"; exit 1; }
}
refuse "after something that can match nothing (a -> a)" 'a = opt a "x" | "y"
opt = *( "p" )'
refuse "every alternative begins with .a., so it can never start" 'a = a "x" | a "y"'
refuse "the alternative .a. is the rule itself" 'a = a | "x"'
refuse "an empty alternative beside the other bases" 'a = a "x" | "y" |'
echo "leftrec: OK (refusals)"

# Left recursion through another rule is written into the rule where it begins and read as a loop, in every backend installed.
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
		[ "$got" = "$want" ] || { echo "leftrec: FAIL ($1: \`$(cat "$W/cases/c$k.txt")\` should be $want and is $got)"; fail=1; }
		k=$((k + 1))
	done
	n=$((n + 1))
}
run_backends() {   # GRAMMAR CASES-FILE
	H=$1; prepare "$2"
	"$CLI" $H --backend=c > "$W/p.c" 2> "$W/err" || { echo "leftrec: FAIL ($H does not generate for C: $(head -c 300 "$W/err"))"; exit 1; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
	cat "$W/p.c" corpus/c/check.c > "$W/pm.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$root" "$W/pm.c" -o "$W/pcheck" 2> "$W/cc.err" || { echo "leftrec: FAIL (C: $(head -c 300 "$W/cc.err"))"; exit 1; }
	"$W/pcheck" "$W"/cases/c*.txt > "$W/p.out" 2>&1; verdicts c "$W/p.out"
	if have rustc; then
		d=$W/rs; rm -rf "$d"; mkdir -p "$d"
		"$CLI" $H --backend=rust > "$d/l.rs" 2> "$d/err" || { echo "leftrec: FAIL (does not generate for Rust: $(head -c 300 "$d/err"))"; fail=1; }
		sed "s/MODULE/l/g" corpus/c/check.rs > "$d/m.rs"
		if (cd "$d" && rustc --edition 2021 -A warnings -O -o m m.rs > cc.txt 2>&1); then
			"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1; verdicts rust "$d/out"
		else echo "leftrec: FAIL (Rust does not compile: $(head -c 300 "$d/cc.txt"))"; fail=1; fi
	fi
	if have zig; then
		d=$W/zg; rm -rf "$d"; mkdir -p "$d"
		"$CLI" $H --backend=zig > "$d/l.zig" 2> "$d/err" || { echo "leftrec: FAIL (does not generate for Zig: $(head -c 300 "$d/err"))"; fail=1; }
		: > "$d/files.txt"; k=1
		while [ $k -le $nc ]; do
			cp "$W/cases/c$k.txt" "$d/f$k.dat"
			printf '    .{ .name = "c%d.txt", .data = @embedFile("f%d.dat") },\n' $k $k >> "$d/files.txt"
			k=$((k + 1))
		done
		sed "s/MODULE/l.zig/g" corpus/c/check.zig | awk -v f="$d/files.txt" '$0 == "FILES" { while ((getline l < f) > 0) print l; next } { print }' > "$d/m.zig"
		if (cd "$d" && zig build-exe m.zig -O ReleaseFast -femit-bin=m > cc.txt 2>&1); then
			"$d/m" > "$d/out" 2>&1; verdicts zig "$d/out"
		else echo "leftrec: FAIL (Zig does not compile: $(head -c 300 "$d/cc.txt"))"; fail=1; fi
	fi
	if have gnatmake; then
		d=$W/ad; rm -rf "$d"; mkdir -p "$d"
		"$CLI" $H --backend=ada --package=Lr > "$d/all.ada" 2> "$d/err" || { echo "leftrec: FAIL (does not generate for Ada: $(head -c 300 "$d/err"))"; fail=1; }
		root=$(grep -o "return [A-Za-z0-9_]*_Type" "$d/all.ada" | head -1 | sed 's/return \(.*\)_Type/\1/')
		sed "s/MODULE/Lr/g; s/ROOT/$root/g" corpus/posix/check.adb > "$d/check.adb"
		if (cd "$d" && gnatchop -w all.ada > /dev/null 2>&1 && gnatmake -q -O2 -gnat2022 -gnatws check.adb -o m > cc.txt 2>&1); then
			"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1; verdicts ada "$d/out"
		else echo "leftrec: FAIL (Ada does not compile: $(grep -m2 error "$d/cc.txt" | head -c 300))"; fail=1; fi
	fi
}
run_backends tests/leftrec/indirect.hbnf tests/leftrec/indirect-cases.txt
[ $fail = 0 ] || exit 1
echo "leftrec: OK (left recursion through another rule, in $n backend run(s))"
