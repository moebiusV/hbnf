#!/bin/sh
# The layouts of the Parser IR (ROADMAP 3.2, layouts/NAME/ir.hbnf):
#   1. layouts/NAME/ir.c in the tree is what scripts/gen-layouts.sh makes from the grammar;
#   2. every layout with no rewrite in it is the identity: the IR text of every grammar of the repository, read through it and printed again,
#      is the same text (the blank line `hbnf --backend=ir` prints at the end is not part of the tree).
#   HBNF=/path/to/hbnf sh tests/layout-ir.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0

HBNF=$CLI sh scripts/gen-layouts.sh "$W/gen" > /dev/null 2>&1 || { echo "layout-ir: FAIL (scripts/gen-layouts.sh)"; exit 1; }
for g in layouts/*/ir.hbnf; do
	n=$(basename "$(dirname "$g")")
	cmp -s "$W/gen/$n/ir.c" "layouts/$n/ir.c" || { echo "layout-ir: FAIL (layouts/$n/ir.c is not what $g makes: sh scripts/gen-layouts.sh)"; fail=1; }
done

cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Itests/bsdinc tests/layout/print.c cli/hbnf-layout.c cli/hbnf-layout-*.c -o "$W/print" 2> "$W/cc" || { echo "layout-ir: FAIL (cc)"; head -5 "$W/cc"; exit 1; }
total=0
same=0
names=
for g in layouts/*/ir.hbnf; do
	n=$(basename "$(dirname "$g")")
	grep -q '=>' "$g" && continue		# a layout with a rewrite is not the identity: it has tests of its own
	names="$names $n"
done
for f in $(git ls-files '*.hbnf' | sort); do
	"$CLI" "$f" --backend=ir > "$W/in" 2> /dev/null || continue
	for n in $names; do
		total=$((total+1))
		if "$W/print" "$n" < "$W/in" > "$W/out" 2> "$W/err" && [ "$(cat "$W/in")" = "$(cat "$W/out")" ]; then
			same=$((same+1))
		else
			echo "layout-ir: FAIL ($n changes the IR of $f: $(head -1 "$W/err"))"; fail=1
		fi
	done
done

# The layouts with a rewrite, on a sample whose answer is written here, and on the IR of every grammar: `nocompact` takes the word `partial`
# from the fields and changes nothing else; `nooverlay` leaves no `(alt`, and a text with none in it comes out as it went in.
cat > "$W/sample" <<'EOF'
(types
  (type b
    (struct
      (field c partial)
      (field d partial)
      (alt
        (field c))
      (alt
        (field d list))))
  (type e
    (list
      (struct
        (field f partial)
        (alt
          (field f))))))
EOF
cat > "$W/sample.nocompact" <<'EOF'
(types
  (type b
    (struct
      (field c)
      (field d)
      (alt
        (field c))
      (alt
        (field d list))))
  (type e
    (list
      (struct
        (field f)
        (alt
          (field f))))))
EOF
cat > "$W/sample.nooverlay" <<'EOF'
(types
  (type b
    (struct
      (field c partial)
      (field d partial)))
  (type e
    (list
      (struct
        (field f partial)))))
EOF
for n in nocompact nooverlay; do
	if "$W/print" "$n" < "$W/sample" > "$W/got" 2> "$W/err" && cmp -s "$W/got" "$W/sample.$n"; then
		total=$((total+1)); same=$((same+1))
	else
		echo "layout-ir: FAIL ($n on the sample: $(head -1 "$W/err"))"; diff "$W/sample.$n" "$W/got" | head -6; fail=1
	fi
done
rew=0
for f in $(git ls-files '*.hbnf' | sort); do
	"$CLI" "$f" --backend=ir > "$W/in" 2> /dev/null || continue
	rew=$((rew+1))
	sed 's/^\( *(\(field\|ref\) [^ ()]*\) partial)/\1)/' "$W/in" > "$W/want"
	if "$W/print" nocompact < "$W/in" > "$W/out" 2> "$W/err" && [ "$(cat "$W/want")" = "$(cat "$W/out")" ]; then :; else
		echo "layout-ir: FAIL (nocompact on $f: $(head -1 "$W/err"))"; fail=1
	fi
	if "$W/print" nooverlay < "$W/in" > "$W/out" 2> "$W/err" && ! grep -qE '^ *\(alt([ )]|$)' "$W/out" \
	   && { grep -qE '^ *\(alt([ )]|$)' "$W/in" || [ "$(cat "$W/in")" = "$(cat "$W/out")" ]; } && "$W/print" ast < "$W/out" > /dev/null 2>&1; then :; else
		echo "layout-ir: FAIL (nooverlay on $f: $(head -1 "$W/err"))"; fail=1
	fi
done
[ "$fail" = 0 ] && echo "layout-ir: OK ($same of $total IR texts come through the identity layouts unchanged; the layouts with a rewrite on a sample and on $rew more)"
exit $fail
