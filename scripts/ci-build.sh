#!/bin/sh
# Build ./hbnf on a machine that has GNAT and gprbuild.  hbnf.gpr asks for a static executable; where GNAT ships no static libgnat
# (Debian, Ubuntu) that link fails, and the program is linked against the shared one.
#   sh scripts/ci-build.sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p tmp
export TMPDIR="${TMPDIR:-$(pwd)/tmp}"
sh scripts/gen-revision.sh
export HBNF_REV_DIR=tmp/rev
gprbuild -q -P libhbnf.gpr -p -XLIBRARY_TYPE=static -j0
if gprbuild -q -P hbnf.gpr -p -XLIBRARY_TYPE=static -j0 > tmp/link.log 2>&1; then exit 0; fi
gprbuild -q -c -P hbnf.gpr -p -XLIBRARY_TYPE=static -j0
gprbuild -q -b -P hbnf.gpr -XLIBRARY_TYPE=static
adalib=$(dirname "$(gcc -print-libgcc-file-name)")/adalib
(cd obj-cli && gcc hbnf.o b__hbnf.o hbnf-cli.o ../lib-hbnf/libhbnf.a -L"$adalib" -shared-libgcc "-lgnat-$(gcc -dumpversion | cut -d. -f1)" -ldl -o ../hbnf.new)
mv hbnf.new hbnf
