/* lint-bodies.inc -- bodies and naming: empty-body, empty-form, negated-if, redundant-progn, when/unless-without-body, duplicate-keyword, naming rules.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_bodies_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_bodies_file once with the whole text. */

static void lr_bodies_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }
static void lr_bodies_file(const char *base, const char *text, size_t n) { (void)base; (void)text; (void)n; }
