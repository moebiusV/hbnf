#!/bin/sh
# run.sh LISPFMT SESSION EXPECTED: feed the language server (`lispfmt lsp') the messages of SESSION (one JSON message to a line, framed here with
# Content-Length; a line that starts with `RAW ' is sent as it is, a frame that is wrong on purpose) and compare what it says, one message to a
# line, with EXPECTED.  A reply is read by eye against sift's server (src/sift/lsp.scm) when EXPECTED is made; WRITE=1 writes it again.
# Exit status: 0 unless a fourth argument says otherwise (1: an exit without a shutdown before it).
# The standard library is off (`stdlib: false') unless SESSION.yaml, the configuration of the run, says otherwise: these sessions are about the server, and the
# library is checked against the real guile, emacs, sbcl and racket by real.sh.  The home and the cache are in the run's own directory.
set -u
status=${4:-0}; lf=$(realpath "$1"); in=$(realpath "$2"); want=$(realpath -m "$3"); here=$(dirname "$(realpath "$0")"); proj=$here/proj
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export HOME="$W" XDG_CONFIG_HOME="$W/xdg" XDG_CACHE_HOME="$W/cache" XDG_DATA_DIRS="$W/none" XDG_DATA_HOME="$W/none"
unset PLTCOLLECTS
export LISPFMT_COMPILER_SYNC=1        # the compiler's report is waited for, so the messages come in the same order each run
printf 'stdlib: false\ncompiler-diagnostics: false\n' > "$W/sift.yaml"
[ -f "${in%.jsonl}.yaml" ] && sed "s|@PROJ@|$proj|g" "${in%.jsonl}.yaml" > "$W/sift.yaml"      # SESSION.yaml, if there is one, is the configuration of the run (the server runs in $W)
while IFS= read -r line; do
	case $line in
	"RAW "*) printf '%b' "${line#RAW }" ;;
	*) line=$(printf %s "$line" | sed "s|@PROJ@|$proj|g"); printf 'Content-Length: %s\r\n\r\n%s' "$(printf %s "$line" | wc -c)" "$line" ;;
	esac
done < "$in" > "$W/in"
(cd "$W" && PATH="${LSP_PATH:-$PATH}" "$lf" lsp < "$W/in" > "$W/out" 2> "$W/err"); st=$?        # LSP_PATH: where the server finds its programs (curl, tar, the implementations)
cc -O1 -o "$W/unframe" "$here/unframe.c" || exit 1
"$W/unframe" < "$W/out" > "$W/got1" || { echo "lsp: FAIL (a frame the server wrote is not one)"; cat "$W/got1"; exit 1; }
sed "s|$proj|@PROJ@|g; s|$XDG_CACHE_HOME|@WORK@/cache|g; s|/sources/[0-9a-f]*/|/sources/HASH/|g; s|$W|@WORK@|g" "$W/got1" > "$W/got2"
[ "$st" = "$status" ] || { echo "lsp: FAIL (exit status $st, want $status)"; cat "$W/err"; exit 1; }
[ -s "$W/err" ] && { echo "lsp: FAIL (the server wrote to standard error)"; cat "$W/err"; exit 1; }
if [ "${WRITE:-}" = 1 ]; then cp "$W/got2" "$want"; echo "lsp: wrote $want"; exit 0; fi
cmp -s "$W/got2" "$want" || { echo "lsp: FAIL ($in)"; diff "$W/got2" "$want" | head -20; exit 1; }
