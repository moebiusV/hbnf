/* lint-bodies.inc -- bodies and naming: empty-body, empty-form, negated-if, redundant-progn, when/unless-without-body, duplicate-keyword,
   naming-convention, predicate-name, single-letter-name, nesting-depth (sift's checkers/bodies.scm, naming.scm, ergonomics.scm; Scheme dialect).
   Included by scheme-scope.hbnf after the helpers.  These rules ask whether a form is code or quoted data, which the list-by-list callback cannot
   know, so the work is lr_bodies_file's: one walk of the text that carries that one bit.  lr_bodies_list has nothing to do.
   Not here: special-variable-name (sift runs it for Emacs Lisp and Common Lisp only), and the match-pattern exemption of empty-form. */
static const char *const lr_bodies_params[] = { "lambda", "lambda*", "define", "define*", "define-public", "let", "let*", "letrec", "letrec*", "let-values", "let*-values",
    "case-lambda", "do", "guard", "parameterize", "with-exception-handler", "define-values", "syntax-rules", "syntax-case", 0 };
static const char *const lr_bodies_nobody[] = { "let", "let*", "letrec", "letrec*", "flet", "labels", "lambda", 0 };
static const char *const lr_bodies_lets[] = { "let", "let*", "letrec", "letrec*", "let-values", "let*-values", 0 };
static const char *const lr_bodies_skip1[] = { "lambda", "lambda*", "cl-lambda", 0 };
static const char *const lr_bodies_skip2[] = { "let", "let*", "letrec", "letrec*", "let-values", "let*-values", "flet", "labels", "macrolet", "symbol-macrolet", "define", "define*", "define-public", 0 };
static const char *const lr_bodies_skip3[] = { "defun", "defmacro", "defsubst", "cl-defun", "cl-defmacro", "cl-defsubst", "defmethod", "defgeneric", 0 };
static const char *const lr_bodies_named1[] = { "define", "define*", "define-public", "define-syntax", "define-inlinable", 0 };
static const char *const lr_bodies_named2[] = { "defun", "defmacro", "defsubst", "cl-defun", "cl-defmacro", "cl-defsubst", "defmethod", "defgeneric", "defvar", "defconst", "defcustom",
    "defparameter", "defconstant", "defface", "defalias", "define-minor-mode", "define-derived-mode", 0 };
static const char *const lr_bodies_cond[] = { "if", "cond", "case", "when", "unless", "and", "or", "do", "loop", "while", "match", "pcase", "cond-expand", "if-let", "when-let", "if-let*",
    "when-let*", "typecase", "etypecase", "ctypecase", "ecase", "ccase", "handler-case", "restart-case", 0 };
static const char *const lr_bodies_bool[] = { "=", "<", ">", "<=", ">=", "eq?", "eqv?", "equal?", "not", "null?", "pair?", "list?", "number?", "string?", "symbol?", "boolean?", "char?",
    "vector?", "procedure?", "zero?", "positive?", "negative?", "odd?", "even?", "string=?", "string<?", "string>?", "memq", "memv", "member", "assq", "assv", "assoc", "null", "empty?",
    "any", "every", "eq", "eql", "equal", "atom", "consp", "listp", "stringp", "numberp", "symbolp", "functionp", "zerop", "evenp", "oddp", "plusp", "minusp", "endp", 0 };

