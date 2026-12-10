/* lint-infer.inc -- rules that need the definitions or the types of the file: call-arity, unused-definition, unused-import, eq-non-symbol, string/number-literal-argument.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_infer_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_infer_file once with the whole text. */
#include <stdarg.h>

static void lr_infer_warn(const char *base, const char *at, const char *rule, const char *fmt, ...) {
    char m[1024];
    va_list ap;
    va_start(ap, fmt); vsnprintf(m, sizeof m, fmt, ap); va_end(ap);
    sc_warn(base, at, rule, m);
}
/* what kind of literal an atom is (sift's literal-kind), or 0 */
static const char *lr_infer_kind(sc_tok t) {
    if (!sc_atom(t)) return 0;
    if (t.b[0] == '"') return "string";
    if (sc_number(t.b, t.e)) return "number";
    if (t.b[0] == '#' && t.b[1] == '\\') return "character";
    return sc_is(t, "#t") || sc_is(t, "#f") || sc_is(t, "#true") || sc_is(t, "#false") ? "boolean" : 0;
}
static const char *const lr_infer_s0[] = { "string-length", "string-upcase", "string-downcase", "string-trim", "string-trim-both", "string-trim-right", "string-null?",
    "string-reverse", "string-copy", "string-split", "string-pad", "string-pad-right", 0 };
static const char *const lr_infer_s01[] = { "string-contains", "string-prefix?", "string-suffix?", "string=?", "string<?", "string>?", "string<=?", "string>=?", "string-ci=?", 0 };
static const char *const lr_infer_num[] = { "=", "<", ">", "<=", ">=", "+", "-", "*", "/", "quotient", "remainder", "modulo", "expt", "abs", "sqrt", "min", "max",
    "1+", "1-", "zero?", "positive?", "negative?", "even?", "odd?", 0 };

static void lr_infer_list(const char *base, const char *form, const char *end, sc_tok *k, int nk) {
    (void)form; (void)end;
    for (int i = 1; i < nk; i++) {
        const char *kind = lr_infer_kind(k[i]);
        if (!kind) continue;
        if (kind[0] != 's' && (sc_is(k[0], "string-append") || (i == 1 && sc_in(k[0], lr_infer_s0)) || (i < 3 && sc_in(k[0], lr_infer_s01))))
            lr_infer_warn(base, k[i].b, "string-literal-argument", "`%.*s` takes a string here, and %.*s is a %s", (int)(k[0].e - k[0].b), k[0].b, (int)(k[i].e - k[i].b), k[i].b, kind);
        if (sc_in(k[0], lr_infer_num) && kind[0] == 's')
            lr_infer_warn(base, k[i].b, "number-literal-argument", "`%.*s` works on numbers, and %.*s is a string", (int)(k[0].e - k[0].b), k[0].b, (int)(k[i].e - k[i].b), k[i].b);
        if ((sc_is(k[0], "memq") || sc_is(k[0], "assq")) && kind[0] != 'b') {
            const char *w = k[0].b[0] == 'm' ? "member" : "assoc";
            lr_infer_warn(base, k[0].b, "eq-non-symbol", "`%.*s` compares identity, and %.*s is a %s; `%s` compares it", (int)(k[0].e - k[0].b), k[0].b, (int)(k[i].e - k[i].b), k[i].b, kind, w);
            sc_fix(k[0].b, k[0].e, sc_str(w, w + strlen(w)));
        }
    }
}

/* ---- call-arity: what the top-level definitions of the file take (clauses of lo..hi, hi -1 for no limit; the keywords, or any) against the calls ---- */
typedef struct { int n, lo[8], hi[8], nk, any; sc_tok kw[16]; } lr_infer_ar;
static struct { sc_tok name, f; int skip; } lr_infer_defs[256];
static int lr_infer_nd;
static sc_tok lr_infer_top[4096];
static int lr_infer_nt;
static const char *const lr_infer_defh[] = { "define", "define*", "define-public", "define-inlinable", 0 };
static const char *const lr_infer_decl[] = { "define-module", "use-modules", "import", "export", "re-export", 0 };

