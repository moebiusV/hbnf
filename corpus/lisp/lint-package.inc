/* lint-package.inc -- Emacs Lisp package-header rules and the rest of checkers/elisp.scm about the file as a package: package-summary, package-url, package-version,
   package-keywords, package-requires, package-name-emacs, commentary-missing, provide-mismatch, provide-missing, require-cl, reserved-keybindings, eval-after-load,
   literal-emacs-path, autoload-private.  All of them run for LINT_DIALECT=elisp only.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn ...).  The descriptor is comments, so it is read from the text (the header is the
   run of blank and comment lines that opens the file); the forms are walked once from lr_package_file, so lr_package_list has nothing to do. */

static void lr_package_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) { (void)base; (void)form; (void)end; (void)k; (void)nk; }

static const char *lr_package_eol(const char *p, const char *end) { const char *q = memchr(p, '\n', (size_t)(end - p)); return q ? q : end; }
static const char *lr_package_nb(const char *p, const char *q) { while (p < q && (*p == ' ' || *p == '\t' || *p == '\r')) p++; return p; }
static const char *lr_package_body(const char *p, const char *q) { while (p < q && (*p == ' ' || *p == '\t' || *p == ';' || *p == '\r')) p++; return p; }
static int lr_package_quiet(const char *p, const char *q) { p = lr_package_nb(p, q); return p == q || *p == ';'; }
static sc_tok lr_package_trim(const char *b, const char *e) { while (b < e && sc_ws((unsigned char)*b)) b++; while (e > b && sc_ws((unsigned char)e[-1])) e--; return (sc_tok){ b, e }; }
static int lr_package_ci(sc_tok t, const char *w) { return (size_t)(t.e - t.b) == strlen(w) && strncasecmp(t.b, w, strlen(w)) == 0; }
static const char *lr_package_find(const char *b, const char *e, const char *w) { for (size_t n = strlen(w); (size_t)(e - b) >= n; b++) if (!memcmp(b, w, n)) return b; return 0; }
static int lr_package_version(sc_tok t) {   /* 1, 24.3, 2024.1.2 */
    int digits = 0, dot = 1;
    for (const char *p = t.b; p < t.e; p++) { if (*p >= '0' && *p <= '9') { digits++; dot = 0; } else if (*p == '.' && !dot) dot = 1; else return 0; }
    return digits > 0 && !dot;
}
/* the header: lines [text, hend); lr_package_next steps through them */
static const char *lr_package_hend(const char *text, const char *end) {
    for (const char *p = text, *q; p < end; p = q < end ? q + 1 : end) { q = lr_package_eol(p, end); if (!lr_package_quiet(p, q)) return p; }
    return end;
}
static int lr_package_next(const char **p, const char *hend, sc_tok *l) {
    if (*p >= hend) return 0;
    l->b = *p; l->e = lr_package_eol(*p, hend); *p = l->e < hend ? l->e + 1 : hend;
    return 1;
}
/* `;; Name: value`: the value (trimmed) and where it starts, the name compared without case */
static int lr_package_field(const char *text, const char *hend, const char *name, const char **at, sc_tok *val) {
    sc_tok l;
    for (const char *p = text; lr_package_next(&p, hend, &l); ) {
        const char *body = lr_package_body(l.b, l.e), *colon = memchr(body, ':', (size_t)(l.e - body));
        sc_tok nm;
        int ok;
        if (!colon) continue;
        nm = lr_package_trim(body, colon);
        ok = nm.b < nm.e;
        for (const char *c = nm.b; c < nm.e; c++) ok = ok && (isalnum((unsigned char)*c) || *c == '-' || (unsigned char)*c >= 0x80);
        if (!ok || !lr_package_ci(nm, name)) continue;
        *at = lr_package_nb(colon + 1, l.e); *val = lr_package_trim(colon + 1, l.e);
        return 1;
    }
    return 0;
}
/* `;;; NAME.el --- Summary`: where it starts, the name without .el, and the summary (without its -*- cookie) */
static int lr_package_line(const char *text, const char *hend, const char **start, sc_tok *name, const char **sum, sc_tok *summary) {
    sc_tok l;
    for (const char *p = text; lr_package_next(&p, hend, &l); ) {
        const char *sep = lr_package_find(l.b, l.e, "---"), *cookie;
        sc_tok nm;
        if (!sep) continue;
        nm = lr_package_trim(lr_package_body(l.b, sep), sep);
        if (nm.e - nm.b < 3 || strncmp(nm.e - 3, ".el", 3)) continue;
        *start = l.b; *name = (sc_tok){ nm.b, nm.e - 3 }; *sum = lr_package_nb(sep + 3, l.e);
        *summary = lr_package_trim(*sum, l.e);
        if ((cookie = lr_package_find(summary->b, summary->e, "-*-")) != 0) *summary = lr_package_trim(summary->b, cookie);
        return 1;
    }
    return 0;
}
static int lr_package_chars(sc_tok t) { int n = 0; for (const char *p = t.b; p < t.e; p++) n += ((unsigned char)*p & 0xC0) != 0x80; return n; }
static int lr_package_emacs(sc_tok t) {   /* says Emacs without saying Emacs Lisp */
    for (const char *p = t.b; p + 5 <= t.e; p++) if (!strncasecmp(p, "emacs", 5)) { sc_tok r = lr_package_trim(p + 5, t.e); if (r.e - r.b < 4 || strncasecmp(r.b, "lisp", 4)) return 1; }
    return 0;
}
static void lr_package_summary(const char *base, const char *at, sc_tok s) {
    char m[96];
    if (s.b == s.e) { sc_warn(base, at, "package-summary", "the summary after `---` is empty, and a package menu shows that column"); return; }
    if (!isupper((unsigned char)*s.b) && !isdigit((unsigned char)*s.b) && (unsigned char)*s.b < 0x80) sc_warn(base, at, "package-summary", "the summary starts in lower case; it is shown as the package's title");
    if (lr_package_chars(s) > 60) { snprintf(m, sizeof m, "the summary is %d columns long, and the list of packages gives it 60", lr_package_chars(s)); sc_warn(base, at, "package-summary", m); }
    if (s.e[-1] == '.') sc_warn(base, at, "package-summary", "the summary ends with a full stop, which the column it is shown in does not need");
    if (lr_package_emacs(s)) sc_warn(base, at, "package-summary", "the summary says Emacs; every package in an Emacs archive is an Emacs package");
}
/* a Package-Requires value is read as Lisp: balanced, one list, each entry (name) or (name "version") */
static int lr_package_balanced(sc_tok t) {
    sc_tok k[SC_MAX];
    int n;
    if (!sc_is_list(t)) return 1;
    if (t.e[-1] != (*t.b == '[' ? ']' : ')') || t.e - t.b < 2) return 0;
    n = sc_kids(t.b, t.e - 1, k, SC_MAX);
    for (int i = 0; i < n; i++) if (!lr_package_balanced(k[i])) return 0;
    return 1;
}
static const char *lr_package_requires(sc_tok v) {
    sc_tok d[SC_MAX], e[3];
    int nd = 0, n;
    for (const char *p = sc_trivia(v.b, v.e); p < v.e; p = sc_trivia(p, v.e)) {
        if (*p == ')' || *p == ']') return "the header is not Lisp that reads";
        d[nd].b = p; d[nd].e = sc_datum(p, v.e); p = d[nd].e;
        if (!lr_package_balanced(d[nd])) return "the header is not Lisp that reads";
        if (nd < SC_MAX - 1) nd++;
    }
    if (nd != 1) return "the header is more than one expression";
    if (!sc_is_list(d[0])) return "the header is not a list of dependencies";
    n = sc_kids(d[0].b, d[0].e, d, SC_MAX);
    for (int i = 0; i < n; i++) {
        int ne = sc_is_list(d[i]) ? sc_kids(d[i].b, d[i].e, e, 3) : 0;
        if (ne < 1 || ne > 2 || !sc_symbol(e[0]) || (ne == 2 && (*e[1].b != '"' || !lr_package_version((sc_tok){ e[1].b + 1, e[1].e - 1 })))) return "each dependency is written `(name \"version\")'";
    }
    return 0;
}
static const char *const lr_package_keywords[] = { "abbrev", "bib", "c", "calendar", "comm", "convenience", "data", "docs", "emulations", "extensions", "faces", "files",
    "frames", "games", "hardware", "help", "hypermedia", "i18n", "internal", "languages", "lisp", "local", "maint", "mail", "matching", "mouse", "multimedia", "news",
    "outlines", "processes", "terminals", "tex", "tools", "unix", "vc", "wp", 0 };
