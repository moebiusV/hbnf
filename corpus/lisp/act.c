/* act.c -- the refactors and the import sorting of the language server's code actions (sift's analysis.scm and imports.scm), on the tree that the
   grammar scheme-act.hbnf reads: the hooks below build it (nodes and their elements) and the rest looks at it.  See act.h. */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include "act.h"
#include "generated/scheme-act.c"

typedef struct { int kind, nk, *kid; size_t b, e; } nd;                         /* kind: 0 list, 1 vector, 2 prefix, 3 atom */
static nd *nodes;
static int nn, capn, *stk, sp, *made, ntop;
static const char *T;
static size_t N;

static void act_node(int kind, const char *s, size_t n) {
    size_t o = (size_t)(s - T);
    int i = sp, k;
    if (made[o]) return;                                                        /* a place read again is the node it was */
    if (nn == capn) nodes = (nd *)realloc(nodes, (size_t)(capn = capn ? capn * 2 : 256) * sizeof *nodes);
    if (kind == 2) { if (i && nodes[stk[i - 1]].b > o) i--; } else if (kind < 3) while (i && nodes[stk[i - 1]].b > o) i--;
    nodes[nn] = (nd){ kind, sp - i, (int *)malloc((size_t)(sp - i + 1) * sizeof(int)), o, o + n };
    for (k = i; k < sp; k++) nodes[nn].kid[k - i] = stk[k];
    sp = i; stk[sp++] = nn; made[o] = ++nn;
}
void act_read(int dialect, const char *text, size_t n) {
    static const char *const names[4] = { "scheme", "racket", "elisp", "cl" };
    char err[256];
    size_t l, c;
    OUT_T tree;
    for (int i = 0; i < nn; i++) free(nodes[i].kid);
    free(stk); free(made);
    T = text; N = n; nn = sp = 0;
    stk = (int *)malloc((n + 1) * sizeof(int)); made = (int *)calloc(n + 1, sizeof(int));
    setenv("LINT_DIALECT", names[dialect], 1);
    parse_text_n(text, n, &tree, err, sizeof err, &l, &c);
    ntop = sp;
}

/* ---- looking at the tree ---- */
static int nk(int i) { return nodes[i].nk; }
static int kid(int i, int k) { return k < nodes[i].nk ? nodes[i].kid[k] : -1; }
static int is_list(int i) { return i >= 0 && nodes[i].kind == 0; }
static int is_atom(int i) { return i >= 0 && nodes[i].kind == 3; }
static size_t B(int i) { return nodes[i].b; }
static size_t E(int i) { return nodes[i].e; }
static int same(int i, const char *w) { return is_atom(i) && E(i) - B(i) == strlen(w) && !memcmp(T + B(i), w, strlen(w)); }
static int eqn(int i, int j) { return E(i) - B(i) == E(j) - B(j) && !memcmp(T + B(i), T + B(j), E(i) - B(i)); }
static int is_in(int i, const char *const *w) { for (; *w; w++) if (same(i, *w)) return 1; return 0; }
static char *cut(size_t b, size_t e) { char *r = (char *)malloc(e - b + 1); memcpy(r, T + b, e - b); r[e - b] = 0; return r; }
static char *fmt(const char *f, ...) { va_list a; char *r; va_start(a, f); if (vasprintf(&r, f, a) < 0) abort(); va_end(a); return r; }
static int number(int i) { const char *s = T + B(i); size_t n = E(i) - B(i); return n && (isdigit((unsigned char)s[0]) || (n > 1 && strchr("+-.", s[0]) && isdigit((unsigned char)s[1]))); }
static int symbol(int i) {                                                      /* an atom that names something: not a string, character, number, boolean or keyword */
    const char *s = T + B(i);
    return is_atom(i) && !number(i) && !strchr("\"#:", s[0]) && E(i) - B(i) > 0 && s[E(i) - B(i) - 1] != ':';
}
static int head(int i) { return is_list(i) ? kid(i, 0) : -1; }
static int head_is(int i, const char *const *w) { return is_in(head(i), w); }
static int in_list(const char *w, int i) { return is_list(i) && same(head(i), w); }
static const char *const syntax[] = { "lambda", "let", "let*", "letrec", "if", "cond", "begin", "when", "unless", "and", "or", "define", "set!", "quote", "case", "do", "named-lambda", 0 };
static const char *const defs1[] = { "define", "define*", "define-public", "define-inlinable", 0 };
static const char *const defs2[] = { "defun", "defmacro", "defsubst", "cl-defun", "cl-defmacro", "cl-defsubst", 0 };
static const char *const lets[] = { "let", "let*", "letrec", "letrec*", 0 };
static const char *const binders[] = { "let", "let*", "letrec", "letrec*", "lambda", "define", "define*", "define-values", "named-lambda", "let-values", 0 };
static int definition(int i) { return head_is(i, defs1) || head_is(i, defs2); }
static int formals_of(int i) {                                                  /* the list of a definition's parameters, or of a lambda's */
    int f = head_is(i, defs1) ? kid(i, 1) : head_is(i, defs2) ? kid(i, 2) : in_list("lambda", i) ? kid(i, 1) : -1;
    return f >= 0 && (is_list(f) || in_list("lambda", i)) ? f : -1;
}