/* the parameter list f (from its element skip, or a lone rest parameter) as one more clause; 0 when it holds a marker not known */
static int lr_infer_formals(lr_infer_ar *a, sc_tok f, int skip, const char *end) {
    sc_tok k[SC_MAX];
    int n = sc_is_list(f) ? sc_kids(f.b, end, k, SC_MAX) : 0, req = 0, opt = 0, st = 0, inf = !sc_is_list(f);
    for (int i = skip; i < n && !inf; i++) {
        sc_tok c = k[i], m = c, q[1];
        if (sc_is_list(c) || sc_is(c, ".") || !((c.e - c.b > 2 && c.b[0] == '#' && c.b[1] == ':') || (c.e - c.b > 1 && (c.b[0] == '&' || c.b[0] == ':')))) {
            if (sc_is(c, ".")) inf = 1;
            else if (st == 2) {
                if (sc_is_list(c) && sc_kids(c.b, end, q, 1)) c = q[0];
                if (sc_is_list(c) && sc_kids(c.b, end, q, 1)) c = q[0];
                if (a->nk < 16) a->kw[a->nk++] = c;
            } else if (st == 0) req++;
            else if (st == 1) opt++;
            continue;
        }
        m.b += c.b[0] == '#' ? 2 : 1;
        if (sc_is(m, "rest") || sc_is(m, "body")) inf = 1;
        else if (sc_is(m, "optional")) st = 1;
        else if (sc_is(m, "key")) st = 2;
        else if (sc_is(m, "aux")) st = 3;
        else if (sc_is(m, "allow-other-keys")) a->any = 1;
        else if (!sc_is(m, "whole") && !sc_is(m, "environment")) return 0;
    }
    if (inf) a->any = 1;
    if (a->n < 8) { a->lo[a->n] = req; a->hi[a->n++] = inf ? -1 : req + opt; }
    return 1;
}
/* t binds the name for the forms under it: its parameters, its let bindings, a loop name, a definition among its children (the head of a top-level definition is not its own shadow) */
static int lr_infer_shadow(sc_tok t, const char *end, sc_tok name, int top) {
    sc_tok k[SC_MAX], c[SC_MAX], nm[64];
    int n = sc_kids(t.b, end, k, SC_MAX);
    if (n < 2 || sc_binds(t, end, name)) return n >= 2;
    if (sc_is(k[0], "let") && n > 3 && sc_symbol(k[1]) && sc_tok_eq(k[1], name)) return 1;
    if (sc_in(k[0], sc_def_heads) && sc_is_list(k[1])) {
        int nn = sc_formal_syms(k[1].b, end, nm, 64);
        for (int j = top ? 1 : 0; j < nn; j++) if (sc_tok_eq(nm[j], name)) return 1;
    }
    for (int i = 1; i < n; i++)
        if (sc_is_list(k[i]) && sc_kids(k[i].b, end, c, SC_MAX) >= 2 && sc_in(c[0], sc_def_heads) && sc_binding_names(c[1], end, nm, 1) == 1 && sc_tok_eq(nm[0], name)) return 1;
    return 0;
}
static void lr_infer_check(const char *base, const char *end, sc_tok *k, int n, sc_tok *anc, int na) {
    lr_infer_ar a = { 0 };
    int p = 0, in = 0, lo = 1 << 30, ok = 0;
    char ph[128], ks[256];
    for (int i = 0; i < lr_infer_nd; i++) if (sc_tok_eq(lr_infer_defs[i].name, k[0])) lr_infer_formals(&a, lr_infer_defs[i].f, lr_infer_defs[i].skip, end);
    if (!a.n) return;
    for (int i = 0; i < na; i++) if (lr_infer_shadow(anc[i], end, k[0], i == 0)) return;
    for (int i = 0; i < a.n; i++) if (a.lo[i] < lo) lo = a.lo[i];
    for (int i = 1; i < n; i++) {
        sc_tok x = k[i];
        if ((x.b[0] == ':' || (x.b[0] == '#' && x.b[1] == ':')) && (in || ((a.nk || a.any) && p >= lo))) {
            const char *nm = x.b + (x.b[0] == ':' ? 1 : 2);
            int known = a.any, o = 0;
            for (int j = 0; j < a.nk; j++) if (a.kw[j].e - a.kw[j].b == x.e - nm && !memcmp(a.kw[j].b, nm, (size_t)(x.e - nm))) known = 1;
            for (int j = 0; j < a.nk; j++) o += snprintf(ks + o, sizeof ks - (size_t)o, "%s`%.*s%.*s`", j ? ", " : "", (int)(nm - x.b), x.b, (int)(a.kw[j].e - a.kw[j].b), a.kw[j].b);
            if (!known && a.nk) lr_infer_warn(base, x.b, "call-arity", "`%.*s` does not take `%.*s`; it takes %s", (int)(k[0].e - k[0].b), k[0].b, (int)(x.e - x.b), x.b, ks);
            else if (!known) lr_infer_warn(base, x.b, "call-arity", "`%.*s` takes no keyword arguments, and is called with `%.*s`", (int)(k[0].e - k[0].b), k[0].b, (int)(x.e - x.b), x.b);
            if (i + 1 >= n) { lr_infer_warn(base, x.b, "call-arity", "`%.*s` is called with `%.*s` and no value", (int)(k[0].e - k[0].b), k[0].b, (int)(x.e - x.b), x.b); break; }
            i++; in = 1;
        } else p++;
    }
    for (int i = 0; i < a.n; i++) if (p >= a.lo[i] && (a.hi[i] < 0 || p <= a.hi[i])) ok = 1;
    if (!ok) {
        int o = 0, l = a.lo[a.n - 1], h = a.hi[a.n - 1];
        for (int i = 0; i < a.n; i++)
            o += snprintf(ph + o, sizeof ph - (size_t)o, a.hi[i] < 0 ? "%sat least %d" : a.hi[i] == a.lo[i] ? "%s%d" : "%s%d to %d", i ? " or " : "", a.lo[i], a.hi[i]);
        lr_infer_warn(base, k[0].b, "call-arity", "`%.*s` takes %s %s and is called with %d", (int)(k[0].e - k[0].b), k[0].b, ph, (h < 0 || h == l) && l == 1 ? "argument" : "arguments", p);
    }
}
/* every list in code (not quoted, not a parameter list or a binding name) is a call to look at; q says the list is data */
static void lr_infer_walk(const char *base, sc_tok t, const char *end, int q, sc_tok *anc, int na) {
    sc_tok k[SC_MAX], b[SC_MAX];
    int n, p = sc_prefix(t.b);
    if (t.b >= t.e) return;
    if (p) {
        sc_tok d = { t.b + p, t.e };
        if (d.b < d.e) lr_infer_walk(base, d, end, strchr("'`", t.b[0]) || t.b[1] == '`' ? 1 : t.b[0] == ',' || t.b[1] == ',' ? 0 : q, anc, na);
        return;
    }
    if (!sc_is_list(t) || na > 60) return;
    n = sc_kids(t.b, end, k, SC_MAX);
    if (t.b[0] == '#') q = 1;
    if (n < 1) return;
    if (sc_is(k[0], "quote") || sc_is(k[0], "quasiquote")) q = 1;
    if (sc_is(k[0], "unquote") || sc_is(k[0], "unquote-splicing")) q = 0;
    if (sc_in(k[0], lr_infer_decl)) return;
    if (!q && sc_symbol(k[0]) && !sc_in(k[0], sc_def_heads)) lr_infer_check(base, end, k, n, anc, na);
    anc[na] = t;
    for (int i = 0; i < n; i++) {
        int bi = i == 1 || (i == 2 && sc_is(k[0], "let") && sc_symbol(k[1]));
        if (i == 1 && sc_is_list(k[1]) && (sc_in(k[0], sc_def_heads) || sc_in(k[0], (const char *const[]){ "lambda", "lambda*", "named-lambda", 0 }))) continue;
        if (bi && sc_in(k[0], sc_let_heads) && sc_is_list(k[i])) {
            int nb = sc_kids(k[i].b, end, b, SC_MAX);
            for (int j = 0; j < nb; j++) {
                sc_tok v[SC_MAX];
                int nv = sc_is_list(b[j]) ? sc_kids(b[j].b, end, v, SC_MAX) : 0;
                for (int m = 1; m < nv; m++) lr_infer_walk(base, v[m], end, q, anc, na + 1);
            }
        } else lr_infer_walk(base, k[i], end, q, anc, na + 1);
    }
}
static void lr_infer_collect(const char *end) {
    sc_tok k[SC_MAX], c[SC_MAX], x[1];
    for (int t = 0; t < lr_infer_nt; t++) {
        int nk = sc_is_list(lr_infer_top[t]) ? sc_kids(lr_infer_top[t].b, end, k, SC_MAX) : 0, nc;
        if (nk < 2 || !sc_in(k[0], lr_infer_defh) || lr_infer_nd >= 250) continue;
        if (sc_is_list(k[1])) {
            if (sc_kids(k[1].b, end, c, 1) == 1 && sc_symbol(c[0])) { lr_infer_defs[lr_infer_nd].name = c[0]; lr_infer_defs[lr_infer_nd].f = k[1]; lr_infer_defs[lr_infer_nd++].skip = 1; }
        } else if (nk > 2 && sc_symbol(k[1]) && sc_is_list(k[2]) && (nc = sc_kids(k[2].b, end, c, SC_MAX)) >= 2) {
            int cl = sc_is(c[0], "case-lambda");
            for (int j = 1; j < nc && lr_infer_nd < 250 && (cl || j == 1); j++) {
                if (!(sc_is(c[0], "lambda") || sc_is(c[0], "lambda*") || cl)) break;
                if (cl && !(sc_is_list(c[j]) && sc_kids(c[j].b, end, x, 1) == 1)) continue;
                lr_infer_defs[lr_infer_nd].name = k[1]; lr_infer_defs[lr_infer_nd].f = cl ? x[0] : c[1]; lr_infer_defs[lr_infer_nd++].skip = 0;
            }
        }
    }
}

