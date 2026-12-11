/* lint-scheme.inc -- sift's checkers/scheme.scm and ergonomics.scm, simplify's composition.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_scheme_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_scheme_file once with the whole text.
   These rules ask where a form stands (sift's for-each-form: not in a quote, a vector, a parameter list, a case datum or a match pattern), which a list
   alone does not say, so lr_scheme_file walks the text once itself, carrying that state down, and lr_scheme_list has nothing to do. */

static int lr_scheme_has(sc_tok t, const char *words) {
    size_t n = (size_t)(t.e - t.b);
    for (const char *p = words; *p; p += strcspn(p, " ") + (p[strcspn(p, " ")] != 0)) if (strcspn(p, " ") == n && memcmp(p, t.b, n) == 0) return 1;
    return 0;
}
static char *lr_scheme_s(const char *s) { return sc_str(s, s + strlen(s)); }
/* the children of a list that is not a vector and begins with a symbol (their number, at most max), else 0 */
static int lr_scheme_call(sc_tok t, const char *end, sc_tok *k, int max) {
    int n = sc_is_list(t) && *t.b != '#' ? sc_kids(t.b, end, k, max) : 0;
    return n && sc_symbol(k[0]) ? n : 0;
}
static int lr_scheme_head(sc_tok t, const char *end, const char *name) { sc_tok h[1]; return lr_scheme_call(t, end, h, 1) && sc_is(h[0], name); }
/* how many arguments of a clause-taking form come before its clauses */
static int lr_scheme_lead(sc_tok h) {
    return lr_scheme_has(h, "condition-case syntax-case") ? 2
         : lr_scheme_has(h, "case ecase ccase typecase etypecase ctypecase cl-case cl-ecase cl-typecase cl-etypecase pcase handler-case restart-case match match* syntax-parse") ? 1
         : lr_scheme_has(h, "match-lambda match-lambda*") ? 0 : 999;
}
static int lr_scheme_head_in(sc_tok t, const char *end, const char *words) { sc_tok h[1]; return lr_scheme_call(t, end, h, 1) && lr_scheme_has(h[0], words); }
/* sift's complexity.scm: the decisions under a definition (not under a definition inside it, nor a quoted datum); a decision at nesting n costs 1 + n */
static const char *const lr_scheme_defs = "define define* define-public define-record-type define-syntax define-syntax-rule define-macro define-inlinable define-values define-constant define-primitive define-option-constant lambda define-lambda"
    " defun defmacro defsubst defcustom defvar defconst defalias cl-defun cl-defmacro cl-defgeneric cl-defmethod defmethod defgeneric defstruct defclass deftype define-derived-mode define-minor-mode define-globalized-minor-mode";
