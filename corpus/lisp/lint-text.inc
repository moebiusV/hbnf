/* lint-text.inc -- whitespace, comments and parens: the rules that read the text of the file.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_text_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_text_file once with the whole text.
   Rules: trailing-whitespace, tabs, line-length, trailing-blank-lines, blank-line-in-body, comment-semicolons, unmatched-parens, reader-prefix-break. */

static const struct { const char *name; int skip; } lr_text_bodies[] = { { "define", 2 }, { "define*", 2 }, { "define-public", 2 }, { "define-inlinable", 2 },
    { "lambda", 2 }, { "lambda*", 2 }, { "case-lambda", 2 }, { "defun", 3 }, { "defmacro", 3 }, { "defsubst", 3 }, { "cl-defun", 3 }, { "cl-defmacro", 3 },
    { "cl-defsubst", 3 }, { "defmethod", 3 }, { "defgeneric", 3 }, { "let", 2 }, { "let*", 2 }, { "letrec", 2 }, { "letrec*", 2 }, { 0, 0 } };
static const char *const lr_text_defs[] = { "define", "define*", "define-public", "define-inlinable", "define-syntax", "define-record-type", "define-class", "defun",
    "defmacro", "defsubst", "defvar", "defconst", "defcustom", "defparameter", "defconstant", 0 };
static int lr_text_def(sc_tok t, const char *end) { sc_tok h[1]; return sc_open_w(t.b) == 1 && sc_kids(t.b, end, h, 1) == 1 && sc_in(h[0], lr_text_defs); }

/* blank-line-in-body: a blank line (two newlines in the blanks) before a form of a body, unless a definition is on either side */
static void lr_text_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) {
    int skip = 0;
    (void)form;
    for (int i = 0; lr_text_bodies[i].name; i++) if (sc_is(k[0], lr_text_bodies[i].name)) skip = lr_text_bodies[i].skip;
    for (int i = skip ? skip + 1 : nk; i < nk; i++) {
        int nl = 0;
        for (const char *p = k[i].b; p > k[i - 1].e && sc_ws((unsigned char)p[-1]); p--) nl += p[-1] == '\n';
        if (nl >= 2 && !lr_text_def(k[i - 1], end) && !lr_text_def(k[i], end)) sc_warn(base, k[i].b, "blank-line-in-body", "blank line inside a body; the body of a form is one paragraph");
    }
}

