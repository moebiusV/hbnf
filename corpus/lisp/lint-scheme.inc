/* lint-scheme.inc -- sift's checkers/scheme.scm and ergonomics.scm, simplify's composition.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_scheme_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_scheme_file once with the whole text. */

static void lr_scheme_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }
static void lr_scheme_file(const char *base, const char *text, size_t n) { (void)base; (void)text; (void)n; }