static void lr_scheme_cx(sc_tok t, const char *end, int nest, int *score, int *decisions) {
    sc_tok k[SC_MAX];
    int p = sc_prefix(t.b), n, dec;
    if (p) { if (p == 1 && *t.b == '\'') return; if (t.b + p < t.e) lr_scheme_cx((sc_tok){ t.b + p, t.e }, end, nest, score, decisions); return; }
    if (!sc_is_list(t)) return;
    n = sc_kids(t.b, end, k, SC_MAX);
    dec = *t.b != '#' && n && sc_symbol(k[0]) && lr_scheme_has(k[0], "if when unless cond case case-lambda and or let let* letrec letrec* let-values let*-values do loop dolist dotimes while guard condition-case"
                                                                  " ignore-errors unwind-protect cond-expand typecase etypecase handler-case restart-case catch throw");
    if (dec) { ++*decisions; *score += 1 + nest; }
    for (int i = 0; i < n; i++)
        if (!(lr_scheme_head_in(k[i], end, lr_scheme_defs)))
            lr_scheme_cx(k[i], end, nest + dec, score, decisions);
}
static int lr_scheme_depth(sc_tok t, const char *end) {
    sc_tok k[SC_MAX];
    int n = sc_is_list(t) ? sc_kids(t.b, end, k, SC_MAX) : -1, m = 0;
    for (int i = 0; i < n; i++) { int e = lr_scheme_depth(k[i], end); if (e > m) m = e; }
    return n < 0 ? 0 : m + 1;
}
/* the rules that look at every list, quoted or not (qq: a quasiquote encloses it, with no comma between) */
static void lr_scheme_any(const char *base, sc_tok t, const char *end, sc_tok *k, int n, int qq, int hs) {
    if (hs && !strcmp(lint_dialect(), "scheme") && (sc_is(k[0], "lambda") || (sc_is(k[0], "define") && n > 1 && sc_is_list(k[1])))) {
        int i = 2, seen = 0;
        if (i < n && *k[i].b == '"') i++;
        for (; i < n; i++)
            if (!lr_scheme_head(k[i], end, "define")) seen = 1;
            else if (seen) sc_warn(base, k[i].b, "internal-define", "`define` inside a procedure body, after the first expression");
    }
    /* (key . ,value), or (key . , value) as the tokens come: the dot, a comma, the value */
    if (qq && n >= 3 && sc_is(k[1], ".") && ((n == 3 && sc_prefix(k[2].b) == 1 && *k[2].b == ',' && k[2].e - k[2].b > 1) || (n == 4 && sc_is(k[2], ",")))) {
        const char *comma_end = k[2].b + 1, *v = n == 3 ? comma_end : k[3].b, *p = k[1].e;
        int same = memchr(comma_end, '\n', (size_t)(v - comma_end)) == NULL;
        sc_warn(base, t.b, "quasiquote-dotted-unquote", "a dotted pair with an unquote in its tail, which `unquote` written out says the same way");
        while (p < k[2].b && sc_ws((unsigned char)*p)) p++;
        if (p == k[2].b) sc_fix(k[1].b, same ? v : comma_end, lr_scheme_s(same ? "unquote " : "unquote"));
    }
}
/* a form in the indentation table is a special form or a known macro, and knows its own argument list (lispfmt.c has the table; a test program of the grammar alone has none) */
extern int lispfmt_indent_known(const char *dialect, const char *name, size_t n) __attribute__((weak));
/* the rules of a form in a place where code is evaluated; k[0] is its symbol */
static void lr_scheme_form(const char *base, sc_tok t, const char *end, sc_tok *k, int nk) {
    sc_tok *a = k + 1, f[SC_MAX], b[3];
    int na = nk - 1, i, nb;
    char m[320];
    if (lr_scheme_has(k[0], "cond case match match* match-lambda match-lambda*")) {   /* brackets=square|parens|preserve; Scheme and Racket default to square */
        const char *bs = lint_option("brackets"), *dia = lint_dialect();
        char want = bs ? (!strcmp(bs, "square") ? '[' : !strcmp(bs, "parens") ? '(' : 0) : !strcmp(dia, "scheme") || !strcmp(dia, "racket") ? '[' : 0;
        for (i = want ? (sc_is(k[0], "cond") ? 0 : lr_scheme_lead(k[0])) : na; i < na; i++)
            if ((*a[i].b == '(' || *a[i].b == '[') && *a[i].b != want && (a[i].e[-1] == ')' || a[i].e[-1] == ']')) {
                char *r = sc_str(a[i].b, a[i].e);
                sc_tok c[SC_MAX];
                int hd = sc_kids(a[i].b, end, c, SC_MAX) >= 1 && sc_is_list(c[0]);
                if (hd) { sc_tok in[1]; hd = sc_kids(c[0].b, end, in, 1) >= 1; if (hd) c[0] = in[0]; }      /* a clause `((a x) body)` is named by the head of its head, as sift's node-head-name of node-head */
                hd = hd && sc_symbol(c[0]);
                snprintf(m, sizeof m, "`%.*s` clause is written with %s; this project writes it with %s", hd ? (int)(c[0].e - c[0].b) : 6, hd ? c[0].b : "clause",
                         want == '[' ? "parentheses" : "square brackets", want == '[' ? "square brackets" : "parentheses");
                sc_warn(base, a[i].b, "clause-brackets", m);
                r[0] = want; r[a[i].e - a[i].b - 1] = want == '[' ? ']' : ')';
                sc_fix(a[i].b, a[i].e, r);
            }
    }
    if (lr_scheme_has(k[0], "letrec letrec*") && na >= 1 && sc_is_list(a[0])) {
        sc_tok bs[SC_MAX], names[SC_MAX];
        int nn = 0;
        nb = sc_kids(a[0].b, end, bs, SC_MAX);
        for (i = 0; i < nb; i++) if (sc_is_list(bs[i]) && sc_kids(bs[i].b, end, b, 3) >= 2 && !sc_is_list(b[0])) names[nn++] = b[0];
        if (nb == 1 && nn == 1) { sc_kids(bs[0].b, end, b, 3); if (sc_count(b[1].b, b[1].e, b[0]) == 0) { snprintf(m, sizeof m, "`%.*s` with one binding that is not recursive; use `let`", (int)(k[0].e - k[0].b), k[0].b); sc_warn(base, t.b, "letrec-single-binding", m); } }
        for (i = 0; i < nb && sc_is(k[0], "letrec") && !strcmp(lint_dialect(), "scheme"); i++)
            if (sc_is_list(bs[i]) && sc_kids(bs[i].b, end, b, 3) >= 2 && !sc_is_list(b[0]) && !lr_scheme_head(b[1], end, "lambda"))
                for (int j = 0; j < nn; j++)
                    if (sc_count(b[1].b, b[1].e, names[j]) > 0) {
                        snprintf(m, sizeof m, "this initializer refers to `%.*s`, which `letrec` has not assigned yet; `letrec*` evaluates them in order", (int)(names[j].e - names[j].b), names[j].b);
                        sc_warn(base, b[1].b, "letrec-init-reference", m);
                        break;
                    }
    }
    if (lr_scheme_has(k[0], "define define* define-public lambda lambda*") && !strcmp(lint_dialect(), "scheme") && na >= 2 && sc_is_list(a[0]) && *a[1].b == '"') {
        nb = sc_kids(a[0].b, end, f, SC_MAX);
        for (i = 1; i < nb; i++) {
            size_t len = (size_t)(f[i].e - f[i].b);
            snprintf(m, sizeof m, "@var{%.*s}", (int)len, f[i].b);
            if (sc_atom(f[i]) && f[i].b[0] != ':' && !(f[i].b[0] == '#' && f[i].b[1] == ':') && !(f[i].b[0] == '&' && len > 1) && memchr(f[i].b, '.', len) == NULL
                && memmem(a[1].b, (size_t)(a[1].e - a[1].b), m, strlen(m)) == NULL) {
                snprintf(m, sizeof m, "the docstring does not document `@var{%.*s}`", (int)len, f[i].b);
                sc_warn(base, a[1].b, "docstring-texinfo", m);
            }
        }
    }
    {   /* keyword-arguments: a call, not a declaration or a definition, with too many positional arguments */
        int paired = lr_scheme_has(k[0], "setq setq-default setq-local setopt setf psetf psetq"), count = paired ? na / 2 : na, maxp = (int)lint_option_long("max-positional", 5);
        if (count > (paired ? 2 * maxp : maxp) && (paired || !lispfmt_indent_known || !lispfmt_indent_known(lint_dialect(), k[0].b, (size_t)(k[0].e - k[0].b))) && !lint_option_has("field-macros", "(package operating-system)", k[0].b, (size_t)(k[0].e - k[0].b)) && !sc_in(k[0], sc_def_heads)
            && !lr_scheme_has(k[0], "define-module use-modules import export re-export include include-ci include-library-declarations library define-library cond-expand declare in-package defpackage require provide use-package require-theme declare-function eval-after-load with-eval-after-load eval-when-compile eval-when proclaim declaim"
                                    " list vector list* append apply call-with-values values format error warn display string-append string-join + * and or begin cond case ")
            && (paired || !lr_scheme_has(k[0], "lambda lambda* case-lambda define define* define-public define-syntax define-syntax-rule define-record-type define-values define-module define-class define-generic define-method define-inlinable define-constant library define-library import export include include-ci include-library-declarations eval-when with-syntax syntax-parameterize define-syntax-parameter identifier-syntax quasisyntax unsyntax unsyntax-splicing package/inherit origin gexp ungexp ungexp-splicing modify-phases add-before add-after replace delete substitute* modify-inputs substitute-keyword-arguments call-with-prompt call-with-port test-eq with-fluids match-record with-imported-modules with-extensions let let* letrec letrec* let-values let*-values let-syntax letrec-syntax let-optionals let-keywords cond case cond-expand when unless if and or begin do delay delay-force force parameterize with-exception-handler guard dynamic-wind call-with-values call-with-current-continuation call/cc with-input-from-file with-output-to-file call-with-output-string call-with-input-string quasiquote unquote unquote-splicing quote syntax-rules syntax-case match-lambda match assert test test-assert test-equal test-error test-group assert-equal assert-true assert-false assert-error assert-no-error assert-raises assert-eq assert-eqv assert-contains assert-matches assert-empty assert-in-range assert-not-equal assert-length assert-one-of suite test-each suite-each scenario given when-step then and-step but-step while benchmark veritas-run data-driven")))
        {
            for (i = 0; i < na && !(a[i].b[0] == ':' || (a[i].b[0] == '#' && a[i].b[1] == ':')); i++) ;
            if (i == na) {
                if (paired) snprintf(m, sizeof m, "`%.*s` states %d pairs in one form; split it", (int)(k[0].e - k[0].b), k[0].b, count);
                else snprintf(m, sizeof m, "`%.*s` takes %d positional arguments; consider `%s`", (int)(k[0].e - k[0].b), k[0].b, count, lint_is("racket") ? "#:key" : ":key");
                sc_warn(base, t.b, "keyword-arguments", m);
            }
        }
    }
    if (lr_scheme_has(k[0], lr_scheme_defs)) {   /* cognitive-complexity and cyclomatic-complexity: a definition over its budget */
        int score = 0, decisions = 0;
        lr_scheme_cx(t, end, 0, &score, &decisions);
        if (score > lint_option_long("max-cognitive-complexity", 15)) { snprintf(m, sizeof m, "this definition's cognitive complexity is %d, over the budget of %ld; split it", score, lint_option_long("max-cognitive-complexity", 15)); sc_warn(base, t.b, "cognitive-complexity", m); }
        if (decisions + 1 > lint_option_long("max-cyclomatic-complexity", 10)) { snprintf(m, sizeof m, "this definition has %d paths, over the budget of %ld; split it", decisions + 1, lint_option_long("max-cyclomatic-complexity", 10)); sc_warn(base, t.b, "cyclomatic-complexity", m); }
    }
    if (lr_scheme_has(k[0], "define define* define-public lambda let let* letrec letrec* let-values let*-values parameterize defun defmacro defsubst cl-defun cl-defmacro defmethod defgeneric")) {
        int skip = lr_scheme_has(k[0], "defun defmacro defsubst cl-defun cl-defmacro defmethod defgeneric") ? 3 : 2;
        for (i = skip; i < nk; i++) {
            int depth, elements;
            if (!sc_is_list(k[i])) continue;   /* a docstring is not a list either */
            depth = lr_scheme_depth(k[i], end);
            elements = sc_kids(k[i].b, end, f, SC_MAX);
            if (depth > lint_option_long("max-depth", 6)) { snprintf(m, sizeof m, "this body form nests %d deep; bind part of it", depth); sc_warn(base, k[i].b, "wrap-in-let", m); }
            else if (elements > lint_option_long("max-elements", 20) && !(elements && *k[i].b != '#' && sc_symbol(f[0]) && lr_scheme_has(f[0], "cond case"))) {
                snprintf(m, sizeof m, "this body form has %d elements; bind part of it in a `let`", elements);
                sc_warn(base, k[i].b, "wrap-in-let", m);
            }
        }
    }
    if (sc_is(k[0], "lambda") && na == 2 && sc_is_list(a[0]) && sc_kids(a[0].b, end, b, 2) == 1 && sc_symbol(b[0]) && b[0].b[0] != '&') {
        sc_tok o[3], in[3];
        static const char *const special = "if when unless cond case case-lambda and or not let let* letrec letrec* let-values let*-values let-syntax letrec-syntax lambda define define* define-public define-syntax define-values begin do delay delay-force force make-promise parameterize guard quote quasiquote unquote unquote-splicing set! syntax-rules syntax-case named-lambda lambda* λ match match* match-lambda match-lambda* match-let match-let* syntax syntax-parse quasisyntax unsyntax unsyntax-splicing syntax-quote quote-syntax for for/list for*/list for/vector for*/vector for/hash for/and for/or for/first for/last for/sum for/product for/set for/fold for*/fold with-handlers with-handlers* struct define/contract define/match module module* module+ let/cc let/ec defun defmacro defsubst defvar defconst defcustom defparameter defclass defmethod defgeneric defstruct declare function let-over-lambda the the-future future";
        if (lr_scheme_call(a[1], end, o, 3) == 2 && lr_scheme_call(o[1], end, in, 3) == 2 && !lr_scheme_has(o[0], special) && !lr_scheme_has(in[0], special) && sc_tok_eq(in[1], b[0])) {
            snprintf(m, sizeof m, "`(lambda (%.*s) (%.*s (%.*s %.*s)))` is `(compose %.*s %.*s)`", (int)(b[0].e - b[0].b), b[0].b, (int)(o[0].e - o[0].b), o[0].b, (int)(in[0].e - in[0].b), in[0].b, (int)(b[0].e - b[0].b), b[0].b, (int)(o[0].e - o[0].b), o[0].b, (int)(in[0].e - in[0].b), in[0].b);
            if (lint_is("scheme") || lint_is("racket")) { sc_warn(base, t.b, "composition", m); sc_fix(t.b, t.e, sc_make("(compose", o, 1, in, 1, ")")); }
        }
    }
}
/* one token and everything under it.  d: in data (a quote, a vector, a parameter list); qq: under a quasiquote with no comma between;
   st: 0 code, 1 a clause (its first element is a pattern), 2 a pattern (only ? and app, and == let code back in) */
