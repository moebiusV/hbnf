/* lint-infer.inc -- rules that need the definitions or the types of the file: call-arity, unused-definition, unused-import, eq-non-symbol, string/number-literal-argument.
   Included by scheme-scope.hbnf after the helpers (sc_tok, sc_kids, sc_is, sc_warn, sc_fix, sc_make ...).  lr_infer_list is called for every list as its
   closer is read (form = its opener, end = its end, k[0..nk) = its children), lr_infer_file once with the whole text. */
#include <stdarg.h>
#include <dirent.h>
#include <sys/stat.h>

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
static struct { sc_tok name, form; } lr_infer_defs[256];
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
/* the arity a lambda, lambda* or case-lambda expression e states, added to a as clauses; 0 when none */
static int lr_infer_lam(lr_infer_ar *a, sc_tok e, const char *end) {
    sc_tok c[SC_MAX], x[1];
    int nc = sc_is_list(e) && *e.b != '#' ? sc_kids(e.b, end, c, SC_MAX) : 0, r = 0;
    if (nc >= 2 && (sc_is(c[0], "lambda") || sc_is(c[0], "lambda*"))) return lr_infer_formals(a, c[1], 0, end);
    for (int j = 1; nc && sc_is(c[0], "case-lambda") && j < nc; j++) if (sc_is_list(c[j]) && sc_kids(c[j].b, end, x, 1) == 1) r |= lr_infer_formals(a, x[0], 0, end);
    return r;
}
/* the name a definition form defines (the head of its second element, or that element), and its arity added to a (when a is not 0) */
static int lr_infer_def(lr_infer_ar *a, sc_tok form, const char *end, sc_tok *name) {
    sc_tok k[SC_MAX], c[1];
    int nk = sc_is_list(form) && *form.b != '#' ? sc_kids(form.b, end, k, SC_MAX) : 0;
    if (nk < 2 || !sc_in(k[0], lr_infer_defh)) return 0;
    if (sc_is_list(k[1])) { if (sc_kids(k[1].b, end, c, 1) != 1 || !sc_symbol(c[0])) return 0; *name = c[0]; return !a || lr_infer_formals(a, k[1], 1, end); }
    if (nk < 3 || !sc_symbol(k[1])) return 0;
    *name = k[1];
    return !a || lr_infer_lam(a, k[2], end);
}
/* the arity the forms around the call mean by its name: a lambda a let binds, a named let, a definition in a body (nearest first, then the last before the call) */
static int lr_infer_local(lr_infer_ar *a, const char *end, sc_tok *k, sc_tok *anc, int na) {
    sc_tok c[SC_MAX], b[SC_MAX], v[2], nm;
    for (int i = na - 1; i >= 0; i--) {
        int nc = sc_kids(anc[i].b, end, c, SC_MAX);
        if (nc >= 3 && sc_in(c[0], sc_let_heads) && sc_symbol(c[1]) && sc_tok_eq(c[1], k[0]) && sc_is_list(c[2])) {
            int count = sc_kids(c[2].b, end, b, SC_MAX);
            a->lo[0] = a->hi[0] = count; a->n = 1;
            return 1;
        }
        if (nc >= 2 && sc_in(c[0], sc_let_heads) && sc_is_list(c[sc_symbol(c[1]) && nc > 2 ? 2 : 1]))
            for (int j = 0, nb = sc_kids(c[sc_symbol(c[1]) && nc > 2 ? 2 : 1].b, end, b, SC_MAX); j < nb; j++)
                if (sc_is_list(b[j]) && sc_kids(b[j].b, end, v, 2) == 2 && sc_tok_eq(v[0], k[0]) && lr_infer_lam(a, v[1], end)) return 1;
    }
    for (int i = na - 1; i >= 0; i--) {
        sc_tok c2[SC_MAX], pick = { 0, 0 };
        int nc = sc_kids(anc[i].b, end, c2, SC_MAX);
        if (lr_infer_def(0, anc[i], end, &nm) && sc_tok_eq(nm, k[0])) { if (lr_infer_def(a, anc[i], end, &nm) && a->n) return 1; continue; }
        for (int j = 0; j < nc; j++)
            if (lr_infer_def(0, c2[j], end, &nm) && sc_tok_eq(nm, k[0]) && (!pick.b || c2[j].b < k[0].b)) pick = c2[j];
        if (pick.b && lr_infer_def(a, pick, end, &nm) && a->n) return 1;
    }
    return 0;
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
/* a table of the symbols of a file: those it writes outside a quote and an import (for unused-import), and those a definition or a binding names (what a call can mean) */
typedef struct { const char *b; size_t n; } lr_infer_slot;
typedef struct { lr_infer_slot *s; size_t cap, n; int ready; } lr_infer_tab;
static lr_infer_tab lr_infer_set, lr_infer_callable;
static unsigned long lr_infer_hash(const char *b, size_t n) { unsigned long h = 5381; for (size_t i = 0; i < n; i++) h = h * 33 + (unsigned char)b[i]; return h; }
static void lr_infer_tadd(lr_infer_tab *t, const char *b, size_t n) {
    if ((t->n + 1) * 2 > t->cap) {
        size_t oc = t->cap;
        lr_infer_slot *old = t->s;
        t->cap = oc ? oc * 2 : 256;
        t->s = (lr_infer_slot *)memset(hbnf_new(t->cap, sizeof *t->s), 0, t->cap * sizeof *t->s);
        t->n = 0;
        for (size_t i = 0; i < oc; i++) if (old[i].b) lr_infer_tadd(t, old[i].b, old[i].n);
        free(old);
    }
    for (size_t j = lr_infer_hash(b, n) & (t->cap - 1); ; j = (j + 1) & (t->cap - 1)) {
        if (!t->s[j].b) { t->s[j].b = b; t->s[j].n = n; t->n++; return; }
        if (t->s[j].n == n && !memcmp(t->s[j].b, b, n)) return;
    }
}
static int lr_infer_thas(const lr_infer_tab *t, sc_tok name) {
    size_t n = (size_t)(name.e - name.b);
    if (!t->cap) return 0;
    for (size_t j = lr_infer_hash(name.b, n) & (t->cap - 1); t->s[j].b; j = (j + 1) & (t->cap - 1))
        if (t->s[j].n == n && !memcmp(t->s[j].b, name.b, n)) return 1;
    return 0;
}
static void lr_infer_treset(lr_infer_tab *t) { free(t->s); memset(t, 0, sizeof *t); }
static void lr_infer_gather(sc_tok t, const char *end) {
    sc_tok k[SC_MAX];
    int p = sc_prefix(t.b), n;
    if (t.b >= t.e) return;
    if (p) { sc_tok d = { t.b + p, t.e }; if (t.b[0] != '\'' && d.b < d.e) lr_infer_gather(d, end); return; }
    if (!sc_is_list(t)) { if (sc_symbol(t)) lr_infer_tadd(&lr_infer_set, t.b, (size_t)(t.e - t.b)); return; }
    n = sc_kids(t.b, end, k, SC_MAX);
    if (n && (sc_is(k[0], "import") || sc_is(k[0], "quote"))) return;
    for (int i = 0; i < n; i++) lr_infer_gather(k[i], end);
}
/* every name a definition (at any depth), a let binding or a named let gives: all a call's name can mean besides the file's top-level definitions */
static void lr_infer_names(sc_tok t, const char *end) {
    sc_tok k[SC_MAX], b[SC_MAX], v[2], nm;
    int n;
    if (t.b >= t.e || !sc_is_list(t) || *t.b == '#') { if (t.b < t.e && sc_prefix(t.b)) { sc_tok d = { t.b + sc_prefix(t.b), t.e }; if (d.b < d.e) lr_infer_names(d, end); } return; }
    n = sc_kids(t.b, end, k, SC_MAX);
    if (n >= 2 && lr_infer_def(0, t, end, &nm)) lr_infer_tadd(&lr_infer_callable, nm.b, (size_t)(nm.e - nm.b));
    if (n >= 2 && sc_in(k[0], sc_let_heads)) {
        int at = sc_symbol(k[1]) && n > 2 ? 2 : 1;
        if (at == 2) lr_infer_tadd(&lr_infer_callable, k[1].b, (size_t)(k[1].e - k[1].b));
        if (sc_is_list(k[at])) {
            int nb = sc_kids(k[at].b, end, b, SC_MAX);
            for (int j = 0; j < nb; j++) if (sc_is_list(b[j]) && sc_kids(b[j].b, end, v, 2) == 2 && sc_symbol(v[0])) lr_infer_tadd(&lr_infer_callable, v[0].b, (size_t)(v[0].e - v[0].b));
        }
    }
    for (int i = 0; i < n; i++) lr_infer_names(k[i], end);
}
static void lr_infer_check(const char *base, const char *end, sc_tok *k, int n, sc_tok *anc, int na) {
    lr_infer_ar a = { 0 };
    int p = 0, in = 0, lo = 1 << 30, ok = 0;
    char ph[128], ks[256];
    if (!lr_infer_callable.ready) {
        lr_infer_treset(&lr_infer_callable);
        for (int t = 0; t < lr_infer_nt; t++) lr_infer_names(lr_infer_top[t], end);
        lr_infer_callable.ready = 1;
    }
    if (!lr_infer_thas(&lr_infer_callable, k[0])) return;                    /* a name nothing in the file defines or binds: no arity to check */
    if (!lr_infer_local(&a, end, k, anc, na) || !a.n) {
        memset(&a, 0, sizeof a);
        for (int i = 0; i < na; i++) if (lr_infer_shadow(anc[i], end, k[0], i == 0)) return;
        for (int i = 0; i < lr_infer_nd; i++) if (sc_tok_eq(lr_infer_defs[i].name, k[0])) lr_infer_def(&a, lr_infer_defs[i].form, end, &(sc_tok){ 0 });
        if (!a.n) return;
    }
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
    sc_tok nm;
    for (int t = 0; t < lr_infer_nt && lr_infer_nd < 250; t++)
        if (lr_infer_def(0, lr_infer_top[t], end, &nm)) { lr_infer_defs[lr_infer_nd].name = nm; lr_infer_defs[lr_infer_nd++].form = lr_infer_top[t]; }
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
    if (ne >= 0) {
        sc_tok *names = (sc_tok *)hbnf_new((size_t)(lr_infer_nt + 1), sizeof *names);
        int *counts = (int *)hbnf_new((size_t)(lr_infer_nt + 1), sizeof *counts), nn = 0;
        for (int t = 0; t < lr_infer_nt; t++) {
            sc_tok nm;
            nk = sc_is_list(lr_infer_top[t]) ? sc_kids(lr_infer_top[t].b, end, k, SC_MAX) : 0;
            if (nk < 2 || !(sc_is(k[0], "define") || sc_is(k[0], "define*"))) continue;
            nm = k[1];
            if (sc_is_list(nm) && sc_kids(nm.b, end, c, 1) == 1) nm = c[0];
            if (!sc_atom(nm)) continue;
            names[nn++] = nm;
        }
        sc_count_all(text, end, names, nn, counts);                            /* once for the whole file: a count for each name was a scan of the file for each */
        for (int t = 0; t < nn; t++) {
            int dup = 0;
            for (int i = 0; i < ne; i++) dup |= sc_tok_eq(ex[i], names[t]);
            if (!dup && counts[t] == 1)
                lr_infer_warn(base, names[t].b, "unused-definition", "`%.*s` is defined here, never used, and not exported; nothing can reach it", (int)(names[t].e - names[t].b), names[t].b);
        }
        free(names); free(counts);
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
static int lr_infer_used_file(sc_tok name, const char *end) {
    if (!lr_infer_set.ready) {
        lr_infer_treset(&lr_infer_set);
        for (int t = 0; t < lr_infer_nt; t++) lr_infer_gather(lr_infer_top[t], end);
        lr_infer_set.ready = 1;
    }
    return sc_symbol(name) && lr_infer_thas(&lr_infer_set, name);
}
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
/* ---- the libraries a text declares (define-library, library, define-module: its name and what it exports), of this file and of the project ---- */
static struct { char *key, **ex; int n, here; } lr_infer_lib[512];
static int lr_infer_nl;
static char *lr_infer_key(sc_tok spec, const char *end) {   /* the names of (a b c) joined by a space */
    sc_tok c[SC_MAX];
    int n = sc_is_list(spec) ? sc_kids(spec.b, end, c, SC_MAX) : 0;
    char *r = (char *)memset(hbnf_new(1, (size_t)(spec.e - spec.b) + 1), 0, (size_t)(spec.e - spec.b) + 1);
    size_t at = 0;   /* the names with a space between are no longer than the list they stand in */
    for (int i = 0; i < n; i++) if (!sc_is_list(c[i])) { size_t k = (size_t)(c[i].e - c[i].b); if (at) r[at++] = ' '; memcpy(r + at, c[i].b, k); at += k; }
    return r;
}
/* the names (a (rename b c)) exports: a and c */
static void lr_infer_exports(int l, sc_tok *el, int n, const char *end) {
    sc_tok c[3];
    for (int i = 0; i < n && lr_infer_lib[l].n < 255; i++) {
        sc_tok x = el[i];
        if (sc_is_list(x) && sc_kids(x.b, end, c, 3) == 3 && sc_is(c[0], "rename")) x = c[2];
        if (!sc_is_list(x)) lr_infer_lib[l].ex[lr_infer_lib[l].n++] = sc_str(x.b, x.e);
    }
}
static void lr_infer_declared(const char *text, const char *end, int here) {
    for (const char *s = sc_trivia(text, end); s < end; s = sc_trivia(s, end)) {
        sc_tok t = { s, sc_datum(s, end) }, k[SC_MAX], e[SC_MAX];
        int nk = sc_is_list(t) && *s != '#' ? sc_kids(s, end, k, SC_MAX) : 0, mod = nk && sc_is(k[0], "define-module"), l = lr_infer_nl;
        s = t.e;
        if (nk < 2 || l >= 512 || !(mod || sc_is(k[0], "define-library") || sc_is(k[0], "library"))) continue;
        lr_infer_lib[l].key = lr_infer_key(k[1], end);
        lr_infer_lib[l].ex = (char **)memset(hbnf_new(256, sizeof(char *)), 0, 256 * sizeof(char *));
        lr_infer_lib[l].n = 0;                      /* the slot was another file's: its count is not this library's */
        lr_infer_lib[l].here = here;
        for (int j = 2; j < nk; j++) {
            int ne = 0;
            if (mod && (sc_is(k[j], "#:export") || sc_is(k[j], "#:re-export")) && j + 1 < nk && sc_is_list(k[j + 1])) ne = sc_kids(k[j + 1].b, end, e, SC_MAX);
            else if (!mod && sc_is_list(k[j]) && (ne = sc_kids(k[j].b, end, e, SC_MAX)) > 0 && (sc_is(e[0], "export") || sc_is(e[0], "re-export"))) { lr_infer_exports(l, e + 1, ne - 1, end); continue; }
            lr_infer_exports(l, e, ne, end);
        }
        lr_infer_nl++;
    }
}
/* the libraries of the files under the directory of the file named in LINT_FILE (sift's scan: .scm .ss .sld .sls .sps, not under a dot, depth 5, 400 files, 300000 bytes each) */
static void lr_infer_project(void) {
    static const char *const skip[] = { "node_modules", "build", "dist", "target", "vendor", 0 }, *const ext[] = { ".scm", ".ss", ".sld", ".sls", ".sps", 0 };
    const char *f = getenv("LINT_FILE");
    if (f && !*f) f = NULL;   /* an empty name is no name */
    char *queue[512], *slash;
    int files = 0, depth[512], nq = 1;
    if (!f) return;
    queue[0] = sc_sdup(f); depth[0] = 0;
    if ((slash = strrchr(queue[0], '/'))) { if (slash == queue[0]) slash[1] = 0; else *slash = 0; } else memcpy(queue[0], ".", 2);   /* a name that is not empty has the room */
    for (int q = 0; q < nq && files < 400 && depth[q] <= 5; q++) {
        struct dirent **names = NULL;   /* scandir leaves it alone when the directory is not there */
        int nn = scandir(queue[q], &names, 0, alphasort);
        for (int i = 0; i < nn; i++) {
            const char *nm = names[i]->d_name;
            size_t room = strlen(queue[q]) + strlen(nm) + 2;
            char *path = (char *)hbnf_new(room, 1);
            struct stat st;
            size_t len = strlen(nm);
            int ok = 0;
            snprintf(path, room, "%s/%s", queue[q], nm);
            if (nm[0] != '.' && !stat(path, &st) && S_ISDIR(st.st_mode) && nq < 512 && !sc_in((sc_tok){ nm, nm + len }, skip)) { queue[nq] = path; depth[nq++] = depth[q] + 1; continue; }
            for (int e = 0; ext[e]; e++) ok |= len > strlen(ext[e]) && !strcmp(nm + len - strlen(ext[e]), ext[e]);
            if (nm[0] != '.' && ok && files < 400) {
                FILE *fp = fopen(path, "rb");
                files++;
                if (fp) {
                    char *b = (char *)hbnf_new(300001, 1);
                    size_t got = fread(b, 1, 300000, fp);
                    fclose(fp);
                    b[got] = 0;
                    if (got < 300000 && !memchr(b, 0, got) && (strstr(b, "library") || strstr(b, "define-module"))) lr_infer_declared(b, b + got, 0);   /* the names are copies */
                    free(b);
                }
            }
            free(path); free(names[i]);
        }
        free(names);
    }
}
/* the exports of the library of the key, this file's first (-1 when none declares it) */
static int lr_infer_find(const char *key) {
    for (int pass = 1; pass >= 0; pass--) for (int i = 0; i < lr_infer_nl; i++) if (lr_infer_lib[i].here == pass && !strcmp(lr_infer_lib[i].key, key)) return i;
    return -1;
}
/* the library a spec names, as a key, and the node of the name */
static char *lr_infer_spec_key(sc_tok spec, const char *end, sc_tok *node) {
    sc_tok c[SC_MAX];
    int n = sc_is_list(spec) && *spec.b != '#' ? sc_kids(spec.b, end, c, SC_MAX) : 0;
    if (!n || !sc_symbol(c[0])) return 0;
    if (sc_in(c[0], (const char *const[]){ "only", "except", "prefix", "rename", 0 })) { if (n < 2 || !sc_is_list(c[1])) return 0; *node = c[1]; }
    else *node = spec;
    return lr_infer_key(*node, end);
}
static int lr_infer_dead(sc_tok spec, const char *end) {
    sc_tok k[SC_MAX], nd;
    int n = sc_is_list(spec) ? sc_kids(spec.b, end, k, SC_MAX) : 0, names = 0;
    if (n >= 1 && !sc_is(k[0], "only") && !sc_in(k[0], (const char *const[]){ "except", "prefix", "rename", 0 }) && !sc_is_list(k[0])) {   /* a library: its exports are known and none is used */
        char *key = lr_infer_spec_key(spec, end, &nd);
        int l = key ? lr_infer_find(key) : -1, any = 0;
        free(key);
        for (int i = 0; l >= 0 && i < lr_infer_lib[l].n; i++) any |= lr_infer_used_file((sc_tok){ lr_infer_lib[l].ex[i], lr_infer_lib[l].ex[i] + strlen(lr_infer_lib[l].ex[i]) }, end);
        return l >= 0 && lr_infer_lib[l].n && !any;
    }
    if (n < 3 || !sc_is(k[0], "only")) return 0;
    for (int i = 2; i < n; i++) if (!sc_is_list(k[i])) { names++; if (lr_infer_used_file(k[i], end)) return 0; }
    return names > 0;
}
/* a site: an `import` form (sp = its specs) or a clause of define-module (kw: its keyword, sp: the one datum) */
static void lr_infer_site(const char *base, sc_tok form, sc_tok *anchor, sc_tok *sp, int nk, const char *end) {
    sc_tok s[SC_MAX];
    char dead[SC_MAX];
    int nu = 0;
    for (int i = 0; i < nk; i++) nu += dead[i] = (char)lr_infer_dead(sp[i], end);
    if (nk > 0 && nu == nk) {
        const char *e = form.e, *b = form.b;
        char *t = lr_infer_line((sc_tok){ form.b, anchor ? anchor->e : form.e });
        if (anchor) {   /* the lines of the clause */
            const char *x = anchor->e + 1 > end ? end : anchor->e + 1;
            while (b > base && b[-1] != '\n') b--;
            while (x > base && x[-1] != '\n') x--;
            e = x;
        } else {
            while (e < end && (*e == ' ' || *e == '\t')) e++;
            e = e >= end ? e : *e == '\n' ? e + 1 : form.e;
        }
        lr_infer_warn(base, form.b, "unused-import", "`%s` imports nothing this file uses", t);
        sc_fix(b, e, sc_str(t, t));
        free(t);
        return;
    }
    for (int i = 0; i < nk; i++) {
        char *t = lr_infer_line(sp[i]);
        int ns = sc_is_list(sp[i]) ? sc_kids(sp[i].b, end, s, SC_MAX) : 0, all = 1, some = 0;
        const char *cb, *ce;
        if (dead[i]) {
            lr_infer_cut(sp, nk, i, &cb, &ce);
            lr_infer_warn(base, sp[i].b, "unused-import", "`%s` imports nothing this file uses", t);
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
/* library-not-found: an import of a library that no file declares (silent when nothing is declared anywhere, and for the well-known namespaces) */
static void lr_infer_notfound(const char *base, sc_tok *sp, int n, const char *end) {
    static const char *const ns[] = { "scheme", "srfi", "srfi-1", "rnrs", "r6rs", "r7rs", "guile", "ice-9", "gnu", "chibi", "chicken", "racket", "gambit", "kawa", "loko", "sagittarius", "mit", "chez", "larceny", "slib", "sld", "spock", 0 };
    for (int i = 0; i < n; i++) {
        sc_tok node, c[SC_MAX];
        char *key = lr_infer_spec_key(sp[i], end, &node);
        int nc = key ? sc_kids(node.b, end, c, SC_MAX) : 0, known = !key || !nc || (nc && !strncmp(c[0].b, "srfi", 4));
        for (int j = 0; j < nc && !known; j++) known = !sc_is_list(c[j]) && sc_in(c[j], ns);
        if (key && !known && lr_infer_find(key) < 0) lr_infer_warn(base, node.b, "library-not-found", "`(%s)` is imported but no file of this project declares it", key);
        free(key);
    }
}

static void lr_infer_file(const char *base, const char *text, size_t n) {
    const char *end = text + n, *s;
    sc_tok k[SC_MAX], anc[64];
    int scheme = !strcmp(lint_dialect(), "scheme");
    lr_infer_nt = lr_infer_nd = lr_infer_nl = 0;
    lr_infer_set.ready = 0;
    lr_infer_callable.ready = 0;
    for (s = sc_trivia(text, end); s < end && lr_infer_nt < 4096; s = sc_trivia(s, end)) { lr_infer_top[lr_infer_nt].b = s; s = lr_infer_top[lr_infer_nt++].e = sc_datum(s, end); }
    lr_infer_collect(end);
    for (int t = 0; t < lr_infer_nt; t++) lr_infer_walk(base, lr_infer_top[t], end, 0, anc, 0);
    if (scheme) lr_infer_unused_def(base, text, end);
    if (!scheme) return;
    lr_infer_declared(text, end, 1);
    lr_infer_project();
    for (int t = 0; t < lr_infer_nt; t++) {
        int nk = sc_is_list(lr_infer_top[t]) ? sc_kids(lr_infer_top[t].b, end, k, SC_MAX) : 0;
        if (nk && sc_is(k[0], "import")) { lr_infer_site(base, lr_infer_top[t], 0, k + 1, nk - 1, end); if (nk > 1) lr_infer_notfound(base, k + 1, nk - 1, end); }
        if (nk && sc_is(k[0], "define-module"))
            for (int i = 1; i + 1 < nk; i++)
                if (sc_is(k[i], "#:use-module") || sc_is(k[i], "#:autoload") || sc_is(k[i], "#:use-syntax")) { lr_infer_site(base, k[i], &k[i + 1], k + i + 1, 1, end); }          /* a #:use-module clause is not an import form: sift's library-not-found reads `import' only */
        if (nk && (sc_is(k[0], "define-library") || sc_is(k[0], "library")))
            for (int i = 1; i < nk; i++) {
                sc_tok c[SC_MAX];
                int nc = sc_is_list(k[i]) ? sc_kids(k[i].b, end, c, SC_MAX) : 0;
                if (nc && sc_is(c[0], "import")) { lr_infer_site(base, k[i], 0, c + 1, nc - 1, end); lr_infer_notfound(base, c + 1, nc - 1, end); }
            }
    }
}