static int lr_bodies_l(sc_tok t) { return sc_is_list(t) && *t.b != '#'; }
static int lr_bodies_suffix(sc_tok t, const char *s) { size_t n = strlen(s); return (size_t)(t.e - t.b) >= n && memcmp(t.e - n, s, n) == 0; }
static int lr_bodies_keyword(sc_tok t) { return t.b[0] == ':' && t.e - t.b > 1; }
/* the number of forms before the body of the definition or binder with this head, or -1 */
static int lr_bodies_skip(sc_tok h) { return sc_in(h, lr_bodies_skip1) ? 1 : sc_in(h, lr_bodies_skip2) ? 2 : sc_in(h, lr_bodies_skip3) ? 3 : -1; }
/* the first body form at index skip, after a docstring */
static int lr_bodies_start(sc_tok *k, int nk, int skip) { return skip < nk && k[skip].b[0] == '"' ? skip + 1 : skip; }
static void lr_bodies_say(const char *base, sc_tok at, const char *rule, const char *post) {
    char m[512];
    snprintf(m, sizeof m, "`%.*s`%s", (int)(at.e - at.b), at.b, post);
    sc_warn(base, at.b, rule, m);
}
/* the atom that names the definition k, if any */
static int lr_bodies_defname(const char *end, sc_tok *k, int nk, sc_tok *name) {
    sc_tok f[1];
    if (nk < 2) return 0;
    if (sc_in(k[0], lr_bodies_named1) && lr_bodies_l(k[1])) { if (sc_kids(k[1].b, end, f, 1) < 1) return 0; *name = f[0]; return sc_symbol(f[0]); }
    if (!sc_in(k[0], lr_bodies_named1) && !sc_in(k[0], lr_bodies_named2)) return 0;
    *name = k[1];
    return sc_symbol(k[1]);
}
/* the deepest chain of conditionals under t */
static int lr_bodies_depth(sc_tok t, const char *end) {
    sc_tok k[SC_MAX];
    int n, m = 0;
    if (!lr_bodies_l(t)) return 0;
    n = sc_kids(t.b, end, k, SC_MAX);
    for (int i = 0; i < n; i++) { int d = lr_bodies_depth(k[i], end); if (d > m) m = d; }
    return m + (n > 0 && sc_in(k[0], lr_bodies_cond));
}
/* the checks of one form that is code */
static void lr_bodies_form(const char *base, sc_tok t, const char *end, sc_tok *k, int nk) {
    sc_tok *a = k + 1, q[SC_MAX], name;
    int na = nk - 1, skip = lr_bodies_skip(k[0]), start;
    char m[512], rule[64];
    if (sc_is(k[0], "cond")) {
        int any = 0;
        for (int i = 0; i < na; i++) if (lr_bodies_l(a[i])) { any = 1; if (sc_kids(a[i].b, end, q, 2) < 2) sc_warn(base, a[i].b, "empty-body", "`cond` clause has no body"); }
        if (!any) sc_warn(base, t.b, "empty-body", "`cond` form has no clauses");
    }
    if (nk < 3 && sc_in(k[0], lr_bodies_nobody)) { snprintf(m, sizeof m, "`%.*s` form has no body", (int)(k[0].e - k[0].b), k[0].b); sc_warn(base, t.b, "empty-body", m); }
    if (nk < 3 && (sc_is(k[0], "when") || sc_is(k[0], "unless"))) {
        snprintf(rule, sizeof rule, "%.*s-without-body", (int)(k[0].e - k[0].b), k[0].b);
        snprintf(m, sizeof m, "`%.*s` form has no body", (int)(k[0].e - k[0].b), k[0].b);
        sc_warn(base, t.b, rule, m);
    }
    if ((sc_is(k[0], "if") || sc_is(k[0], "when")) && na >= 1 && lr_bodies_l(a[0]) && sc_kids(a[0].b, end, q, 3) == 2 && sc_is(q[0], "not")) {
        snprintf(m, sizeof m, "`%.*s` with a negated test is an `unless`", (int)(k[0].e - k[0].b), k[0].b);
        sc_warn(base, t.b, "negated-if", m);
        sc_fix(t.b, t.e, sc_make("(unless", q + 1, 1, a + 1, na - 1, ")"));
    }
    start = skip >= 0 ? lr_bodies_start(k, nk, skip) : nk;
    if (skip >= 0 && nk - start == 1 && lr_bodies_l(k[start]) && sc_kids(k[start].b, end, q, SC_MAX) >= 1 && sc_is(q[0], "progn")) {
        int nq = sc_kids(k[start].b, end, q, SC_MAX);
        snprintf(m, sizeof m, "redundant `progn` as the only body of `%.*s`", (int)(k[0].e - k[0].b), k[0].b);
        sc_warn(base, k[start].b, "redundant-progn", m);
        sc_fix(k[start].b, k[start].e, sc_make("", q + 1, nq - 1, 0, 0, ""));
    }
    if (lr_bodies_defname(end, k, nk, &name)) {
        size_t len = (size_t)(name.e - name.b);
        int alnum = 0, lower = 0, camel = 0;
        for (size_t i = 0; i < len; i++) {
            unsigned char c = (unsigned char)name.b[i];
            alnum |= c >= 0x80 || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
            camel |= lower && c >= 'A' && c <= 'Z';
            lower = c >= 'a' && c <= 'z';
        }
        if (alnum && memchr(name.b, '_', len)) lr_bodies_say(base, name, "naming-convention", " has an underscore; Lisp names use hyphens");
        else if (alnum && camel) lr_bodies_say(base, name, "naming-convention", " is camelCase; Lisp names use hyphens");
        else if (alnum && len > 1 && name.b[0] >= 'A' && name.b[0] <= 'Z') lr_bodies_say(base, name, "naming-convention", " starts with a capital; Lisp names are lower case");
        start = lr_bodies_start(k, nk, skip >= 0 ? skip : 2);
        if (start < nk && lr_bodies_l(k[nk - 1]) && sc_kids(k[nk - 1].b, end, q, 1) == 1 && (sc_in(q[0], lr_bodies_bool) || lr_bodies_suffix(q[0], "?") || lr_bodies_suffix(q[0], "-p"))
            && !lr_bodies_suffix(name, "?") && !lr_bodies_suffix(name, "-p")) {
            snprintf(m, sizeof m, " returns a boolean; name it `%.*s?`", (int)len, name.b);
            lr_bodies_say(base, name, "predicate-name", m);
        }
    }
    if (sc_in(k[0], lr_bodies_lets) || sc_in(k[0], lr_bodies_skip1) || sc_in(k[0], lr_bodies_skip3) || sc_in(k[0], lr_bodies_named1)) {
        int bind = sc_in(k[0], lr_bodies_lets), at = sc_in(k[0], lr_bodies_skip3) ? 2 : 1;
        sc_tok el[SC_MAX];
        if (nk > at && lr_bodies_l(k[at]) && !(sc_in(k[0], lr_bodies_named1) && sc_in(k[0], lr_bodies_skip3))) {
            int ne = sc_kids(k[at].b, end, el, SC_MAX);
            for (int i = sc_in(k[0], lr_bodies_named1) ? 1 : 0; i < ne; i++) {
                sc_tok n = el[i];
                if (bind && lr_bodies_l(n) && sc_kids(n.b, end, q, 1) == 1) n = q[0];
                if (sc_symbol(n) && n.e - n.b == 1 && ((n.b[0] | 32) >= 'a' && (n.b[0] | 32) <= 'z') && n.b[0] != 'i' && n.b[0] != 'j')
                    lr_bodies_say(base, n, "single-letter-name", " is a single-letter name; give it a word, or list it in `single-letter-names`");
            }
        }
    }
    if (sc_in(k[0], sc_def_heads) && skip >= 0 && !sc_in(k[0], lr_bodies_lets)) {
        int d = 0;
        for (int i = lr_bodies_start(k, nk, skip); i < nk; i++) { int x = lr_bodies_depth(k[i], end); if (x > d) d = x; }
        if (d > 4) { snprintf(m, sizeof m, "this definition chains %d conditionals deep; split it", d); sc_warn(base, t.b, "nesting-depth", m); }
    }
}
/* t and what is under it; code is false inside a quote (and the datum of a case clause), true again under an unquote */
static void lr_bodies_walk(const char *base, sc_tok t, const char *end, int code) {
    sc_tok k[SC_MAX], c[SC_MAX];
    int p = t.b < t.e ? sc_prefix(t.b) : 0, nk;
    if (p) { lr_bodies_walk(base, (sc_tok){ t.b + p, t.e }, end, t.b[0] == ',' || t.b[1] == ',' ? 1 : t.b[0] == '\'' || t.b[0] == '`' || t.b[1] == '`' ? 0 : code); return; }
    if (!lr_bodies_l(t)) return;
    nk = sc_kids(t.b, end, k, SC_MAX);
    if (nk < 1) return;
    for (int i = 0; i < nk; i++)
        if (lr_bodies_keyword(k[i]) && !sc_is(k[0], "cond") && !sc_is(k[0], "case"))
            for (int j = 0; j < i; j++) if (sc_tok_eq(k[i], k[j])) { char m[256]; snprintf(m, sizeof m, "`%.*s` is given twice in this call; the second one wins", (int)(k[i].e - k[i].b), k[i].b); sc_warn(base, k[i].b, "duplicate-keyword", m); break; }
    if (sc_symbol(k[0]) && code) {
        lr_bodies_form(base, t, end, k, nk);
        if (!sc_in(k[0], lr_bodies_params))
            for (int i = 1; i < nk; i++) if (lr_bodies_l(k[i]) && sc_kids(k[i].b, end, c, 1) == 0) sc_warn(base, k[i].b, "empty-form", "`()` is not a value here; the empty list needs quoting");
    }
    for (int i = 1; i < nk; i++) {
        int sub = sc_is(k[0], "quote") || sc_is(k[0], "quasiquote") || sc_is(k[0], "quasisyntax") ? 0 : sc_is(k[0], "unquote") || sc_is(k[0], "unquote-splicing") ? 1 : code;
        if ((i == 1 && (sc_in(k[0], sc_def_heads) || sc_in(k[0], lr_bodies_skip1))) || (i == 2 && sc_in(k[0], lr_bodies_skip3))) continue;   /* the formals are not code */
        if (i >= 2 && (sc_is(k[0], "case") || sc_is(k[0], "ecase")) && lr_bodies_l(k[i])) {
            int nc = sc_kids(k[i].b, end, c, SC_MAX);
            for (int j = 0; j < nc; j++) lr_bodies_walk(base, c[j], end, j ? sub : 0);
        } else lr_bodies_walk(base, k[i], end, sub);
    }
}
static void lr_bodies_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }
static void lr_bodies_file(const char *base, const char *text, size_t n) {
    const char *s = text, *end = text + n, *e;
    for (s = sc_trivia(s, end); s < end; s = sc_trivia(e, end)) { e = sc_datum(s, end); lr_bodies_walk(base, (sc_tok){ s, e }, end, 1); }
}
