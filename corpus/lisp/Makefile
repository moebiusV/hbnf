# The Lisp formatter, lispfmt.  `make` builds it from the committed generated parsers (corpus/lisp/generated); hbnf is not needed.
# `make regen-parsers` makes those again from the grammars (it needs hbnf) and is not part of `all`; `make check` runs the gate.
CC ?= cc
CFLAGS ?= -O2
BUILD ?= .
HBNF ?= ../../hbnf
# each generated parser is a translation unit of its own, with the names that would clash made different
PARSERS = scheme racket elisp cl
OBJS = $(addprefix $(BUILD)/,$(addsuffix -fmt.o,$(PARSERS)) cli.o cfg.o lispfmt.o)
CC_GEN = $(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -w -I. -I../../runtime

.PHONY: all check regen-parsers
all: $(BUILD)/lispfmt

$(BUILD)/lispfmt: $(OBJS)
	$(CC) $(CFLAGS) -o $@ $(OBJS)

$(BUILD)/%-fmt.o: generated/%-fmt.c lispfmt.h
	$(CC_GEN) -Dparse_text=parse_text_$* -Dparse_text_n=parse_text_n_$* -Dfmt_api=fmt_api_$* -c $< -o $@
$(BUILD)/cli.o: generated/lispfmt-cli.c
	$(CC_GEN) -Dparse_text=parse_text_cli -Dparse_text_n=parse_text_n_cli -c $< -o $@
$(BUILD)/cfg.o: generated/sift-yaml.c
	$(CC_GEN) -Dparse_text=parse_text_cfg -Dparse_text_n=parse_text_n_cfg -c $< -o $@
$(BUILD)/lispfmt.o: lispfmt.c lispfmt.h
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -I. -I../../runtime -c $< -o $@

check: all
	cd ../.. && sh tests/lisp-fmt.sh

regen-parsers:
	cd ../.. && HBNF=$(abspath $(HBNF)) sh corpus/lisp/regen-parsers.sh
