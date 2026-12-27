# Sourced by the tests, from the top of the tree.  A parser with rewrites, contexts or parameters calls
# runtime/hbnf_skalibs.c, so every cc line that compiles a parser takes $HBNF_RT: where its header is, and the object,
# built here once (an object, not the source, so that a test's -include does not reach it).
mkdir -p tmp
export TMPDIR="${TMPDIR:-$(pwd)/tmp}"      # scratch files stay in the tree: /tmp is RAM
if [ ! -f tmp/hbnf_skalibs.o ] || [ runtime/hbnf_skalibs.c -nt tmp/hbnf_skalibs.o ] || [ runtime/hbnf_skalibs.h -nt tmp/hbnf_skalibs.o ]; then
	${CC:-cc} -O2 -std=gnu11 -fPIC -c runtime/hbnf_skalibs.c -o "tmp/hbnf_skalibs.o.$$" && mv "tmp/hbnf_skalibs.o.$$" tmp/hbnf_skalibs.o
fi
HBNF_RT="-I$(pwd)/runtime $(pwd)/tmp/hbnf_skalibs.o"
