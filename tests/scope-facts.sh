#!/bin/sh
# Counting facts (`=> tag.attr += K`, `=> tag.attr -= K`, `%where (tag.attr <op> K)`),
# scope exit enumeration (`%exit(ctx as N [where N.attr <op> K]) { ... } | %action | %where`),
# and committed `%scope` exit preserving outer-scope facts/counters while isolating
# local/shadowed bindings and rolling back failed speculative PEG branches.
#   HBNF=/path/to/hbnf sh tests/scope-facts.sh      (default ./hbnf)
. "$(dirname "$0")/have.sh"
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0

cat > "$W/decl.hbnf" <<'EOF'
context bound
program = %scope *stmt %exit(bound as N) %where (N.uses >= 1)
stmt = "{" %scope *stmt %exit(bound as N) %where (N.uses >= 1) "}"
     / "let" word as N ";" => bound += N
     / "use" word in bound as N ";" => N.uses += 1
     / "drop" word in bound as N ";" => N.uses -= 1
     / "once" word in bound as N ";" %where (N.uses == 1)
     / bump_try "="
     / "tryfail" word in bound as N ";" "!"
bump_try = "tryfail" word in bound as N ";" => N.uses += 1
EOF

mkdir -p "$W/cases"
i=0
add_case() {
	want=$1; input=$2
	i=$((i + 1))
	printf '%s' "$input" > "$W/cases/c$i.txt"
	echo "$want" > "$W/cases/c$i.want"
}

add_case ok   "let x; use x;"
add_case bad  "let x;"
add_case ok   "let x; { use x; }"
add_case bad  "let x; { let y; use y; }"
add_case bad  "let x; use x; { let x; } once x;"
add_case ok   "let x; use x; { let x; use x; } once x;"
add_case ok   "let x; use x; { let x; use x; use x; } once x;"
add_case bad  "let x; { use x; use x; } once x;"
add_case bad  "{ let y; use y; } { let y; }"
add_case ok   "{ let y; use y; } { let y; use y; } let x; use x;"
add_case ok   "let x; use x; use x; drop x; once x;"
add_case bad  "let x; use x; drop x;"
add_case ok   "let x; use x; tryfail x; ! once x;"
add_case bad  "let x; tryfail x; !"
add_case ok   "let a; let b; use a; use b;"
add_case bad  "let a; let b; use a;"
nc=$i

# Check Zig generation cleanly (and run if zig binary is installed)
mkdir -p "$W/zig"
if "$CLI" "$W/decl.hbnf" --backend=zig > "$W/zig/p.zig" 2> "$W/zig/err"; then
	if grep -q "cx_fact_inc" "$W/zig/p.zig" && grep -q "cx_fact_count" "$W/zig/p.zig" \
	   && grep -q "cx_scope_end" "$W/zig/p.zig" && grep -q "cx_scope_names" "$W/zig/p.zig"; then
		:
	else
		echo "scope-facts: FAIL (zig generated code missing expected helpers)"
		fail=1
	fi
else
	echo "scope-facts: FAIL (zig codegen failed: $(head -c 300 "$W/zig/err"))"
	fail=1
fi

LIST="c rust ada"
if have zig; then
	LIST="$LIST zig"
fi

