#!/bin/sh
# The RFC corpus (corpus/rfc/): each snippet is <id>.bnf, the RFC's text as
# published, and <id>.hbnf, the form hbnf compiles (<id>.md says what changed
# and why).  For every <id>.vectors/<RULE>.accept and .reject, <id>.hbnf is
# generated with --root=RULE and every input line must parse (.accept) or not
# (.reject).
#
# A vector is one line, read with printf's %b: `\r`, `\n`, `\t` and `\NNN` are
# the characters, `\\` a backslash, and an empty line is the empty input.
#
# Every rule runs in C.  The rules listed in corpus/rfc/headline.txt (one `<id>
# <RULE>` per line) run in Ada, Rust and Zig as well.
#   HBNF=/path/to/hbnf sh tests/rfc.sh      (default ./hbnf)
#   RFC_ONLY=rfc3986-1 sh tests/rfc.sh      (one snippet)
#   RFC_QUICK=1 sh tests/rfc.sh             (only the headline rules; what e2e.sh runs)
#
# The rules listed in corpus/rfc/<id>.verbatim are also run on the RFC's own
# text, <id>.bnf, with --abnf: it must give the same answers.
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
T=tests/schema
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
rc=0
ALL="${RFC_BACKENDS:-c ada rust zig}"
BACKENDS=c
want() { case " $BACKENDS " in *" $1 "*) return 0 ;; esac; return 1; }
. tests/suite.sh

# vectors FILE PREFIX: one file per line, named PREFIX<n>.txt; prints the names.
vectors() {
	n=0
	[ -f "$1" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		printf '%b' "$line" > "$2$n.txt"
		printf '%s ' "$2$n.txt"
	done < "$1"
}

for hb in corpus/rfc/${RFC_ONLY:-rfc*}.hbnf; do
	[ -f "$hb" ] || continue
	r=$(basename "$hb" .hbnf)
	vdir=corpus/rfc/$r.vectors
	for af in "$vdir"/*.accept; do
		[ -f "$af" ] || continue
		rule=$(basename "$af" .accept)
		mkdir -p "$W/$r/$rule"
		ACCEPT=$(vectors "$af" "$W/$r/$rule/a")
		REJECT=$(vectors "$vdir/$rule.reject" "$W/$r/$rule/r")
		BACKENDS=c
		if grep -qx "$r $rule" corpus/rfc/headline.txt 2> /dev/null; then
			BACKENDS=$ALL
		elif [ -n "${RFC_QUICK:-}" ]; then
			continue
		fi
		suite "$r $rule" "$hb" "$rule"
		#  The RFC's own text, read as RFC 5234 reads it, must give the same
		#  answers wherever it compiles at all (`<id>.md` says where it does
		#  not and why).
		if [ -f "corpus/rfc/$r.verbatim" ] && grep -qx "$rule" "corpus/rfc/$r.verbatim"; then
			REAL_CLI=$CLI
			printf '#!/bin/sh\nexec %s "$@" --abnf\n' "$REAL_CLI" > "$W/abnf-cli"
			chmod +x "$W/abnf-cli"
			CLI="$W/abnf-cli" suite "$r $rule (verbatim)" "corpus/rfc/$r.bnf" "$rule"
		fi
	done
done
exit $rc
