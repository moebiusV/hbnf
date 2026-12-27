#!/bin/sh
# Macros expand to what a hand-expanded config says: pfctl's parser, with the
# generated deep compare (--compare), finds tests/compare/macros.conf and
# expanded.conf equal rule by rule, and different.conf not.
#   HBNF=/path/to/hbnf sh tests/compare.sh     (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
"$CLI" grammars/obconf_pfctl.hbnf --backend=c --compare > "$W/pf.c" || { echo "compare: FAIL (generate)"; exit 1; }
cat "$W/pf.c" tests/compare/main.c > "$W/cmp.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function -Itests/bsdinc "$W/cmp.c" -o "$W/cmp" || { echo "compare: FAIL (compile)"; exit 1; }
if ! out=$("$W/cmp" tests/compare/macros.conf tests/compare/expanded.conf); then
	echo "compare: FAIL (macros.conf vs expanded.conf: $out)"; exit 1
fi
if "$W/cmp" tests/compare/expanded.conf tests/compare/different.conf >/dev/null; then
	echo "compare: FAIL (different.conf compared equal)"; exit 1
fi
echo "compare: OK ($out; different.conf differs)"