static void lr_scheme_walk(const char *base, sc_tok t, const char *end, int d, int qq, int st) {
    sc_tok k[SC_MAX];
    int p = sc_prefix(t.b), n, hs, vec, dn, qn, lead;
    if (p) {
        sc_tok c = { t.b + p, t.e };
        int tick = p == 1 && *t.b == '`', comma = p == 1 && *t.b == ',';
        int open = (p == 1 && strchr("'`", *t.b)) || strncmp(t.b, "#`", 2) == 0, close = *t.b == ',' || strncmp(t.b, "#,", 2) == 0;
        if (c.b < c.e) lr_scheme_walk(base, c, end, open ? 1 : close ? 0 : d, tick ? 1 : comma ? 0 : qq, st == 2 ? 2 : 0);
        return;
    }
    if (!sc_is_list(t)) return;
    n = sc_kids(t.b, end, k, SC_MAX);
    vec = *t.b == '#';
    hs = !vec && n && sc_symbol(k[0]);
    if (n) lr_scheme_any(base, t, end, k, n, qq, hs);
    if (hs && !d && st != 2) lr_scheme_form(base, t, end, k, n);
    dn = vec ? 1 : hs && lr_scheme_has(k[0], "unquote unquote-splicing unsyntax unsyntax-splicing") ? 0
       : hs && lr_scheme_has(k[0], "quote quasiquote quasisyntax define-module use-modules import export re-export include include-ci include-library-declarations require provide require-theme declare-function defpackage in-package declare declaim proclaim") ? 1 : d;
    qn = hs && sc_is(k[0], "quasiquote") ? 1 : hs && sc_is(k[0], "unquote") ? 0 : qq;
    lead = hs ? lr_scheme_lead(k[0]) : 999;
    for (int i = 0; i < n; i++) {
        int s = 0, arg = i ? i - 1 : 0;
        if (st == 1) s = i == 0 ? 2 : 0;
        else if (st == 2) s = hs && (sc_is(k[0], "==") || (i == 1 && lr_scheme_has(k[0], "? app"))) ? 0 : 2;
        else if (hs) s = sc_is(k[0], "syntax-case") && arg == 1 ? 2 : arg >= lead ? 1 : 0;
        int cd = hs && ((i == 1 && lr_scheme_has(k[0], "lambda lambda* case-lambda define define* define-public define-inlinable define-values destructuring-bind"))
                     || (i == 2 && lr_scheme_has(k[0], "defun defmacro defsubst cl-defun cl-defmacro cl-defsubst cl-defmethod defmethod defgeneric cl-defgeneric defsetf define-setf-expander"))) ? 1 : dn;
        /* empty-form (Scheme and Racket): `()` as an argument of a call, in code (not data, not a pattern), where it is no parameter list or literal list */
        if (i && hs && !vec && !cd && s != 2 && sc_is_list(k[i]) && *k[i].b != '#' && sc_kids(k[i].b, end, (sc_tok[1]){ 0 }, 1) == 0
            && (!strcmp(lint_dialect(), "scheme") || !strcmp(lint_dialect(), "racket"))
            && !lr_scheme_has(k[0], "lambda λ lambda* define define* define-public let let* letrec letrec* let-values let*-values case-lambda do guard parameterize with-exception-handler define-values syntax-rules syntax-case"))
            sc_warn(base, k[i].b, "empty-form", "`()` is not a value here; the empty list needs quoting");
        lr_scheme_walk(base, k[i], end, cd, qn, s);
    }
}

static void lr_scheme_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }
static void lr_scheme_file(const char *base, const char *text, size_t n) {
    const char *s = text, *end = text + n;
    for (;;) {
        sc_tok t;
        s = sc_trivia(s, end);
        if (s >= end) break;
        t.b = s; t.e = sc_datum(s, end);
        lr_scheme_walk(base, t, end, 0, 0, 0);
        s = t.e;
    }
}
