#!/bin/sh
# Parsers of the corpus, built with the given CFLAGS (sanitizers, a static PIE) and run over their good and bad files: every good one
# is accepted, every bad one refused, and no run dies.
#   CFLAGS='-O1 -fsanitize=address,undefined' sh scripts/ci-smoke.sh
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}"   # a tree is the caller's until the process ends
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
# run NAME ROOT
run() {
	name=$1
	"${HBNF:-./hbnf}" "corpus/$name/$name.hbnf" ${2:+--root=$2} --backend=c > "$W/p.c" 2> "$W/err" || { echo "smoke: FAIL ($name does not generate: $(head -c 200 "$W/err"))"; fail=1; return; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
	cat >> "$W/p.c" <<-EOC
	int main(int argc, char **argv) {
	    static char buf[1 << 20];
	    FILE *f = fopen(argv[argc - 1], "rb"); if (!f) return 2;
	    size_t n = fread(buf, 1, sizeof buf - 1, f); buf[n] = 0; fclose(f);
	    $root out; char err[512]; size_t l = 0, c = 0;
	    return parse_text(buf, &out, err, sizeof err, &l, &c) ? 0 : 1;
	}
	EOC
	# shellcheck disable=SC2086
	${CC:-cc} ${CFLAGS:--O2} -std=gnu11 "$W/p.c" -o "$W/p" -Iruntime runtime/hbnf_skalibs.c ${LDFLAGS:-} 2> "$W/cc" || { echo "smoke: FAIL ($name: $(grep -m1 error "$W/cc"))"; fail=1; return; }
	n=0
	for kind in good bad; do
		want=0; [ $kind = good ] || want=1
		for f in corpus/$name/tests/$kind/*; do
			[ -f "$f" ] || { echo "smoke: FAIL ($name has no $kind files)"; fail=1; continue; }
			"$W/p" "$f" > "$W/out" 2>&1; got=$?
			[ $got = $want ] || { echo "smoke: FAIL ($f: status $got, wanted $want)"; head -5 "$W/out"; fail=1; }
			n=$((n + 1))
		done
	done
	echo "smoke: $name read $n files"
}
run json
run yaml yaml
run toml
[ $fail = 0 ] && echo "smoke: ok"
exit $fail
