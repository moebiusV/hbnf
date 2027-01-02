#!/bin/sh
# The entry points that take a context of the caller's (parse_ctx_new, parse_ctx_text, parse_ctx_error, parse_ctx_free): they answer
# as parse_text does, one context serves one parse after another, parse_ctx_free gives everything back (the leak checker), and two
# threads with their own contexts and two parsers in one program do not meet (the thread checker).  No writable symbol of the
# engine's is left but hbnf_def, the context parse_text reads with.
#   HBNF=/path/to/hbnf sh tests/api.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
CC=${CC:-cc}
printf 'int main(void) { return 0; }\n' > "$W/probe.c"
ASAN="-fsanitize=address,undefined"; $CC $ASAN "$W/probe.c" -o "$W/probe" 2> /dev/null && "$W/probe" || { echo "api: SKIP (no address sanitizer)"; exit 0; }

# drive NAME GRAMMAR FILE...: the parser of GRAMMAR on the files
drive() {
	n=$1; g=$2; shift 2
	"$CLI" "$g" --backend=c > "$W/$n.c" 2> "$W/err" || { echo "api: FAIL ($n: generate: $(head -c 300 "$W/err"))"; fail=1; return; }
	root=$(sed -n 's/^{*static __attribute__((unused)) bool parse_ctx_text(hbnf_ctx \*x, const char \*text, size_t len, \(.*\) \*out);$/\1/p' "$W/$n.c")
	cat "$W/$n.c" tests/api/drive.c > "$W/$n-m.c"
	$CC $ASAN -g -std=gnu11 -D_GNU_SOURCE -Wall -Wextra -Wmissing-prototypes -Wno-unused-function -Wno-unused-parameter -Werror \
		-Iruntime -I"$(dirname "$g")" "-DOUT_T=$root" "$W/$n-m.c" runtime/hbnf_skalibs.c -o "$W/$n" 2> "$W/cc" \
		|| { echo "api: FAIL ($n: compile)"; grep -m5 error "$W/cc"; fail=1; return; }
	ASAN_OPTIONS=detect_leaks=1 "$W/$n" "$@" > "$W/out" 2>&1 || { echo "api: FAIL ($n)"; head -20 "$W/out"; fail=1; }
}

