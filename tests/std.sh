#!/bin/sh
# The C hbnf makes is C99 (with the GNU extensions it names: statement expressions, __typeof__, __thread) and compiles as C++ too (Q21, R146, R147):
# each grammar below is generated and compiled with `cc -std=gnu99 -Werror=implicit-function-declaration`, with `cc -std=c17 -Wextra` and with `g++ -std=gnu++11`.  The feature macro
# is -D_XOPEN_SOURCE=700 (POSIX 2008 and X/Open: realpath, strdup, posix_memalign), as a program that includes the parser would ask for it.
# A line of GRAMMARS is a grammar of the tree and the options it is generated with.
#   HBNF=/path/to/hbnf sh tests/std.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v cc > /dev/null 2>&1 || { echo "std: SKIP (no C compiler)"; exit 0; }
cxx=1; command -v g++ > /dev/null 2>&1 || cxx=0
fail=0; n=0
# The first warning in $W/cc, status 0 when there is one.  -Werror is not used for one known case: --layout=tape on a grammar that
# writes its own tape (json-tape.hbnf) defines TAPE_IS_OPENER and TAPE_IS_TEXT twice (open: should hbnf refuse it?).
warned() { grep 'warning:' "$W/cc" | grep -v 'TAPE_IS_\(OPENER\|TEXT\).*redefined' | grep -m1 .; }
while IFS= read -r line; do
	[ -n "$line" ] || continue
	set -- $line; g=$1; shift; n=$((n + 1)); f=$W/p$n.c
	"$CLI" "$g" "$@" --backend=c > "$f" 2> "$W/err" || { echo "std: FAIL ($line does not generate: $(head -c 200 "$W/err"))"; fail=1; continue; }
	cc -std=gnu99 -D_XOPEN_SOURCE=700 -Werror=implicit-function-declaration -Wall -Wno-unused-function -I runtime -c "$f" -o /dev/null 2> "$W/cc" || { echo "std: FAIL ($line, C99: $(grep -m1 error "$W/cc" | cut -c1-160))"; fail=1; }
	! warned || { echo "std: FAIL ($line, C99: $(warned | cut -c1-160))"; fail=1; }
	# strict ISO C, no GNU dialect: the header shows less (no MAP_ANONYMOUS before glibc 2.41, say)
	cc -std=c17 -D_XOPEN_SOURCE=700 -Werror=implicit-function-declaration -Wall -Wextra -Wno-unused-function -I runtime -c "$f" -o /dev/null 2> "$W/cc" || { echo "std: FAIL ($line, C17: $(grep -m1 error "$W/cc" | cut -c1-160))"; fail=1; }
	! warned || { echo "std: FAIL ($line, C17: $(warned | cut -c1-160))"; fail=1; }
	[ $cxx = 0 ] || g++ -x c++ -std=gnu++11 -D_XOPEN_SOURCE=700 -Wall -Wno-unused-function -I runtime -fsyntax-only "$f" 2> "$W/cc" || { echo "std: FAIL ($line, C++: $(grep -m1 error "$W/cc" | cut -c1-160))"; fail=1; }
	[ $cxx = 0 ] || ! warned || { echo "std: FAIL ($line, C++: $(warned | cut -c1-160))"; fail=1; }
	rm -f "$f"
