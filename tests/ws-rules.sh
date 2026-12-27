#!/bin/sh
# A white-space rule that names rules of the tree (REFERENCE.md, "Rules run by white space"): they are parsed where white
# space is skipped.  record.hbnf: what one records is known from there on.  rewrite.hbnf: a `=>` of one is made at once.
# A case is `ok`, `refused` or the `line:column` the refusal has to name, a tab, and the input (printf's escapes).
#   HBNF=/path/to/hbnf sh tests/ws-rules.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
CLI=${HBNF:-./hbnf}
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
export ASAN_OPTIONS=detect_leaks=0
mkdir -p tmp
W=$(mktemp -d "$(pwd)/tmp/ws-rules.XXXXXX")
trap 'rm -rf "$W"' EXIT
fail=0 n=0
for g in record rewrite; do
	"$CLI" tests/ws-rules/$g.hbnf --backend=c > "$W/$g.c" 2> "$W/err" || { echo "ws-rules: FAIL ($g: $(head -c 300 "$W/err"))"; fail=1; continue; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/$g.c")
	cat "$W/$g.c" - > "$W/m.c" <<END
#include <stdio.h>
int main(int argc, char **argv) {
    static char in[65536]; static $root t; char e[512]; size_t l, c, k = fread(in, 1, sizeof in - 1, stdin);
    in[k] = 0;  (void)argc;  (void)argv;
    if (parse_text(in, &t, e, sizeof e, &l, &c)) puts("ok");  else printf("%zu:%zu\n", l, c);
    return 0;
}
END
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -g -Wall -Werror -Wno-unused-function -fsanitize=address,undefined -I runtime "$W/m.c" -o "$W/$g" 2> "$W/err" \
		|| { echo "ws-rules: FAIL ($g does not compile: $(grep -m1 error "$W/err"))"; fail=1; continue; }
	while IFS='	' read -r want text; do
		n=$((n + 1))
		got=$(printf "$text" | "$W/$g" 2> "$W/err")
		case $want:$got in refused:[0-9]*) got=refused ;; esac
		[ "$got" = "$want" ] || { echo "ws-rules: FAIL ($g: $text: $got, want $want $(head -c 300 "$W/err"))"; fail=1; }
	done < tests/ws-rules/$g-cases.txt
done
for b in rust zig ada; do
	n=$((n + 1))
	if "$CLI" tests/ws-rules/record.hbnf --backend=$b > /dev/null 2> "$W/err" || ! grep -q 'only the C backend' "$W/err"; then
		echo "ws-rules: FAIL ($b does not refuse it)"; fail=1
	fi
done
[ "$fail" = 0 ] && echo "ws-rules: PASS ($n)"
exit "$fail"
