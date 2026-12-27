#!/bin/sh
# The builders (builders/NAME): the committed parser is what its grammar makes, and the make builder's Makefile builds,
# installs and cleans a project of two parsers.
cd "$(dirname "$0")/.." || exit 1
. tests/rt.sh
command -v cc > /dev/null 2>&1 && command -v make > /dev/null 2>&1 || { echo "builders: SKIP (no cc or make)"; exit 0; }
HBNF=$(realpath "${HBNF:-./hbnf}")
mkdir -p tmp
W=$(mktemp -d "$PWD/tmp/builders.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
fail=0
bad() { echo "builders: FAIL ($1)"; fail=1; }

"$HBNF" builders/make/make.hbnf --backend=c > "$W/make.c" 2> /dev/null && cmp -s "$W/make.c" builders/make/make.c ||
	bad "builders/make/make.c is not what its grammar makes: sh scripts/gen-builders.sh"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -I runtime builders/make/main.c -o "$W/hbnf-make" 2> "$W/cc.txt" || { bad "the builder does not compile"; head "$W/cc.txt"; exit 1; }

mkdir "$W/p" && cd "$W/p" || exit 1
printf 'total = num *( "+" num )\nnum = 1*( 0x30..0x39 )\n' > calc.hbnf
printf 'item-list = 1*( 0x61..0x7A ) *( "," 1*( 0x61..0x7A ) )\n' > word-list.hbnf
"$HBNF" calc.hbnf --backend=c > calc.c 2> /dev/null
"$HBNF" word-list.hbnf --backend=c > word-list.c 2> /dev/null
cat > main.c <<'EOC'
#include <stdio.h>
#include "calc.c"
int check_words(const char *);
int main(void) {
    hyper_total_t s; char e[256]; size_t l, c;
    memset(&s, 0, sizeof s);
    printf("%d%d", parse_text("1+22+3", &s, e, sizeof e, &l, &c), parse_text("1+", &s, e, sizeof e, &l, &c));
    printf("%d%d\n", check_words("ab,cd"), check_words("ab,"));
    return 0;
}
EOC
cat > words.c <<'EOC'
#include "word-list.c"
int check_words(const char *text) {
    hyper_item_list_t w; char e[256]; size_t l, c;
    memset(&w, 0, sizeof w);
    return parse_text(text, &w, e, sizeof e, &l, &c);
}
EOC
echo 'int util_unused;' > util.c
cat > project.conf <<'EOC'
# a small program with two parsers
project "calc"
version "0.1"
language c

parser "calc.hbnf" in "main.c"
parser "word-list.hbnf" in "words.c"
source "util.c"
EOC
"$W/hbnf-make" > Makefile || bad "project.conf was refused"
make -s > make.txt 2>&1 || { bad "make"; grep -m3 error make.txt; }
[ "$(./calc 2> /dev/null)" = 1010 ] || bad "the program's parsers"
make -s install DESTDIR="$W/dest" > /dev/null 2>&1 && [ -x "$W/dest/usr/local/bin/calc" ] || bad "make install"
make -s uninstall DESTDIR="$W/dest" > /dev/null 2>&1 && [ ! -e "$W/dest/usr/local/bin/calc" ] || bad "make uninstall"
cp calc.c calc.before
make -s regen-parsers HBNF="$HBNF" > /dev/null 2>&1 && cmp -s calc.c calc.before || bad "make regen-parsers"
make -s clean && [ ! -e calc ] && [ ! -e main.o ] || bad "make clean"
printf 'project "x"\nversion "1"\nlanguage rust\nsource "a.c"\n' > rust.conf
! "$W/hbnf-make" rust.conf > /dev/null 2>&1 || bad "language rust is not refused"

[ "$fail" = 0 ] && echo "builders: OK"
exit $fail