/* ---- unused-definition: in a module that says what it exports, a define written once in the whole file and not exported ---- */
static void lr_infer_unused_def(const char *base, const char *text, const char *end) {
    sc_tok k[SC_MAX], ex[SC_MAX], c[3];
    int ne = -1, nk;
    for (int t = 0; t < lr_infer_nt && ne < 0; t++) {
        nk = sc_is_list(lr_infer_top[t]) ? sc_kids(lr_infer_top[t].b, end, k, SC_MAX) : 0;
        if (nk < 1 || !sc_is(k[0], "define-module")) continue;
        for (int j = 1; j + 1 < nk && ne < 0; j++)
            if (sc_is(k[j], "#:export")) {
                ne = sc_is_list(k[j + 1]) ? sc_kids(k[j + 1].b, end, ex, SC_MAX) : 0;
                for (int i = 0; i < ne; i++) if (sc_is_list(ex[i]) && sc_kids(ex[i].b, end, c, 3) == 3 && sc_is(c[0], "rename")) ex[i] = c[2];
            }
        break;
    }
    for (int t = 0; ne >= 0 && t < lr_infer_nt; t++) {
        sc_tok nm;
        int dup = 0;
        nk = sc_is_list(lr_infer_top[t]) ? sc_kids(lr_infer_top[t].b, end, k, SC_MAX) : 0;
        if (nk < 2 || !(sc_is(k[0], "define") || sc_is(k[0], "define*"))) continue;
        nm = k[1];
        if (sc_is_list(nm) && sc_kids(nm.b, end, c, 1) == 1) nm = c[0];
        if (!sc_atom(nm)) continue;
        for (int i = 0; i < ne; i++) dup |= sc_tok_eq(ex[i], nm);
        if (!dup && sc_count(text, end, nm) == 1)
            lr_infer_warn(base, nm.b, "unused-definition", "`%.*s` is defined here, never used, and not exported; nothing can reach it", (int)(nm.e - nm.b), nm.b);
    }
}

