#!/bin/sh
# `layout tape` (RFCPLAN.md step 17): a plain grammar, with no %emit in it, makes a parser that writes a
# flat tape instead of building the tree.  (1) The exact tape of a small JSON document.  (2) The tape of
# every good JSON document of the corpus has the objects, arrays, members, strings, numbers and literals
# Python finds, and the bad ones are refused.  (3) TOML and YAML: the tape parsers accept and refuse what
# the plain ones do (tests/toml-diff.sh against tomllib; the YAML test suite).  (4) The directive in a
# grammar, and --layout= with something else, are read as they should be.  (5) `layout tailq`.
#   HBNF=/path/to/hbnf sh tests/layout.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0

"$CLI" corpus/json/json.hbnf --backend=c --layout=tape > "$W/j.c" 2> "$W/j.err" \
	|| { echo "layout: FAIL (json: $(head -c 300 "$W/j.err"))"; fail=1; }
cat "$W/j.c" tests/layout/dump.c > "$W/jm.c"
${CC:-cc} $HBNF_RT -O1 -std=gnu11 -Wall -Werror -Wno-unused-function -D_GNU_SOURCE -Iruntime -DOUT_T=json_t -o "$W/j" "$W/jm.c" 2> "$W/cc.err" \
	|| { echo "layout: FAIL (json does not compile: $(head -c 300 "$W/cc.err"))"; fail=1; }
if [ -x "$W/j" ]; then
	"$W/j" tests/layout/small.json > "$W/small.out"
	cmp -s "$W/small.out" tests/layout/small.expected \
		|| { echo "layout: FAIL (the tape of small.json is not the expected one)"; diff "$W/small.out" tests/layout/small.expected | head -6; fail=1; }
	python3 tests/layout/json-counts.py corpus/json/tests "$W/j" > "$W/counts.out" 2>&1 \
		|| { echo "layout: FAIL (json counts: $(head -c 300 "$W/counts.out"))"; fail=1; }
fi

# YAML: the exact tape of a small document (the `flat` rules write no node, the blanks and quotes are hidden,
# a scalar over several lines is one entry), as the hand-written tape has it
"$CLI" corpus/yaml/yaml.hbnf --backend=c --root=yaml --layout=tape > "$W/y.c" 2> "$W/y.err" \
	|| { echo "layout: FAIL (yaml: $(head -c 300 "$W/y.err"))"; fail=1; }
cat "$W/y.c" tests/layout/dump.c > "$W/ym.c"
${CC:-cc} $HBNF_RT -O1 -std=gnu11 -Wall -Werror -Wno-unused-function -D_GNU_SOURCE -Iruntime -DOUT_T=yaml_t -o "$W/yd" "$W/ym.c" 2> "$W/cc.err" \
	|| { echo "layout: FAIL (yaml does not compile: $(head -c 300 "$W/cc.err"))"; fail=1; }
if [ -x "$W/yd" ]; then
	"$W/yd" tests/layout/small.yaml > "$W/small-yaml.out"
	cmp -s "$W/small-yaml.out" tests/layout/small-yaml.expected \
		|| { echo "layout: FAIL (the tape of small.yaml is not the expected one)"; diff "$W/small-yaml.out" tests/layout/small-yaml.expected | head -6; fail=1; }
fi

HBNF_FLAGS=--layout=tape HBNF="$CLI" sh tests/toml-diff.sh 300 1 > "$W/toml.out" 2>&1 \
	|| { echo "layout: FAIL (toml: $(tail -2 "$W/toml.out" | head -c 300))"; fail=1; }
Y=${YAML_TEST_SUITE:-bench/cache/yaml-test-suite}
if [ -d "$Y" ]; then
	HBNF_FLAGS=--layout=tape YAML_TEST_SUITE="$Y" HBNF="$CLI" sh tests/yaml-suite.sh > "$W/yaml.out" 2>&1 \
		|| { echo "layout: FAIL (yaml: $(tail -2 "$W/yaml.out" | head -c 300))"; fail=1; }
fi

