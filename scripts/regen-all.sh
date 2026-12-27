#!/bin/sh
# Writes every committed generated parser again: cli/, ir/, layouts/, languages/, builders/ and corpus/lisp/generated/.
# Run it after a change to the templates or to the emitter; hbnf itself links some of these, so build it again after.
#   HBNF=/path/to/hbnf sh scripts/regen-all.sh        (default ./hbnf)
set -eu
cd "$(dirname "$0")/.."
export HBNF=${HBNF:-$(pwd)/hbnf}
export HBNF_TEMPLATES="${HBNF_TEMPLATES:-$(pwd)/templates}"
mkdir -p tmp
export TMPDIR="$(pwd)/tmp"
for s in cli ir layouts languages builders; do
	sh scripts/gen-$s.sh
done
make -s -C corpus/lisp regen-parsers HBNF="$HBNF"