/* the parameter names a formals list holds (markers are not names; destructuring is read): node numbers, appended to a[] */
static void params(int f, int skip, int *a, int *na) {
    for (int k = skip; k < nk(f); k++) {
        int x = kid(f, k);
        if (is_list(x)) params(x, 0, a, na); else if (symbol(x) && !strchr("&", T[B(x)])) a[(*na)++] = x;
    }
}
static int names_of_definition(int d, int *a) {
    int na = 0, f = formals_of(d);
    if (f >= 0 && is_list(f)) params(f, head_is(d, defs1) ? 1 : 0, a, &na);
    return na;
}
/* what the forms around an expression bind: the parameters of a definition, the variables of a let */
static int enclosing(const int *anc, int nanc, int *a) {
    int na = 0;
    for (int i = 0; i < nanc; i++) {
        int x = anc[i];
        if (head_is(x, lets)) {
            int first = kid(x, 1), bl = is_atom(first) && nk(x) > 2 ? kid(x, 2) : first;
            if (is_list(bl)) for (int k = 0; k < nk(bl); k++) if (is_list(kid(bl, k)) && is_atom(head(kid(bl, k)))) a[na++] = head(kid(bl, k));
        } else if (definition(x)) na += names_of_definition(x, a + na);
    }
    return na;
}
static void symbols(int i, int *a, int *na) {                                   /* every symbol under a node, in source order */
    if (symbol(i)) a[(*na)++] = i; else if (nodes[i].kind == 0 || nodes[i].kind == 2) for (int k = 0; k < nk(i); k++) symbols(kid(i, k), a, na);
}
static int lisp_alpha(char c) { return isalpha((unsigned char)c) || (unsigned char)c >= 0x80; }
static char *name_from(int node, const char *fallback) {                       /* `(compute-area w h)` is called compute-area, `(* w h)` suggests nothing */
    int h = head(node), from = h >= 0 && symbol(h) && !is_in(h, syntax) ? h : symbol(node) ? node : -1, k = 0;
    char *r;
    if (from < 0) return strdup(fallback);
    r = (char *)calloc(E(from) - B(from) + 1, 1);
    for (size_t i = B(from); i < E(from); i++) if (lisp_alpha(T[i]) || isdigit((unsigned char)T[i]) || T[i] == '-') r[k++] = T[i];
    if (k && lisp_alpha(r[0])) return r;
    free(r);
    return strdup(fallback);
}
static int used(const char *name) {                                             /* a symbol of the text is written so */
    for (int i = 0; i < nn; i++) if (symbol(i) && E(i) - B(i) == strlen(name) && !memcmp(T + B(i), name, strlen(name))) return 1;
    return 0;
}
static char *fresh(char *base) {
    char *r = base;
    for (int c = 2; used(r); c++) { if (r != base) free(r); r = fmt("%s-%d", base, c); }
    if (r != base) free(base);
    return r;
}
static char *wrapped(size_t b, size_t e) {                                      /* the text, every line but the first indented by two more spaces */
    char *r = (char *)malloc(3 * (e - b) + 1), *q = r;
    for (size_t i = b; i < e; i++) { *q++ = T[i]; if (T[i] == '\n') { *q++ = ' '; *q++ = ' '; } }
    *q = 0;
    return r;
}

