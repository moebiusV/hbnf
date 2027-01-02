#!/bin/sh
# Writes tmp/rev/hbnf_revision.ads with the short revision of the checkout ("-dirty" where tracked files are changed), for
# `hbnf --version`; empty where there is no git.  The file is rewritten only when the revision changes.
#   sh scripts/gen-revision.sh
set -eu
cd "$(dirname "$0")/.."
rev=$(git rev-parse --short HEAD 2> /dev/null || true)
[ -z "$rev" ] || git diff --quiet HEAD -- 2> /dev/null || rev="$rev-dirty"
mkdir -p tmp/rev
sed "s/Value : constant String := \"\";/Value : constant String := \"$rev\";/" version/hbnf_revision.ads > tmp/rev/new
if cmp -s tmp/rev/new tmp/rev/hbnf_revision.ads; then rm -f -- tmp/rev/new; else mv tmp/rev/new tmp/rev/hbnf_revision.ads; fi
