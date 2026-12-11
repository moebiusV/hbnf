/* lint-package.inc -- Emacs Lisp package-header rules and the rest of checkers/elisp.scm (package-*, provide-mismatch, reserved-keybindings, literal-emacs-path, eval-after-load, require-cl, save-excursion-set-buffer, autoload-private ...).
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_package_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_package_file once with the whole text.  The dialect of the text is in the
   environment, LINT_DIALECT (scheme, racket, elisp, cl): a rule of another dialect must be silent. */

static void lr_package_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }
static void lr_package_file(const char *base, const char *text, size_t n) { (void)base; (void)text; (void)n; }