/* the innermost datum that holds `at' and the ones around it, nearest first; the head of a call is not "this expression", the call is */
static int expression(size_t at, int *anc, int *nanc) {
    int path[512], np = 0, i = -1;
    for (int k = 0; k < ntop; k++) if (B(stk[k]) <= at && at < E(stk[k])) i = stk[k];
    while (i >= 0 && np < 512) {
        int next = -1;
        path[np++] = i;
        if (nodes[i].kind == 0) for (int k = 0; k < nk(i); k++) if (B(kid(i, k)) <= at && at < E(kid(i, k))) next = kid(i, k);
        i = next;
    }
    *nanc = 0;
    for (int k = np - 2; k >= 0; k--) anc[(*nanc)++] = path[k];
    if (np && *nanc && head(anc[0]) == path[np - 1]) { for (int k = 1; k < *nanc; k++) anc[k - 1] = anc[k]; --*nanc; return path[np - 2]; }
    return np ? path[np - 1] : -1;
}
int act_top_at(size_t at, size_t *b, size_t *e) {
    for (int k = 0; k < ntop; k++) if (B(stk[k]) <= at && at < E(stk[k])) { *b = B(stk[k]); *e = E(stk[k]); return 1; }
    return 0;
}
static int list_headed(int i) { return is_list(i) && is_list(head(i)); }

