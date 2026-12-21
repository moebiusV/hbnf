#!/bin/sh
# The C a suite compiles is compiled with its warnings on.  A bare -w silences them all, so no script
# here may pass it to a C compiler: use -Wall -Werror -Wno-unused-function (a generated parser is one
# file of static functions, and a driver calls only some of them), or name the one warning to silence.
#   sh tests/warnings.sh
set -u
cd "$(dirname "$0")/.."
# wc -w counts words, gnatchop -w overwrites, docker -w is a directory: none of them is a compiler's flag
bad=$(grep -rnE '(^|[[:space:]"'"'"'])-w([[:space:]"'"'"']|$)' tests --include='*.sh' \
	| grep -E '(^|[^A-Za-z_])(cc|CC|gcc|g\+\+|clang)([^A-Za-z_]|$)|"-w"|\$\{?CC' \
	| grep -vE '^tests/warnings\.sh:|wc -w|gnatchop|docker|-E |^[^:]*:[0-9]*:[[:space:]]*#')
if [ -n "$bad" ]; then
	echo "warnings: FAIL (a bare -w hides what the compiler says:)"
	echo "$bad" | cut -c1-200
	exit 1
fi
echo "warnings: OK (no test script silences the C compiler with -w)"
