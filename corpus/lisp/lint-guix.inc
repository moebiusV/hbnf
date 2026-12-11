/* lint-guix.inc -- sift's checkers/guix.scm and sxml.scm (and the gexp rules).
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_guix_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children): the sxml rules need no ancestor.  lr_guix_file is called once with the
   whole text: it walks the forms carrying what the ancestors say (inside a gexp, a quote, a package ...), for the rules that ask "inside what". */

typedef struct { int gexp, quoted, build, dh, script, phases, origin, mods; sc_tok pkg, deriv; } lr_guix_ctx;
static const char *const lr_guix_dforms[] = { "gexp->derivation", "gexp->script", "gexp->file", "derivation", "computed-file", 0 };
static const char *const lr_guix_inputs[] = { "inputs", "native-inputs", "propagated-inputs", 0 };
static const char *const lr_guix_fields[] = { "inputs", "native-inputs", "propagated-inputs", "direct-inputs", 0 };
static const char *const lr_guix_pforms[] = { "package-inputs", "package-native-inputs", "package-propagated-inputs", "package-direct-inputs", "package-arguments", 0 };

/* the children of the list t, if it is one headed by h (any head if h is 0); else -1 */
static int lr_guix_kids(sc_tok t, const char *end, const char *h, sc_tok *k, int max) {
    int n = sc_is_list(t) && t.b[0] != '#' ? sc_kids(t.b, end, k, max) : -1;
    return h && n >= 0 && !(n >= 1 && sc_is(k[0], h)) ? -1 : n;
}
/* the datum inside the prefix p or the list (w x) */
static int lr_guix_wrap(sc_tok t, const char *end, char p, const char *w, sc_tok *d) {
    sc_tok k[3];
    if (t.b[0] == p && sc_prefix(t.b) == 1 && t.b + 1 < t.e) { d->b = t.b + 1; d->e = t.e; return 1; }
    if (lr_guix_kids(t, end, w, k, 3) == 2) { *d = k[1]; return 1; }
    return 0;
}
static char *lr_guix_cat(const char *pre, const char *b, const char *e) {
    size_t n = strlen(pre), m = b ? (size_t)(e - b) : 0;
    char *r = (char *)malloc(n + m + 1);
    memcpy(r, pre, n); if (m) memcpy(r + n, b, m);
    r[n + m] = 0;
    return r;
}
static int lr_guix_str(sc_tok t) { return t.b[0] == '"' && sc_atom(t); }
static int lr_guix_pfx(const char *p, const char *e, const char *w) { for (; *w; w++, p++) if (p >= e || (*p | 32) != *w) return 0; return 1; }
static int lr_guix_comment(sc_tok t) {
    for (const char *s = t.b; s < t.e; s++) {
        if (*s == '"') { for (s++; s < t.e && *s != '"'; s++) if (*s == '\\') s++; }
        else if (*s == '#' && s[1] == '\\') s += 2;
        else if (*s == ';' || (*s == '#' && s[1] == '|')) return 1;
    }
    return 0;
}
/* the first argument of the (field value) form of a package or origin */
static int lr_guix_field(sc_tok form, const char *end, const char *name, sc_tok *v) {
    sc_tok k[SC_MAX], f[2];
    int n = sc_kids(form.b, end, k, SC_MAX);
    for (int i = 1; i < n; i++) if (lr_guix_kids(k[i], end, name, f, 2) >= 0) { *v = f[1]; return lr_guix_kids(k[i], end, name, f, 2) == 2; }
    return 0;
}
static int lr_guix_gexp(sc_tok t, const char *end) { sc_tok k[1]; return strncmp(t.b, "#~", 2) == 0 || lr_guix_kids(t, end, "gexp", k, 1) >= 0; }

