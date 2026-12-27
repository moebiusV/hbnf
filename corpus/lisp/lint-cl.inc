/* lint-cl.inc -- Common Lisp rules (sift's checkers/cl.scm, and dangling-paren, special-variable-name and unused-import-from for Common Lisp).
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_cl_list is called by the grammar for every list as its
   closer is read; it is not used here, because these rules want what the grammar's walk does not carry: whether a list is in a quote or in a defpackage, and every atom.
   lr_cl_file walks the text twice (pass 0 collects the exports of the defpackages, the atoms outside them and the in-package; pass 1 reports), each list as
   lr_cl_form (mode: 1 data (a quote, a vector), 2 inside a defpackage, 4 at the top).  Silent unless LINT_DIALECT is cl.
   Rules: mixed-lambda-list, ecase-otherwise, defpackage-use, double-colon, package-prefix, redundant-identity, defun-no-docstring, loop-keyword-style,
   dangling-paren, special-variable-name, unused-import-from.
   Not done: package-prefix does not read the other files of the directory for the exports of the package, as sift does. */

static const char *const lr_cl_loopw[] = { "for", "in", "on", "do", "doing", "collect", "collecting", "append", "appending", "nconc", "nconcing", "sum", "summing", "count",
    "counting", "maximize", "maximizing", "minimize", "minimizing", "when", "unless", "if", "else", "end", "while", "until", "repeat", "initially", "finally", "return",
    "with", "being", "the", "of", "from", "below", "above", "to", "upto", "downto", "by", "then", "across", "into", "named", "thereis", "always", "never", 0 };
static const char *const lr_cl_ll[] = { "lambda", "defun", "defmacro", "defsubst", "defmethod", "defgeneric", "cl-defun", "cl-defmacro", "cl-defsubst", "cl-defmethod", "cl-defgeneric", 0 };
static const char *const lr_cl_ecase[] = { "ecase", "etypecase", "ccase", "ctypecase", 0 };
static int lr_cl_pass;
static const char *lr_cl_base;
static sc_tok lr_cl_pk, lr_cl_used[65536], lr_cl_ex[1024], lr_cl_expk[1024];
static int lr_cl_haspk, lr_cl_nused, lr_cl_nex;

static int lr_cl_on(void) { const char *d = getenv("LINT_DIALECT"); return d && !strcmp(d, "cl"); }
static int lr_cl_hd(sc_tok t, const char *w) { return (size_t)(t.e - t.b) == strlen(w) && strncasecmp(t.b, w, strlen(w)) == 0; }
static int lr_cl_hdin(sc_tok t, const char *const *l) { for (; *l; l++) if (lr_cl_hd(t, *l)) return 1; return 0; }
/* the name of a symbol or keyword atom without its package marker (sift's atom-symbol), or an empty token */
static sc_tok lr_cl_nm(sc_tok t) {
    const char *p = t.b, *c;
    sc_tok none = { t.b, t.b };
    if (!sc_atom(t) || *p == '"' || (*p == '#' && p[1] != ':') || sc_number(t.b, t.e)) return none;
    if (*p == '#') p += 2;
    else if (*p == ':') p++;
    else if ((c = memchr(p, ':', (size_t)(t.e - p))) && c > p) p = c + 1 + (c + 1 < t.e && c[1] == ':');
    t.b = p;
    return t;
}
static int lr_cl_eq(sc_tok t, const char *w) { t = lr_cl_nm(t); return lr_cl_hd(t, w); }
static int lr_cl_same(sc_tok a, sc_tok b) { a = lr_cl_nm(a); b = lr_cl_nm(b); return a.e > a.b && a.e - a.b == b.e - b.b && strncasecmp(a.b, b.b, (size_t)(a.e - a.b)) == 0; }
static void lr_cl_say(const char *at, const char *rule, const char *fmt, sc_tok a) {
    char m[512];
    a = lr_cl_nm(a);
    snprintf(m, sizeof m, fmt, (int)(a.e - a.b), a.b);
    sc_warn(lr_cl_base, at, rule, m);
}

