#!/bin/sh
# Right (tail) recursion read as a loop (Right_Recursion_To_Loops in hbnf_grammar.adb) and the greedy check's reading of the exception `A - B`.
# For each form: the lint line says which form read the rule; the generated C has no call of the rule to itself (and with --no-tail-loop it has);
# the loop's parser and the recursion's parser say the same OK or FAIL to thousands of inputs (a differential test); and a run of 100000 steps,
# which the recursion's parser (a stack level for each step, built
# with a limit of 4096) cannot take, the loop's does.  The shapes that must stay recursive stay.
#   HBNF=/path/to/hbnf sh tests/tailrec.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
DEPTH=
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
rc=0
pass() { echo "  PASS [$1]"; }
fail() { echo "  FAIL [$1]${2:+: $2}"; rc=1; }

build() { # $1 = grammar file, $2 = name; the rest: flags of hbnf.  Makes $W/$2 (reads inputs from stdin, one a line, "~" for a line feed, says OK or FAIL for each).
	g=$1; o=$2; shift 2
	"$CLI" "$g" --backend=c "$@" > "$W/$o.c" 2> "$W/$o.err" || return 1
	ROOT=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/$o.c")
	cp "$W/$o.c" "$W/$o.m.c"
	cat >> "$W/$o.m.c" <<EOC
int main(void) {
    char *line = NULL; size_t cap = 0; ssize_t n;
    while ((n = getline(&line, &cap, stdin)) > 0) {
        if (line[n - 1] == '\n') line[--n] = 0;
        for (ssize_t i = 0; i < n; i++) if (line[i] == '~') line[i] = '\n';
        $ROOT out; char err[256]; size_t l = 0, c = 0;
        puts(parse_text(line, &out, err, sizeof err, &l, &c) ? "OK" : "FAIL");
    }
    return 0;
}
EOC
	gcc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -O1 -Wall -Werror -Wno-unused-function $DEPTH -Itests/bsdinc "$W/$o.m.c" -o "$W/$o"
}

randoms() { # $1 = alphabet, $2 = how many: random strings of 0 to 14 of those characters
	awk -v A="$1" -v N="$2" 'BEGIN { srand(20261203); for (i = 0; i < N; i++) { n = int(rand() * 15); s = ""; for (j = 0; j < n; j++) s = s substr(A, int(rand() * length(A)) + 1, 1); print s } }'
}

# form NAME FORM RULE ALPHABET UNIT TAIL: the grammar is $W/g.hbnf; HAND are inputs written by hand, one a line
form() {
	name=$1; fm=$2; rule=$3; alpha=$4; unit=$5; tail=$6
	build "$W/g.hbnf" "$name-loop" --lint || { fail "$name: does not generate"; return; }
	DEPTH=-DHBNF_MAX_DEPTH=4096
	build "$W/g.hbnf" "$name-rec" --no-tail-loop || { fail "$name: does not generate with --no-tail-loop"; DEPTH=; return; }
	DEPTH=
	if grep -q "right recursive: read as a loop (form F$fm;" "$W/$name-loop.err"; then pass "$name: read as form F$fm"; else fail "$name: not read as form F$fm" "$(head -2 "$W/$name-loop.err")"; fi
	if grep -q "right recursive" "$W/$name-rec.err"; then fail "$name: --no-tail-loop still rewrites"; else pass "$name: --no-tail-loop does not rewrite"; fi
	a=$(grep -c "parse_rule_$rule(p, &" "$W/$name-loop.c"); b=$(grep -c "parse_rule_$rule(p, &" "$W/$name-rec.c")
	if [ "$a" = 0 ] && [ "$b" -ge 1 ]; then pass "$name: the loop has no call of the rule to itself (the recursion has $b)"; else fail "$name: calls of the rule to itself: loop $a, recursion $b"; fi
	{ printf '%s\n' "$HAND"; randoms "$alpha" 4000; } > "$W/$name.in"
	"$W/$name-loop" < "$W/$name.in" > "$W/$name.o1"; "$W/$name-rec" < "$W/$name.in" > "$W/$name.o2"
	nok=$(grep -c '^OK' "$W/$name.o1"); nin=$(wc -l < "$W/$name.in")
	if cmp -s "$W/$name.o1" "$W/$name.o2"; then pass "$name: the loop and the recursion agree on $nin inputs ($nok read, the rest refused)"; else fail "$name: the loop and the recursion differ" "$(paste -d' ' "$W/$name.in" "$W/$name.o1" "$W/$name.o2" | awk '$2 != $3' | head -3 | tr '\n' ';')"; fi
	[ "$nok" -ge 5 ] || fail "$name: the inputs hold too few that are read ($nok): the test proves little"
	awk -v U="$unit" -v T="$tail" 'BEGIN { for (i = 0; i < 100000; i++) printf "%s", U; print T }' > "$W/$name.long"
	if [ "$("$W/$name-loop" < "$W/$name.long")" = OK ]; then pass "$name: 100000 steps are read by the loop"; else fail "$name: 100000 steps are not read by the loop"; fi
	if [ "$("$W/$name-rec" < "$W/$name.long")" = FAIL ]; then pass "$name: and are beyond the recursion's depth, as they were"; else fail "$name: the recursion read 100000 steps?"; fi
}

