#!/bin/sh
# A parse grows with its input, not with 2^depth: each case below is a shape nested to depth n, 2n and 4n, and the CPU time of the deepest
# must stay within 8 times that of the shallowest (times under 5 ms count as 5 ms).  Alternatives that each read the same nested thing again
# double the time at every level, and do not finish.
#   HBNF=/path/to/hbnf sh tests/scaling.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
command -v cc > /dev/null 2>&1 || { echo "scaling: SKIP (no C compiler)"; exit 0; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0; n=0
N=12

# build GRAMMAR ROOT: a program at $W/p that parses the file it is given and says how long that took
build() {
	"$CLI" "$1" --root="$2" --backend=c > "$W/p.c" 2> "$W/err" || { echo "scaling: FAIL ($1 does not generate: $(head -c 200 "$W/err"))"; return 1; }
	root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/p.c")
	cat >> "$W/p.c" <<-EOC
	#include <time.h>
	int main(int argc, char **argv) {
	    static char buf[1 << 20];
	    FILE *f = fopen(argv[argc - 1], "rb"); if (!f) return 2;
	    size_t n = fread(buf, 1, sizeof buf - 1, f); buf[n] = 0; fclose(f);
	    $root out; char err[512]; size_t l = 0, c = 0;
	    clock_t t = clock();
	    bool ok = parse_text(buf, &out, err, sizeof err, &l, &c);
	    printf("%s %ld\n", ok ? "OK" : "REJECT", (long)((clock() - t) * 1000 / CLOCKS_PER_SEC));
	    return 0;
	}
	EOC
	cc -O2 -std=gnu99 -D_XOPEN_SOURCE=700 "$W/p.c" -o "$W/p" $HBNF_RT 2> "$W/cc" || { echo "scaling: FAIL ($1: $(grep -m1 error "$W/cc" | cut -c1-160))"; return 1; }
}

rep() { i=0; r=; while [ $i -lt "$2" ]; do r=$r$1; i=$((i + 1)); done; printf '%s' "$r"; }

# shape NAME WANTED BEFORE OPEN MIDDLE CLOSE AFTER: WANTED is OK or REJECT
shape() {
	n=$((n + 1)); first=
	for d in $N $((N * 2)) $((N * 4)); do
		printf '%s%s%s%s%s\n' "$3" "$(rep "$4" $d)" "$5" "$(rep "$6" $d)" "$7" > "$W/in"
		out=$(timeout 20 "$W/p" "$W/in") || { echo "scaling: FAIL ($1, depth $d: no answer in 20 s)"; fail=1; return; }
		[ "${out% *}" = "$2" ] || { echo "scaling: FAIL ($1, depth $d: ${out% *}, wanted $2)"; fail=1; return; }
		ms=${out#* }; [ "$ms" -ge 5 ] || ms=5
		[ -n "$first" ] || first=$ms
	done
	[ "$ms" -le $((first * 8)) ] || { echo "scaling: FAIL ($1: $first ms at depth $N, $ms ms at depth $((N * 4)))"; fail=1; }
}

if build corpus/yaml/yaml.hbnf yaml; then
	shape 'yaml flow sequences'          OK     'a: ' '['    ''  ']' ''
	shape 'yaml flow mappings'           OK     'a: ' '{k: ' 'v' '}' ''
	shape 'yaml sequences in mappings'   OK     'a: ' '[{k: ' 'v' '}]' ''
	shape 'yaml keys that are sequences' OK     'a: [' '['   'k' ']: v' ']'
	shape 'yaml unclosed sequences'      REJECT 'a: ' '['    ''  '' ''
	shape 'yaml unclosed mappings'       REJECT 'a: ' '{k: ' ''  '' ''
else
	fail=1
fi
if build corpus/yaml/yaml-tape.hbnf yaml; then
	shape 'yaml-tape flow sequences'          OK     'a: ' '['    ''  ']' ''
	shape 'yaml-tape sequences in mappings'   OK     'a: ' '[{k: ' 'v' '}]' ''
	shape 'yaml-tape unclosed sequences'      REJECT 'a: ' '['    ''  '' ''
else
	fail=1
fi
# A grammar that is exponential by construction (`e` and `f` are the same rule, so each level is tried twice) is stopped by the step budget
printf 'whitespace ws\nprefix none\ndoc = e\ne = "(" e "!" | "(" f "?" | int\nf = e\nws = *" "\n' > "$W/exp.hbnf"
if build "$W/exp.hbnf" doc; then
	printf '%s1%s' "$(rep '(' 60)" "$(rep '?' 60)" > "$W/in"
	got=$(timeout 60 "$W/p" "$W/in")
	case $got in "REJECT "*) n=$((n + 1)) ;; *) echo "scaling: FAIL (the step budget: wanted REJECT, got ${got:-no answer in 60 s})"; fail=1 ;; esac
else
	fail=1
fi
[ $fail = 0 ] && echo "scaling: ok ($n shapes)"
exit $fail