done <<'GRAMMARS'
corpus/json/json.hbnf
corpus/json/json.hbnf --forks
corpus/json/json.hbnf --ast
corpus/json/json.hbnf --writer --spans --parents
corpus/json/json.hbnf --layout=tailq
corpus/json/json-tape.hbnf --layout=tape
corpus/toml/toml.hbnf
corpus/yaml/yaml.hbnf
corpus/xml/xml.hbnf
corpus/c/c79.hbnf
corpus/c/c89.hbnf
corpus/c/c99.hbnf
corpus/c/cpp.hbnf
corpus/cobol/cobol.hbnf
corpus/cobol/cobol-copy.hbnf --root=compilation-group
corpus/markdown/markdown.hbnf
corpus/js/js.hbnf
corpus/css/css.hbnf
corpus/html/html.hbnf
corpus/graphql/graphql.hbnf
tests/optarg/toy.hbnf
tests/consequence/loop.hbnf
tests/consequence/fn.hbnf
tests/charset/plain.hbnf
tests/charset/ebcdic.hbnf
tests/inside/host.hbnf
tests/names/node.hbnf
tests/names/word.hbnf
tests/names/int.hbnf
tests/names/str.hbnf
GRAMMARS
# the step budget where size_t has 32 bits: 1024 bytes of it for each byte of a 4 MiB input wraps to nothing (built with zig cc, if there)
ZIG=${ZIG:-$(command -v zig || echo "$HOME/.local/bin/zig")}
if [ -x "$ZIG" ]; then
	printf 'prefix none\ndoc = *e\ne = "(" e ")" | "x"\n' > "$W/steps.hbnf"
	"$CLI" "$W/steps.hbnf" --backend=c > "$W/steps.c" 2> "$W/err" || { echo "std: FAIL (the step budget grammar does not generate)"; fail=1; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/steps.c")
	cat >> "$W/steps.c" <<-EOC
	int main(void) {
	    size_t n = (size_t)4 << 20, l = 0, c = 0;
	    char *text = (char *)malloc(n + 1), err[256];
	    $root out;
	    if (!text) return 2;
	    memset(text, 'x', n);  text[n] = 0;
	    if (parse_text(text, &out, err, sizeof err, &l, &c)) return 0;
	    puts(err);  return 1;
	}
	EOC
	"$ZIG" cc -target x86-linux-musl -O1 -std=gnu99 -D_XOPEN_SOURCE=700 -DHBNF_MAX_STEPS=1 -I runtime "$W/steps.c" runtime/hbnf_skalibs.c -o "$W/steps" 2> "$W/cc" \
		&& "$W/steps" > "$W/out" 2>&1 || { echo "std: FAIL (the step budget on a 32-bit host: $(head -c 200 "$W/out" 2> /dev/null)$(grep -m1 error "$W/cc" | cut -c1-160))"; fail=1; }
else
	echo "std: SKIP (no zig: the 32-bit step budget)"
fi
# a number read before a part that is then given up keeps its value
printf 'prefix none\ndoc = "f" "port" int "auth" word | "f" "port" int "dot" | "f" "port" int\n' > "$W/num.hbnf"
"$CLI" "$W/num.hbnf" --backend=c > "$W/num.c" 2> "$W/err" || { echo "std: FAIL (the kept number grammar does not generate)"; fail=1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/num.c")
cat >> "$W/num.c" <<-EOC
int main(void) {
    const char *in[] = { "f port 5353", "f port 5353 dot", "f port 5353 auth x" };
    char err[256]; size_t l = 0, c = 0; int i;
    for (i = 0; i < 3; i++) {
        $root out;
        if (!parse_text(in[i], &out, err, sizeof err, &l, &c) || out.hyper_int != 5353) return 1;
    }
    return 0;
}
EOC
cc -std=gnu99 -D_XOPEN_SOURCE=700 -I runtime "$W/num.c" $HBNF_RT -o "$W/num" 2> "$W/cc" && "$W/num" || { echo "std: FAIL (a number before a part given up: $(grep -m1 error "$W/cc" | cut -c1-160))"; fail=1; }
# two parsers, each with its --prefix, link into one program
cat > "$W/two.c" <<'EOC'
#include <string.h>
#include "a.h"
int main(void) {
	char err[128]; size_t l = 0, c = 0;
	return !(a_ok("[1]", err, sizeof err, &l, &c) && b_ok("x = 1\n", err, sizeof err, &l, &c));
}
EOC
printf '#include <stddef.h>\nint a_ok(const char *, char *, size_t, size_t *, size_t *);\nint b_ok(const char *, char *, size_t, size_t *, size_t *);\n' > "$W/a.h"
for x in "a corpus/json/json.hbnf" "b corpus/toml/toml.hbnf"; do
	set -- $x
	"$CLI" "$2" --backend=c --prefix=$1_ > "$W/$1.c" 2> "$W/err" || { echo "std: FAIL ($2 with --prefix does not generate)"; fail=1; continue; }
	root=$(sed -n "s/^bool $1_parse_text(const char \*text, \(.*\) \*out,\$/\1/p" "$W/$1.c")
	printf 'int %s_ok(const char *t, char *e, size_t n, size_t *l, size_t *c) { %s out; return %s_parse_text(t, &out, e, n, l, c); }\n' "$1" "$root" "$1" >> "$W/$1.c"
done
cc -std=gnu99 -D_XOPEN_SOURCE=700 -I runtime -I "$W" "$W/a.c" "$W/b.c" "$W/two.c" $HBNF_RT -o "$W/two" 2> "$W/cc" && "$W/two" || { echo "std: FAIL (two parsers in one program: $(grep -m1 -E 'error|multiple' "$W/cc" | cut -c1-160))"; fail=1; }
[ $fail = 0 ] && echo "std: ok ($n grammars as C99, C17$([ $cxx = 1 ] && echo ' and C++'))"
exit $fail