# stays NAME: the rule must not be rewritten: no lint line, and the C is what --no-tail-loop makes
stays() {
	name=$1
	build "$W/g.hbnf" "$name-a" --lint || { fail "$name: does not generate"; return; }
	build "$W/g.hbnf" "$name-b" --no-tail-loop || { fail "$name: does not generate with --no-tail-loop"; return; }
	if grep -q "right recursive" "$W/$name-a.err"; then fail "$name: rewritten, and should stay"; elif cmp -s "$W/$name-a.c" "$W/$name-b.c"; then pass "$name: stays recursive"; else fail "$name: the C differs though nothing was said"; fi
}

echo "== F1: the base first, then the tail:  body = end | line body  =>  *( !end line ) end"
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc   = body
body  = end | line body
end   = "END" LF
line  = 1*ALPHA LF
LF    = 0x0A
ALPHA = 0x41..0x5A | 0x61..0x7A
G
HAND=$(printf 'END~\nab~END~\nab~cd~END~\na~b~c~END~\nabc~d~e~END~\nxyz~END~\nEND~END~\nab~\nab~END\nab~cd\n\nEND\nab~EN~END~\nab~END~x~')
form f1 1 body "abEND~~" "ab~" "END~"

echo "== F2: the tail begins with the base:  xs = x xs | x  =>  1*( x )   and  xs = a , xs | a  =>  a *( , a )"
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = xs
xs  = x xs | x
x   = "a" LF
LF  = 0x0A
G
HAND=$(printf 'a~\na~a~\na~a~a~\n\na\na~a\nb~')
form f2 2 xs "a~b" "a~" ""
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = xs
xs  = "a" "," xs | "a"
G
HAND=$(printf 'a\na,a\na,a,a\na,\n,a\na,,a\n')
form f2s 2 xs "a,b" "a," "a"

echo "== F3: the tail first and the base begins otherwise:  u = - u | n  =>  *( - ) n"
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc   = u
u     = "-" u | prim
prim  = 1*DIGIT
DIGIT = 0x30..0x39
G
HAND=$(printf '5\n-5\n--5\n---12\n-\n--\n5-\n-5-\n')
form f3 3 u "-05a" "-" "5"

cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx  = "a" rx | "b" rx | "c"
G
HAND=$(printf 'c\nac\nbc\nabbac\n\na\nca\nabd\n')
form f3-tails 3 rx "abc" "ab" "c"
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc   = u
u     = "-" u | prim | "(" u ")" | "+" u
prim  = 1*DIGIT
DIGIT = 0x30..0x39
G
stays bracket-and-tails
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc   = u
u     = "-" u | prim | "x" | "+" u
prim  = 1*DIGIT
DIGIT = 0x30..0x39
G
HAND=$(printf '5\nx\n-5\n+-x\n-\n+\n5x\nx5\n')
form f3-both 3 u "-+5x" "-+" "x"

