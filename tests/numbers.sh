#!/bin/sh
# A number is a number: every place that takes one reads decimal, 0x hex, 0b binary and 0o octal alike
# (enum values, the bit a field starts at, widths, constants).
# A bool or flag is yes, no, on, off, true or false and nothing else.
# A number out of the range of its type (int, iN, uN, N from 1 to 64) is not matched: the range cases run in C, Rust, Zig and Ada.
#   HBNF=/path/to/hbnf sh tests/numbers.sh      (default ./hbnf)
set -u
. "$(dirname "$0")/have.sh"
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
CC=${CC:-gcc}
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fail=0

"$CLI" tests/numbers/enum.hbnf --backend=c > "$T/enum.c" 2> "$T/err" || { echo "FAIL enum generation: $(cat "$T/err")"; exit 1; }
"$CLI" tests/numbers/bits.hbnf --backend=c > "$T/bits.c" 2> "$T/err" || { echo "FAIL bits generation: $(cat "$T/err")"; exit 1; }
"$CLI" tests/numbers/range.hbnf --backend=c > "$T/range.c" 2> "$T/err" || { echo "FAIL range generation: $(cat "$T/err")"; exit 1; }
"$CLI" tests/numbers/range-alt.hbnf --backend=c > "$T/alt.c" 2> "$T/err" || { echo "FAIL range-alt generation: $(cat "$T/err")"; exit 1; }
cat > "$T/r.c" <<'M'
#include <stdio.h>
#include "range.c"
int main(void) {
	static const struct { const char *text; int ok; } t[] = {
		{ "i 9223372036854775807", 1 }, { "i 9223372036854775808", 0 },
		{ "i -9223372036854775808", 1 }, { "i -9223372036854775809", 0 },
		{ "i 999999999999999999999999999999", 0 },
		{ "s 127", 1 }, { "s 128", 0 }, { "s -128", 1 }, { "s -129", 0 },
		{ "u 255", 1 }, { "u 256", 0 }, { "u -1", 0 },
		{ "q 18446744073709551615", 1 }, { "q 18446744073709551616", 0 },
		{ "t 9223372036854775807", 1 }, { "t 9223372036854775808", 0 } };
	int bad = 0;
	for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
		doc_t out; char err[128]; size_t line, col;
		if (!!parse_text(t[i].text, &out, err, sizeof err, &line, &col) != t[i].ok) {
			printf("FAIL %s: %s\n", t[i].text, t[i].ok ? "refused" : "accepted");
			bad++;
		}
	}
	printf(bad ? "FAIL range\n" : "PASS range\n");
	return bad != 0;
}
M
cat > "$T/a.c" <<'M'
#include <stdio.h>
#include "alt.c"
int main(void) {
	doc_t out; char err[128]; size_t line, col;
	/* too big for u8: the next alternative reads it */
	int ok = parse_text("300", &out, err, sizeof err, &line, &col)
		&& out._alt == 2;
	printf(ok ? "PASS range-alt\n" : "FAIL range-alt\n");
	return !ok;
}
M
cat > "$T/e.c" <<'M'
#include <stdio.h>
#include "enum.c"
int main(void) {
	struct { const char *text; int want; } t[] = { { "dec", 40 }, { "hex", 31 }, { "bin", 5 }, { "oct", 8 }, { "next", 9 } };
	int bad = 0;
	for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
		doc_t out; char err[128]; size_t line, col;
		char in[32]; snprintf(in, sizeof in, "%s 1", t[i].text);
		if (!parse_text(in, &out, err, sizeof err, &line, &col) || (int)out.n != t[i].want) {
			printf("FAIL %s: %d, wanted %d\n", t[i].text, (int)out.n, t[i].want);
			bad++;
		}
	}
	printf(bad ? "FAIL enum\n" : "PASS enum\n");
	return bad != 0;
}
M
cat > "$T/b.c" <<'M'
#include <stdio.h>
#include "bits.c"
int main(void) {
	/* hi = 0b100 = 4 bits, lo at bit 4 for 4 bits, the constant 0xF0, oct = 3 bits, pad = 5 */
	static const unsigned char in[] = { 0xA5, 0xF0, 0xBF };
	rec_t out; char err[128]; size_t at;
	if (!parse_bytes(in, sizeof in, &out, err, sizeof err, &at)) { printf("FAIL bits: %s\n", err); return 1; }
	if (out.hi != 0xA || out.lo != 0x5 || out.oct != 5 || out.pad != 0x1F) {
		printf("FAIL bits: hi=%x lo=%x oct=%x pad=%x\n", out.hi, out.lo, out.oct, out.pad); return 1; }
	printf("PASS bits\n");
	return 0;
}
M
rc=0
for x in e b r a; do
	$CC $HBNF_RT -Wall -I"$T" -o "$T/$x" "$T/$x.c" 2> "$T/cc" || { echo "FAIL $x: cc"; cat "$T/cc"; rc=1; continue; }
	"$T/$x" || rc=1