static int lr_package_known(sc_tok v) {
    const char *p = v.b;
    for (const char *q; p < v.e; p = q) {
        while (p < v.e && (sc_ws((unsigned char)*p) || *p == ',' || *p == ';')) p++;
        for (q = p; q < v.e && !sc_ws((unsigned char)*q) && *q != ',' && *q != ';'; ) q++;
        if (q > p && sc_in((sc_tok){ p, q }, lr_package_keywords)) return 1;
    }
    return 0;
}

/* the sequence a key binding names: a string, or a kbd form around one */
static int lr_package_sequence(sc_tok t, sc_tok *s) {
    sc_tok k[4];
    if (*t.b == '"') { *s = (sc_tok){ t.b + 1, t.e - 1 }; return t.e - t.b >= 2; }
    return sc_is_list(t) && sc_kids(t.b, t.e, k, 4) >= 2 && sc_is(k[0], "kbd") && lr_package_sequence(k[1], s);
}
static const char *lr_package_reserved(sc_tok seq) {
    sc_tok w[64];
    int n = 0;
    const char *p = seq.b;
    for (const char *q; p < seq.e && n < 64; p = q) {
        while (p < seq.e && (sc_ws((unsigned char)*p) || *p == ',' || *p == ';')) p++;
        for (q = p; q < seq.e && !sc_ws((unsigned char)*q) && *q != ',' && *q != ';'; ) q++;
        if (q > p) { w[n] = (sc_tok){ p, q }; if (q - p > 2 && *p == '<' && q[-1] == '>') { w[n].b++; w[n].e--; } n++; }
    }
    if (!n) return 0;
    for (int i = 0; i < n; i++) if (w[i].e - w[i].b == 2 && w[i].b[0] == 'f' && w[i].b[1] >= '5' && w[i].b[1] <= '9') return "F5 to F9 are reserved by the manual for the user's own use";
    if (n > 1 && lr_package_ci(w[n - 1], "C-g")) return "a sequence ending in `C-g` is how a user stops one";
    if (lr_package_ci(w[n - 1], "C-h")) return "`C-h` is how a user asks for help";
    if (lr_package_ci(w[n - 1], "ESC") && !(n > 1 && lr_package_ci(w[n - 2], "ESC"))) return "`ESC` alone is Emacs's";
    if (lr_package_ci(w[0], "C-c") && n > 1 && w[1].e - w[1].b == 1 && isalpha((unsigned char)*w[1].b)) return "`C-c` and a letter belongs to the user, who is owed it by the manual";
    return 0;
}

