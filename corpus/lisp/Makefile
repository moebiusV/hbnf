# The Lisp formatter, lispfmt.  ./configure && make && make check && make install   (hbnf is not needed: the generated parsers are committed).
# `make regen-parsers` makes those again from the grammars (it needs hbnf) and is not part of `all`.
-include config.mk
CC ?= cc
CFLAGS ?= -O2
prefix ?= /usr/local
bindir ?= $(prefix)/bin
mandir ?= $(prefix)/share/man
RUNTIME ?= ../../runtime
BUILD ?= .
HBNF ?= ../../hbnf
VERSION = 0.1
PARSERS = scheme racket elisp cl
LINTERS = scope pat lint
OBJS = $(addprefix $(BUILD)/,$(addsuffix -fmt.o,$(PARSERS)) $(addsuffix -lint.o,$(LINTERS)) cli.o cfg.o lsp-json.o stdmeta.o cout.o inflate.o proc.o compiler.o sources.o stdidx.o lsindex.o act.o lsp.o lispfmt.o hbnf_skalibs.o)
# each generated parser is a translation unit of its own, with the names that would clash made different
CC_GEN = $(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -w -I. -I$(RUNTIME)
DISTFILES = configure Makefile README COPYING AUTHORS NEWS ChangeLog INSTALL README.distributions lispfmt.1 lispfmt.yaml.5 lispfmt.c lispfmt.h lsp.c lsp.h lspmsg.h lsindex.c lsindex.h inflate.c inflate.h compiler.c compiler.h proc.c proc.h sources.c sources.h stdidx.c stdidx.h act.c act.h \
$(addsuffix -indent.inc,$(PARSERS)) lintwrap.c rules.inc rules-examples.inc configkeys.inc ranges.inc extract-rules.py extract-examples.py extract-config-keys.py lint-*.inc $(addprefix generated/,$(addsuffix -fmt.c,$(PARSERS)) lispfmt-cli.c sift-yaml.c lsp-json.c stdlib-meta.c compiler-out.c scheme-index.c scheme-act.c scheme-scope.c scheme-pat.c scheme-lint.c)

.SECONDEXPANSION:
.PHONY: all check install uninstall clean distclean dist regen-parsers
all: $(BUILD)/lispfmt

$(BUILD)/lispfmt: $(OBJS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(OBJS)
$(BUILD)/hbnf_skalibs.o: $(RUNTIME)/hbnf_skalibs.c $(RUNTIME)/hbnf_skalibs.h
	$(CC) $(CFLAGS) -std=gnu11 -Wall -c $< -o $@
$(BUILD)/%-fmt.o: generated/%-fmt.c lispfmt.h
	$(CC_GEN) -Dparse_text=parse_text_$* -Dparse_text_n=parse_text_n_$* -Dfmt_api=fmt_api_$* -c $< -o $@
# a linter: its generated parser and lintwrap.c in one unit, the parser's root type found in the parser
LINT_scope = scheme-scope
LINT_pat = scheme-pat
LINT_lint = scheme-lint
RESET_scope = sc_ne = 0; sc_last_rule = 0; sc_pb = 0
RESET_pat = lint_n = 0
RESET_lint = lint_last = 0
FIXED_scope = sc_apply(text)
FIXED_pat = hbnf_rr_count(parse_ctx()) ? strdup(parse_ctx()->rw.rr_buf) : NULL
FIXED_lint = hbnf_rr_count(parse_ctx()) ? strdup(parse_ctx()->rw.rr_buf) : NULL
$(BUILD)/%-lint.o: lintwrap.c generated/$$(LINT_$$*).c lint-*.inc lispfmt.h
	$(CC_GEN) -Dparse_text=parse_text_$* -Dparse_text_n=parse_text_n_$* -DLINT_PARSER='"generated/$(LINT_$*).c"' -DLINT_FN=lint_$* \
	 -D"OUT_T=$$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$$/\1/p' generated/$(LINT_$*).c)" -D'LINT_RESET=$(RESET_$*)' -D'LINT_FIXED=$(FIXED_$*)' -c lintwrap.c -o $@
$(BUILD)/cli.o: generated/lispfmt-cli.c
	$(CC_GEN) -Dparse_text=parse_text_cli -Dparse_text_n=parse_text_n_cli -c $< -o $@
$(BUILD)/cfg.o: generated/sift-yaml.c
	$(CC_GEN) -Dparse_text=parse_text_cfg -Dparse_text_n=parse_text_n_cfg -c $< -o $@
$(BUILD)/lsp-json.o: generated/lsp-json.c lspmsg.h
	$(CC_GEN) -Dparse_text=parse_text_lsp -Dparse_text_n=parse_text_n_lsp -c $< -o $@
$(BUILD)/stdmeta.o: generated/stdlib-meta.c stdidx.h
	$(CC_GEN) -Dparse_text=parse_text_meta -Dparse_text_n=parse_text_n_meta -c $< -o $@
$(BUILD)/cout.o: generated/compiler-out.c compiler.h
	$(CC_GEN) -Dparse_text=parse_text_cout -Dparse_text_n=parse_text_n_cout -c $< -o $@
$(BUILD)/compiler.o: compiler.c compiler.h proc.h lsindex.h
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -Wextra -c $< -o $@
$(BUILD)/inflate.o: inflate.c inflate.h
	$(CC) $(CFLAGS) -std=c17 -Wall -Wextra -c $< -o $@
$(BUILD)/proc.o: proc.c proc.h
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -Wextra -c $< -o $@
$(BUILD)/sources.o: sources.c sources.h proc.h
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -Wextra -c $< -o $@
$(BUILD)/stdidx.o: stdidx.c stdidx.h inflate.h sources.h lsindex.h
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -I. -I$(RUNTIME) -c $< -o $@
$(BUILD)/lsindex.o: lsindex.c lsindex.h lsp.h stdidx.h generated/scheme-index.c
	$(CC_GEN) -Dparse_text=parse_text_index -Dparse_text_n=parse_text_n_index -D"OUT_T=$$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$$/\1/p' generated/scheme-index.c)" -c lsindex.c -o $@
$(BUILD)/act.o: act.c act.h generated/scheme-act.c
	$(CC_GEN) -Dparse_text=parse_text_act -Dparse_text_n=parse_text_n_act -D"OUT_T=$$(sed -n 's/^bool parse_text(const char \*text, \(.*\) \*out,$$/\1/p' generated/scheme-act.c)" -c act.c -o $@
$(BUILD)/lsp.o: lsp.c lsp.h lspmsg.h lsindex.h act.h
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -I. -I$(RUNTIME) -c $< -o $@
$(BUILD)/lispfmt.o: lispfmt.c lispfmt.h lsp.h ranges.inc rules.inc rules-examples.inc configkeys.inc $(addsuffix -indent.inc,$(PARSERS))
	$(CC) $(CFLAGS) -std=gnu11 -D_GNU_SOURCE -Wall -I. -I$(RUNTIME) -c $< -o $@

# in the repository: the whole gate; in a tarball: a smoke test
check: all
	@if [ -f ../../tests/lisp-fmt.sh ]; then cd ../.. && sh tests/lisp-fmt.sh; else \
	 out=$$(printf '(define (f x)\n(let ((a 1))\n(a)))\n' | HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent $(BUILD)/lispfmt --dialect=scheme) && \
	 [ "$$out" = "$$(printf '(define (f x)\n  (let ((a 1))\n    (a)))')" ] && echo "check: ok" || { echo "check: FAIL"; exit 1; }; fi

install: all
	mkdir -p $(DESTDIR)$(bindir) $(DESTDIR)$(mandir)/man1 $(DESTDIR)$(mandir)/man5
	cp $(BUILD)/lispfmt $(DESTDIR)$(bindir)/lispfmt.new && chmod 755 $(DESTDIR)$(bindir)/lispfmt.new && mv $(DESTDIR)$(bindir)/lispfmt.new $(DESTDIR)$(bindir)/lispfmt
	cp lispfmt.1 $(DESTDIR)$(mandir)/man1/lispfmt.1 && chmod 644 $(DESTDIR)$(mandir)/man1/lispfmt.1
	cp lispfmt.yaml.5 $(DESTDIR)$(mandir)/man5/lispfmt.yaml.5 && chmod 644 $(DESTDIR)$(mandir)/man5/lispfmt.yaml.5
uninstall:
	rm -f $(DESTDIR)$(bindir)/lispfmt $(DESTDIR)$(mandir)/man1/lispfmt.1 $(DESTDIR)$(mandir)/man5/lispfmt.yaml.5
clean:
	rm -f $(OBJS) $(BUILD)/lispfmt
distclean: clean
	rm -f config.mk
# a tarball that builds with no hbnf and no checkout around it (hbnf_argv.h is copied in beside the sources)
dist: $(DISTFILES)
	rm -rf lispfmt-$(VERSION) && mkdir lispfmt-$(VERSION) lispfmt-$(VERSION)/generated
	for f in $(DISTFILES); do cp $$f lispfmt-$(VERSION)/$$f; done
	cp $(RUNTIME)/hbnf_argv.h $(RUNTIME)/hbnf_skalibs.c $(RUNTIME)/hbnf_skalibs.h lispfmt-$(VERSION)/
	tar cf - lispfmt-$(VERSION) | gzip -9 > lispfmt-$(VERSION).tar.gz && rm -rf lispfmt-$(VERSION)

regen-parsers:
	cd ../.. && HBNF=$(abspath $(HBNF)) sh corpus/lisp/regen-parsers.sh