done

# the range cases in the other backends: the same texts, the same answers
cat > "$T/cases" <<'M'
1 i 9223372036854775807
0 i 9223372036854775808
1 i -9223372036854775808
0 i -9223372036854775809
0 i 999999999999999999999999999999
1 s 127
0 s 128
1 s -128
0 s -129
1 u 255
0 u 256
0 u -1
0 u -0
1 q 18446744073709551615
0 q 18446744073709551616
1 t 9223372036854775807
0 t 9223372036854775808
1 a 127
0 a 128
1 b 262143
0 b 262144
1 c 68719476735
0 c 68719476736
1 d 8388607
0 d 8388608
1 d -8388608
0 d -8388609
1 e 1
0 e 2
1 f -1
1 f 0
0 f 1
0 f -2
1 g 9223372036854775807
0 g 9223372036854775808
1 h 4611686018427387903
0 h 4611686018427387904
1 h -4611686018427387904
0 h -4611686018427387905
1 y yes
1 y no
1 y on
1 y off
1 y true
1 y false
0 y maybe
0 y yesno
1 z off
0 z 1
M
cat > "$T/seq-cases" <<'M'
1 12 34
1 12
0 12 34 5
0 300
M
"$CLI" tests/numbers/seq-alt.hbnf --backend=c > "$T/seq.c" 2> "$T/err" || { echo "FAIL seq-alt generation: $(cat "$T/err")"; exit 1; }
cat > "$T/s.c" <<'M'
#include <stdio.h>
#include "seq.c"
int main(int argc, char **argv) {
	doc_t out; char err[128]; size_t line, col;
	printf("%d\n", !!parse_text(argv[1], &out, err, sizeof err, &line, &col));
	return 0;
}
M
# run PROGRAM LABEL: each case is its argument; it prints 1 or 0
run_cases() {
	bad=0
	while read -r want text; do
		got=$("$1" "$text" 2>&1)
		[ "$got" = "$want" ] || { echo "FAIL $text ($2): wanted $want, got $(echo "$got" | head -3)"; bad=1; }
	done < "$T/${3:-cases}"
	[ $bad = 0 ] && echo "PASS ${4:-range} ($2)" || { echo "FAIL ${4:-range} ($2)"; rc=1; }
}
# alt PROGRAM LABEL: "300" is too big for u8, so the next alternative, u64, reads it
run_alt() {
	got=$("$1" 300 2>&1)
	[ "$got" = "0 300" ] && echo "PASS range-alt ($2)" || { echo "FAIL range-alt ($2): $(echo "$got" | head -3)"; rc=1; }
}
gen() { # GRAMMAR BACKEND OUT [OPTION]
	"$CLI" "tests/numbers/$1.hbnf" --backend="$2" ${4:-} > "$3" 2> "$T/err" || { echo "FAIL $1 generation ($2): $(cat "$T/err")"; rc=1; return 1; }
}

if $CC $HBNF_RT -Wall -I"$T" -o "$T/s" "$T/s.c" 2> "$T/cc"; then run_cases "$T/s" C seq-cases seq-alt
else echo "FAIL seq-alt: cc"; cat "$T/cc"; rc=1; fi

