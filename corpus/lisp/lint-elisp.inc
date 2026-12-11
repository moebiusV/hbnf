/* lint-elisp.inc -- Emacs Lisp rules about docstrings, interactive forms, lexical-binding and the like (sift's checkers/elisp.scm, first part).
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_elisp_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_elisp_file once with the whole text.  The dialect of the text is in the
   environment, LINT_DIALECT (scheme, racket, elisp, cl): a rule of another dialect must be silent.
   Rules: docstring-missing, docstring-first-line, docstring-indent, docstring-arguments, docstring-before-interactive, checkdoc-style-verb,
   interactive-without-docstring, interactive-without-arguments, declare-indent, require-cl, save-excursion-set-buffer, special-variable-name (the Emacs Lisp
   half), lexical-binding-missing, lexical-binding-first-line, commentary-missing, provide-missing. */

#include <ctype.h>
#include <strings.h>
static const char *const lr_elisp_defs[] = { "defun", "defmacro", "defsubst", "cl-defun", "cl-defmacro", "cl-defsubst", 0 };
static const char *const lr_elisp_doc3[] = { "defun", "defmacro", "defsubst", "defmethod", "cl-defun", "cl-defmacro", "cl-defsubst", "defgeneric", "defvar", "defconst",
    "defcustom", "defparameter", "defface", 0 };
static const char *const lr_elisp_third[] = { "Returns", "Calls", "Creates", "Sets", "Gets", "Checks", "Adds", "Removes", "Starts", "Stops", "Opens", "Closes", "Kills",
    "Sends", "Loads", "Builds", "Computes", "Converts", "Displays", "Draws", "Finds", "Formats", "Makes", "Moves", "Parses", "Prints", "Reads", "Runs", "Shows",
    "Sorts", "Toggles", "Updates", "Writes", 0 };

static int lr_elisp_chars(const char *b, const char *e) { int n = 0; for (; b < e; b++) n += ((unsigned char)*b & 0xC0) != 0x80; return n; }
static int lr_elisp_str(sc_tok t) { return t.e - t.b >= 2 && t.b[0] == '"' && t.e[-1] == '"'; }
/* the index of the docstring among the children of a definition (sift's docstring-node), or 0 */
static int lr_elisp_doc(sc_tok *k, int nk) {
    int at = sc_in(k[0], lr_elisp_doc3) ? 3 : sc_in(k[0], (const char *const[]){ "lambda", "lambda*", "cl-lambda", 0 }) ? 2
           : sc_in(k[0], (const char *const[]){ "define", "define*", "define-public", 0 }) && nk > 1 && sc_is_list(k[1]) ? 2 : 0;
    return at && nk > at && lr_elisp_str(k[at]) ? at : 0;
}
/* the first line of the text of the docstring t, in [*b, *e) */
static void lr_elisp_line1(sc_tok t, const char **b, const char **e) { *b = t.b + 1; *e = (const char *)memchr(*b, '\n', (size_t)(t.e - 1 - *b)); if (!*e) *e = t.e - 1; }
/* the list t is (name ...): its children in kids */
static int lr_elisp_headed(sc_tok t, const char *end, const char *name, sc_tok *kids, int max) {
    return sc_is_list(t) && *t.b == '(' && sc_kids(t.b, end, kids, max) >= 1 && sc_is(kids[0], name);
}
static int lr_elisp_col(const char *base, const char *at) { const char *p = at; while (p > base && p[-1] != '\n') p--; return lr_elisp_chars(p, at) + 1; }
/* the first call of name among the nodes of t and under it, in the order written */
static const char *lr_elisp_find(sc_tok t, const char *end, const char *name) {
    sc_tok kids[SC_MAX];
    int n;
    if (!sc_is_list(t)) return 0;
    n = sc_kids(t.b, end, kids, SC_MAX);
    if (n && lr_elisp_headed(t, end, name, kids, 1)) return t.b;
    for (int i = 0; i < n; i++) { const char *r = lr_elisp_find(kids[i], end, name); if (r) return r; }
    return 0;
}
/* a word of the docstring text [b, e): letters, digits, - and _ (sift's string-words), equal to name without regard to case */
static int lr_elisp_word(const char *b, const char *e, sc_tok name) {
    size_t nl = (size_t)(name.e - name.b);
    while (b < e) {
        const char *w = b;
        while (w < e && (isalnum((unsigned char)*w) || *w == '-' || *w == '_')) w++;
        if ((size_t)(w - b) == nl && strncasecmp(b, name.b, nl) == 0) return 1;
        b = w + (w == b);
    }
    return 0;
}
static int lr_elisp_marker(sc_tok t) {
    return sc_atom(t) && (t.b[0] == ':' || sc_is(t, ".") || sc_is(t, "...") || (t.e - t.b > 1 && t.b[0] == '&'));
}

