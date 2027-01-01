#!/bin/sh
# Block templates (`"""`, `r"""`, `%{...}`) in the four arrows `->`, `->>`, `=>`, `=>>` (C; `->>`, `=>` and `=>>` in Rust too
# where the block has no splice on a line of its own), and the errors, each at its line.
#   HBNF=/path/to/hbnf sh tests/heredoc.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=$(realpath "${HBNF:-./hbnf}")
command -v cc > /dev/null 2>&1 || { echo "heredoc: SKIP (no C compiler)"; exit 0; }
mkdir -p tmp
W=$(mktemp -d "$PWD/tmp/heredoc.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
fail=0; total=0
san=-fsanitize=address,undefined
echo 'int main(void) { return 0; }' | cc $san -x c - -o "$W/t" 2> /dev/null || san=
bad() { echo "heredoc: FAIL ($1)"; fail=1; }

# build GRAMMAR DRIVER [cc options]: $W/m is the parser of GRAMMAR with DRIVER
build() {
	g=$1; drv=$2; shift 2
	"$CLI" "$g" --backend=c > "$W/p.c" 2> "$W/err" || { bad "$g does not generate: $(head -c 300 "$W/err")"; return 1; }
	cat "$W/p.c" "$drv" > "$W/m.c"
	cc $HBNF_RT $san -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "$@" "$W/m.c" -o "$W/m" 2> "$W/cc.txt" \
		|| { bad "$g: the C does not compile: $(head -c 400 "$W/cc.txt")"; return 1; }
}
# yields NAME TEXT: what `->` of tests/heredoc/NAME.hbnf makes of TEXT is NAME.out, byte for byte
yields() {
	for o in --views --no-views; do
		total=$((total + 1))
		def=; [ $o = --views ] && def=-DHBNF_VIEWS_DRIVER
		"$CLI" "tests/heredoc/$1.hbnf" --backend=c $o > "$W/p.c" 2> "$W/err" || { bad "$1 $o does not generate: $(head -c 300 "$W/err")"; continue; }
		cat "$W/p.c" tests/consequence/yield-driver.c > "$W/m.c"
		cc $HBNF_RT $san $def -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -I runtime "$W/m.c" -o "$W/m" 2> "$W/cc.txt" \
			|| { bad "$1 $o: the C does not compile: $(head -c 400 "$W/cc.txt")"; continue; }
		ASAN_OPTIONS=detect_leaks=0 "$W/m" "$2" > "$W/got" 2> "$W/san.txt" && cmp -s "tests/heredoc/$1.out" "$W/got" ||
			{ bad "$1 $o: $(diff "tests/heredoc/$1.out" "$W/got" | head -8) $(head -c 300 "$W/san.txt")"; }
	done
}
# reads NAME: each case of NAME-cases.txt is read (ok) or not (bad) by the parser of NAME.hbnf
reads() {
	n=$1; mkdir -p "$W/$n"; i=0
	while IFS="$(printf '\t')" read -r want input; do
		i=$((i + 1)); printf '%b' "$input" > "$W/$n/c$i.txt"; echo "$want" > "$W/$n/c$i.want"
	done < "tests/heredoc/$n-cases.txt"
	nc=$i
	"$CLI" "tests/heredoc/$n.hbnf" --backend=c > "$W/p.c" 2> "$W/err" || { bad "$n does not generate: $(head -c 300 "$W/err")"; return; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
	build "tests/heredoc/$n.hbnf" corpus/c/check.c "-DOUT_T=$root" || return
	ASAN_OPTIONS=detect_leaks=0 "$W/m" "$W/$n"/c*.txt > "$W/$n/out" 2>&1
	k=1
	while [ $k -le $nc ]; do
		total=$((total + 1))
		want=$(cat "$W/$n/c$k.want")
		got=$(grep -aF "/c$k.txt" "$W/$n/out" | head -1 | cut -d' ' -f1); [ -n "$got" ] || got=none
		[ "$got" = "$want" ] || bad "$n case $k should be $want and is $got"
		k=$((k + 1))
	done
}

yields yield 'ab=7;ab cd [e][f]'
yields fences ab
reads reread
reads hidden
reads tree

# a block with no splice on a line of its own is the same in Rust: `->>` here
if have rustc; then
	total=$((total + 1))
	mkdir -p "$W/rs"
	if "$CLI" tests/heredoc/tree.hbnf --backend=rust > "$W/rs/l.rs" 2> "$W/err"; then
		sed "s/MODULE/l/g" corpus/c/check.rs > "$W/rs/m.rs"
		if (cd "$W/rs" && rustc --edition 2021 -D warnings -o m m.rs > cc.txt 2>&1); then
			"$W/rs/m" "$W"/tree/c*.txt > "$W/rs/out" 2>&1
			[ "$(grep -a 'c1.txt\|c2.txt\|c3.txt' "$W/rs/out" | cut -d' ' -f1 | tr '\n' ' ')" = "ok ok bad " ] || bad "tree in Rust: $(cat "$W/rs/out")"
		else bad "tree: the Rust does not compile: $(grep -m3 error "$W/rs/cc.txt")"; fi
	else bad "tree does not generate in Rust: $(head -c 300 "$W/err")"; fi
else
	echo "heredoc: SKIP the Rust case (no rustc)"
fi
# and one with such a splice is refused there, not read differently
total=$((total + 1))
if "$CLI" tests/heredoc/reread.hbnf --backend=rust > /dev/null 2> "$W/err" || ! grep -q "only the C backend" "$W/err"; then
	bad "a standalone splice is not refused in Rust: $(head -c 300 "$W/err")"
fi

# a literal longer than the 4095 bytes a C compiler need take
total=$((total + 1))
x=$(printf '%5000s' '' | tr ' ' x)
{ printf 'prefix none\nwhitespace none\ndoc  = name as N\n       -> """\n          %s\n          %%{N}\n          """\nname = 1*0x61..0x7A\n' "$x"; } > "$W/long.hbnf"
printf '%s\nab\n' "$x" > "$W/long.out"
if build "$W/long.hbnf" tests/consequence/yield-driver.c -DHBNF_VIEWS_DRIVER -Woverlength-strings; then
	ASAN_OPTIONS=detect_leaks=0 "$W/m" ab > "$W/got" 2>&1 && cmp -s "$W/long.out" "$W/got" || bad "the long literal"
fi

# refused NAME LINE WORDS: the grammar on standard input is refused, at line LINE, with WORDS in the message
refused() {
	total=$((total + 1))
	cat > "$W/$1.hbnf"
	if "$CLI" "$W/$1.hbnf" --backend=c > /dev/null 2> "$W/err"; then
		bad "$1 is accepted"
	elif ! grep -q "\b$2: .*$3" "$W/err"; then
		bad "$1: not \"$3\" at line $2: $(head -c 300 "$W/err")"
	fi
}
refused margin 5 "indented less" <<'EOG'
whitespace none
doc  = name as N
       -> """
          %{N}
         short
          """
name = 1*0x61..0x7A
EOG
refused unbound 6 "no .as nope" <<'EOG'
whitespace none
doc  = name as N
       -> """
          %{N}

          x %{nope} y
          """
name = 1*0x61..0x7A
EOG
refused unclosed 3 "not closed" <<'EOG'
whitespace none
doc  = name as N
       -> """
          %{N}
name = 1*0x61..0x7A
EOG
refused brace 4 'no .}. on its line' <<'EOG'
whitespace none
doc  = name as N
       -> """
          %{N
          """
name = 1*0x61..0x7A
EOG
refused word 4 "a splice is" <<'EOG'
whitespace none
doc  = name as N
       -> """
          %{N N}
          """
name = 1*0x61..0x7A
EOG

[ "$fail" = 0 ] && echo "heredoc: PASS ($total checks)"
exit $fail