/* ---- the actions ---- */
static void add(act_action **o, size_t *n, char *title, const char *kind, size_t ne, ...) {
    va_list a;
    act_action *x;
    *o = (act_action *)realloc(*o, (*n + 1) * sizeof **o);
    x = &(*o)[(*n)++];
    x->title = title; x->kind = kind; x->n = ne; x->edit = (act_edit *)malloc(ne * sizeof *x->edit);
    va_start(a, ne);
    for (size_t i = 0; i < ne; i++) { x->edit[i].b = va_arg(a, size_t); x->edit[i].e = va_arg(a, size_t); x->edit[i].text = va_arg(a, char *); }
    va_end(a);
}
static char *definition_text(const char *name, int formals, int first_body, size_t body_end) {   /* (define (name formals)\n  body) */
    char *inner = cut(B(formals) + 1, E(formals) - 1), *w = wrapped(B(first_body), body_end), *r;
    r = fmt("(define (%s%s%s)\n  %s)", name, *inner ? " " : "", inner, w);
    free(inner); free(w);
    return r;
}
size_t act_extract(size_t at, act_action **out) {
    int anc[512], na, nodei = expression(at, anc, &na), top = na ? anc[na - 1] : -1, lam, defl;
    size_t n = 0;
    *out = NULL;
    if (nodei < 0) return 0;
    lam = in_list("lambda", nodei) && nk(nodei) >= 3 && is_list(kid(nodei, 1));
    defl = lam && na && definition(anc[0]) && nk(anc[0]) == 3 && kid(anc[0], 2) == nodei && is_atom(kid(anc[0], 1));
    if (defl) {
        char *name = cut(B(kid(anc[0], 1)), E(kid(anc[0], 1)));
        add(out, &n, fmt("lispfmt: write this lambda as the definition `%s`", name), "refactor.extract", 1, B(anc[0]), E(anc[0]), definition_text(name, kid(nodei, 1), kid(nodei, 2), E(kid(nodei, nk(nodei) - 1))));
        free(name);
    } else if (lam && top >= 0) {
        char *name = fresh(strdup("procedure"));
        add(out, &n, fmt("lispfmt: extract this lambda to the procedure `%s`", name), "refactor.extract", 2, B(nodei), E(nodei), strdup(name),
            B(top), B(top), fmt("%s\n\n", definition_text(name, kid(nodei, 1), kid(nodei, 2), E(kid(nodei, nk(nodei) - 1)))));
        free(name);
    }
    {   /* a let around the form that holds it: the binding list and the formals are not expressions, so the walk climbs past them */
        int parent = -1, below = nodei;
        for (int i = 0; i < na; i++) {
            int p = anc[i];
            if (formals_of(p) == below || list_headed(p) || (i + 1 < na && list_headed(anc[i + 1]))) { below = p; continue; }
            if (!definition(p)) parent = p;
            break;
        }
        if (parent >= 0) {
            char *name = fresh(name_from(nodei, "value")), *ex = cut(B(nodei), E(nodei)), *pre = cut(B(parent), B(nodei)), *post = cut(E(nodei), E(parent));
            add(out, &n, fmt("lispfmt: bind this expression to `%s`", name), "refactor.extract", 1, B(parent), E(parent), fmt("(let ((%s %s)) %s%s%s)", name, ex, pre, name, post));
            free(name); free(ex); free(pre); free(post);
        }
    }
    if (top >= 0 && formals_of(top) != nodei) {
        int enc[512], ne = enclosing(anc, na, enc), sy[512], ns = 0, a[512], nargs = 0;
        char *name = fresh(name_from(nodei, "extracted")), *args = strdup(""), *ex, *call, *w, *proc;
        symbols(nodei, sy, &ns);
        for (int i = 0; i < ns; i++) {
            int in = 0, dup = 0;
            for (int j = 0; j < ne; j++) in |= eqn(sy[i], enc[j]);
            for (int j = 0; j < nargs; j++) dup |= eqn(sy[i], a[j]);
            if (in && !dup) { char *w2 = cut(B(sy[i]), E(sy[i])), *t = fmt("%s %s", args, w2); a[nargs++] = sy[i]; free(args); free(w2); args = t; }
        }
        ex = fmt("%s", args + (*args ? 1 : 0));
        w = wrapped(B(nodei), E(nodei));
        call = nargs ? fmt("(%s %s)", name, ex) : fmt("(%s)", name);
        proc = fmt("\n\n(define (%s%s%s)\n  %s)", name, nargs ? " " : "", ex, w);
        add(out, &n, fmt("lispfmt: extract this expression to the procedure `%s`", name), "refactor.extract", 2, B(nodei), E(nodei), call, E(top), E(top), proc);
        free(name); free(args); free(ex); free(w);
    }
    return n;
}
size_t act_inline(size_t at, act_action **out) {
    int anc[512], na, call = expression(at, anc, &na), def = -1, f, body = -1, nb = 0, names[512], nnames = 0, all[4096], nall = 0;
    size_t n = 0;
    *out = NULL;
    if (call < 0 || !is_list(call) || !symbol(head(call))) return 0;
    for (int k = 0; k < ntop; k++) { int x = stk[k], h; if (def < 0 && head_is(x, defs1) && is_list(h = kid(x, 1)) && is_atom(head(h)) && eqn(head(h), head(call))) def = x; }
    if (def < 0 || nk(def) < 3) return 0;
    f = kid(def, 1);
    for (int k = 2; k < nk(def); k++) if (!(is_atom(kid(def, k)) && T[B(kid(def, k))] == '"')) { body = kid(def, k); nb++; }
    if (nb != 1) return 0;
    for (size_t i = B(f); i < E(f); i++) if (strchr(":.&", T[i])) return 0;       /* a keyword, a default or a dotted tail is not read by position */
    params(f, 1, names, &nnames);
    if (nk(call) - 1 != nnames) return 0;
    for (int k = 1; k < nk(call); k++) if (is_atom(kid(call, k)) && (T[B(kid(call, k))] == ':' || !strncmp(T + B(kid(call, k)), "#:", 2))) return 0;
    {   /* the nodes of the body: a binding form, a quote, or a parameter called as a procedure makes the inlining a guess */
        int todo[4096], nt = 0;
        todo[nt++] = body;
        while (nt && nall < 4096) {
            int x = todo[--nt];
            all[nall++] = x;
            if (nodes[x].kind == 0 || nodes[x].kind == 2) for (int k = nk(x) - 1; k >= 0 && nt < 4096; k--) todo[nt++] = kid(x, k);
        }
    }
    for (int i = 0; i < nall; i++) {
        int x = all[i], h = head(x);
        if (head_is(x, binders) || (nodes[x].kind == 2 && strchr("'`,", T[B(x)]))) return 0;
        for (int j = 0; j < nnames; j++) if (h >= 0 && is_atom(h) && eqn(h, names[j])) return 0;
    }
    {   /* the body as written, each parameter by the argument that takes its place (the atoms in source order) */
        char *r = strdup(""), *name;
        size_t at2 = B(body);
        int order[4096], no = 0;
        for (int i = 0; i < nall; i++) for (int j = 0; j < nnames; j++) if (is_atom(all[i]) && eqn(all[i], names[j])) order[no++] = all[i];
        for (int i = 0; i < no; i++) for (int j = i + 1; j < no; j++) if (B(order[j]) < B(order[i])) { int t = order[i]; order[i] = order[j]; order[j] = t; }
        for (int i = 0; i < no; i++) {
            int arg = 0;
            char *t;
            for (int j = 0; j < nnames; j++) if (eqn(order[i], names[j])) arg = kid(call, j + 1);
            t = fmt("%s%.*s%.*s", r, (int)(B(order[i]) - at2), T + at2, (int)(E(arg) - B(arg)), T + B(arg));
            free(r); r = t; at2 = E(order[i]);
        }
        { char *t = fmt("%s%.*s", r, (int)(E(body) - at2), T + at2); free(r); r = t; }
        name = cut(B(head(call)), E(head(call)));
        add(out, &n, fmt("lispfmt: inline the call to `%s`", name), "refactor.inline", 1, B(call), E(call), r);
        free(name);
    }
    return n;
}
void act_free(act_action *a, size_t n) {
    for (size_t i = 0; i < n; i++) { free(a[i].title); for (size_t j = 0; j < a[i].n; j++) free(a[i].edit[j].text); free(a[i].edit); }
    free(a);
}

