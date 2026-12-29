#!/bin/sh
# The Parser IR (roadmap Phase 3.1; hbnf_ir.adb, grammars/irops.hbnf, hbnf-ir(5)): `hbnf G --backend=ir` prints the tree of a grammar's rules as
# S-expressions.  Here: ir/hbnf-ir.c in the tree is what grammars/irops.hbnf makes; every grammar of the repository that hbnf accepts dumps an
# IR text that the reader generated from irops.hbnf accepts; the text is the same on a second run; and a text with a fault is refused.
#   HBNF=/path/to/hbnf sh tests/ir.sh      (default ./hbnf)
set -u
cd "$(dirname "$0")/.."
. tests/rt.sh
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0; n=0
HBNF=$CLI sh scripts/gen-ir.sh "$W/gen" > /dev/null 2>&1 && cmp -s "$W/gen/hbnf-ir.c" ir/hbnf-ir.c || { echo "ir: FAIL (ir/hbnf-ir.c is not what grammars/irops.hbnf makes: sh scripts/gen-ir.sh)"; fail=1; }
root=$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$/\1/p' ir/hbnf-ir.c)
cat ir/hbnf-ir.c corpus/c/check.c > "$W/m.c"
cc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -Wall -Werror -Wno-unused-function "-DOUT_T=$root" "$W/m.c" -o "$W/chk" > "$W/cc.out" 2>&1 || { echo "ir: FAIL (the reader does not compile)"; head -5 "$W/cc.out"; exit 1; }
ok=0; refused=0
for g in tests/*/*.hbnf grammars/*.hbnf grammars/*/*.hbnf corpus/*/*.hbnf corpus/*/*/*.hbnf; do
	"$CLI" "$g" --backend=ir > "$W/a.ir" 2> /dev/null || { refused=$((refused + 1)); continue; }
	n=$((n + 1))
	"$W/chk" "$W/a.ir" > "$W/chk.out" 2>&1 || { echo "ir: FAIL ($g: its IR is refused: $(cut -c1-200 "$W/chk.out" | head -1))"; fail=1; continue; }
	ok=$((ok + 1))
done
[ $ok -ge 250 ] || { echo "ir: FAIL (only $ok grammars dumped; the repository has more than 250)"; fail=1; }
"$CLI" tests/boundary/words.hbnf --backend=ir > "$W/b1.ir" 2> /dev/null; "$CLI" tests/boundary/words.hbnf --backend=ir > "$W/b2.ir" 2> /dev/null
cmp -s "$W/b1.ir" "$W/b2.ir" && [ -s "$W/b1.ir" ] || { echo "ir: FAIL (the dump is not the same twice)"; fail=1; }
# a choice of literals is the node the C and Rust backends write it from, each literal with where it may end
printf 'top = *item\nitem = color word\ncolor = "red" | i"in" | "<"\n' > "$W/l.hbnf"
got=$("$CLI" "$W/l.hbnf" --backend=ir 2> /dev/null | grep '^      (lit ' | tr -d '\n' | tr -s ' ')
want=' (lit "red" word) (lit "in" nocase word) (lit "<" bytes)))'
[ "$got" = "$want" ] || { echo "ir: FAIL (a choice of literals dumps as:$got)"; fail=1; }
# a rule that is one other name, in its three forms
printf 'top = *item\nitem = a n k\na = pair\nn = u8\nk = pair - two\npair = "p" word\ntwo = "p" "q"\n' > "$W/al.hbnf"
got=$("$CLI" "$W/al.hbnf" --backend=ir 2> /dev/null | grep '^    (alias ' | tr -d '\n' | tr -s ' ')
want=' (alias pair rule)) (alias u8 core)) (alias pair rule except two))'
[ "$got" = "$want" ] || { echo "ir: FAIL (aliases dump as:$got)"; fail=1; }
# a rule of characters is a scanner, and says whether it may match nothing
printf 'top = name _sp\nname = 1*0x61..0x7A\n_sp = *0x20\n' > "$W/tk.hbnf"
got=$("$CLI" "$W/tk.hbnf" --backend=ir 2> /dev/null | grep '^    (token' | tr -d '\n' | tr -s ' ')
want=' (token (token (token may-be-empty'
[ "$got" = "$want" ] || { echo "ir: FAIL (token rules dump as:$got)"; fail=1; }
# a plain run of literals and references: every step, the white space between them included
printf 'item = "new" name u8 ";"\nname = 1*0x61..0x7A\n' > "$W/sq.hbnf"
got=$("$CLI" "$W/sq.hbnf" --backend=ir 2> /dev/null | grep '^      (' | head -8 | tr -d '\n' | tr -s ' ')
want=' (skip) (lit "new" boundary) (skip) (call name text never-empty into name) (skip) (scan u8 unsigned 8 into u8) (skip) (lit ";" bytes)))'
[ "$got" = "$want" ] || { echo "ir: FAIL (a plain sequence dumps as:$got)"; fail=1; }
# a token rule that a grammar switch replaces says which rule scans while that grammar is in force
"$CLI" tests/switch/tok-hid.hbnf --backend=ir 2> /dev/null | grep -qF '(switched 1 dec--number)' ||
	{ echo "ir: FAIL (a switched token rule does not say so)"; fail=1; }
# a call of a rule that runs in a frame of numbers says what the frame is given
"$CLI" tests/params/ok_named.hbnf --backend=ir 2> /dev/null | grep -qF '(frame 1 1' ||
	{ echo "ir: FAIL (a framed call does not say its frame)"; fail=1; }
# an ordered choice of plain runs, with the bytes each branch can begin with
printf 'item = "<" name ";" | "n" u8\nname = 1*0x61..0x7A\n' > "$W/ch.hbnf"
got=$("$CLI" "$W/ch.hbnf" --backend=ir 2> /dev/null | grep '^      (branch' | tr -d '\n' | tr -s ' ')
want=' (branch 1 starts "3c" then "41-5a 61-7a" (branch 2 starts "6e"'
[ "$got" = "$want" ] || { echo "ir: FAIL (the branches of a choice dump as:$got)"; fail=1; }
# branches that begin alike: the shared steps once
printf 'item = "new" name ";" | "new" u8 ";"\nname = 1*0x61..0x7A\n' > "$W/sh.hbnf"
got=$("$CLI" "$W/sh.hbnf" --backend=ir 2> /dev/null | grep -E '^ +\((shared|branch|lit|call|scan)' | tr -d '\n' | tr -s ' ')
case $got in *'(shared'*'(lit "new"'*'(branch 1'*'(call name'*'(branch 2'*'(scan u8'*) ;; *) echo "ir: FAIL (a shared beginning dumps as:$got)"; fail=1 ;; esac
# a repeated item: its bounds, and what one entry reads
printf 'top = 1*item\nitem = "n" u8 ";"\n' > "$W/li.hbnf"
got=$("$CLI" "$W/li.hbnf" --backend=ir 2> /dev/null | sed -n '/rule top/,/rule item/p' | grep -E '^ +\((list|seq|skip|call)' | tr -d '\n' | tr -s ' ')
case $got in *'(list 1 inf (seq (skip) (call item'*) ;; *) echo "ir: FAIL (a list dumps as:$got)"; fail=1 ;; esac
# left recursion: a base and a tail, the tail's alternatives numbered as written
printf 'e = n | e "+" n\nn = u8\n' > "$W/lr.hbnf"
got=$("$CLI" "$W/lr.hbnf" --backend=ir 2> /dev/null | sed -n '/rule e/,/rule n/p' | grep -E '^ +\((left-loop|branch)' | tr -d '\n' | tr -s ' ')
case $got in *'(left-loop (branch 1'*'(branch 2'*) ;; *) echo "ir: FAIL (left recursion dumps as:$got)"; fail=1 ;; esac
# a choice of single names: each branch one step
printf 'doc = u8 | name\nname = 1*0x61..0x7A\n' > "$W/un.hbnf"
got=$("$CLI" "$W/un.hbnf" --backend=ir 2> /dev/null | sed -n '/rule doc/,/rule name/p' | grep -E '^ +\((choose|branch|scan|call)' | tr -d '\n' | tr -s ' ')
case $got in *'(choose (branch 1'*'(scan u8'*'(branch 2'*'(call name'*) ;; *) echo "ir: FAIL (a union dumps as:$got)"; fail=1 ;; esac
# tests of where the position is
printf 'line = bol "x" eol\n' > "$W/bl.hbnf"
got=$("$CLI" "$W/bl.hbnf" --backend=ir 2> /dev/null | grep -E '^ +\((bol|eol|lit)' | tr -d '\n' | tr -s ' ')
case $got in *'(bol)'*'(lit "x"'*'(eol)'*) ;; *) echo "ir: FAIL (bol and eol dump as:$got)"; fail=1 ;; esac
# a text kept and read again
printf 'blk = name as t "{" "}" "END-" + $t\nname = 1*0x41..0x5A\n' > "$W/as.hbnf"
got=$("$CLI" "$W/as.hbnf" --backend=ir 2> /dev/null | sed -n '/rule blk/,/rule name/p' | grep -E '^ +\((as|same)' | tr -d '\n' | tr -s ' ')
case $got in *'(as t)'*'(same t front "END-" bytes)'*) ;; *) echo "ir: FAIL (as and same dump as:$got)"; fail=1 ;; esac
# the contexts: a name is bound, then tested
got=$("$CLI" tests/context/ctx.hbnf --backend=ir 2> /dev/null | grep -E '^ +\((bind|in-ctx)' | tr -d '\n' | tr -s ' ')
case $got in *'(bind types "name")'*'(in-ctx types)'*) ;; *) echo "ir: FAIL (context steps dump as:$got)"; fail=1 ;; esac
# a choice of literals makes an enum type
printf 'whitespace none\ntop = kind ";"\nkind = "red" | "green"@5 | "blue"\n' > "$W/en.hbnf"
got=$("$CLI" "$W/en.hbnf" --backend=ir 2> /dev/null | sed -n '/(type kind/,$p' | tr -d '\n' | tr -s ' ')
case $got in *'(type kind (enum (variant "red" 0) (variant "green" 5) (variant "blue" 6)))'*) ;; *) echo "ir: FAIL (enum type dumps as:$got)"; fail=1 ;; esac
# a rule that is one name, or one thing that is not a name, has a scalar type
printf 'whitespace ws\ntop = a d ";"\nws = *( " " )\na = b\nb = c "y" | "z" c\nc = int\nd = "q"\n' > "$W/sc.hbnf"
got=$("$CLI" "$W/sc.hbnf" --backend=ir 2> /dev/null | sed -n '/(type ws/,$p' | tr -d '\n' | tr -s ' ')
case $got in *'(type a (ref b)) (type b (struct (field c) (alt (field c)) (alt (field c)))) (type c (ref int)) (type d (text))'*) ;; *) echo "ir: FAIL (scalar types dump as:$got)"; fail=1 ;; esac
# a rule that keeps fields has a struct type
printf 'whitespace ws\ntop = a d ";"\nws = *( " " )\na = b | c\nb = c "y" | "z" d\nc = int\nd = "q"\n' > "$W/st.hbnf"
got=$("$CLI" "$W/st.hbnf" --backend=ir 2> /dev/null | sed -n '/(type top/,$p' | tr -d '\n' | tr -s ' ')
case $got in *'(type top (struct (field a) (field d)))'*'(type b (struct (field c partial) (field d partial) (alt (field c)) (alt (field d))))'*) ;; *) echo "ir: FAIL (struct types dump as:$got)"; fail=1 ;; esac
# a rule that is one repeated item has a list type
printf 'whitespace ws\ntop = a b ";"\nws = *( " " )\na = *d\nb = *( d "," )\nd = int\n' > "$W/li.hbnf"
got=$("$CLI" "$W/li.hbnf" --backend=ir 2> /dev/null | sed -n '/(type a/,$p' | tr -d '\n' | tr -s ' ')
case $got in *'(type a (list (ref d))) (type b (list (struct (field d))))'*) ;; *) echo "ir: FAIL (list types dump as:$got)"; fail=1 ;; esac
# a choice of names only has a union type
got=$("$CLI" "$W/st.hbnf" --backend=ir 2> /dev/null | sed -n '/(type a/,$p' | tr -d '\n' | tr -s ' ')
case $got in *'(type a (union (ref b partial) (ref c partial) (alt (field b)) (alt (field c))))'*) ;; *) echo "ir: FAIL (union type dumps as:$got)"; fail=1 ;; esac
# the options of the person are the last node, in the order of asking
got=$("$CLI" "$W/st.hbnf" --backend=ir --spans --writer 2> /dev/null | tr -d '\n' | tr -s ' ')
case $got in *'(options spans writer))') ;; *) echo "ir: FAIL (options dump as:$got)"; fail=1 ;; esac
got=$("$CLI" "$W/st.hbnf" --backend=ir 2> /dev/null | tr -d '\n' | tr -s ' ')
case $got in *'(options'*) echo "ir: FAIL (options in a dump of a run with none:$got)"; fail=1 ;; esac
# texts with a fault are refused
t() {
	n=$((n + 1))
	printf '%s' "$2" > "$W/t.ir"
	if "$W/chk" "$W/t.ir" > /dev/null 2>&1; then echo "ir: FAIL ($1 is accepted)"; fail=1; fi
}
t "an open node" '(a (b)'
t "a node after the end" '(a) (b)'
t "an atom after a child" '(a (b) c)'
t "an unclosed string" '(a "x)'
t "a bad escape" '(a "\q")'
t "a bare atom" 'a'
t "no operation" '()'
[ $fail = 0 ] || exit 1
echo "ir: OK ($ok grammars dump IR the reader accepts; $refused refused by hbnf as bad grammars; the faulty texts refused)"
