#!/bin/sh
# practices.sh SCOPE_BIN [RULE...]  (DIALECT=elisp|cl|racket: the cases of tests/practices-DIALECT and the rules of practices-DIALECT.rules, the linter told by LINT_DIALECT)  (PAT=BIN: the linter of scheme-pat.hbnf, for the rules of practices.pat): run sift's cases of the rules (default: those of practices.rules) against the scope linter; prints the failures and a count.
#   (from the repository root; the binary is made by: sh corpus/lisp/build.sh corpus/lisp/scheme-scope.hbnf BIN lint.c)
bin=$1; shift
d=corpus/lisp/tests
dia=${DIALECT:-scheme}; export LINT_DIALECT=$dia
suf=; [ $dia = scheme ] || suf=-$dia
rules=${*:-$(cat $d/practices$suf.rules 2> /dev/null)}
f=0; n=0; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
for r in $rules; do
	b0=$bin; case " $(tr "\n" " " < $d/practices.pat) " in *" $r "*) b0=${PAT:-$bin} ;; esac
	name=$(echo "$r" | sed 's/needless-let-star/needless-let*/')
	pat=$(echo "$name" | sed 's/[*]/[*]/')
	for i in $d/practices$suf/$r-[0-9]*.scm; do
		[ -f "$i" ] || continue
		b=${i%.scm}; grep -qx "$dia/$(basename "$b")" $d/practices.known 2> /dev/null && continue   # a known hole, listed until it is filled
		n=$((n + 1))
		if [ -f "$b.fixed" ]; then
			LINT_OPTIONS="$(tr "\n" " " < "$b.opts" 2> /dev/null)" SC_ONLY=$name "$b0" "$i" --fix 2> /dev/null | cmp -s - "$b.fixed" || { echo "FAIL $(basename "$b"): the fixed text differs"; f=$((f + 1)); }
		else
			LINT_OPTIONS="$(tr "\n" " " < "$b.opts" 2> /dev/null)" "$b0" "$i" 2>&1 > /dev/null | awk -F'[: ]+' -v r="$pat" '$3 ~ "^" r "$" { print $1, $2 }' | sort -n > "$t/got"
			sort -n "$b.expect" > "$t/want"
			cmp -s "$t/got" "$t/want" || { echo "FAIL $(basename "$b"): got [$(tr '\n' ';' < "$t/got")] want [$(tr '\n' ';' < "$t/want")]"; f=$((f + 1)); }
		fi
	done
done
echo "practices: $n cases, $f failing"
[ $f = 0 ]