/* the docstring of a definition: the string after the arguments (a variable's value), as base.scm's docstring-node */
static const char *const lr_package_fun[] = { "defun", "defmacro", "defsubst", "defmethod", "cl-defun", "cl-defmacro", "cl-defsubst", "defgeneric", 0 };
static const char *const lr_package_var[] = { "defvar", "defconst", "defcustom", "defparameter", "defface", 0 };
static const char *const lr_package_priv[] = { "defun", "defmacro", "defsubst", "defvar", "defcustom", "defalias", "define-minor-mode", "define-globalized-minor-mode", "define-derived-mode", 0 };
static const char *const lr_package_defs[] = { "defun", "defmacro", "defsubst", "defvar", "defcustom", "defface", "define-minor-mode", 0 };
static const char *const lr_package_old[] = { "cl", "cl-macs", "cl-seq", "cl-extra", "cl-19", 0 };
static sc_tok lr_package_docs[8192];
static int lr_package_ndocs;
static sc_tok lr_package_want;   /* the feature the file's name says */
static int lr_package_theme, lr_package_named;

static void lr_package_form(const char *base, const char *end, sc_tok t, sc_tok *k, int nk) {
    sc_tok s, a, args[8];
    int doc = -1, na = nk - 1;
    char m[256];
    for (int i = 0; i < na && i < 8; i++) args[i] = k[i + 1];
    if (sc_in(k[0], lr_package_fun)) doc = 3;
    else if (sc_in(k[0], lr_package_var)) doc = 3;
    else if (sc_is(k[0], "lambda")) doc = 2;
    else if ((sc_is(k[0], "define") || sc_is(k[0], "define*") || sc_is(k[0], "define-public")) && nk > 1 && sc_is_list(k[1])) doc = 2;
    if (doc > 0 && doc < nk && *k[doc].b == '"' && lr_package_ndocs < 8192) lr_package_docs[lr_package_ndocs++] = k[doc];
    if ((sc_is(k[0], "eval-after-load") || sc_is(k[0], "with-eval-after-load"))) { snprintf(m, sizeof m, "`%.*s` belongs in a user's configuration; a package wants a hook or its own load", (int)(k[0].e - k[0].b), k[0].b); sc_warn(base, t.b, "eval-after-load", m); }
    if (sc_is(k[0], "require") && na >= 1) {
        sc_tok lib = args[0];
        if (sc_quoted(lib, end, &a)) lib = a;
        if (lib.b < lib.e && (*lib.b == '"' ? (lib = (sc_tok){ lib.b + 1, lib.e - 1 }, 1) : sc_symbol(lib)) && sc_in(lib, lr_package_old)) {
            snprintf(m, sizeof m, "`%.*s` is the deprecated Common Lisp compatibility library; `cl-lib` is the one Emacs still ships", (int)(lib.e - lib.b), lib.b); sc_warn(base, t.b, "require-cl", m);
        }
    }
    if ((sc_is(k[0], "define-key") && na >= 2 && lr_package_sequence(args[1], &s)) || ((sc_is(k[0], "global-set-key") || sc_is(k[0], "local-set-key")) && na >= 1 && lr_package_sequence(args[0], &s))) {
        const char *why = lr_package_reserved(s);
        if (why) { snprintf(m, sizeof m, "`%.*s` is a key a package may not take: %s", (int)(s.e - s.b), s.b, why); sc_warn(base, t.b, "reserved-keybindings", m); }
    }
    if (lr_package_named && sc_is(k[0], lr_package_theme ? "provide-theme" : "provide") && na >= 1) {
        s = args[0];
        if (sc_quoted(s, end, &a)) s = a;
        if (sc_symbol(s) && ((s.e - s.b) != (lr_package_want.e - lr_package_want.b) || memcmp(s.b, lr_package_want.b, (size_t)(s.e - s.b)))) {
            snprintf(m, sizeof m, "the file provides `%.*s`, and its name says `%.*s`; `(require '%.*s)` is what a reader will type", (int)(s.e - s.b), s.b, (int)(lr_package_want.e - lr_package_want.b), lr_package_want.b, (int)(lr_package_want.e - lr_package_want.b), lr_package_want.b);
            sc_warn(base, t.b, "provide-mismatch", m);
        }
    }
    if (sc_in(k[0], lr_package_priv) && na >= 1) {
        const char *line, *prev;
        s = args[0];
        if (sc_quoted(s, end, &a)) s = a;
        for (line = t.b; line > base && line[-1] != '\n'; ) line--;
        if (line > base && sc_symbol(s) && lr_package_find(s.b, s.e, "--")) {
            for (prev = line - 1; prev > base && prev[-1] != '\n'; ) prev--;
            prev = lr_package_nb(prev, line - 1);
            if (line - 1 - prev >= 14 && !strncmp(prev, ";;;###autoload", 14)) {
                snprintf(m, sizeof m, "`%.*s` is private by its name, and the autoload cookie above it publishes it", (int)(s.e - s.b), s.b); sc_warn(base, t.b, "autoload-private", m);
            }
        }
    }
}
/* every list of the text, through its prefixes; the head must be a symbol */
static void lr_package_walk(const char *base, const char *s, const char *end) {
    sc_tok k[SC_MAX];
    int nk, n;
    while ((n = sc_prefix(s)) != 0) s += n;
    if (!sc_is_list(( sc_tok){ s, end }) || (nk = sc_kids(s, end, k, SC_MAX)) < 1) return;
    if (sc_symbol(k[0]) && *s != '#') lr_package_form(base, end, (sc_tok){ s, end }, k, nk);
    for (int i = 0; i < nk; i++) lr_package_walk(base, k[i].b, k[i].e);
}