/* ---- unused-import: the names of `only` and the pairs of `rename` that the file never writes outside a quote and an import ---- */
static int lr_infer_used(sc_tok t, const char *end, sc_tok name) {
    sc_tok k[SC_MAX];
    int p = sc_prefix(t.b), n;
    if (t.b >= t.e) return 0;
    if (p) { sc_tok d = { t.b + p, t.e }; return t.b[0] != '\'' && d.b < d.e && lr_infer_used(d, end, name); }
    if (!sc_is_list(t)) return sc_symbol(t) && sc_tok_eq(t, name);
    n = sc_kids(t.b, end, k, SC_MAX);
    if (n && (sc_is(k[0], "import") || sc_is(k[0], "quote"))) return 0;
    for (int i = 0; i < n; i++) if (lr_infer_used(k[i], end, name)) return 1;
    return 0;
}
static int lr_infer_used_file(sc_tok name, const char *end) { for (int t = 0; t < lr_infer_nt; t++) if (lr_infer_used(lr_infer_top[t], end, name)) return 1; return 0; }
/* the element i of el with the space before it (the first, with the space after it): what a fix cuts */
static void lr_infer_cut(sc_tok *el, int n, int i, const char **b, const char **e) { *b = i ? el[i - 1].e : el[i].b; *e = i || n == 1 ? el[i].e : el[1].b; }
static void lr_infer_drop(const char *base, const char *at, const char *rule, sc_tok *el, int n, int i, const char *fmt, sc_tok a, sc_tok b) {
    const char *cb, *ce;
    lr_infer_cut(el, n, i, &cb, &ce);
    lr_infer_warn(base, at, rule, fmt, (int)(a.e - a.b), a.b, (int)(b.e - b.b), b.b);
    sc_fix(cb, ce, sc_str(cb, cb));
}
/* the one-line text of the spec or the site, for a message */
static char *lr_infer_line(sc_tok t) {
    char *r = sc_str(t.b, t.e), *w = r;
    for (char *p = r; *p; p++) if (!sc_ws((unsigned char)*p) || (w > r && w[-1] != ' ')) *w++ = sc_ws((unsigned char)*p) ? ' ' : *p;
    *w = 0;
    return r;
}
static int lr_infer_dead(sc_tok spec, const char *end) {
    sc_tok k[SC_MAX];
    int n = sc_is_list(spec) ? sc_kids(spec.b, end, k, SC_MAX) : 0, names = 0;
    if (n < 3 || !sc_is(k[0], "only")) return 0;
    for (int i = 2; i < n; i++) if (!sc_is_list(k[i])) { names++; if (lr_infer_used_file(k[i], end)) return 0; }
    return names > 0;
}
static void lr_infer_site(const char *base, sc_tok form, const char *end) {
    sc_tok k[SC_MAX], s[SC_MAX];
    char dead[SC_MAX];
    int nk = sc_kids(form.b, end, k, SC_MAX), nu = 0;
    for (int i = 1; i < nk; i++) nu += dead[i] = (char)lr_infer_dead(k[i], end);
    if (nk > 1 && nu == nk - 1) {
        const char *e = form.e;
        char *t = lr_infer_line(form);
        while (e < end && (*e == ' ' || *e == '\t')) e++;
        lr_infer_warn(base, form.b, "unused-import", "`%s` imports nothing this file uses", t);
        sc_fix(form.b, e >= end ? e : *e == '\n' ? e + 1 : form.e, sc_str(t, t));
        free(t);
        return;
    }
    for (int i = 1; i < nk; i++) {
        char *t = lr_infer_line(k[i]);
        int ns = sc_is_list(k[i]) ? sc_kids(k[i].b, end, s, SC_MAX) : 0, all = 1, some = 0;
        const char *cb, *ce;
        if (dead[i]) {
            lr_infer_cut(k + 1, nk - 1, i - 1, &cb, &ce);
            lr_infer_warn(base, k[i].b, "unused-import", "`%s` imports nothing this file uses", t);
            sc_fix(cb, ce, sc_str(cb, cb));
        }
        free(t);
        if (ns < 3) continue;
        for (int j = 2; j < ns; j++) if (!sc_is_list(s[j])) { int u = !lr_infer_used_file(s[j], end); all &= u; some |= u; }
        for (int j = 2; j < ns; j++) {
            sc_tok x[2];
            if (sc_is(s[0], "only") && !sc_is_list(s[j]) && some && !all && !lr_infer_used_file(s[j], end))
                lr_infer_drop(base, s[j].b, "unused-import", s + 2, ns - 2, j - 2, "`%.*s` is imported from `%.*s` and never used", s[j], s[1]);
            if (sc_is(s[0], "rename") && sc_is_list(s[j]) && sc_kids(s[j].b, end, x, 2) == 2 && !lr_infer_used_file(x[1], end))
                lr_infer_drop(base, s[j].b, "unused-import", s + 2, ns - 2, j - 2, "`%.*s` is imported from `%.*s` under a new name and never used", x[1], s[1]);
        }
    }
}

