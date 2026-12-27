#!/bin/sh
# What C++ ambiguity still needs from the engine (Phase 2, item 1: measured before GLR is built).  corpus/cpp/slice/ambig.hbnf is the
# ambiguous part of C++ declarations and statements, settled by lookups in named scopes; tests/cpp-ambig/cases.txt gives, for each input,
# the readings the standard demands (the rules `...-decl` and `...-expr` that match, in order, or `bad`).  Every case must come out so,
# in the plain parser and with --forks, except those in tests/cpp-ambig/known-gaps.txt (input, tab, what the parser gives), which must
# come out exactly so: a gap that is closed fails here, to be taken out of the list.  Then what the slice showed about --forks
# (tests/cpp-ambig/forks-block.hbnf): it made no retry where a block (a %bind) follows in the sequence, and now does.
#   HBNF=/path/to/hbnf sh tests/cpp-ambig.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
n=0; fail=0
tab=$(printf '\t')
rootof() { sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$1"; }

for mode in plain forks; do
	flags=""; [ $mode = forks ] && flags="--forks --quiet-forks"
	"$CLI" corpus/cpp/slice/ambig.hbnf --backend=c --ast-tools $flags > "$W/$mode.c" 2> "$W/$mode.err" \
		|| { echo "cpp-ambig: FAIL ($mode: does not generate: $(head -c 300 "$W/$mode.err"))"; exit 1; }
	cat "$W/$mode.c" tests/cpp-ambig/main.c > "$W/$mode.m.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Wno-unused-function -Wno-unused-but-set-variable "-DOUT_T=$(rootof "$W/$mode.c")" -DWALK=walk_tu \
		"$W/$mode.m.c" -o "$W/$mode" 2> "$W/$mode.cc" || { echo "cpp-ambig: FAIL ($mode: does not compile: $(head -c 300 "$W/$mode.cc"))"; exit 1; }
	i=0
	while IFS="$tab" read -r want input; do
		i=$((i + 1)); printf '%s' "$input" > "$W/c.txt"
		got=$("$W/$mode" "$W/c.txt" 2>&1 | head -1)
		gap=$(grep -F "$input$tab" tests/cpp-ambig/known-gaps.txt | head -1 | cut -f2)
		if [ -n "$gap" ]; then
			[ "$got" = "$gap" ] || { echo "cpp-ambig: FAIL ($mode: \`$input\` is a known gap and the parser gives \`$got\`, not \`$gap\`)"; fail=1; }
			[ "$got" != "$want" ] || { echo "cpp-ambig: FAIL ($mode: \`$input\` gives what the standard demands: take it out of known-gaps.txt)"; fail=1; }
		elif [ "$got" != "$want" ]; then
			echo "cpp-ambig: FAIL ($mode: \`$input\` should read \`$want\` and reads \`$got\`)"; fail=1
		fi
		n=$((n + 1))
	done < tests/cpp-ambig/cases.txt
done

# --forks and the blocks after a retried rule: the same input, a plain parser and a forking one, with the sequence as it is, with the
# alternatives ordered longest first (no fork needed), and without the %bind that follows
variant() {   # NAME SEDSCRIPT: a copy of the reproducer, changed
	sed "$2" tests/cpp-ambig/forks-block.hbnf > "$W/$1.hbnf"
}
try() {       # TITLE GRAMMAR-FILE FLAGS EXPECTED
	"$CLI" "$2" --backend=c $3 > "$W/t.c" 2> "$W/t.err" || { echo "cpp-ambig: FAIL (forks-block $1: $(head -c 200 "$W/t.err"))"; fail=1; return; }
	cat "$W/t.c" corpus/c/check.c > "$W/t.m.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$(rootof "$W/t.c")" "$W/t.m.c" -o "$W/t" 2> "$W/t.cc" || { echo "cpp-ambig: FAIL (forks-block $1 does not compile)"; fail=1; return; }
	printf '%s' 'class A { class T { } ; } ; A :: T x ;' > "$W/f.txt"
	got=$("$W/t" "$W/f.txt" 2>&1 | cut -d' ' -f1)
	[ "$got" = "$4" ] || { echo "cpp-ambig: FAIL (forks-block $1: \`$got\`, expected \`$4\`)"; fail=1; }
	n=$((n + 1))
}
variant ordered 's/^qtype    = .*/qtype    = word "::" tname | word in types/'
variant nobind 's/^var-decl = qtype vname %bind values += vname ";"/var-decl = qtype vname ";"/'
try "as written, plain" tests/cpp-ambig/forks-block.hbnf "" bad
try "as written, --forks (the retry is made through the %bind)" tests/cpp-ambig/forks-block.hbnf "--forks --quiet-forks" ok
try "longest first, plain" "$W/ordered.hbnf" "" ok
try "no %bind, plain" "$W/nobind.hbnf" "" bad
try "no %bind, --forks (the retry is made)" "$W/nobind.hbnf" "--forks --quiet-forks" ok
# the slice itself with its qualified name second, the order that needs the retry: plain it fails on `A :: T x ;`, with --forks it reads
sed 's/^qtype  = "int" | nsname as Q "::" tname in types within Q | tname in types/qtype  = "int" | tname in types | nsname as Q "::" tname in types within Q/' \
	corpus/cpp/slice/ambig.hbnf > "$W/swapped.hbnf"
grep -q '^qtype  = "int" | tname in types | nsname' "$W/swapped.hbnf" || { echo "cpp-ambig: FAIL (the slice's qtype is not as this test expects)"; fail=1; }
for mode in plain forks; do
	flags=""; [ $mode = forks ] && flags="--forks --quiet-forks"
	"$CLI" "$W/swapped.hbnf" --backend=c --ast-tools $flags > "$W/sw.c" 2> "$W/sw.err" || { echo "cpp-ambig: FAIL (swapped $mode: $(head -c 200 "$W/sw.err"))"; fail=1; continue; }
	cat "$W/sw.c" tests/cpp-ambig/main.c > "$W/sw.m.c"
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$(rootof "$W/sw.c")" -DWALK=walk_tu "$W/sw.m.c" -o "$W/sw" 2> "$W/sw.cc" || { echo "cpp-ambig: FAIL (swapped $mode does not compile)"; fail=1; continue; }
	printf '%s' 'class A { class T { } ; } ; A :: T x ;' > "$W/sw.txt"
	got=$("$W/sw" "$W/sw.txt" 2>&1 | head -1)
	want=bad; [ $mode = forks ] && want=var-decl
	[ "$got" = "$want" ] || { echo "cpp-ambig: FAIL (the slice with the qualified name second, $mode: \`$got\`, expected \`$want\`)"; fail=1; }
	n=$((n + 1))
done
[ $fail = 0 ] || exit 1
echo "cpp-ambig: OK ($n results: the readings of $(wc -l < tests/cpp-ambig/cases.txt | tr -d ' ') statements plain and with --forks, $(wc -l < tests/cpp-ambig/known-gaps.txt | tr -d ' ') known gap, and --forks through a %bind)"
