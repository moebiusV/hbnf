#!/bin/sh
# The parser hbnf writes is strict C17: every grammar of corpus/ and grammars/ whose parser compiles at all compiles with
# -std=c17 -pedantic -Werror, under gcc and clang and under clang's Microsoft mode, except those named below, whose own C (the code
# in the grammar or a file it includes) is not.  -Woverlength-strings is off: a grammar's own tables may be long.  The program asks
# for the system's functions (-D_XOPEN_SOURCE=700, as tests/std.sh does): the parser defines no feature-test macro.
#   HBNF=/path/to/hbnf sh tests/strict.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
# grammar: what of its own is not strict C
OWN='corpus/lisp/lisp-fmt.hbnf corpus/lisp/scheme-act.hbnf corpus/lisp/scheme-index.hbnf corpus/lisp/scheme-scope.hbnf corpus/xml/xml.hbnf'
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
compilers=
for cc in gcc clang; do command -v $cc > /dev/null 2>&1 && compilers="$compilers $cc"; done
[ -n "$compilers" ] || { echo "strict: SKIP (no C compiler)"; exit 0; }
command -v clang > /dev/null 2>&1 || echo "strict: SKIP clang and its Microsoft mode (not installed)"

one() {   # GRAMMAR: a line for each way it fails
	t=$W/$(echo "$1" | tr / _).c
	"$CLI" "$1" --backend=c > "$t" 2> /dev/null || return 0   # another backend's grammar
	d=$(dirname "$1")
	for cc in $compilers; do
		flags="-D_XOPEN_SOURCE=700 -std=c17 -pedantic -Werror -Wno-overlength-strings -fsyntax-only -Iruntime -I$d"
		$cc $flags "$t" 2> "$t.err" && continue
		$cc -std=gnu11 -fsyntax-only -Iruntime -I"$d" "$t" 2> /dev/null || return 0   # needs a header of its own
		echo "$1 ($cc): $(grep -m1 -E 'error:' "$t.err" | cut -c1-200)"
		return 0
	done
	case " $compilers " in *" clang "*)
		# its math.h in that mode says HUGE_VAL is out of range
		clang -fms-compatibility -fms-extensions -D_XOPEN_SOURCE=700 -std=c17 -pedantic -Werror -Wno-overlength-strings -Wno-literal-range -fsyntax-only -Iruntime -I"$d" "$t" 2> "$t.err" ||
			echo "$1 (clang -fms-compatibility): $(grep -m1 -E 'error:' "$t.err" | cut -c1-200)" ;;
	esac
}

n=0; jobs=$(getconf _NPROCESSORS_ONLN 2> /dev/null || echo 2); i=0
for g in $(git ls-files 'corpus/*.hbnf' 'grammars/*.hbnf'); do
	case " $OWN " in *" $g "*) continue ;; esac
	n=$((n + 1))
	one "$g" > "$W/$n.bad" &
	i=$((i + 1)); [ "$i" -lt "$jobs" ] || { wait; i=0; }
done
wait
bad=$(cat "$W"/*.bad)
if [ -n "$bad" ]; then
	echo "strict: FAIL"
	echo "$bad" | head -20
	exit 1
fi
echo "strict: OK ($n grammars, strict C17 with:$compilers)"