static void lr_elisp_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) {
    int doc = lr_elisp_doc(k, nk), isdef = sc_in(k[0], lr_elisp_defs), body = nk > 3 ? 3 : nk;
    char m[256];
    sc_tok h[SC_MAX];
    if (!lint_elisp() || (form > base && (form[-1] == '\'' || form[-1] == '`'))) return;
    if (sc_in(k[0], (const char *const[]){ "defun", "defmacro", "defsubst", "defvar", "defcustom", 0 }) && !doc && nk >= 3) {
        snprintf(m, sizeof m, "`%.*s` form has no docstring", (int)(k[0].e - k[0].b), k[0].b);
        sc_warn(base, form, "docstring-missing", m);
    }
    if (doc) {
        const char *b, *e;
        lr_elisp_line1(k[doc], &b, &e);
        if (e > b) {
            const char *t = e;
            if (lr_elisp_chars(b, e) > 74) { snprintf(m, sizeof m, "the first line is %d columns long; the manual asks for 74", lr_elisp_chars(b, e)); sc_warn(base, k[doc].b, "docstring-first-line", m); }
            if (islower((unsigned char)*b)) sc_warn(base, k[doc].b, "docstring-first-line", "the first line does not start with a capital letter");
            while (t > b && (t[-1] == ' ' || t[-1] == '\t' || t[-1] == '\r')) t--;
            if (t > b && !strchr(".?!:", t[-1])) sc_warn(base, k[doc].b, "docstring-first-line", "the first line does not end with a period");
        }
        for (const char *p = e; p < k[doc].e - 1; p++)
            if (*p == '\n' && (p[1] == ' ' || p[1] == '\t')) { sc_warn(base, k[doc].b, "docstring-indent", "docstring continuation lines are indented; start them at column zero"); break; }
        { const char *w = b; while (w < e && *w != ' ') w++;
          for (int i = 0; lr_elisp_third[i]; i++) if ((size_t)(w - b) == strlen(lr_elisp_third[i]) && !strncmp(b, lr_elisp_third[i], (size_t)(w - b))) {
              snprintf(m, sizeof m, "the docstring opens with `%s`; use the imperative", lr_elisp_third[i]); sc_warn(base, k[doc].b, "checkdoc-style-verb", m); } }
        if (isdef && nk > 2 && sc_is_list(k[2])) {
            sc_tok f[SC_MAX];
            int nf = sc_kids(k[2].b, end, f, SC_MAX);
            for (int i = 0; i < nf; i++) {
                sc_tok p = f[i];
                if (sc_is_list(p)) { if (sc_kids(p.b, end, h, 1) < 1) continue; p = h[0]; if (!sc_symbol(p)) continue; }
                else if (!sc_atom(p) || sc_is(p, "&optional") || sc_is(p, "&rest") || sc_is(p, "&key") || sc_is(p, "&aux") || sc_is(p, "&allow-other-keys") || sc_is(p, "&body")) continue;
                if (!lr_elisp_word(k[doc].b, k[doc].e, p)) { snprintf(m, sizeof m, "the docstring does not mention the argument `%.*s`", (int)(p.e - p.b), p.b); sc_warn(base, k[doc].b, "docstring-arguments", m); }
            }
        }
    }
    if (sc_in(k[0], lr_elisp_defs)) {   /* the body: what follows the name and the formals, without a docstring that opens it */
        int nreq = 0, col = lr_elisp_col(base, form);
        sc_tok *in = 0, f[SC_MAX];
        for (int i = doc ? 4 : 3; i < nk && !in; i++) if (lr_elisp_headed(k[i], end, "interactive", h, SC_MAX)) in = &k[i];
        if (in && !doc && (sc_is(k[0], "defun") || sc_is(k[0], "defmacro"))) sc_warn(base, in->b, "interactive-without-docstring", "an interactive command without a docstring");
        if (in && (sc_is(k[0], "defun") || sc_is(k[0], "cl-defun")) && nk > 2 && sc_is_list(k[2]) && sc_kids(in->b, end, h, 2) == 1) {
            int nf = sc_kids(k[2].b, end, f, SC_MAX);
            for (int i = 0; i < nf && !lr_elisp_marker(f[i]); i++) nreq++;
            if (nreq > 0) { snprintf(m, sizeof m, "this command takes %d argument%s but `(interactive)` supplies none, so calling it interactively fails", nreq, nreq == 1 ? "" : "s"); sc_warn(base, in->b, "interactive-without-arguments", m); }
        }
        if (!doc && !sc_is(k[0], "cl-defsubst"))   /* a string among the first forms of the body: Emacs reads a docstring from the first form only */
            for (int i = 4; i < nk && i < 6; i++) if (lr_elisp_str(k[i])) { sc_warn(base, k[i].b, "docstring-before-interactive", "this string is in the body, not at its head"); break; }
        if (!sc_is(k[0], "cl-defsubst"))
            for (int i = 3; i < nk; i++)
                if (lr_elisp_headed(k[i], end, "declare", h, 1) && lr_elisp_col(base, k[i].b) != col + 2) {
                    char *r = (char *)malloc((size_t)col + 3);
                    snprintf(m, sizeof m, "`declare` should be indented 2 columns from `%.*s`", (int)(k[0].e - k[0].b), k[0].b);
                    sc_warn(base, k[i].b, "declare-indent", m);
                    r[0] = '\n'; memset(r + 1, ' ', (size_t)col + 1); r[col + 2] = 0;
                    sc_fix(k[i - 1].e, k[i].b, r);
                }
    }
    if (sc_is(k[0], "require") && nk > 1) {
        const char *b = k[1].b;
        int p = sc_prefix(b);
        sc_tok lib = { b + p, k[1].e };
        if ((p || sc_symbol(k[1])) && sc_symbol(lib) && sc_in(lib, (const char *const[]){ "cl", "cl-macs", "cl-seq", "cl-extra", "cl-19", 0 })) {
            snprintf(m, sizeof m, "`%.*s` is the deprecated Common Lisp compatibility library; `cl-lib` is the one Emacs still ships", (int)(lib.e - lib.b), lib.b);
            sc_warn(base, form, "require-cl", m);
        }
    }
    if (sc_is(k[0], "save-excursion"))
        for (int i = 1; i < nk; i++) {
            const char *f = sc_is_list(k[i]) ? lr_elisp_find(k[i], end, "set-buffer") : 0;
            if (f) { sc_warn(base, f, "save-excursion-set-buffer", "`save-excursion` saves point for one buffer; `with-current-buffer` says which buffer this body is about"); break; }
        }
    if ((sc_is(k[0], "defvar") || sc_is(k[0], "defparameter")) && nk > 1 && sc_symbol(k[1]) && k[1].e - k[1].b > 2 && k[1].b[0] == '*' && k[1].e[-1] == '*') {
        snprintf(m, sizeof m, "`%.*s` is earmuffed; Emacs Lisp writes it `%.*s`", (int)(k[1].e - k[1].b), k[1].b, (int)(k[1].e - k[1].b - 2), k[1].b + 1);
        sc_warn(base, k[1].b, "special-variable-name", m);
    }
}