static void lr_text_file(const char *base, const char *text, size_t n) {
    const char *end = text + n, *p, *q, *s, *st[8192];
    char m[96];
    int depth = 0, nl = 0, len, limit = (int)lint_option_long("line-length", lint_elisp() ? 80 : 96);
    /* the lines: trailing-whitespace and line-length */
    for (p = text; p < end; p = q + 1) {
        const char *w, *c = 0;
        q = memchr(p, '\n', (size_t)(end - p));
        if (!q) q = end;
        for (w = q; w > p && (w[-1] == ' ' || w[-1] == '\t'); ) w--;
        if (w < q) { sc_warn(base, w, "trailing-whitespace", "line ends with whitespace"); sc_fix(w, q, sc_str(w, w)); }
        for (s = p, len = 0; s < q; s++) if (((unsigned char)*s & 0xC0) != 0x80 && len++ == limit) c = s;
        if (len > limit) { snprintf(m, sizeof m, "line is %d columns long, over the limit of %d", len, limit); sc_warn(base, c, "line-length", m); }
    }
    /* the end: more than two blank lines */
    for (p = end; p > text && sc_ws((unsigned char)p[-1]); ) p--;
    s = p == text ? text : memchr(p, '\n', (size_t)(end - p)) ? (const char *)memchr(p, '\n', (size_t)(end - p)) : end;
    for (q = s; q < end; q++) nl += *q == '\n';
    nl += (p == text) - (end > text && end[-1] == '\n');
    if (nl > 2) { snprintf(m, sizeof m, "%d blank lines at end of file", nl); sc_warn(base, p == text ? text : s + 1, "trailing-blank-lines", m); sc_fix(s, end, sc_str("\n\n", "\n\n" + 2)); }
    /* the text, as the reader reads it: strings, comments and prefixes, the depth of the lists */
    for (p = text; p < end; ) {
        unsigned char c = (unsigned char)*p;
        int k;
        if (p == text || p[-1] == '\n') {   /* a line that does not begin inside a string or a block comment */
            for (q = p; q < end && (*q == ' ' || *q == '\t'); ) q++;
            if (memchr(p, '\t', (size_t)(q - p))) {
                char *r = (char *)hbnf_new((size_t)(q - p) * 2 + 1, 1), *o = r;
                for (s = p; s < q; s++) { *o++ = ' '; if (*s == '\t') *o++ = ' '; }
                *o = 0;
                sc_warn(base, (const char *)memchr(p, '\t', (size_t)(q - p)), "tabs", "indentation contains a tab character");
                sc_fix(p, q, r);
            }
        }
        if (sc_ws(c)) p++;
        else if (c == ';') {
            int semis = 0, inline_ = 0;
            for (q = p; q < end && *q != '\n'; ) q++;
            while (p[semis] == ';') semis++;
            for (s = p; s > text && s[-1] != '\n'; s--) inline_ |= !sc_ws((unsigned char)s[-1]);
            if (!inline_) {
                int space = p + semis == q || p[semis] == ' ', top = lint_is("racket") ? 2 : 3, right = depth ? semis == 2 : semis >= top, lvl = right ? semis : depth ? 2 : top;
                if (!space || !right) {
                    char *r = (char *)hbnf_new((size_t)(q - p) + 4, 1), *o = r;
                    for (s = p + semis; s < q && (*s == ' ' || *s == '\t'); ) s++;
                    memset(o, ';', (size_t)lvl); o += lvl;
                    if (s < q) { *o++ = ' '; memcpy(o, s, (size_t)(q - s)); o += q - s; }
                    *o = 0;
                    sc_warn(base, p, "comment-semicolons", !space ? "write a space between the semicolons and the text" : depth ? "a comment inside a form takes two semicolons" : top == 2 ? "a top-level comment takes two semicolons" : "a top-level comment takes three semicolons");
                    sc_fix(p, q, r);
                }
            }
            p = q;
        }
        else if (c == '#' && p[1] == '|') p = sc_skip_bc(p);
        else if (c == '#' && p[1] == ';') { s = sc_trivia(p + 2, end); p = s < end && *s != ')' && *s != ']' ? sc_datum(s, end) : s; }
        else if (c == '"' || c == '|') { for (p++; p < end && *p != c; p++) if (*p == '\\') p++; p++; }
        else if (c == '(' || c == '[') {   /* scheme-scope.hbnf's sc_list does not call lr_text_list, so it is called from here */
            sc_tok kids[SC_MAX];
            int nk = sc_kids(p, end, kids, SC_MAX);
            if (nk > 0 && sc_symbol(kids[0]) && p[-(p > text)] != '#') lr_text_list(base, p, sc_datum(p, end), kids, nk);
            if (depth < 8192) st[depth++] = p;
            p++;
        }
        else if (c == ')' || c == ']') {
            if (depth && *st[depth - 1] == (c == ')' ? '(' : '[')) depth--;
            else { snprintf(m, sizeof m, "unmatched closing delimiter `%c'", c); sc_warn(base, p, "unmatched-parens", m); }
            p++;
        }
        else if (!(c == '#' && p[1] == '\\') && (k = sc_prefix(p)) != 0) {
            for (q = p + k; q < end && sc_ws((unsigned char)*q); ) q++;
            if (memchr(p + k, '\n', (size_t)(q - p - k)) && q < end && !strchr(")];", *q)) {
                snprintf(m, sizeof m, "%.*s is separated from its datum by a newline", k, p);
                sc_warn(base, p, "reader-prefix-break", m);
                sc_fix(p + k, q, sc_str(p, p));
            }
            p += k;
        }
        else { p += c == '#' && p[1] == '\\' && p + 2 < end ? 3 : 1; while (p < end && !sc_delim((unsigned char)*p)) p++; }
    }
    for (int i = 0; i < depth; i++) sc_warn(base, st[i], "unmatched-parens", *st[i] == '(' ? "unmatched opening parenthesis" : "unmatched opening bracket");
}
