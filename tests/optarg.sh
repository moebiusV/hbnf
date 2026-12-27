#!/bin/sh
# grammars/optarg.hbnf, the grammar of a GNU-style command line (the arguments made one text, each followed by NUL): the toy
# program of tests/optarg/toy.hbnf is built with the C driver tests/optarg/main.c, and each case is a command line and
# what the grammar reads from it (the functions of the program print it), or the error with the number of the argument.
#   HBNF=/path/to/hbnf sh tests/optarg.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "optarg: SKIP (no C compiler)"; exit 0; }
"$CLI" tests/optarg/toy.hbnf --backend=c > "$W/p.c" 2> "$W/err" || { echo "optarg: FAIL (does not generate: $(head -c 300 "$W/err"))"; exit 1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
cat "$W/p.c" tests/optarg/main.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "-DOUT_T=$root" "$W/m.c" -o "$W/m" 2> "$W/cc.txt" || { echo "optarg: FAIL (the C does not compile: $(head -c 300 "$W/cc.txt"))"; exit 1; }
fail=0; n=0
# e N ARGUMENT...: the command line is refused, at argument N
e() {
	at=$1; shift; n=$((n + 1))
	got=$("$W/m" "$@" 2>&1 | grep '^error')
	case $got in "error argument $at:"*) ;; *) echo "optarg: FAIL ($*: should be refused at argument $at, got: $got)"; fail=1;; esac
}
# t EXPECTED ARGUMENT...: the output must be EXPECTED (lines separated by a newline)
t() {
	want=$1; shift; n=$((n + 1))
	got=$("$W/m" "$@" 2>&1)
	[ "$got" = "$want" ] || { echo "optarg: FAIL ($*)"; echo "  want: $(printf %s "$want" | tr '\n' '|')"; echo "  got:  $(printf %s "$got" | tr '\n' '|')"; fail=1; }
}
t "" 
t "operand [a]
operand [b]" a b
t "command build
flag verbose
operand [x]" build --verbose x
t "flag v
flag q" -vq
t "valued n 5" -n5
t "valued n 5" -n 5
t "flag v
valued n 12" -vn12
t "valued style dangling" --style=dangling
t "valued style dangling" --style dangling
t "operand [f]
valued count 7" f --count=7
t "operand [-]" -
t "operand [-x]
operand [--verbose]" -- -x --verbose
t "flag verbose
operand [-x]" --verbose -- -x
t "operand []" ""
# an argument may hold any byte but NUL, 0x1F (the separator this grammar used to have) among them
t "operand [$(printf 'a\037b')]" "$(printf 'a\037b')"
t "command build
operand [clean]" build clean
t "command clean" clean
e 1 --nonesuch
e 1 --style=weird
e 2 build --count=x
e 3 build -v --count
[ $fail = 0 ] && echo "optarg: ok ($n cases)"
exit $fail
