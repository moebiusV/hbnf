# The Lisp formatter.  `make regen-parsers` makes the parsers of corpus/lisp/generated again from the grammars in corpus/lisp/grammar
# (it needs hbnf, which building does not: the generated parsers are committed); it is not part of `all`.  `make check` runs the gate.
HBNF ?= ../../hbnf

.PHONY: check regen-parsers
check:
	cd ../.. && sh tests/lisp-fmt.sh

regen-parsers:
	cd ../.. && HBNF=$(abspath $(HBNF)) sh corpus/lisp/regen-parsers.sh