/* the lines of the header: the run of blank lines and comments that opens the file; ls[i] is the start of line i */
static int lr_elisp_comment(const char *b, const char *e) { while (b < e && (*b == ' ' || *b == '\t' || *b == '\r')) b++; return b == e || *b == ';'; }
static const char *lr_elisp_body(const char *b, const char *e) { while (b < e && strchr(" \t;\r", *b)) b++; return b; }
static void lr_elisp_file(const char *base, const char *text, size_t n) {
    const char *end = text + n, *p = text, *q, *top = text, *last = 0;
    int line = 1, lexical = 0, heading = 0, first = 0, empty = 1, defines = 0, provides = 0;
    if (!lint_elisp()) return;
    for (; p < end; p = q + 1, line++) {
        const char *w;
        q = (const char *)memchr(p, '\n', (size_t)(end - p));
        if (!q) q = end;
        if (line <= 2 && memmem(p, (size_t)(q - p), "lexical-binding: t", 18)) lexical = 1;
        if (line > 1 && !first && lr_elisp_comment(p, q) && (w = (const char *)memmem(p, (size_t)(q - p), "lexical-binding:", 16))) {
            sc_warn(base, w, "lexical-binding-first-line", "`lexical-binding` is declared below the first line, where Emacs applies it only after the file has been read, if at all");
            first = 1;   /* the first one only */
        }
    }
    if (!lexical) { const char *l = ";;; -*- lexical-binding: t; -*-\n"; sc_warn(base, text, "lexical-binding-missing", "the file does not declare `lexical-binding: t'"); sc_fix(text, text, sc_str(l, l + strlen(l))); }
    /* commentary-missing: the header is read to the first line that is not blank or a comment */
    for (p = text; p < end; p = q + 1) {
        const char *b, *e;
        q = (const char *)memchr(p, '\n', (size_t)(end - p));
        if (!q) q = end;
        if (!lr_elisp_comment(p, q)) break;
        b = lr_elisp_body(p, q); e = q;
        while (e > b && strchr(" \t\r", e[-1])) e--;
        if (heading) {
            const char *s = p;
            while (s < q && (*s == ' ' || *s == '\t' || *s == '\r')) s++;
            if (q - s >= 3 && s[0] == ';' && s[1] == ';' && s[2] == ';') break;
            if (e > b) { empty = 0; break; }
        } else if (e - b == 11 && strncasecmp(b, "commentary:", 11) == 0) { heading = 1; last = p; }
    }
    if (!heading) sc_warn(base, text, "commentary-missing", "the file has no `;;; Commentary:' section, which is the description package.el shows a reader");
    else if (empty) sc_warn(base, last, "commentary-missing", "the `;;; Commentary:' section says nothing, so there is nothing to show");
    /* provide-missing: a file that defines something and never provides */
    for (p = sc_trivia(text, end); p < end; p = sc_trivia(q, end)) {
        sc_tok h[1];
        q = sc_datum(p, end);
        if (*p == '(' && sc_kids(p, q, h, 1) == 1) {
            defines |= sc_in(h[0], (const char *const[]){ "defun", "defmacro", "defsubst", "defvar", "defcustom", "defface", "define-minor-mode", 0 });
            provides |= sc_is(h[0], "provide");
        }
        top = q;
        if (q == p) break;
    }
    if (defines && !provides && top > text) {
        const char *s = top;
        while (s > text && s[-1] != '\n') s--;
        sc_warn(base, s, "provide-missing", "the file defines a package but never calls `provide`");
    }
}
