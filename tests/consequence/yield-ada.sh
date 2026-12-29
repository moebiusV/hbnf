# `->` in the Ada backend: sourced by tests/consequence.sh after tree-ada.sh, whose ada_in and ada_ok it uses.
# the grammars below are generated as Ada, built with tests/consequence/yield-driver.adb, and every case of
# their cases is run.  The inputs are files, as the compile may be in a container.
if [ -n "$ada_ok" ]; then
  for yn in yield-plain yield-param yield-each yield-deep yield-nest yield-reread yield-kept yield-free mixed; do
	d=$W/$yn-ada; mkdir -p "$d"
	"$CLI" tests/consequence/$yn.hbnf --backend=ada --package=Yp > "$d/yp.ada" 2> "$d/err" \
		|| { echo "consequence: FAIL ($yn does not generate for Ada: $(head -c 300 "$d/err"))"; fail=1; }
	cp tests/consequence/yield-driver.adb "$d/"
	n=0
	while IFS="$(printf '\t')" read -r input want; do
		n=$((n + 1))
		input=$(printf '%b_' "$input")
		printf '%s' "${input%_}" > "$d/in$n"
		printf '%b' "$want" > "$d/want$n"
	done < tests/consequence/$yn-cases.txt
	cat > "$d/run.sh" <<'EOS'
i=1
while [ -f "in$i" ]; do
	x=$(cat "in$i"; echo _)
	./m "${x%_}" > "got$i"
	i=$((i + 1))
done
EOS
	if ada_in "$d" "gnatchop -w yp.ada > /dev/null 2>&1 && gnatmake -q -gnat2022 -gnatws yield-driver.adb -o m" > "$d/cc.txt" 2>&1; then
		ada_in "$d" "sh run.sh" 2> "$d/run.err"
		i=1
		while [ "$i" -le "$n" ]; do
			total=$((total + 1))
			cmp -s "$d/want$i" "$d/got$i" || { echo "consequence: FAIL ($yn Ada [$(cat "$d/in$i")]: yields [$(cat "$d/got$i")])"; fail=1; }
			i=$((i + 1))
		done
	else
		echo "consequence: FAIL ($yn: the Ada does not compile: $(head -c 300 "$d/cc.txt"))"; fail=1
	fi
  done
fi
