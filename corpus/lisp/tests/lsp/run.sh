#!/bin/sh
# run.sh LISPFMT SESSION EXPECTED: feed the language server (`lispfmt lsp') the messages of SESSION (one JSON message to a line, framed here with
# Content-Length; a line that starts with `RAW ' is sent as it is, a frame that is wrong on purpose) and compare what it says, one message to a
# line, with EXPECTED.  A reply is read by eye against sift's server (src/sift/lsp.scm) when EXPECTED is made; WRITE=1 writes it again.
# Exit status: 0 unless a fourth argument says otherwise (1: an exit without a shutdown before it).
# The standard library is never the machine's: stdlib/bin (stand-ins for guile, emacs, sbcl and racket, which fail unless SESSION.env, a shell file that
# is read if there is one, exports LISPFMT_STUB=1) is first on PATH, the cache is in the run's own directory (CACHE=DIR to keep one between runs, LOG=FILE
# for the names of the implementations that were asked), and @STD@ in a session or its yaml is stdlib/ (the fixture library).
set -u
status=${4:-0}; lf=$(realpath "$1"); in=$(realpath "$2"); want=$(realpath -m "$3"); here=$(dirname "$(realpath "$0")"); proj=$here/proj
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
std=${STUBS:-$here/stdlib}
export HOME="$W" XDG_CONFIG_HOME="$W/xdg" XDG_CACHE_HOME="${CACHE:-$W/cache}" XDG_DATA_DIRS="$W/none" XDG_DATA_HOME="$W/none" PATH="$std/bin:$PATH" LISPFMT_STUB_LOG="${LOG:-$W/ran}"
unset PLTCOLLECTS LISPFMT_STUB
[ -f "${in%.jsonl}.env" ] && . "${in%.jsonl}.env"
[ -f "${in%.jsonl}.yaml" ] && sed "s|@STD@|$std|g" "${in%.jsonl}.yaml" > "$W/sift.yaml"      # SESSION.yaml, if there is one, is the configuration of the run (the server runs in $W)
while IFS= read -r line; do
	case $line in
	"RAW "*) printf '%b' "${line#RAW }" ;;
	*) line=$(printf %s "$line" | sed "s|@PROJ@|$proj|g; s|@STD@|$std|g"); printf 'Content-Length: %s\r\n\r\n%s' "$(printf %s "$line" | wc -c)" "$line" ;;
	esac
done < "$in" > "$W/in"
(cd "$W" && "$lf" lsp < "$W/in" > "$W/out" 2> "$W/err"); st=$?
cc -O1 -o "$W/unframe" "$here/unframe.c" || exit 1
"$W/unframe" < "$W/out" > "$W/got1" || { echo "lsp: FAIL (a frame the server wrote is not one)"; cat "$W/got1"; exit 1; }
sed "s|$proj|@PROJ@|g; s|$std|@STD@|g; s|$XDG_CACHE_HOME|@WORK@/cache|g; s|$W|@WORK@|g" "$W/got1" > "$W/got2"
[ "$st" = "$status" ] || { echo "lsp: FAIL (exit status $st, want $status)"; cat "$W/err"; exit 1; }
[ -s "$W/err" ] && { echo "lsp: FAIL (the server wrote to standard error)"; cat "$W/err"; exit 1; }
ran=${want%.expected}.ran      # the implementations that were asked (stand-ins' log), when the session has a record of them
if [ "${WRITE:-}" = 1 ]; then cp "$W/got2" "$want"; [ -f "$W/ran" ] && cp "$W/ran" "$ran"; echo "lsp: wrote $want"; exit 0; fi
[ -f "$ran" ] && { [ -f "$W/ran" ] || : > "$W/ran"; cmp -s "$W/ran" "$ran" || { echo "lsp: FAIL (implementations asked: $(tr '\n' ' ' < "$W/ran"), want $(tr '\n' ' ' < "$ran"))"; exit 1; }; }
cmp -s "$W/got2" "$want" || { echo "lsp: FAIL ($in)"; diff "$W/got2" "$want" | head -20; exit 1; }