printf '{"a": 1,}' > "$W/bad.json"
drive json corpus/json/json.hbnf corpus/json/tests/good/*.json "$W/bad.json"
drive tape corpus/json/json-tape.hbnf corpus/json/tests/good/*.json "$W/bad.json"
i=0
while IFS="$(printf '\t')" read -r want input; do i=$((i + 1)); printf '%b' "$input" > "$W/m$i.txt"; done < tests/consequence/macros-cases.txt
drive rewrite tests/consequence/macros.hbnf "$W"/m*.txt

# out of memory: a text large enough that the arena and the buffers grow more than once
oom() {
	n=$1; g=$2; f=$3
	"$CLI" "$g" --backend=c > "$W/o-$n.c" 2> "$W/err" || { echo "api: FAIL (oom $n: generate)"; fail=1; return; }
	root=$(sed -n 's/^{*static __attribute__((unused)) bool parse_ctx_text(hbnf_ctx \*x, const char \*text, size_t len, \(.*\) \*out);$/\1/p' "$W/o-$n.c")
	cat "$W/o-$n.c" tests/api/oom.c > "$W/o-$n-m.c"
	$CC $ASAN -g -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -Iruntime -I"$(dirname "$g")" "-DOUT_T=$root" "$W/o-$n-m.c" \
		runtime/hbnf_skalibs.c -Wl,--wrap=malloc,--wrap=realloc,--wrap=mmap -o "$W/o-$n" 2> "$W/cc" || { echo "api: FAIL (oom $n: compile)"; grep -m5 error "$W/cc"; fail=1; return; }
	ASAN_OPTIONS=detect_leaks=1:allocator_may_return_null=1 "$W/o-$n" "$f" > "$W/out" 2>&1 || { echo "api: FAIL (oom $n)"; head -20 "$W/out"; fail=1; }
	[ -z "${OOM_COUNTS:-}" ] || echo "api: oom $n: $(tail -1 "$W/out")"
}
awk 'BEGIN { printf "["; for (i = 0; i < 4000; i++) printf "%s{\"k%d\": [\"a\\n\", %d, true]}", i ? "," : "", i, i; printf "]" }' > "$W/big.json"
oom json corpus/json/json.hbnf "$W/big.json"
oom tape corpus/json/json-tape.hbnf "$W/big.json"
awk 'BEGIN { printf "["; for (i = 0; i < 600000; i++) printf "%s1", i ? "," : ""; printf "]" }' > "$W/dense.json"   # the tape outgrows its room
oom dense corpus/json/json-tape.hbnf "$W/dense.json"
printf 'typedef int A; int B; (A) * 0; (B) * 0; (C) * 0;' > "$W/ctx.txt"   # context sets
oom ctx tests/context/ctx.hbnf "$W/ctx.txt"
oom js corpus/js/js.hbnf corpus/js/tests/good/arrow-functions.js          # the failures remembered
oom yaml corpus/yaml/yaml.hbnf corpus/yaml/tests/good/anchors.yaml        # frames (parameters worked out while parsing)
# --header: a program apart from the parser's file
"$CLI" corpus/json/json.hbnf --backend=c --header="$W/json.h" > "$W/hp.c" 2> "$W/err" &&
$CC -std=gnu11 -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-parameter -I"$W" -Iruntime "$W/hp.c" tests/api/header.c runtime/hbnf_skalibs.c \
	-o "$W/header" 2> "$W/cc" && "$W/header" > "$W/out" 2>&1 || { echo "api: FAIL (header)"; cat "$W/out" 2> /dev/null; grep -m5 error "$W/cc"; fail=1; }

# two parsers with their prefixes in one program, two threads
TSAN="-fsanitize=thread"
if $CC $TSAN "$W/probe.c" -o "$W/probe" 2> /dev/null && "$W/probe"; then
	"$CLI" corpus/json/json-tape.hbnf --backend=c --prefix=t_ > "$W/t.c" 2> "$W/err" && cat tests/api/shim-tape.c >> "$W/t.c" &&
	"$CLI" tests/consequence/macros.hbnf --backend=c --prefix=r_ > "$W/r.c" 2> "$W/err" && cat tests/api/shim-rewrite.c >> "$W/r.c" &&
	$CC $TSAN -g -std=gnu11 -D_GNU_SOURCE -Iruntime -Icorpus/json "$W/t.c" "$W/r.c" tests/api/threads.c runtime/hbnf_skalibs.c \
		-pthread -o "$W/threads" 2> "$W/cc" || { echo "api: FAIL (threads: build)"; grep -m5 error "$W/cc"; fail=1; }
	[ ! -x "$W/threads" ] || "$W/threads" > "$W/out" 2>&1 || { echo "api: FAIL (threads)"; head -30 "$W/out"; fail=1; }
else
	echo "api: threads SKIP (no thread sanitizer)"
fi

# the engine's writable symbols: hbnf_def alone
$CC -c -std=gnu11 -O1 -fno-pic -Iruntime -Icorpus/json "$W/tape.c" -o "$W/tape.o" 2> /dev/null &&
$CC -c -std=gnu11 -O1 -fno-pic -Iruntime "$W/rewrite.c" -o "$W/rewrite.o" 2> /dev/null || { echo "api: FAIL (symbols: compile)"; fail=1; }
for o in "$W/tape.o" "$W/rewrite.o"; do
	left=$(nm "$o" | awk '$2 ~ /^[bBdDgGsScC]$/ && $3 != "hbnf_def" { print $3 }')
	[ -z "$left" ] || { echo "api: FAIL (writable: $left)"; fail=1; }
done
[ "$fail" = 0 ] && echo "api: PASS"
exit $fail