static void lr_guix_ung(const char *base, sc_tok t, int p) {
    char m[128];
    snprintf(m, sizeof m, "`%.*s` is only read inside a gexp; this one has no `#~` around it", p, t.b);
    sc_warn(base, t.b, "ungexp-outside-gexp", m);
}
/* the rules about a list, with what its ancestors are in c */
static void lr_guix_form(const char *base, sc_tok t, lr_guix_ctx c, sc_tok *k, int nk) {
    const char *E = t.e;
    sc_tok *a = k + 1, d, v, q[SC_MAX];
    int na = nk - 1, n;
    char m[256];
    if (sc_is(k[0], "assoc-ref") && c.build && na == 2 && sc_atom(a[0]) && (sc_is(a[0], "%outputs") || sc_is(a[0], "outputs")) && lr_guix_str(a[1])) {
        sc_warn(base, t.b, "assoc-ref-outputs", c.gexp ? "a gexp names an output with `#$output`; the alist is what the form was for" : "a build body names its output with `%output`; the alist is what the form was for");
        sc_fix(t.b, t.e, lr_guix_cat(c.gexp ? "#$output" : "%output", 0, 0));
    }
    if (sc_is(k[0], "string-append") && c.build && na >= 2) {
        int p = sc_prefix(a[0].b), ok = (p == 2 && strncmp(a[0].b, "#$", 2) == 0) || (p == 1 && *a[0].b == ',');
        sc_tok pk = { a[0].b + p, a[0].e };
        for (int i = 1; i < na; i++) ok = ok && lr_guix_str(a[i]);
        if (ok && sc_atom(pk) && !sc_is(pk, "output")) {
            sc_warn(base, t.b, "string-append-file-append", c.gexp ? "`file-append` puts the whole file name in the store path, where a run-time `string-append` does not" : "a quasiquoted build body builds this file name at run time; a gexp says it with `#$(file-append ...)` elsewhere");
            if (c.gexp) sc_fix(t.b, t.e, sc_make("#$(file-append", &pk, 1, a + 1, na - 1, ")"));
        }
    }
    if (c.phases && sc_in(k[0], (const char *const[]){ "delete", "replace", "add-before", "add-after", 0 }))
        for (int i = 0; i < (sc_is(k[0], "delete") || sc_is(k[0], "replace") ? 1 : 2) && i < na; i++) {
            sc_tok x = a[i];
            int p;
            if (sc_quoted(x, E, &d) && sc_atom(d)) continue;
            while ((p = sc_prefix(x.b)) && x.b + p < x.e) x.b += p;
            if (x.b[0] == '"' && x.e - x.b >= 3 && lr_guix_str(x)) { x.b++; x.e--; }
            else if (sc_is_list(x) || !sc_symbol(x)) continue;
            snprintf(m, sizeof m, "`%.*s` names a phase, and a name is a quoted symbol", (int)(x.e - x.b), x.b);
            sc_warn(base, a[i].b, "phase-name-quoting", m);
            sc_fix(a[i].b, a[i].e, lr_guix_cat("'", x.b, x.e));
        }
    if (sc_is(k[0], "use-modules") && c.build && !c.mods) {
        int given = 0, lib = 0;
        if (c.deriv.b) { n = sc_kids(c.deriv.b, c.deriv.e, q, SC_MAX); for (int i = 1; i < n; i++) given |= sc_is(q[i], "#:modules") || sc_is(q[i], "#:extensions"); }
        for (int i = 0; i < na; i++) lib |= lr_guix_kids(a[i], E, 0, &v, 1) >= 1 && (sc_is(v, "guix") || sc_is(v, "gnu"));
        if (!given && lib) sc_warn(base, t.b, "use-modules-in-gexp", c.gexp ? "this build module is imported inside a gexp, where it exists only if `with-imported-modules` marks the gexp" : "a quasiquoted build body imports a build module the builder only has through `#:modules`");
    }
    if (sc_is(k[0], "sha256") && c.origin && na >= 1) {
        n = lr_guix_kids(a[0], E, "base32", q, 3);
        if (n < 0) sc_warn(base, a[0].b, "sha256-base32", "a `sha256` is written `(base32 \"...\")`, the encoding Guix stores a hash in");
        else {
            int ok = n == 2 && lr_guix_str(q[1]) && q[1].e - q[1].b == 54;
            for (const char *s = q[1].b + 1; ok && s < q[1].e - 1; s++) ok = (*s >= '0' && *s <= '9') || (*s >= 'a' && *s <= 'z');
            if (!ok) sc_warn(base, a[0].b, "sha256-base32", "a SHA-256 in base32 is 52 lower-case characters");
        }
    }
    if (sc_is(k[0], "package"))
        for (int i = 1; i < nk; i++) {
            sc_tok f[2], e[SC_MAX];
            if (lr_guix_kids(k[i], E, 0, f, 2) < 2 || !sc_symbol(f[0])) continue;
            v = f[1];
            if (sc_is(f[0], "synopsis") && lr_guix_str(v)) {
                const char *s = v.b + 1, *z = v.e - 1;
                if (lr_guix_pfx(s, z, "a ") || lr_guix_pfx(s, z, "an ") || lr_guix_pfx(s, z, "the ")) sc_warn(base, v.b, "package-synopsis", "a synopsis that opens with an article says less; start with the thing itself");
                if (z > s && z[-1] == '.') sc_warn(base, v.b, "package-synopsis", "the manual asks a synopsis not to end with a period");
                if (z > s && *s >= 'a' && *s <= 'z') sc_warn(base, v.b, "package-synopsis", "a synopsis starts with a capital letter");
            }
            if (sc_is(f[0], "description") && !lr_guix_str(v)) sc_warn(base, v.b, "package-description-literal", "xgettext can only extract a description written as one literal string");
            if (sc_is(f[0], "arguments") && lr_guix_wrap(v, E, '\'', "quote", &d) && sc_is_list(d)) {
                int ne = sc_kids(d.b, E, e, SC_MAX), pairs = ne > 0 && ne % 2 == 0 && strncmp(e[0].b, "#:", 2) == 0, com = lr_guix_comment(d);
                sc_warn(base, v.b, "arguments-quoted", pairs && !com ? "a quoted `arguments` is the form, not the value; write `(list ...)` and a gexp for each value" : "a quoted `arguments` is the form, not the value; write `(list ...)` with a gexp for each value, and keep the comment by hand");
                if (pairs && !com) {
                    char *r = lr_guix_cat("(list", 0, 0);
                    for (int j = 0; j < ne; j++) {
                        char *w = lr_guix_cat(r, 0, 0), *x;
                        int plain = strncmp(e[j].b, "#:", 2) == 0 || lr_guix_gexp(e[j], E);
                        x = (char *)realloc(r, strlen(w) + (size_t)(e[j].e - e[j].b) + 8);
                        r = x; strcpy(r, w); free(w);
                        strcat(r, plain ? " " : " #~"); strncat(r, e[j].b, (size_t)(e[j].e - e[j].b));
                    }
                    r = (char *)realloc(r, strlen(r) + 2); strcat(r, ")");
                    sc_fix(v.b, v.e, r);
                }
            }
        }
    if (sc_is(k[0], "origin") && c.pkg.b) {
        sc_tok mt, home, ver;
        if (lr_guix_field(t, E, "method", &mt) && sc_is(mt, "url-fetch") && lr_guix_field(c.pkg, c.pkg.e, "home-page", &home) && lr_guix_field(c.pkg, c.pkg.e, "version", &ver)) {
            int git = 0;
            for (const char *s = home.b; s < home.e; s++)
                for (const char *const *h = (const char *const[]){ "github.com", "gitlab.com", "codeberg.org", "git.sr.ht", "savannah.gnu.org", "gitea.com", "bitbucket.org", 0 }; *h; h++) git |= lr_guix_pfx(s, home.e, *h);
            if (git) {
                snprintf(m, sizeof m, "this source is a Git checkout held by `url-fetch`; use `git-fetch` with `git-reference`, and check that `v%.*s` is tagged", (int)(ver.e - ver.b) - 2 * (*ver.b == '"'), ver.b + (*ver.b == '"'));
                sc_warn(base, k[0].b, "origin-git-source", m);
            }
        }
    }
    if (c.pkg.b && sc_in(k[0], lr_guix_inputs) && na == 1 && lr_guix_wrap(a[0], E, '`', "quasiquote", &d) && sc_is_list(d)) {
        sc_tok pk[SC_MAX], e[SC_MAX], en[3];
        int ne = sc_kids(d.b, E, e, SC_MAX), any = 0, drop = 1;
        const char *pol = lint_option("inputs-simplification") ? lint_option("inputs-simplification") : "silent";
        for (int i = 0; i < ne; i++) {
            int ok = lr_guix_kids(e[i], E, 0, en, 3) == 2 && lr_guix_str(en[0]) && lr_guix_wrap(en[1], E, ',', "unquote", &pk[i]);
            any |= ok;
            int same = ok && en[0].e - en[0].b - 2 == pk[i].e - pk[i].b && memcmp(en[0].b + 1, pk[i].b, (size_t)(pk[i].e - pk[i].b)) == 0, seen = 0;
            if (ok && !same && !strcmp(pol, "safe"))   /* the label is written nowhere else in the package */
                for (const char *s = c.pkg.b; (s = memmem(s, (size_t)(c.pkg.e - s), en[0].b + 1, (size_t)(en[0].e - en[0].b - 2))) != NULL; s++) seen++;
            drop = drop && ok && (same || !strcmp(pol, "always") || (!strcmp(pol, "safe") && seen <= 1));
        }
        if (any) {
            char pre[128];
            sc_warn(base, t.b, "inputs-label-alist", drop ? "an input list is a list of packages; the labels are the pre-gexp spelling and say each name twice" : "an input list is a list of packages; this label differs from the package's name, and `inputs-simplification` says not to drop it");
            snprintf(pre, sizeof pre, "(%.*s (list", (int)(k[0].e - k[0].b), k[0].b);
            if (drop && !lr_guix_comment(d)) sc_fix(t.b, t.e, sc_make(pre, pk, ne, 0, 0, "))"));
        }
    }
    if (c.pkg.b) {
        int old = sc_is(k[0], "assoc-ref") && na >= 1 && sc_in(a[0], lr_guix_fields);
        if (sc_in(k[0], (const char *const[]){ "alist-delete", "alist-cons", "alist-delete!", 0 }))
            for (int i = 0; i < na; i++) { n = lr_guix_kids(a[i], E, 0, q, 1); old |= n >= 1 && sc_in(q[0], lr_guix_pforms); }
        if (old) { snprintf(m, sizeof m, "`%.*s` on a package's inputs is the old spelling; `modify-inputs` takes the field and deletes in place", (int)(k[0].e - k[0].b), k[0].b); sc_warn(base, k[0].b, "inputs-modify", m); }
    }
}
static void lr_guix_walk(const char *base, sc_tok t, lr_guix_ctx c) {
    sc_tok k[SC_MAX];
    lr_guix_ctx n = c;
    int p = t.b < t.e ? sc_prefix(t.b) : 0, nk;
    if (p) {
        sc_tok ch = { t.b + p, t.e };
        if ((t.b[0] == '#' && (t.b[1] == '$' || t.b[1] == '+')) && !c.gexp) lr_guix_ung(base, t, p);
        if (t.b[0] == '#' && t.b[1] == '~') { if (c.quoted) sc_warn(base, t.b, "gexp-quoted", "a quoted gexp is the form and not the object; write the gexp where it is used"); n.gexp = n.build = 1; }
        if (p == 2 && strncmp(t.b, "#$", 2) == 0 && sc_is(ch, "output") && c.script) sc_warn(base, t.b, "gexp-output-script", "a file-making gexp has no output directory; `#$output` is for a derivation");
        if (t.b[0] == '\'' || t.b[0] == '`') n.quoted = 1;
        if (t.b[0] == '`') n.build = c.dh;
        if (ch.b < ch.e) lr_guix_walk(base, ch, n);
        return;
    }
    if (t.b >= t.e || !sc_is_list(t)) return;
    nk = sc_kids(t.b, t.e, k, SC_MAX);
    if (nk >= 1 && sc_symbol(k[0]) && *t.b != '#') {
        if (sc_is(k[0], "gexp")) { if (c.quoted) sc_warn(base, t.b, "gexp-quoted", "a quoted gexp is the form and not the object; write the gexp where it is used"); n.gexp = n.build = 1; }
        if (sc_is(k[0], "quote") || sc_is(k[0], "quasiquote")) n.quoted = 1;
        if (sc_is(k[0], "quasiquote")) n.build = c.dh;
        if ((n.dh = sc_in(k[0], lr_guix_dforms))) n.deriv = t;
        n.script |= sc_in(k[0], (const char *const[]){ "program-file", "scheme-file", "gexp->script", "gexp->file", 0 });
        n.phases |= sc_is(k[0], "modify-phases");
        n.origin |= sc_is(k[0], "origin");
        n.mods |= sc_is(k[0], "with-imported-modules") || sc_is(k[0], "with-extensions");
        if (sc_is(k[0], "package")) n.pkg = t;
        lr_guix_form(base, t, c, k, nk);
    }
    else n.dh = 0;
    for (int i = 0; i < nk; i++) lr_guix_walk(base, k[i], n);
}