if have rustc; then
	for g in range alt seq; do
		d=$T/rust-$g; mkdir -p "$d"; src=$g; [ $g = alt ] && src=range-alt; [ $g = seq ] && src=seq-alt
		gen $src rust "$d/p.rs" || continue
		if [ $g != alt ]; then body='println!("{}", p::parse_text(&a).is_ok() as u8);'
		else body='match p::parse_text(&a) { Ok(d) => println!("{} {}", d.u8, d.u64), Err(_) => println!("refused") }'; fi
		printf '#[allow(dead_code, unused)]\nmod p;\nfn main() { let a = std::env::args().nth(1).unwrap(); %s }\n' "$body" > "$d/main.rs"
		(cd "$d" && rustc --edition 2021 -D warnings -o m main.rs > cc.txt 2>&1) || { echo "FAIL $g (rust compile): $(head -5 "$d/cc.txt")"; rc=1; continue; }
		case $g in range) run_cases "$d/m" Rust ;; seq) run_cases "$d/m" Rust seq-cases seq-alt ;; alt) run_alt "$d/m" Rust ;; esac
	done
fi
if have zig; then
	for g in range alt seq; do
		d=$T/zig-$g; mkdir -p "$d"; src=$g; [ $g = alt ] && src=range-alt; [ $g = seq ] && src=seq-alt
		gen $src zig "$d/p.zig" || continue
		if [ $g != alt ]; then ok='"1\n", .{}'; no='"0\n", .{}'; else ok='"{d} {d}\n", .{ d.u8, d.u64 }'; no='"refused\n", .{}'; fi
		cat > "$d/main.zig" <<M
const std = @import("std");
const p = @import("p.zig");
pub fn main(init: std.process.Init) !void {
    var it = init.minimal.args.iterate();
    _ = it.next();
    const a = it.next().?;
    var err: [512]u8 = undefined;
    var line: usize = 0;
    var col: usize = 0;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    if (p.parse_text(arena.allocator(), a, &err, &line, &col)) |d| {
        _ = &d;
        std.debug.print($ok);
    } else |_| {
        std.debug.print($no);
    }
}
M
		(cd "$d" && zig build-exe main.zig -femit-bin=m > cc.txt 2>&1) || { echo "FAIL $g (zig compile): $(head -5 "$d/cc.txt")"; rc=1; continue; }
		case $g in range) run_cases "$d/m" Zig ;; seq) run_cases "$d/m" Zig seq-cases seq-alt ;; alt) run_alt "$d/m" Zig ;; esac
	done
fi
if have gnatmake; then
	for g in range alt seq; do
		d=$T/ada-$g; mkdir -p "$d"; src=$g; [ $g = alt ] && src=range-alt; [ $g = seq ] && src=seq-alt
		gen $src ada "$d/all.ada" --package=Num || continue
		if [ $g != alt ]; then ok='Put_Line ("1");'; no='Put_Line ("0");'
		else ok='Put_Line (Trim (D.U8'"'"'Image, Both) \& " " \& Trim (D.U64'"'"'Image, Both));'; no='Put_Line ("refused");'; fi
		ok=$(printf '%s' "$ok" | sed 's/\\&/\&/g')
		cat > "$d/main.adb" <<M
with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Ada.Strings; use Ada.Strings;
with Ada.Strings.Fixed; use Ada.Strings.Fixed;
with Num; use Num;
with Num.Parser; use Num.Parser;
procedure Main is
begin
   declare
      D : constant Doc_Type := Parse_Text (Argument (1));
   begin
      $ok
   end;
exception
   when Parse_Error => $no
end Main;
M
		(cd "$d" && gnatchop -w all.ada > /dev/null 2>&1 && gnatmake -q -gnat2022 main.adb -o m > cc.txt 2>&1) || { echo "FAIL $g (ada compile): $(head -5 "$d/cc.txt")"; rc=1; continue; }
		case $g in range) run_cases "$d/m" Ada ;; seq) run_cases "$d/m" Ada seq-cases seq-alt ;; alt) run_alt "$d/m" Ada ;; esac
	done
fi
exit $rc
