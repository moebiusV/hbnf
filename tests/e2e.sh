#!/bin/sh
# Cross-language end-to-end smoke test for the hbnf CLI: emit a self-contained
# parser (declarations + lexer + parser) in each language, compile and run it.
# Run inside the ada-toolchain:edge-full container (gcc-gnat, g++, rust, zig).
. "$(dirname "$0")/have.sh"
set -u
rc=0   # any suite below that fails makes this one fail
cd "$(dirname "$0")/.."
. tests/rt.sh
# it builds the generators with gnatmake and compiles a parser in each language: without the GNAT tools it runs in the container
command -v gnatmake > /dev/null 2>&1 || { echo "e2e: SKIP (no gnatmake: run it in the ada-toolchain:edge-full container)"; exit 0; }
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
HERE=$(pwd)
# everything is written under the repository's tmp/ (the system's is memory)
mkdir -p "$HERE/tmp"
export TMPDIR="${TMPDIR:-$HERE/tmp}"
E=$(mktemp -d "$HERE/tmp/e2e.XXXXXX") || exit 1
export TMPDIR=$E
trap 'rm -rf "$E"' EXIT

# The code templates are rendered by HBNF_Template (hbnf_template.ad[sb] and the parser in
# hbnf_template_syntax*.ad[sb], both in this directory), so there is nothing to find or link.
A="-gnat2022 -I. -Itests"