static void lr_infer_file(const char *base, const char *text, size_t n) {
    const char *end = text + n, *s;
    sc_tok k[SC_MAX], anc[64];
    lr_infer_nt = lr_infer_nd = 0;
    for (s = sc_trivia(text, end); s < end && lr_infer_nt < 4096; s = sc_trivia(s, end)) { lr_infer_top[lr_infer_nt].b = s; s = lr_infer_top[lr_infer_nt++].e = sc_datum(s, end); }
    lr_infer_collect(end);
    for (int t = 0; t < lr_infer_nt; t++) lr_infer_walk(base, lr_infer_top[t], end, 0, anc, 0);
    lr_infer_unused_def(base, text, end);
    for (int t = 0; t < lr_infer_nt; t++) {
        int nk = sc_is_list(lr_infer_top[t]) ? sc_kids(lr_infer_top[t].b, end, k, SC_MAX) : 0;
        if (nk && sc_is(k[0], "import")) lr_infer_site(base, lr_infer_top[t], end);
        if (nk && (sc_is(k[0], "define-library") || sc_is(k[0], "library")))
            for (int i = 1; i < nk; i++) {
                sc_tok c[1];
                if (sc_is_list(k[i]) && sc_kids(k[i].b, end, c, 1) == 1 && sc_is(c[0], "import")) lr_infer_site(base, k[i], end);
            }
    }
}