echo "== what must stay recursive"
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = x
x   = "(" x ")" | "n"
G
stays nontail
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx   = "a" rx | "a" "b"
G
stays overlap
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx   = "a" rx | [ "b" ]
G
stays nullable-base
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx   = "a" !"b" rx | "c"
G
stays holds-a-lookahead
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx   = "a" rx "b" | "c"
G
stays not-the-last-element
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx   = rx "a" | "b"
G
stays left-recursion
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc = rx
rx   = "b" | "a" rx
G
build "$W/g.hbnf" f1ts --lint --backend=tree-sitter > /dev/null 2> "$W/ts.err"
if grep -q "form F1" "$W/ts.err"; then fail "tree-sitter: the form that needs a lookahead was used"; else pass "tree-sitter: F1 (it needs a lookahead) is not used"; fi

echo "== the exception  A - B  in the greedy check: *line end needs no guard when no line can be what ends the list"
exgram() { # $1 = the rules of the exception; the grammar is doc = *line end, a line is a word that is not reserved
	cat > "$W/g.hbnf" <<G
prefix none
whitespace none
doc      = *line end
end      = "END" LF
line     = prop LF
$1
LF = 0x0A
ALPHA = 0x41..0x5A | 0x61..0x7A
G
}
refused() { # $1 = label: the grammar $W/g.hbnf must be refused as matched greedily
	if "$CLI" "$W/g.hbnf" --backend=c > /dev/null 2> "$W/ref.err"; then fail "$1: accepted"; elif grep -q "matched greedily" "$W/ref.err"; then pass "$1: refused as matched greedily"; else fail "$1: refused for another reason" "$(head -1 "$W/ref.err")"; fi
}
HANDX=$(printf 'END~\na~END~\na~b~END~\nab~ENDX~END~\nENDX~END~\nEND~END~\na~\nEND\na~END\nEN~END~\nEND~a~END~')
exgram 'prop = word - reserved
word = 1*ALPHA
reserved = "END"'
if build "$W/g.hbnf" ex1 --lint; then pass "name - reserved: *line end is accepted without a guard"; else fail "name - reserved: refused" "$(head -2 "$W/ex1.err" 2>/dev/null)"; fi
cat > "$W/g.hbnf" <<'G'
prefix none
whitespace none
doc      = *( !end line ) end
end      = "END" LF
line     = prop LF
prop     = word - reserved
word     = 1*ALPHA
reserved = "END"
LF = 0x0A
ALPHA = 0x41..0x5A | 0x61..0x7A
G
build "$W/g.hbnf" ex1g
{ printf '%s\n' "$HANDX"; randoms "aEND~b" 4000; } > "$W/ex1.in"
"$W/ex1" < "$W/ex1.in" > "$W/ex1.o1"; "$W/ex1g" < "$W/ex1.in" > "$W/ex1.o2"
if cmp -s "$W/ex1.o1" "$W/ex1.o2" && [ "$(grep -c '^OK' "$W/ex1.o1")" -ge 5 ]; then pass "the unguarded grammar and the guarded one agree on $(wc -l < "$W/ex1.in") inputs ($(grep -c '^OK' "$W/ex1.o1") read)"; else fail "the unguarded and the guarded grammar differ or read too few"; fi
V=$(printf 'ENDX~END~'); [ "$(printf '%s\n' "$V" | "$W/ex1")" = OK ] && pass "a line may be ENDX: only END is reserved" || fail "ENDX is not a line"
exgram 'prop = word - reserved
word = 1*ALPHA
reserved = "STOP"'
refused "an exception that is not END (a line can still be END)"
exgram 'prop = word - reserved
word = 1*ALPHA
reserved = "END" | "BEGIN" | "VERSION"'
build "$W/g.hbnf" ex2 && pass "several excluded words: accepted" || fail "several excluded words: refused"
exgram 'prop = word - reserved
word = 1*ALPHA
reserved = i"end"'
build "$W/g.hbnf" ex3 && pass "an excluded word that ignores case (i\"end\" holds END too): accepted" || fail "case-insensitive excluded word: refused"
exgram 'prop = word - "END"
word = 1*ALPHA'
build "$W/g.hbnf" ex4 && pass "a literal written in place, word - \"END\": accepted" || fail "word - \"END\": refused"
exgram 'prop = word - reserved
word = 1*ALPHA
reserved = 1*ALPHA'
refused "an excluded set that is not a list of words (every word)"
exgram 'prop = word - reserved
word = 1*ALPHA
reserved = "EN" | "ND"'
refused "the excluded words are not END"
exgram 'prop = word
word = 1*ALPHA'
refused "no exception at all"

exit $rc