n_ok=0
for b in $LIST; do
	d=$W/run-$b; mkdir -p "$d"
	case $b in
	c)    command -v cc > /dev/null 2>&1 || continue ;;
	rust) have rustc || continue ;;
	ada)  have gnatmake || continue ;;
	zig)  have zig || continue ;;
	esac
	if [ "$b" = ada ]; then
		"$CLI" "$W/decl.hbnf" --backend=ada --package=Sf > "$d/all.ada" 2> "$d/err"
	else
		"$CLI" "$W/decl.hbnf" --backend=$b > "$d/p.$b" 2> "$d/err"
	fi || { echo "scope-facts: FAIL ($b codegen: $(head -c 300 "$d/err"))"; fail=1; continue; }

	case $b in
	c)
		root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$d/p.c")
		cat "$d/p.c" corpus/c/check.c > "$d/m.c"
		cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$root" "$d/m.c" -o "$d/m" 2> "$d/cc.txt" \
			|| { echo "scope-facts: FAIL (C compile: $(head -c 300 "$d/cc.txt"))"; fail=1; continue; }
		"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1 ;;
	rust)
		sed "s/MODULE/p/g" corpus/c/check.rs > "$d/m.rs"; mv "$d/p.rust" "$d/p.rs"
		(cd "$d" && rustc --edition 2021 -D warnings -O -o m m.rs > cc.txt 2>&1) \
			|| { echo "scope-facts: FAIL (Rust compile: $(head -c 300 "$d/cc.txt"))"; fail=1; continue; }
		"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1 ;;
	zig)
		: > "$d/files.txt"; k=1
		while [ $k -le $nc ]; do
			cp "$W/cases/c$k.txt" "$d/f$k.dat"
			printf '    .{ .name = "c%d.txt", .data = @embedFile("f%d.dat") },\n' $k $k >> "$d/files.txt"
			k=$((k + 1))
		done
		mv "$d/p.zig" "$d/l.zig"
		sed "s/MODULE/l.zig/g" corpus/c/check.zig \
			| awk -v f="$d/files.txt" '$0 == "FILES" { while ((getline l < f) > 0) print l; next } { print }' > "$d/m.zig"
		(cd "$d" && zig build-exe m.zig -O ReleaseFast -femit-bin=m > cc.txt 2>&1) \
			|| { echo "scope-facts: FAIL (Zig compile: $(head -c 300 "$d/cc.txt"))"; fail=1; continue; }
		"$d/m" > "$d/out" 2>&1 ;;
	ada)
		root=$(grep -o "return [A-Za-z0-9_]*_Type" "$d/all.ada" | head -1 | sed 's/return \(.*\)_Type/\1/')
		sed "s/MODULE/Sf/g; s/ROOT/$root/g" corpus/posix/check.adb > "$d/check.adb"
		(cd "$d" && gnatchop -w all.ada > /dev/null 2>&1 && gnatmake -q -O2 -gnat2022 -gnatws check.adb -o m > cc.txt 2>&1) \
			|| { echo "scope-facts: FAIL (Ada compile: $(grep -m2 error "$d/cc.txt" | head -c 300))"; fail=1; continue; }
		"$d/m" "$W"/cases/c*.txt > "$d/out" 2>&1 ;;
	esac

	k=1
	while [ $k -le $nc ]; do
		want=$(cat "$W/cases/c$k.want")
		got=$(grep -F "c$k.txt" "$d/out" | head -1 | cut -d' ' -f1)
		[ -n "$got" ] || got=none
		[ "$got" = "$want" ] || { echo "scope-facts: FAIL ($b case $k \`$(cat "$W/cases/c$k.txt")\` expected $want, got $got)"; fail=1; }
		k=$((k + 1))
	done
	n_ok=$((n_ok + 1))
done

# C filtered %exit action + HBNF_COUNT test
if command -v cc > /dev/null 2>&1; then
	cat > "$W/lint.hbnf" <<'EOF'
{
#include <stdio.h>
#include <stddef.h>
static char lint_buf[512];
static size_t lint_len = 0;
static void lint_rec(const char *s, size_t n, long long cnt) {
    int k = snprintf(lint_buf + lint_len, sizeof(lint_buf) - lint_len, "%.*s=%lld;", (int)n, s, cnt);
    if (k > 0) lint_len += (size_t)k;
}
}
context bound
program = %scope *stmt %exit(bound as N where N.uses < 2) {
    lint_rec(text, len, HBNF_COUNT(uses, text, len));
}
stmt = "try" %scope "{" *stmt "}" "=" %exit(bound as N) { lint_rec(text, len, -9); }
     / "try" "{" "let" word as N ";" "}"
     / "{" %scope *stmt %exit(bound as N where N.uses < 2) {
           lint_rec(text, len, HBNF_COUNT(uses, text, len));
       } "}"
     / "let" word as N ";" => bound += N
     / "use" word in bound as N ";" => N.uses += 1
     / "bump" bump_id ";"
bump_id = word in bound %bind { HBNF_INC(uses, text, len, 1); }
EOF
	"$CLI" "$W/lint.hbnf" --backend=c > "$W/lint.c" 2> "$W/lint.err" \
		|| { echo "scope-facts: FAIL (lint.hbnf codegen: $(head -c 300 "$W/lint.err"))"; fail=1; }
	cat "$W/lint.c" > "$W/lint_main.c"
	lint_root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' "$W/lint.c")
	cat >> "$W/lint_main.c" <<'EOF'
int main(void) {
    OUT_T out;
    char err[256];
    size_t line = 0, col = 0;
    const char *src = "try { let spec; } let a; use a; bump a; { let b; use b; } let c;";
    if (!parse_text(src, &out, err, sizeof err, &line, &col)) {
        fprintf(stderr, "parse failed: %s\n", err);
        return 1;
    }
    printf("OUT:%s\n", lint_buf);
    return 0;
}
EOF
	cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$lint_root" "$W/lint_main.c" -o "$W/lint_bin" 2> "$W/lint.cc" \
		|| { echo "scope-facts: FAIL (lint compile: $(head -c 300 "$W/lint.cc"))"; fail=1; }
	if [ -x "$W/lint_bin" ]; then
		got=$("$W/lint_bin")
		want="OUT:b=1;c=0;"
		[ "$got" = "$want" ] || { echo "scope-facts: FAIL (lint output expected '$want', got '$got')"; fail=1; }
	fi
fi

[ "$fail" = 0 ] && echo "scope-facts: ok ($nc cases x $n_ok compiled backends + zig codegen + filtered C exit linter)" || exit 1
