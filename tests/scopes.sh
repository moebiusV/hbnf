#!/bin/sh
# Named scopes (Phase 2, item 3): `%scope(N)` opens the scope the tag N names, what is bound in it stays after it, `x in values within A`
# looks a name up in the scope A, `%import N` makes the scope N visible from the current one.  tests/scopes/scopes.hbnf with its cases
# (each line a verdict, ok or bad, then a tab and an input) in C, and the refusals: a tag that is not kept with `as`, a grammar with no
# `context`, and the other backends, which do not generate scopes yet.
#   HBNF=/path/to/hbnf sh tests/scopes.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
n=0; fail=0
"$CLI" tests/scopes/scopes.hbnf --backend=c > "$W/p.c" 2> "$W/err" || { echo "scopes: FAIL (does not generate: $(head -c 300 "$W/err"))"; exit 1; }
[ ! -s "$W/err" ] || { echo "scopes: FAIL (warns: $(head -c 300 "$W/err"))"; fail=1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
cat "$W/p.c" corpus/c/check.c > "$W/m.c"
# (-Wno-unused-but-set-variable: an option or group in a rule that binds into a context declares the rule's mark and does not use it;
# that is so without scopes too, `[ ":" name %bind values += name ]`, and is not what this suite is about)
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Wno-unused-function -Wno-unused-but-set-variable -Werror "-DOUT_T=$root" "$W/m.c" -o "$W/chk" 2> "$W/cc.err" \
	|| { echo "scopes: FAIL (does not compile: $(head -c 400 "$W/cc.err"))"; exit 1; }
i=0
while IFS="$(printf '\t')" read -r want input; do
	i=$((i + 1)); printf '%s' "$input" > "$W/c$i.txt"
	got=$("$W/chk" "$W/c$i.txt" 2>&1 | head -1 | cut -d' ' -f1)
	[ "$got" = "$want" ] || { echo "scopes: FAIL (\`$input\` should be $want and is $got)"; fail=1; }
	n=$((n + 1))
done < tests/scopes/scopes-cases.txt
# the grammar as C++ (the std suite's way of compiling generated C)
if command -v g++ > /dev/null 2>&1; then
	cp "$W/p.c" "$W/pp.cc"
	g++ -std=gnu++11 -D_GNU_SOURCE -fsyntax-only -Wall -Werror -Wno-unused-function -I runtime -x c++ "$W/pp.cc" 2> "$W/cxx.err" || { echo "scopes: FAIL (as C++: $(head -c 300 "$W/cxx.err"))"; fail=1; }
fi
for f in tests/scopes/bad_*.hbnf; do
	k=$(basename "$f" .hbnf); want=$(head -1 "tests/scopes/$k.want")
	if "$CLI" "$f" --backend=c > /dev/null 2> "$W/$k.err"; then
		echo "scopes: FAIL ($k: accepted)"; fail=1
	elif ! grep -qF -- "$want" "$W/$k.err"; then
		echo "scopes: FAIL ($k: message was: $(head -c 300 "$W/$k.err"))"; fail=1
	fi
	n=$((n + 1))
done
for b in rust zig ada; do
	if "$CLI" tests/scopes/scopes.hbnf --backend=$b --package=Sc > /dev/null 2> "$W/b.err"; then
		echo "scopes: FAIL ($b generated a named scope)"; fail=1
	elif ! grep -qF 'only the C backend generates so far' "$W/b.err"; then
		echo "scopes: FAIL ($b: message was: $(head -c 300 "$W/b.err"))"; fail=1
	fi
	n=$((n + 1))
done
[ $fail = 0 ] || exit 1
echo "scopes: OK ($n results: namespaces, classes with bases, using, qualified lookup and a guess that gave up; the refusals)"