# A stale .o in the source directory wins the link: gnatmake -D <tmpdir>
# compiles into the temp directory, but gnatlink takes hbnf.ali from `.`, so
# the build reports success while running yesterday's code.  They are
# .gitignore'd, so `git status` does not show it.  Clear them, then check the
# binary really is newer than every source that went into it.
rm -f ./*.o ./*.ali

newer_than_sources() { # $1 = binary
	[ -f "$1" ] || return 1
	for f in ./*.ad[bs] tests/*.ad[bs]; do
		[ -f "$f" ] || continue
		[ "$f" -nt "$1" ] && return 1
	done
	return 0
}

echo "== building generators =="
# hbnf has a C half (cli/), so it is built through its project file; the build tree is its own
B=$(mktemp -d) || exit 1
gprbuild -q -P hbnf.gpr -p -XLIBRARY_TYPE=static --relocate-build-tree="$B" --root-dir="$HERE" \
	-bargs -static > "$B/build.out" 2>&1 || { grep -v '(style)' "$B/build.out" | head -20; echo "e2e: hbnf does not build"; exit 1; }
cp "$B/hbnf" $E/hbnf || exit 1
rm -rf "$B"
# the generators' C (the passes of the languages, languages/), which gnatmake does not compile: it is given the objects
mkdir "$E/co"
for f in cli/hbnf-lang*.c runtime/hbnf_skalibs.c; do
	(cd "$E/co" && gcc -O2 -std=gnu11 -D_GNU_SOURCE -I"$HERE/runtime" -c "$HERE/$f" 2> cc.txt) || { head -20 "$E/co/cc.txt"; echo "e2e: $f does not compile"; exit 1; }
done
gnatmake -q $A tests/gen_all.adb -o $E/gen_all -largs "$E"/co/*.o
for b in $E/hbnf $E/gen_all; do
	newer_than_sources "$b" || {
		echo "e2e: $b is older than a source it was built from;" \
		     "a stale object won the link (rm -f *.o *.ali)" >&2
		exit 1
	}
done

# the drivers use unprefixed names: one copy of the schema says so for every leg
(echo "prefix none"; cat tests/server.hbnf) > $E/server-np.hbnf

echo "== C =="
$E/hbnf $E/server-np.hbnf --backend=c --no-views > $E/server.c
cp tests/c_main.c $E/
( cd $E && gcc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -I"$HERE/tests/bsdinc" c_main.c -o c_test 2> c_test.err \
    && ./c_test ) || { head -20 $E/c_test.err; echo "e2e: the C smoke test failed"; rc=1; }

echo "== C: entry points the grammar's epilogue writes (tests/server_ffi.hbnf) =="
$E/hbnf tests/server_ffi.hbnf --backend=c --no-views > $E/server_ffi.c
cat $E/server_ffi.c tests/conf_main.c > $E/conf_test.c
( cd $E
  printf '"example.com"\non wg0 port 443\n"/var/www"\n"www"\nyes\n' > valid.conf
  printf '"example.com"\non wg0 port oops\n"/var/www"\n"www"\nyes\n' > bad.conf
  gcc $HBNF_RT -std=gnu11 -D_GNU_SOURCE -I"$HERE/runtime" -I"$HERE/tests/bsdinc" conf_test.c "$HERE/runtime/hbnf_conf.c" \
    -o conf_test > cc.out 2>&1 \
    && ./conf_test || { head -20 cc.out; false; }
) || { echo "e2e: the C entry-point test failed"; rc=1; }

echo "== FFI (C shared lib + ctypes/Fiddle) =="
( cd $E
  cc $HBNF_RT -shared -fPIC -I"$HERE/runtime" -I"$HERE/tests/bsdinc" server_ffi.c "$HERE/runtime/hbnf_conf.c" -o libhbnfconf.so 2>&1 | head -10
  if command -v python3 >/dev/null 2>&1; then
    cp "$HERE/bindings/python/hbnfconf.py" .
    echo "  python:"; LD_LIBRARY_PATH=. python3 hbnfconf.py valid.conf 2>&1 | head -20
  else
    echo "  SKIP (python3 missing)"
  fi
  if command -v ruby >/dev/null 2>&1; then
    cp "$HERE/bindings/ruby/hbnfconf.rb" .
    echo "  ruby:"; LD_LIBRARY_PATH=. ruby hbnfconf.rb valid.conf 2>&1 | head -20
  else
    echo "  SKIP (ruby missing)"
  fi
)

echo "== Rust =="
if have rustc; then
    $E/hbnf $E/server-np.hbnf --backend=rust > $E/server.rs
    cp tests/rust_main.rs $E/
    ( cd $E && rustc rust_main.rs -o rust_test > cc.out 2>&1 \
        && ./rust_test || { head -20 cc.out; false; } ) || { echo "e2e: a leg failed (see above)"; rc=1; }
else
    echo "  SKIP (rustc missing)"
fi

echo "== Zig =="
if have zig; then
    $E/hbnf $E/server-np.hbnf --backend=zig > $E/server.zig
    cp tests/zig_main.zig $E/
    ( cd $E && zig build-exe zig_main.zig -femit-bin=zig_test > cc.out 2>&1 \
        && ./zig_test || { head -30 cc.out; false; } ) || { echo "e2e: a leg failed (see above)"; rc=1; }
else
    echo "  SKIP (zig missing)"
fi

echo "== Ada =="
$E/gen_all $E/server-np.hbnf
cp tests/ada_main.adb $E/
cp server_schema.ads server_schema-parser.ads server_schema-parser.adb $E/
( cd $E && gnatmake -q -gnat2022 ada_main.adb -o ada_test > cc.out 2>&1 \
        && ./ada_test || { head -30 cc.out; false; } ) || { echo "e2e: a leg failed (see above)"; rc=1; }

echo "== daemon grammars (tests/daemons) =="
HBNF=$E/hbnf sh tests/daemons.sh || rc=1

echo "== statements, macros, include (tests/stmt) =="
HBNF=$E/hbnf sh tests/stmt.sh || rc=1

echo "== macros against hand expansion (tests/compare) =="
HBNF=$E/hbnf sh tests/compare.sh || rc=1

echo "== notation beyond ABNF (tests/syntax) =="
HBNF=$E/hbnf sh tests/syntax.sh || rc=1

echo "== left recursion, read as a loop (tests/leftrec) =="
HBNF=$E/hbnf sh tests/leftrec.sh || rc=1

echo "== one schema through every backend (tests/portable) =="
HBNF=$E/hbnf sh tests/portable.sh || rc=1

echo "== a recursive tree type, compiled and run (tests/recursive) =="
HBNF=$E/hbnf sh tests/recursive.sh || rc=1

echo "== the obconf configuration-file grammar, against tests/accept and tests/reject =="
HBNF=$E/hbnf sh tests/schema.sh || rc=1

echo "== the RFC corpus: corpus/rfc/, RFC 5234, 3986, 5322, 9112 (tests/rfc.sh, headline rules) =="
RFC_QUICK=1 HBNF=$E/hbnf sh tests/rfc.sh || rc=1

echo "== character rules and UTF-8 (tests/utf8-test.sh) =="
HBNF=$E/hbnf sh tests/utf8-test.sh || rc=1

echo "== RFC 5234 forms (tests/abnf.sh) =="
HBNF=$E/hbnf sh tests/abnf.sh || rc=1

echo "== the reader and emitters (tests/hbnf_emit_check.adb) =="
K=$(mktemp -d) || exit 1
if gnatmake -q $A -D "$K" tests/hbnf_emit_check.adb -o "$K/hbnf_emit_check" -largs "$E"/co/*.o; then
    "$K/hbnf_emit_check" tests/server.hbnf hbnf_schema.hbnf > "$K/emit.out" 2>&1; st=$?
    grep -v '^ok:' "$K/emit.out"
    [ $st = 0 ] || { echo "e2e: the emit check failed"; rc=1; }
else
    echo "e2e: the emit check does not build"; rc=1
fi
rm -rf "$K"

rm -f server.c server.rs server.zig server_schema.ads server_schema-parser.ads server_schema-parser.adb
exit $rc