static void lr_guix_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) {
    sc_tok h[2];
    int first = 0, second = 0, n = 0, e, i;
    for (i = 1; i < nk; i++) if (lr_guix_kids(k[i], end, "@", h, 2) >= 0) { if (n++ == 0) first = i; else if (n == 2) second = i; }
    if (!n) return;
    e = lr_guix_kids(k[first], end, "@", h, 2);
    if (n > 1) sc_warn(base, k[second].b, "sxml-attributes", "an element has one attribute list; merge these into one `(@ ...)`");
    else if (first != 1) sc_warn(base, k[first].b, "sxml-attributes", "the attribute list belongs right after the element name");
    else if (e == 1) sc_warn(base, k[first].b, "sxml-attributes", "an empty attribute list adds nothing; remove it");
    for (i = 1; i < nk; i++) {
        int c = i == first ? -1 : lr_guix_kids(k[i], end, 0, h, 1);
        if (c == 0) sc_warn(base, k[i].b, "sxml-child", "this child has no element name");
        else if (c == 1 && sc_is_list(h[0])) sc_warn(base, k[i].b, "sxml-child", "a child is an element, a string or a number; this is a list of them");
    }
    if (nk == 2 && e >= 2 && k[1].e < end && (end[-1] == ')' || end[-1] == ']')) {
        sc_warn(base, form, "sxml-empty-element", "an element has attributes and no children; a markup element that is empty says so with `\"\"`");
        sc_fix(end - 1, end, lr_guix_cat(end[-1] == ')' ? " \"\")" : " \"\"]", 0, 0));
    }
}
static void lr_guix_file(const char *base, const char *text, size_t n) {
    const char *s = text, *end = text + n;
    lr_guix_ctx c;
    memset(&c, 0, sizeof c);
    while ((s = sc_trivia(s, end)) < end) { sc_tok t = { s, sc_datum(s, end) }; lr_guix_walk(base, t, c); s = t.e; }
}
