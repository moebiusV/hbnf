#!/bin/sh
# Make the committed parsers of the builders again: builders/NAME/NAME.hbnf -> builders/NAME/NAME.c.
#   sh scripts/gen-builders.sh        (needs ./hbnf, or HBNF=/path/to/hbnf)
set -e
cd "$(dirname "$0")/.."
HBNF=${HBNF:-./hbnf}
for g in builders/*/; do
	n=$(basename "$g")
	"$HBNF" "builders/$n/$n.hbnf" --backend=c > "builders/$n/$n.c.new"
	mv "builders/$n/$n.c.new" "builders/$n/$n.c"
done