static void lr_cl_form(const char *form, const char *end, sc_tok *k, int nk, int mode) {
    int hd = nk > 0 && *form == '(' && sc_symbol(k[0]), code = hd && !(mode & 1), pos = 1, n;
    sc_tok c[SC_MAX], f[SC_MAX];
    if (nk > 0 && lr_cl_hd(k[0], "defpackage") && hd) {
        for (int i = 2; i < nk; i++) {
            n = sc_is_list(k[i]) ? sc_kids(k[i].b, end, c, SC_MAX) : 0;
            if (n && lr_cl_pass == 0 && lr_cl_eq(c[0], "export"))
                for (int j = 1; j < n && lr_cl_nex < 1024; j++) if (lr_cl_nm(c[j]).e > lr_cl_nm(c[j]).b) { lr_cl_ex[lr_cl_nex] = c[j]; lr_cl_expk[lr_cl_nex++] = k[1]; }
            if (n && lr_cl_pass == 1 && lr_cl_eq(c[0], "use"))
                for (int j = 1; j < n; j++)
                    if (lr_cl_nm(c[j]).e > lr_cl_nm(c[j]).b && !lr_cl_eq(c[j], "cl") && !lr_cl_eq(c[j], "common-lisp"))
                        lr_cl_say(c[j].b, "defpackage-use", "`%.*s` puts every name it exports in scope; `:import-from` names them one at a time", c[j]);
            if (n > 1 && lr_cl_pass == 1 && code && lr_cl_eq(c[0], "import-from"))
                for (int j = 2; j < n; j++) {
                    int used = 0;
                    for (int u = 0; u < lr_cl_nused; u++) used |= lr_cl_same(lr_cl_used[u], c[j]);
                    if (!used && lr_cl_nm(c[j]).e > lr_cl_nm(c[j]).b)
                        for (int q = 0; q < n; q++) if (lr_cl_same(c[q], c[j])) {
                            char m[512];
                            sc_tok p = lr_cl_nm(c[1]), nm = lr_cl_nm(c[j]);
                            snprintf(m, sizeof m, "`%.*s` is imported from %.*s and never used", (int)(nm.e - nm.b), nm.b, p.e > p.b ? (int)(p.e - p.b) : 2, p.e > p.b ? p.b : "#f");
                            sc_warn(lr_cl_base, c[q].b, "unused-import-from", m);
                        }
                }
        }
    }
    if (lr_cl_pass == 0) {
        if ((mode & 4) && code && lr_cl_hd(k[0], "in-package") && nk > 1) {
            lr_cl_pk = lr_cl_nm(k[1]); lr_cl_haspk = lr_cl_pk.e > lr_cl_pk.b;
            if (*k[1].b == '"' && k[1].e - k[1].b > 1) { lr_cl_pk.b = k[1].b + 1; lr_cl_pk.e = k[1].e - 1; lr_cl_haspk = 1; }
        }
        return;
    }
    /* dangling-paren: the closer on a line of its own (a fix where the last datum ends right before the blanks) */
    { const char *e = end - 1, *w = e;
      if (e > form && *e == (*form == '[' ? ']' : ')')) {
          while (w > form && sc_ws((unsigned char)w[-1])) w--;
          if (memchr(w, '\n', (size_t)(e - w))) { sc_warn(lr_cl_base, e, "dangling-paren", "closing parenthesis is on its own line"); if (nk && k[nk - 1].e == w) sc_fix(w, end, sc_str(e, end)); }
      } }
    /* package-prefix: the head of a list is an exported symbol of the package, written without its prefix (a head that is not a symbol counts too) */
    if (nk > 0 && !(mode & 3) && *form == '(' && sc_atom(k[0]) && memchr(k[0].b, ':', (size_t)(k[0].e - k[0].b)) == 0)
        for (int i = 0; i < lr_cl_nex; i++)
            if (lr_cl_same(k[0], lr_cl_ex[i]) && (!lr_cl_haspk || lr_cl_same(lr_cl_pk, lr_cl_expk[i]))) {
                char m[256]; snprintf(m, sizeof m, "exported symbol `%.*s` is used without a package prefix", (int)(k[0].e - k[0].b), k[0].b); sc_warn(lr_cl_base, k[0].b, "package-prefix", m); break;
            }
    if (!code) return;
    /* lambda lists and docstrings: the list after the name (after the qualifiers of a method) */
    if (lr_cl_hd(k[0], "lambda")) pos = 1; else pos = 2;
    if (lr_cl_hd(k[0], "defmethod") || lr_cl_hd(k[0], "cl-defmethod")) while (pos < nk && !sc_is_list(k[pos])) pos++;
    if (lr_cl_hdin(k[0], lr_cl_ll) && pos < nk && sc_is_list(k[pos])) {
        int o = 0, y = 0;
        n = sc_kids(k[pos].b, end, f, SC_MAX);
        for (int i = 0; i < n; i++) { o |= sc_symbol(f[i]) && lr_cl_hd(f[i], "&optional"); y |= sc_symbol(f[i]) && lr_cl_hd(f[i], "&key"); }
        if (o && y) sc_warn(lr_cl_base, k[pos].b, "mixed-lambda-list", "a lambda list with both `&optional` and `&key` reads a caller's first keyword as an optional argument");
    }
    if (lr_cl_hd(k[0], "defun") || lr_cl_hd(k[0], "defmacro") || lr_cl_hd(k[0], "defgeneric") || lr_cl_hd(k[0], "defmethod")) {
        int doc = pos + 1 < nk && *k[pos + 1].b == '"';
        char m[96];
        for (int i = pos + 1; i < nk && lr_cl_hd(k[0], "defgeneric"); i++) {   /* (:documentation "...") is a docstring too (sift misses it) */
            sc_tok d[1];
            doc |= sc_is_list(k[i]) && sc_kids(k[i].b, end, d, 1) == 1 && lr_cl_eq(d[0], "documentation");
        }
        if (!doc) { snprintf(m, sizeof m, "`%.*s` form has no docstring", (int)(k[0].e - k[0].b), k[0].b); sc_warn(lr_cl_base, form, "defun-no-docstring", m); }
    }
    if (lr_cl_hdin(k[0], lr_cl_ecase))
        for (int i = 1; i < nk; i++)
            if (sc_is_list(k[i]) && sc_kids(k[i].b, end, c, 1) == 1 && sc_atom(c[0]) && (lr_cl_eq(c[0], "t") || lr_cl_eq(c[0], "otherwise")))
                sc_warn(lr_cl_base, k[i].b, "ecase-otherwise", "a default clause turns off the exhaustiveness check the form exists for");
    if (lr_cl_hd(k[0], "identity") && nk == 2) sc_warn(lr_cl_base, form, "redundant-identity", "`identity` here adds nothing");
    else if (lr_cl_hd(k[0], "funcall") && nk > 1 && k[1].b[0] == '#' && k[1].b[1] == '\'') sc_warn(lr_cl_base, form, "redundant-identity", "`funcall` of a function name can be a direct call");
    if (lr_cl_hd(k[0], "loop")) {
        const char *style = lint_option("loop-keywords");
        int lit = style && !strcmp(style, "literal"), sym = style && !strcmp(style, "symbolic");
        for (int i = 1; i < nk && (lit || sym); i++) {
            sc_tok nm = lr_cl_nm(k[i]);
            int kw = k[i].b[0] == ':' && k[i].e - k[i].b > 1;
            if (nm.e > nm.b && lr_cl_hdin(nm, lr_cl_loopw) && kw == sym) {
                size_t len = (size_t)(k[i].e - k[i].b);
                char *r = (char *)hbnf_new(len + 2, 1), m[256];
                snprintf(r, len + 2, "%s%.*s", lit ? ":" : "", (int)(len - sym), k[i].b + sym);
                snprintf(m, sizeof m, "LOOP keyword `%.*s` should be written `%s`", (int)len, k[i].b, r);
                sc_warn(lr_cl_base, k[i].b, "loop-keyword-style", m);
                sc_fix(k[i].b, k[i].e, r);
            }
        }
    }
    /* special-variable-name: *earmuffs* for a special variable, +pluses+ for a constant */
    if (nk > 1 && sc_atom(k[1]) && sc_symbol(k[1]) && (lr_cl_hd(k[0], "defparameter") || lr_cl_hd(k[0], "defvar") || lr_cl_hd(k[0], "defconstant"))) {
        int con = lr_cl_hd(k[0], "defconstant"), len = (int)(k[1].e - k[1].b), cc = con ? '+' : '*';
        char m[256];
        if (len < 3 || k[1].b[0] != cc || k[1].e[-1] != cc) {
            snprintf(m, sizeof m, "`%.*s` is %s; Common Lisp writes it `%c%.*s%c`", len, k[1].b, con ? "a constant" : "special", cc, len, k[1].b, cc);
            sc_warn(lr_cl_base, k[1].b, "special-variable-name", m);
        }
    }
}
static void lr_cl_atom(sc_tok t, int mode) {
    const char *p = t.b, *c;
    if (lr_cl_pass == 0 && !(mode & 2) && lr_cl_nused < 65536 && lr_cl_nm(t).e > lr_cl_nm(t).b) lr_cl_used[lr_cl_nused++] = t;
    /* double-colon: a symbol with a marker that ends in two colons */
    if (lr_cl_pass == 1 && *p != '"' && *p != '#' && (c = memchr(p, ':', (size_t)(t.e - p))) && c > p && c + 1 < t.e && c[1] == ':') {
        char m[256]; snprintf(m, sizeof m, "`%.*s` reaches into another package's internals", (int)(t.e - t.b), t.b); sc_warn(lr_cl_base, p, "double-colon", m);
    }
}
static void lr_cl_datum(const char *s, const char *end, int mode) {
    int k = sc_prefix(s);
    sc_tok kids[SC_MAX];
    if (k) { if (s + k < end && !sc_ws((unsigned char)s[k]) && s[k] != ')' && s[k] != ']' && s[k] != ';') lr_cl_datum(s + k, end, *s == '\'' || *s == '`' ? mode | 1 : *s == ',' ? mode & ~1 : mode); return; }
    if (sc_open_w(s)) {
        const char *le = sc_datum(s, end);
        int nk = sc_kids(s, le, kids, SC_MAX), m = mode & ~4;
        lr_cl_form(s, le, kids, nk, mode);
        if (nk && *s == '(' && lr_cl_hd(kids[0], "defpackage")) m |= 2;
        if (*s != '(' || (nk && (lr_cl_hd(kids[0], "quote") || lr_cl_hd(kids[0], "quasiquote")))) m |= 1;
        for (int i = 0; i < nk; i++) lr_cl_datum(kids[i].b, le, m);
    }
    else { sc_tok t = { s, sc_datum(s, end) }; lr_cl_atom(t, mode); }
}
static void lr_cl_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }
static void lr_cl_file(const char *base, const char *text, size_t n) {
    const char *e = text + n, *s;
    if (!lr_cl_on()) return;
    lr_cl_base = base;
    for (lr_cl_pass = 0; lr_cl_pass < 2; lr_cl_pass++)
        for (s = sc_trivia(text, e); s < e; s = sc_trivia(s, e)) { if (*s == ')' || *s == ']') s++; else { lr_cl_datum(s, e, 4); s = sc_datum(s, e); } }
}