/* ---- the order of imports: by the library a spec names, each spec written into the span another held ---- */
static char *library_key(int spec) {                                            /* (only (srfi 1) fold) names (srfi 1), as "srfi 1" (sift's library-key) */
    static const char *const wrap[] = { "only", "except", "prefix", "rename", 0 };
    char *r = strdup("");
    if (head_is(spec, wrap)) spec = kid(spec, 1);
    if (!is_list(spec)) return r;
    for (int k = 0; k < nk(spec); k++) {
        char *x = is_atom(kid(spec, k)) ? cut(B(kid(spec, k)), E(kid(spec, k))) : strdup(""), *t = fmt("%s%s%s", r, k ? " " : "", x);
        free(r); free(x); r = t;
    }
    return r;
}
typedef struct { size_t b, e; char *key; } slot;
static int by_key(const void *x, const void *y) { const slot *a = (const slot *)x, *b = (const slot *)y; int c = strcmp(a->key, b->key); return c ? c : a->b < b->b ? -1 : a->b > b->b; }
static void push(act_edit **a, size_t *n, size_t b, size_t e, char *t) { *a = (act_edit *)realloc(*a, (*n + 1) * sizeof **a); (*a)[(*n)++] = (act_edit){ b, e, t }; }
char *act_sort_imports(void) {
    act_edit *ed = NULL;
    size_t ne = 0, len = 0, at = 0;
    char *r;
    for (int k = 0; k < ntop; k++) {
        int x = stk[k], imp = in_list("import", x), ns = 0;
        slot s[512], o[512];
        if (!imp && !in_list("define-module", x)) continue;
        if (imp && nk(x) == 1) {                                               /* an import with nothing in it is not read by any Scheme: the line goes */
            size_t e = E(x), i = e;
            while (i < N && (T[i] == ' ' || T[i] == '\t')) i++;
            push(&ed, &ne, B(x), i < N && T[i] == '\n' ? i + 1 : e, strdup(""));
            continue;
        }
        for (int i = imp ? 1 : 2; i < nk(x) && ns < 512; i += imp ? 1 : 2) {
            int spec = imp ? kid(x, i) : kid(x, i + 1);
            if (spec >= 0 && (imp || same(kid(x, i), "#:use-module"))) s[ns++] = (slot){ imp ? B(spec) : B(kid(x, i)), E(spec), library_key(spec) };
        }
        memcpy(o, s, (size_t)ns * sizeof *s);
        qsort(o, (size_t)ns, sizeof *o, by_key);
        for (int i = 0; i < ns; i++) { if (o[i].b != s[i].b) push(&ed, &ne, s[i].b, s[i].e, cut(o[i].b, o[i].e)); free(s[i].key); }
    }
    r = (char *)malloc(N + 1);
    for (size_t i = 0; i < ne; i++) {
        size_t m = strlen(ed[i].text);
        r = (char *)realloc(r, len + (ed[i].b - at) + m + N + 1);
        memcpy(r + len, T + at, ed[i].b - at); len += ed[i].b - at;
        memcpy(r + len, ed[i].text, m); len += m; at = ed[i].e;
        free(ed[i].text);
    }
    free(ed);
    r = (char *)realloc(r, len + N - at + 1);
    memcpy(r + len, T + at, N - at); len += N - at; r[len] = 0;
    if (len == N && !memcmp(r, T, N)) { free(r); return NULL; }
    return r;
}
