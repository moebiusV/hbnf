#!/bin/sh
# regen-parsers.sh [OUTDIR]: make again the parsers that are generated from the grammars of corpus/lisp (the command line and the
# configuration file in grammar/, the four formatters and the four linters) and committed in corpus/lisp/generated, so that building the formatter does not need hbnf.  Each is written to a
# temporary name and renamed into place.   `make regen-parsers` runs it; tests/lisp-fmt.sh checks that the committed ones are what it makes.
#   HBNF=/path/to/hbnf sh corpus/lisp/regen-parsers.sh      (default ./hbnf, run from the top of the repository)
set -eu
cd "$(dirname "$0")/../.."
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
CLI=${HBNF:-./hbnf}
out=${1:-corpus/lisp/generated}
mkdir -p "$out"
for g in grammar/lispfmt-cli grammar/sift-yaml grammar/lsp-json grammar/stdlib-meta grammar/compiler-out scheme-index scheme-act scheme-fmt racket-fmt elisp-fmt cl-fmt scheme-scope scheme-pat scheme-lint; do
	"$CLI" "corpus/lisp/$g.hbnf" --backend=c > "$out/${g##*/}.c.new"
	mv "$out/${g##*/}.c.new" "$out/${g##*/}.c"
done