static void lr_package_file(const char *base, const char *text, size_t n) {
    const char *end = text + n, *hend, *start, *at, *sum, *p;
    sc_tok name, summary, v, l;
    int defines = 0, provides = 0, heading = 0;
    const char *last = 0;
    if (!lint_elisp()) return;
    hend = lr_package_hend(text, end);
    /* the header */
    if (!lr_package_line(text, hend, &start, &name, &sum, &summary)) sc_warn(base, text, "package-summary", "the file has no `;;; NAME.el --- SUMMARY` line, which is where package.el reads the name and the summary");
    else lr_package_summary(base, sum, summary);
    lr_package_named = lr_package_line(text, hend, &start, &name, &sum, &summary);
    if (lr_package_named) {
        char *low = sc_str(name.b, name.e);
        lr_package_theme = name.e - name.b >= 6 && !strncmp(name.e - 6, "-theme", 6);
        lr_package_want = (sc_tok){ name.b, lr_package_theme ? name.e - 6 : name.e };
        for (char *c = low; *c; c++) *c = (char)tolower((unsigned char)*c);
        if (strstr(low, "emacs")) sc_warn(base, start, "package-name-emacs", "the package's name says Emacs, and every package in an Emacs archive is one; the `emacs` keyword says it once");
        free(low);
    }
    if (!lr_package_field(text, hend, "URL", &at, &v) && !lr_package_field(text, hend, "Homepage", &at, &v)) sc_warn(base, text, "package-url", "the package has no `;; URL:` or `;; Homepage:` header, so the list of packages has nowhere to send a reader");
    else if (!((v.e - v.b > 8 && !strncmp(v.b, "https://", 8)) || (v.e - v.b > 7 && !strncmp(v.b, "http://", 7))) || memchr(v.b, ' ', (size_t)(v.e - v.b)) || memchr(v.b, '\t', (size_t)(v.e - v.b))) sc_warn(base, at, "package-url", "the header is not one http or https address, which is what a reader can open");
    if (!lr_package_field(text, hend, "Version", &at, &v) && !lr_package_field(text, hend, "Package-Version", &at, &v)) sc_warn(base, text, "package-version", "the file has no `;; Version:` header; MELPA writes one, and the other archives read the one in the file");
    else if (!lr_package_version(v)) { char m[256]; snprintf(m, sizeof m, "`%.*s` is not a version number, so nothing can tell whether this is newer than what it replaces", (int)(v.e - v.b), v.b); sc_warn(base, at, "package-version", m); }
    if (!lr_package_field(text, hend, "Keywords", &at, &v)) sc_warn(base, text, "package-keywords", "the file has no `;; Keywords:` header, so `finder` has no category to put the package in");
    else if (!lr_package_known(v)) sc_warn(base, at, "package-keywords", "none of these is a keyword `finder-known-keywords` knows, so the package is filed under nothing");
    if (lr_package_field(text, hend, "Package-Requires", &at, &v) && (sum = lr_package_requires(v)) != 0) { char m[160]; snprintf(m, sizeof m, "`Package-Requires` cannot be read: %s", sum); sc_warn(base, at, "package-requires", m); }
    /* commentary-missing: the heading, and something under it before the next section */
    for (p = text; lr_package_next(&p, hend, &l) && !heading; ) {
        sc_tok b = lr_package_trim(lr_package_body(l.b, l.e), l.e);
        if (!lr_package_ci(b, "commentary:")) continue;
        heading = 1; b.b = l.b;
        for (const char *q = p; lr_package_next(&q, hend, &l); ) {
            const char *f = lr_package_nb(l.b, l.e);
            if (l.e - f >= 3 && !strncmp(f, ";;;", 3)) break;
            if (lr_package_body(l.b, l.e) < l.e) { heading = 2; break; }
        }
        if (heading == 1) sc_warn(base, b.b, "commentary-missing", "the `;;; Commentary:' section says nothing, so there is nothing to show");
    }
    if (!heading) sc_warn(base, text, "commentary-missing", "the file has no `;;; Commentary:' section, which is the description package.el shows a reader");
    /* the forms */
    lr_package_ndocs = 0;
    for (p = sc_trivia(text, end); p < end; p = sc_trivia(p, end)) {
        sc_tok k[SC_MAX];
        const char *e = sc_datum(p, end);
        if (sc_is_list((sc_tok){ p, e }) && *p == '(' && sc_kids(p, e, k, SC_MAX) >= 1) { defines |= sc_in(k[0], lr_package_defs); provides |= sc_is(k[0], "provide"); }
        last = e;
        lr_package_walk(base, p, e);
        p = e;
    }
    if (defines && !provides) { for (p = last; p > text && p[-1] != '\n'; ) p--; sc_warn(base, p, "provide-missing", "the file defines a package but never calls `provide`"); }
    /* literal-emacs-path: a line that names .emacs.d outside a comment and a docstring */
    for (p = text; p < end; p = lr_package_eol(p, end) + 1) {
        const char *q = lr_package_eol(p, end), *x = lr_package_find(p, q, ".emacs.d"), *c = memchr(p, ';', (size_t)(q - p));
        int in = 0;
        for (int i = 0; x && i < lr_package_ndocs; i++) in |= x >= lr_package_docs[i].b && x < lr_package_docs[i].e;
        if (x && !lr_package_quiet(p, q) && (!c || x < c) && !in) sc_warn(base, p, "literal-emacs-path", "the file names `.emacs.d` itself; `user-emacs-directory` and `locate-user-emacs-file` say where the reader put it");
    }
}
