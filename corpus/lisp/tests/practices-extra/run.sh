#!/bin/sh
# run.sh BIN: the cases of this directory (sift has none for them), RULE-NN.scm with RULE-NN.expect (LINE COLUMN of each warning of RULE);
#   the cases in project/ are run with LINT_FILE set, so that the libraries of the files beside them (project/lib) are known: from the repository root,
#   sh corpus/lisp/tests/practices-extra/run.sh BIN
bin=$1; d=$(dirname "$0"); f=0; n=0
for e in "$d"/*.expect "$d"/project/*.expect; do
	b=${e%.expect}; r=$(basename "$b" | sed 's/-[0-9]*$//'); n=$((n + 1))
	got=$(LINT_DIALECT=scheme LINT_FILE=$b.scm "$bin" "$b.scm" 2>&1 > /dev/null | awk -F'[: ]+' -v r="$r" '$3 == r { print $1, $2 }')
	[ "$got" = "$(cat "$e")" ] || { echo "FAIL $(basename "$b"): got [$got]"; f=$((f + 1)); }
done
echo "practices-extra: $n cases, $f failing"
[ $f = 0 ]