# the directive in a grammar does what the flag does; a layout that is not one is refused
printf 'layout tape\nprefix none\nwhitespace none\ntop = "(" *( top ) ")"\n' > "$W/d.hbnf"
"$CLI" "$W/d.hbnf" --backend=c 2> "$W/d.err" | grep -q 'tape_open' \
	|| { echo "layout: FAIL (the layout directive does not make a tape)"; fail=1; }
"$CLI" "$W/d.hbnf" --backend=c --layout=ast 2> "$W/d.err" | grep -q 'tape_open' \
	&& { echo "layout: FAIL (--layout=ast does not win over the directive)"; fail=1; }
# the C grammar as a tape: it uses the typedef context (`identifier in types`) and recursion through its
# rules, and must accept every file of corpus/c/tests/good and refuse every file of corpus/c/tests/bad,
# as the tree parser does (tests/c.sh)
"$CLI" corpus/c/c11.hbnf --backend=c --layout=tape > "$W/c11t.c" 2> "$W/c11t.err" \
	|| { echo "layout: FAIL (the C grammar as a tape does not generate: $(head -c 300 "$W/c11t.err"))"; fail=1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/c11t.c")
cat "$W/c11t.c" corpus/c/check.c > "$W/c11tm.c"
if ${CC:-cc} $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$root" -Iruntime -Itests/bsdinc "$W/c11tm.c" -o "$W/c11tcheck" 2> "$W/cc.err"; then
	for kind in good bad; do
		for f in corpus/c/tests/$kind/*.c; do
			got=$("$W/c11tcheck" "$f" | cut -d' ' -f1); want=ok; [ $kind = bad ] && want=bad
			[ "$got" = "$want" ] || { echo "layout: FAIL (the C grammar as a tape: $f is a $kind file and the parser says $got)"; fail=1; }
		done
	done
else
	echo "layout: FAIL (the C grammar as a tape does not compile: $(head -c 300 "$W/cc.err"))"; fail=1
fi
# layout tailq is a directory of layouts/ (layouts/tailq/layout.hbnf): its operations and its prologue.
# The directive and the flag make the same parser, it makes TAILQ lists and compiles against <sys/queue.h>
# (tests/bsdinc has OpenBSD's own header, where the libc has none), and a grammar's own layout_ops specialises it
"$CLI" tests/layout/tailq.hbnf --backend=c > "$W/tl.c" 2> "$W/tl.err" \
	&& "$CLI" tests/layout/tailq-plain.hbnf --backend=c --layout=tailq > "$W/tf.c" 2> "$W/tf.err" \
	|| { echo "layout: FAIL (tailq: $(head -c 300 "$W/tl.err" "$W/tf.err"))"; fail=1; }
cmp -s "$W/tl.c" "$W/tf.c" || { echo "layout: FAIL (layout tailq and --layout=tailq make different parsers)"; fail=1; }
grep -q 'TAILQ_INSERT_TAIL' "$W/tl.c" || { echo "layout: FAIL (layout tailq does not make TAILQ lists)"; fail=1; }
${CC:-cc} -std=gnu11 -Wall -Werror -Wno-unused-function -I runtime -Itests/bsdinc -c -o "$W/tl.o" "$W/tl.c" 2> "$W/cc.err" \
	|| { echo "layout: FAIL (tailq does not compile: $(head -c 300 "$W/cc.err"))"; fail=1; }
"$CLI" tests/layout/tailq-special.hbnf --backend=c > "$W/ts.c" 2> "$W/ts.err" \
	|| { echo "layout: FAIL (tailq special: $(head -c 300 "$W/ts.err"))"; fail=1; }
grep -q 'MYINIT' "$W/ts.c" && ! grep -q 'TAILQ_INIT(&head)' "$W/ts.c" && grep -q 'TAILQ_INSERT_TAIL' "$W/ts.c" \
	|| { echo "layout: FAIL (a grammar's layout_ops does not specialise layout tailq)"; fail=1; }
printf 'prefix none\nlayout nonesuch\ntop = "a"\n' > "$W/n.hbnf"
"$CLI" "$W/n.hbnf" --backend=c 2>&1 >/dev/null | grep -q 'no file nonesuch/layout.hbnf' \
	|| { echo "layout: FAIL (an unknown layout is not refused with the file it wanted)"; fail=1; }
# layout rb: the list is OpenBSD's red-black tree in the order of the key, a repeated key is dropped, and
# the walk, with the real RB_FOREACH, is `sort -u`.
"$CLI" tests/layout/rb.hbnf --backend=c > "$W/rb.c" 2> "$W/rb.err" \
	|| { echo "layout: FAIL (rb does not generate: $(head -c 300 "$W/rb.err"))"; fail=1; }
cat "$W/rb.c" tests/layout/rb-main.c > "$W/rbm.c"
${CC:-cc} $HBNF_RT -std=gnu11 -Wall -Werror -Wno-unused-function -Ilayouts/rb -o "$W/rbm" "$W/rbm.c" 2> "$W/cc.err" \
	|| { echo "layout: FAIL (rb does not compile: $(head -c 300 "$W/cc.err"))"; fail=1; }
if [ -x "$W/rbm" ]; then
	words=$(awk 'BEGIN { srand(5); for (i = 0; i < 4000; i++) printf "w%d ", int(rand() * 700) }')
	printf '( %s)' "$words" | "$W/rbm" > "$W/rb.got"
	printf '%s\n' $words | LC_ALL=C sort -u > "$W/rb.want"
	cmp -s "$W/rb.got" "$W/rb.want" || { echo "layout: FAIL (rb does not walk the words in order, once each)"; fail=1; }
	printf '( )' | "$W/rbm" | cmp -s - /dev/null || { echo "layout: FAIL (rb: an empty list is not empty)"; fail=1; }
fi
# the same grammar with each of the options that write more code over the lists (string fields are
# plain pointers without the views): all must compile
for fl in "--ast --ast-tools" --writer --compare --idref --parents --no-compact; do
	"$CLI" tests/layout/rb.hbnf --backend=c $fl > "$W/rbf.c" 2> "$W/rbf.err" \
		&& ${CC:-cc} -std=gnu11 -Wall -Werror -Wno-unused-function -I runtime -Ilayouts/rb -c -o "$W/rbf.o" "$W/rbf.c" 2> "$W/cc.err" \
		|| { echo "layout: FAIL (rb with $fl: $(head -c 300 "$W/rbf.err" "$W/cc.err"))"; fail=1; }
done
printf 'prefix none\nlayout rb\ntop = "(" *( word ) ")"\n' > "$W/nokey.hbnf"
"$CLI" "$W/nokey.hbnf" --backend=c 2>&1 >/dev/null | grep -q 'gives no key' \
	|| { echo "layout: FAIL (rb with no key is not refused with how to give one)"; fail=1; }

# a lookahead over a rule that writes entries (items 17 and 63): the tape holds what is read and nothing of the trial
"$CLI" tests/layout/look-writes.hbnf --backend=c --layout=tape > "$W/lw.c" 2> "$W/lw.err" \
	|| { echo "layout: FAIL (look-writes: $(head -c 300 "$W/lw.err"))"; fail=1; }
if [ -s "$W/lw.c" ]; then
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/lw.c")
	cat "$W/lw.c" tests/layout/dump.c > "$W/lwm.c"
	${CC:-cc} $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -Iruntime "-DOUT_T=$root" "$W/lwm.c" -o "$W/lw" 2> "$W/cc.err" \
		|| { echo "layout: FAIL (look-writes does not compile: $(head -c 300 "$W/cc.err"))"; fail=1; }
	if [ -x "$W/lw" ]; then
		printf 'a1a2a3!' > "$W/lw.txt"
		[ "$("$W/lw" "$W/lw.txt" | tr '\n' ' ')" = "tape doc int 1 int 2 int 3 " ] \
			|| { echo "layout: FAIL (look-writes: the tape of a1a2a3! is not the entries of what was read: $("$W/lw" "$W/lw.txt" | tr '\n' ' '))"; fail=1; }
	fi
fi

[ $fail = 0 ] && echo "layout: OK (a tape from the plain grammars of JSON, TOML and YAML; tailq; rb; C as a tape)"
exit $fail
