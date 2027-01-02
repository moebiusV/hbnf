/* lsindex.c -- the index of the project (see lsindex.h): the definitions, bindings and mentions of every Lisp file under the root and of every open buffer.
   This file includes the parser that scheme-index.hbnf makes (the Makefile names it, as it does the linters' in lintwrap.c): the grammar says what a text
   defines, binds, mentions, imports and exports by calling the hooks below, and the rest of the file keeps those facts (the last word of each place) and
   answers questions about them.  What counts as a definition follows sift (definitions.scm); a local binding hides the name from the project's mentions,
   which sift does not do. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <dirent.h>
#include <unistd.h>
#include <sys/stat.h>
#include "lsindex.h"
#include "lsp.h"
#include "stdidx.h"
#include "generated/scheme-index.c"

/* ---- the files ---- */
static ix_file **files;
static size_t nfiles;
static char *root;
static long seqno;
static const char *const skipped[] = { ".git", ".hg", ".svn", ".darcs", "node_modules", "build", "dist", ".cache", "_build", "target", "vendor", ".venv", ".tox", ".mypy_cache", "__pycache__", 0 };

static void *push(void **a, size_t *n, size_t size) {          /* a new zeroed element at the end; the array doubles at the powers of two */
    void *r;
    if (*n == 0 || (*n & (*n - 1)) == 0) *a = realloc(*a, (*n ? *n * 2 : 1) * size);
    r = (char *)*a + *n * size;
    memset(r, 0, size);
    (*n)++;
    return r;
}
static char *dupn(const char *s, size_t n) { char *r = (char *)malloc(n + 1); memcpy(r, s, n); r[n] = 0; return r; }
static char *dups(const char *s) { return s ? dupn(s, strlen(s)) : NULL; }
static int same(const char *a, const char *b) { return a && b && strcmp(a, b) == 0; }

int ix_dialect_of_path(const char *path) {
    static const char *const ext[4] = { ".scm .ss .sld .sls .sps ", ".rkt .rktd .rktl ", ".el ", ".lisp .cl .asd .lsp .system " };
    const char *dot = strrchr(path, '.');
    char key[16];
    size_t l;
    if (!dot || (l = strlen(dot)) > 8 || strchr(dot, '/')) return -1;
    snprintf(key, sizeof key, "%s ", dot);
    for (size_t i = 0; key[i]; i++) if (key[i] >= 'A' && key[i] <= 'Z') key[i] = (char)(key[i] + 32);
    for (int d = 0; d < 4; d++) { const char *p = ext[d]; for (; (p = strstr(p, key)); p++) if (p == ext[d] || p[-1] == ' ') return d; }
    return -1;
}

static void reset(ix_file *f) {
    for (size_t i = 0; i < f->ndefs; i++) { free(f->defs[i].name); free(f->defs[i].package); free(f->defs[i].params); for (size_t k = 0; k < f->defs[i].nalts; k++) free(f->defs[i].alts[k].params); free(f->defs[i].alts); }
    for (size_t i = 0; i < f->nrefs; i++) { free(f->refs[i].name); free(f->refs[i].package); }
    for (size_t i = 0; i < f->nimports; i++) free(f->imports[i].library);
    for (size_t i = 0; i < f->nexports; i++) free(f->exports[i]);
    free(f->defs); free(f->refs); free(f->nodes); free(f->imports); free(f->exports); free(f->lib); free(f->provide);
    f->defs = NULL; f->refs = NULL; f->nodes = NULL; f->nnodes = 0; f->imports = NULL; f->exports = NULL; f->lib = NULL; f->provide = NULL;
    f->ndefs = f->nrefs = f->nimports = f->nexports = 0;
    f->analysed = 0;
}
static void release(ix_file *f) { reset(f); free(f->text); free(f->path); free(f->uri); free(f); }
static ix_file *find(const char *path) { for (size_t i = 0; i < nfiles; i++) if (strcmp(files[i]->path, path) == 0) return files[i]; return NULL; }
static ix_file *add(const char *path) {
    ix_file *f = (ix_file *)calloc(1, sizeof *f);
    f->path = dups(path); f->dialect = -1;
    files = (ix_file **)realloc(files, (nfiles + 1) * sizeof *files);
    files[nfiles++] = f;
    return f;
}
static void drop(ix_file *f) {
    for (size_t i = 0; i < nfiles; i++) if (files[i] == f) { files[i] = files[--nfiles]; break; }
    release(f);
}

/* the file as it is on disk, in f->text (not for an open buffer, whose text is the editor's); no text if it is too big or cannot be read */
static void load(ix_file *f) {
    FILE *in;
    long l;
    if (f->text) return;
    f->n = 0;
    if (!(in = fopen(f->path, "rb"))) return;
    fseek(in, 0, SEEK_END); l = ftell(in); fseek(in, 0, SEEK_SET);
    if (l >= 0 && l < 500000) {
        f->text = (char *)malloc((size_t)l + 1);
        if (fread(f->text, 1, (size_t)l, in) == (size_t)l) { f->text[l] = 0; f->n = (size_t)l; } else { free(f->text); f->text = NULL; }
    }
    fclose(in);
}

static void scan(const char *dir, int depth) {
    struct dirent **list;
    int n = scandir(dir, &list, NULL, alphasort);
    for (int i = 0; i < n; i++) {
        const char *name = list[i]->d_name;
        char *path;
        struct stat st;
        int skip = name[0] == '.';
        for (int k = 0; !skip && skipped[k]; k++) skip = strcmp(name, skipped[k]) == 0;
        if (!skip && nfiles < 2000) {
            path = (char *)malloc(strlen(dir) + strlen(name) + 2);
            sprintf(path, "%s/%s", strcmp(dir, "/") ? dir : "", name);
            if (stat(path, &st) == 0) {
                if (S_ISDIR(st.st_mode)) { if (depth < 24) scan(path, depth + 1); }
                else if (ix_dialect_of_path(path) >= 0 && !find(path)) add(path);
            }
            free(path);
        }
        free(list[i]);
    }
    if (n >= 0) free(list);
}
void ix_root(const char *path) {
    free(root);
    root = path && *path ? dups(path) : NULL;
    for (size_t i = 0; i < nfiles; ) if (!files[i]->open) drop(files[i]); else i++;
    if (root) scan(root, 0);
}
void ix_set(const char *path, const char *text, size_t n, int dialect, const char *uri) {
    ix_file *f = find(path);
    if (!f) f = add(path);
    reset(f); free(f->text); free(f->uri);
    f->text = dupn(text, n); f->n = strlen(f->text); f->dialect = dialect; f->uri = dups(uri);
    if (!f->open) f->seq = ++seqno;
    f->open = 1;
}
void ix_close(const char *path) {
    ix_file *f = find(path);
    if (!f) return;
    f->open = 0;
    if (access(path, R_OK) != 0 || !root || strncmp(path, root, strlen(root)) != 0) { drop(f); return; }
    reset(f); free(f->text); f->text = NULL; f->n = 0; f->dialect = -1;
}
void ix_touch(const char *path) {
    ix_file *f = find(path);
    if (f && f->open) return;
    if (access(path, R_OK) != 0 || ix_dialect_of_path(path) < 0 || !root || strncmp(path, root, strlen(root)) != 0) { if (f) drop(f); return; }
    if (!f) f = add(path);
    reset(f); free(f->text); f->text = NULL; f->n = 0; f->dialect = -1;
}

/* ---- the hooks of the grammar ---- */
static ix_file *cur;
static const char *B;
static int dia;
static ix_span *parts, *tops, *exps;                    /* the names written by forms, the top-level forms, the exports named: all of them, in the order read */
static size_t nparts, ntops, nexps;
typedef struct { ix_span at; int mark; } fev;                                 /* a formal or a marker of a formal list */
typedef struct { ix_span at; ix_param *p; size_t n; int ok, req, opt, rest, anykey; } sigrec;
static ix_span *nodes_raw, *docs, *vals;
static fev *fevs;
static sigrec *sigs;
static size_t nnodes_raw, ndocs, nvals, nfevs, nsigs;
typedef struct { ix_span at; char *key; ix_span last; } libname;
static libname *libs;
static size_t nlibs;
typedef struct { size_t at; char *name; } pkgsw;
static pkgsw *switches;
static size_t nswitches;
typedef struct { ix_span at; char *name; int require; } feature;
static feature *features;
static size_t nfeatures;

static ix_span span(const char *s, size_t n) { return (ix_span){ (size_t)(s - B), (size_t)(s - B) + n }; }
/* the name a symbol spells, as sift's symbol-name gives it (a keyword loses its `#:' or `:', a qualified name its package; Common Lisp folds to lower case), in
   new memory; NULL for what is no symbol: a number, a character, a boolean.  *kw: written as a keyword.  *pkg: the package a qualified name names, new memory */
static char *symtok(const char *b, size_t l, int *kw, char **pkg) {
    size_t skip = 0, i;
    int digit = 0;
    char *r;
    *kw = 0; *pkg = NULL;
    if (!l || strchr("\"|\\()[]", b[0]) || (dia == 2 && b[0] == '?' && l > 1)) return NULL;
    for (i = 0; i < l; i++) { digit |= b[i] >= '0' && b[i] <= '9'; if (!strchr("0123456789+-./eE", b[i])) break; }
    if (i == l && digit && (b[0] <= '9' && b[0] != '/' && b[0] != 'e' && b[0] != 'E') && (b[l - 1] == '.' || (b[l - 1] >= '0' && b[l - 1] <= '9'))) return NULL;
    if (b[0] == '#') { if (l < 3 || b[1] != ':') return NULL; skip = 2; *kw = dia == 1; }
    else if (b[0] == ':' && l > 1 && dia != 1) { skip = 1; *kw = 1; }
    else if (dia == 0 || dia == 3) {
        const char *c = memchr(b + 1, ':', l - 1);
        if (c && (size_t)(c - b) + 1 + (c[1] == ':') < l) { *pkg = (char *)malloc((size_t)(c - b) + 1); memcpy(*pkg, b, (size_t)(c - b)); (*pkg)[c - b] = 0; skip = (size_t)(c - b) + 1 + (c[1] == ':'); }
    }
    r = dupn(b + skip, l - skip);
    if (dia == 3 && !strpbrk(r, "|\\")) for (char *p = r; *p; p++) if (*p >= 'A' && *p <= 'Z') *p = (char)(*p + 32);
    if (!*r || !strcmp(r, ".")) { free(r); free(*pkg); *pkg = NULL; return NULL; }
    return r;
}
static void ix_part(const char *s, size_t n) { *(ix_span *)push((void **)&parts, &nparts, sizeof *parts) = span(s, n); }
static void ix_top(const char *s, size_t n) { *(ix_span *)push((void **)&tops, &ntops, sizeof *tops) = span(s, n); }
static void ix_datum(const char *s, size_t n) { *(ix_span *)push((void **)&nodes_raw, &nnodes_raw, sizeof *nodes_raw) = span(s, n); }
static void ix_doc(const char *s, size_t n) { *(ix_span *)push((void **)&docs, &ndocs, sizeof *docs) = span(s, n); }
static void ix_val(const char *s, size_t n) { *(ix_span *)push((void **)&vals, &nvals, sizeof *vals) = span(s, n); }
static void ix_fparam(const char *s, size_t n) { fev *e = (fev *)push((void **)&fevs, &nfevs, sizeof *e); e->at = span(s, n); }
static void ix_fmark(const char *s, size_t n) { fev *e = (fev *)push((void **)&fevs, &nfevs, sizeof *e); e->at = span(s, n); e->mark = 1; }
static ix_ref *add_ref(const char *s, size_t n, int quoted, long bind) {
    int kw; char *pkg, *name = symtok(s, n, &kw, &pkg);
    ix_ref *r;
    if (!name || kw) { free(name); free(pkg); return NULL; }
    r = (ix_ref *)push((void **)&cur->refs, &cur->nrefs, sizeof *r);
    r->name = name; r->package = pkg; r->qual = pkg != NULL; r->at = span(s, n); r->quoted = quoted; r->bind = bind;
    return r;
}
static void ix_use(hbnf_ctx *hbnf_x, const char *s, size_t n) {            /* the innermost binder of that name in the context `bound`: its offset, else none */
    long bind = -1;
    for (unsigned i = hbnf_x->cx.n; i-- > 0 && bind < 0; ) {
        const hbnf_ce_t *e = &hbnf_x->cx.e[i];
        if (e->c == CTX_bound && !e->neg && e->n == n && !memcmp(e->s, s, n)) bind = (long)(e->s - B);
    }
    add_ref(s, n, 0, bind);
}
static void ix_quoted(const char *s, size_t n) { add_ref(s, n, 1, -1); }
static void ix_binder(const char *s, size_t n) {
    int kw; char *pkg, *name = symtok(s, n, &kw, &pkg);
    ix_def *d;
    free(pkg);
    if (!name) return;
    d = (ix_def *)push((void **)&cur->defs, &cur->ndefs, sizeof *d);
    d->name = name; d->kind = IX_PARAMETER; d->binding = 1; d->name_at = d->form = span(s, n); d->scope = -1;
    add_ref(s, n, 0, (long)(s - B));
}
static int inside(ix_span a, ix_span in) { return in.b <= a.b && a.e <= in.e; }
static int part_in(ix_span in, size_t skip, ix_span *out) {      /* the lowest part inside `in', after `skip' of them */
    ix_span best = { 0, 0 };
    int found = 0;
    for (size_t i = 0; i < nparts; i++) if (inside(parts[i], in) && parts[i].b >= in.b + skip && (!found || parts[i].b < best.b)) { best = parts[i]; found = 1; }
    *out = best;
    return found;
}
/* the formal list a definition writes, read as sift's signature-of-formals reads it: the items (ix_fparam) and markers (ix_fmark) in the span, outermost first, in order */
static int by_fev(const void *a, const void *b) { const fev *x = (const fev *)a, *y = (const fev *)b; return x->at.b != y->at.b ? (x->at.b > y->at.b ? 1 : -1) : (x->at.e < y->at.e) - (x->at.e > y->at.e); }
static ix_span binder_in(ix_span in) {                       /* the name an item binds: its first binder (else the item) */
    ix_span r = in;
    int found = 0;
    for (size_t i = 0; i < cur->ndefs; i++) { const ix_def *d = &cur->defs[i]; if (d->binding && !d->outline && inside(d->name_at, in) && (!found || d->name_at.b < r.b)) { r = d->name_at; found = 1; } }
    return r;
}
static void ix_sig(const char *s, size_t n) {
    ix_span in = span(s, n), prev = { 1, 0 };
    sigrec *g = (sigrec *)push((void **)&sigs, &nsigs, sizeof *g);
    size_t m = 0, np = 0;
    int state = 0, after = 0;                                 /* 0 required 1 optional 2 key 3 aux; after: the next item is the rest parameter */
    fev *e;
    for (size_t i = nfevs; i-- > 0 && fevs[i].at.e > in.b; ) m += inside(fevs[i].at, in);
    e = (fev *)malloc((m + 1) * sizeof *e);
    m = 0;
    for (size_t i = nfevs; i-- > 0 && fevs[i].at.e > in.b; ) if (inside(fevs[i].at, in)) e[m++] = fevs[i];       /* the items of a list were told just before it */
    qsort(e, m, sizeof *e, by_fev);
    g->at = in; g->ok = 1; g->p = (ix_param *)calloc(m + 1, sizeof *g->p);
    for (size_t i = 0; i < m && g->ok; i++) {
        const char *t = B + e[i].at.b;
        size_t l = e[i].at.e - e[i].at.b;
        int kind = state == 2 ? IX_KEY : state == 1 ? IX_OPTIONAL : IX_REQUIRED;
        if (prev.b <= prev.e && inside(e[i].at, prev)) continue;
        prev = e[i].at;
        if (e[i].mark) {
            size_t k = *t == '#' ? 2 : 1;
            if (l == 1 && *t == '.') { after = 1; continue; }
            if (l < k) { g->ok = 0; break; }
            t += k; l -= k;
            if ((l == 4 && !strncasecmp(t, "rest", 4)) || (l == 4 && !strncasecmp(t, "body", 4))) after = 1;
            else if (l == 8 && !strncasecmp(t, "optional", 8)) state = 1;
            else if (l == 3 && !strncasecmp(t, "key", 3)) state = 2;
            else if (l == 3 && !strncasecmp(t, "aux", 3)) state = 3;
            else if (l == 16 && !strncasecmp(t, "allow-other-keys", 16)) g->anykey = 1;
            else if (!((l == 5 && !strncasecmp(t, "whole", 5)) || (l == 11 && !strncasecmp(t, "environment", 11)))) g->ok = 0;
            continue;
        }
        if (after) { kind = IX_REST; g->rest = 1; g->anykey = 1; }
        else if (state == 0) g->req++;
        else if (state == 1) g->opt++;
        g->p[np++] = (ix_param){ kind, e[i].at, binder_in(e[i].at) };
        if (after) break;
    }
    if (after && !g->rest) { g->rest = 1; g->anykey = 1; }
    g->n = np;
    free(e);
}
static size_t skipws(size_t p) { while (p < cur->n && strchr(" \t\r\n", B[p])) p++; return p; }
static const sigrec *lambda_sig(ix_span v) {          /* the formals of a value that is (lambda formals ...): the list that follows the word */
    size_t p = skipws(v.b + 1), l = 0;
    if (B[v.b] != '(') return NULL;
    if (!strncmp(B + p, "cl-lambda", 9)) l = 9; else if (!strncmp(B + p, "lambda", 6)) l = 6;
    if (!l) return NULL;
    if (B[p + l] == '*') l++;
    p = skipws(p + l);
    for (size_t i = nsigs; i-- > 0 && sigs[i].at.e > v.b; ) if (sigs[i].at.b == p && inside(sigs[i].at, v)) return &sigs[i];
    return NULL;
}
/* the end of the datum that begins at p: past its closing parenthesis, string, comment-free symbol */
static size_t form_end(size_t p) {
    int depth = 0;
    for (; p < cur->n; p++) {
        char c = B[p];
        if (c == '"') { for (p++; p < cur->n && B[p] != '"'; p++) if (B[p] == '\\') p++; if (!depth) return p + 1; }
        else if (c == ';') while (p < cur->n && B[p] != '\n') p++;
        else if (c == '#' && p + 1 < cur->n && B[p + 1] == '\\') p += 2;
        else if (c == '(' || c == '[') depth++;
        else if (c == ')' || c == ']') { if (--depth <= 0) return p + 1; }
        else if (!depth && !strchr(" \t\r\n", c) && (p + 1 >= cur->n || strchr(" \t\r\n()[]\";", B[p + 1]))) return p + 1;
    }
    return p;
}
/* the clauses of a value that is (case-lambda (formals body ...) ...): each clause's formal list, from the signatures the grammar told; a clause (args body ...) is a rest parameter only */
static void case_alts(ix_def *d, ix_span v) {
    size_t p = skipws(v.b + 1), a = 0;
    if (B[v.b] != '(' || strncmp(B + p, "case-lambda", 11) || (p + 11 < cur->n && !strchr(" \t\r\n(", B[p + 11]))) return;
    for (p = skipws(p + 11); p < v.e && B[p] == '('; p = skipws(form_end(p))) {
        size_t q = skipws(p + 1), k;
        const sigrec *g = NULL;
        ix_alt *z;
        for (k = nsigs; k-- > 0 && !g; ) if (sigs[k].at.b == q && inside(sigs[k].at, v)) g = &sigs[k];
        d->alts = (ix_alt *)realloc(d->alts, (a + 1) * sizeof *d->alts);
        z = &d->alts[a++];
        memset(z, 0, sizeof *z);
        if (!g) { z->rest = 1; continue; }                  /* a bare name takes whatever is given */
        z->req = g->req; z->opt = g->opt; z->rest = g->rest; z->anykey = g->anykey;
        if (g->ok && g->n) { z->params = (ix_param *)malloc(g->n * sizeof *g->p); memcpy(z->params, g->p, g->n * sizeof *g->p); z->nparams = g->n; }
    }
    d->nalts = a;
}
static void attach(ix_def *d) {                  /* what the formals and the docstring that follow the name say about the definition */
    const sigrec *g = NULL;
    size_t a = skipws(d->name_at.e), at = (size_t)-1;
    for (size_t i = nsigs; i-- > 0 && !g && sigs[i].at.e > d->form.b; ) if (sigs[i].at.b == a && inside(sigs[i].at, d->form)) g = &sigs[i];
    for (size_t i = nvals; i-- > 0 && !g && vals[i].e > d->form.b; ) if (vals[i].b == a && inside(vals[i], d->form)) { g = lambda_sig(vals[i]); d->lam = g != NULL; if (!g) { case_alts(d, vals[i]); if (d->nalts) { const ix_alt *z = &d->alts[0]; d->sig = 1; d->lam = 1; d->req = z->req; d->opt = z->opt; d->rest = z->rest; d->anykey = z->anykey; d->params = z->nparams ? (ix_param *)memcpy(malloc(z->nparams * sizeof *z->params), z->params, z->nparams * sizeof *z->params) : NULL; d->nparams = z->nparams; } } }       /* (define f (lambda (a) ...)): a signature, but sift gives no hints for it */
    if (g) {
        d->sig = g->ok; d->req = g->req; d->opt = g->opt; d->rest = g->rest; d->anykey = g->anykey;
        if (g->ok && g->n) { d->params = (ix_param *)malloc(g->n * sizeof *d->params); memcpy(d->params, g->p, g->n * sizeof *d->params); d->nparams = g->n; }
        at = skipws(g->at.e);
    } else for (size_t i = nvals; i-- > 0 && at == (size_t)-1; ) if (vals[i].b == a && inside(vals[i], d->form)) at = skipws(vals[i].e);
    for (size_t i = ndocs; i-- > 0; ) if (docs[i].b == at && inside(docs[i], d->form)) { d->doc = docs[i]; break; }
}
static void hk_def(int kind, const char *s, size_t n) {
    ix_span in = span(s, n), nm;
    ix_def *d;
    int kw; char *pkg, *name;
    if (!part_in(in, 0, &nm) || !(name = symtok(B + nm.b, nm.e - nm.b, &kw, &pkg))) return;
    free(pkg);
    d = (ix_def *)push((void **)&cur->defs, &cur->ndefs, sizeof *d);
    d->name = name; d->kind = kind; d->outline = 1; d->scope = -1; d->name_at = nm; d->form = in;
    attach(d);
    add_ref(B + nm.b, nm.e - nm.b, 0, -1);
}
static void ix_libname(const char *s, size_t n) {
    ix_span in = span(s, n), p;
    libname *l;
    size_t len = 0;
    for (size_t i = 0; i < nparts; i++) if (inside(parts[i], in)) len += parts[i].e - parts[i].b + 1;
    if (!len) return;
    l = (libname *)push((void **)&libs, &nlibs, sizeof *l);
    l->key = (char *)calloc(len + 1, 1);
    for (size_t i = 0, skip = 0; part_in(in, skip, &p); skip = p.e - in.b, i++) {
        if (i) strcat(l->key, " ");
        strncat(l->key, B + p.b, p.e - p.b);
        l->last = p;
        if (!i) l->at.b = p.b;
        l->at.e = p.e;
    }
}
static const libname *lib_in(ix_span in) {
    const libname *best = NULL;
    for (size_t i = 0; i < nlibs; i++) if (inside(libs[i].at, in) && (!best || libs[i].at.b < best->at.b)) best = &libs[i];
    return best;
}
static void hk_import(const char *s, size_t n) {
    const libname *l = lib_in(span(s, n));
    ix_import *i;
    if (!l) return;
    i = (ix_import *)push((void **)&cur->imports, &cur->nimports, sizeof *i);
    i->library = dups(l->key); i->at = l->at; i->last = l->last;
}
static void ix_export(const char *s, size_t n) { *(ix_span *)push((void **)&exps, &nexps, sizeof *exps) = span(s, n); add_ref(s, n, 0, -1); }
static void ix_lib(const char *s, size_t n) {
    ix_span in = span(s, n);
    const libname *l = cur->lib ? NULL : lib_in(in);
    if (!l) return;
    cur->lib = dups(l->key); cur->lib_last = l->last;
    for (size_t i = 0; i < nexps; i++) if (inside(exps[i], in)) { char **x = (char **)push((void **)&cur->exports, &cur->nexports, sizeof *x); *x = dupn(B + exps[i].b, exps[i].e - exps[i].b); }
}
static void ix_feature(const char *s, size_t n) {
    ix_span in = span(s, n), p;
    feature *f;
    if (dia != 2 || !part_in(in, 0, &p)) return;
    f = (feature *)push((void **)&features, &nfeatures, sizeof *f);
    f->at = p; f->name = dupn(B + p.b, p.e - p.b); f->require = strstr(s, "require") && strstr(s, "require") < s + n && strstr(s, "require") - s < 4 ? 1 : 0;
}
static void ix_package(const char *s, size_t n) {
    ix_span p;
    int kw; char *pkg, *name;
    if (!part_in(span(s, n), 0, &p)) return;
    name = B[p.b] == '"' ? dupn(B + p.b + 1, p.e - p.b - (p.e - p.b > 1 && B[p.e - 1] == '"' ? 2 : 1)) : symtok(B + p.b, p.e - p.b, &kw, &pkg);
    if (B[p.b] != '"') free(pkg);
    if (name) { pkgsw *w = (pkgsw *)push((void **)&switches, &nswitches, sizeof *w); w->at = (size_t)(s - B); w->name = name; }
}

/* ---- settling what the grammar said ---- */
/* a place may have been said more than once (a guess the parser gave up, a text it read again): `seq' (kept in op / scope while the arrays are being settled)
   tells the last word; a binder at a place is a name bound, whatever else was tried there */
static int by_place(const void *a, const void *b) { const ix_ref *x = (const ix_ref *)a, *y = (const ix_ref *)b; return x->at.b != y->at.b ? (x->at.b > y->at.b ? 1 : -1) : (x->op > y->op) - (x->op < y->op); }
static int by_name_at(const void *a, const void *b) { const ix_def *x = (const ix_def *)a, *y = (const ix_def *)b; return x->name_at.b != y->name_at.b ? (x->name_at.b > y->name_at.b ? 1 : -1) : (x->scope > y->scope) - (x->scope < y->scope); }
static const char *package_at(size_t off) {
    const pkgsw *w = NULL;
    for (size_t i = 0; i < nswitches; i++) if (switches[i].at <= off && (!w || switches[i].at > w->at)) w = &switches[i];
    return w ? w->name : NULL;
}
static void drop_ref(ix_ref *r) { free(r->name); free(r->package); }
static int by_span_b(const void *a, const void *b) { const ix_span *x = (const ix_span *)a, *y = (const ix_span *)b; return x->b != y->b ? (x->b > y->b ? 1 : -1) : (x->e < y->e) - (x->e > y->e); }
static const ix_def *defs_by;
static int by_def_name(const void *a, const void *b) { int c = strcmp(defs_by[*(const size_t *)a].name, defs_by[*(const size_t *)b].name); return c ? c : (*(const size_t *)a > *(const size_t *)b) - (*(const size_t *)a < *(const size_t *)b); }
static void settle(ix_file *f) {
    if (getenv("IXDEBUG")) for (size_t i = 0; i < ntops; i++) fprintf(stderr, "top %zu-%zu\n", tops[i].b, tops[i].e);
    size_t k = 0;
    ix_def *d = f->defs;
    ix_ref *r = f->refs;
    for (size_t i = 0; i < f->nrefs; i++) r[i].op = (int)i;
    qsort(r, f->nrefs, sizeof *r, by_place);
    for (size_t i = 0; i < f->nrefs; i++) {
        if (k && r[k - 1].at.b == r[i].at.b) {
            if (r[k - 1].bind == (long)r[k - 1].at.b) { drop_ref(&r[i]); continue; }
            drop_ref(&r[k - 1]); r[k - 1] = r[i]; continue;
        }
        r[k++] = r[i];
    }
    f->nrefs = k;
    for (size_t i = 0; i < f->ndefs; i++) d[i].scope = (int)i;
    qsort(d, f->ndefs, sizeof *d, by_name_at);
    for (size_t i = k = 0; i < f->ndefs; i++) {
        if (k && d[k - 1].name_at.b == d[i].name_at.b) { free(d[k - 1].name); free(d[k - 1].params); for (size_t z = 0; z < d[k - 1].nalts; z++) free(d[k - 1].alts[z].params); free(d[k - 1].alts); d[k - 1] = d[i]; continue; }
        d[k++] = d[i];
    }
    f->ndefs = k;
    {   /* the scope: the definition a definition is written inside, or -1 (the outline definitions that enclose the one at hand are on a stack); and what a package says */
        size_t *st = (size_t *)malloc((f->ndefs + 1) * sizeof *st), sp = 0;
        for (size_t i = 0; i < f->ndefs; i++) {
            int top = -1;
            d[i].scope = -1;
            while (sp && !(d[st[sp - 1]].form.b <= d[i].form.b && d[i].form.e <= d[st[sp - 1]].form.e)) sp--;
            for (size_t k = sp; k-- > 0 && top < 0; ) if (d[st[k]].form.b != d[i].form.b) top = (int)st[k];
            if (d[i].outline) { d[i].scope = top; d[i].package = dups(package_at(d[i].form.b)); st[sp++] = i; }
        }
        free(st);
    }
    qsort(tops, ntops, sizeof *tops, by_span_b);
    for (size_t i = 0; i < f->ndefs; i++) {              /* a definition written inside a form binds its name there (sift's internal-bindings): up to the smaller of the top-level form and the definition around it */
        ix_span enc = { 0, 0 };
        size_t lo = 0, hi = ntops;
        int have = 0;
        if (!d[i].outline) continue;
        while (lo < hi) { size_t m = (lo + hi) / 2; if (tops[m].b < d[i].form.b) lo = m + 1; else hi = m; }       /* the first top-level form that begins at or after this one */
        if (lo < ntops && tops[lo].b == d[i].form.b) continue;                                                    /* it is one */
        if (lo && tops[lo - 1].e >= d[i].form.e) { enc = tops[lo - 1]; have = 1; }
        if (d[i].scope >= 0 && (!have || d[d[i].scope].form.e - d[d[i].scope].form.b < enc.e - enc.b)) { enc = d[d[i].scope].form; have = 1; }
        d[i].binding = 1; d[i].bound = (ix_span){ d[i].form.b, have ? enc.e : d[i].form.e };
    }
    {   /* a ref's package, and the definition its binder offset names: the inner definitions (few) by name, the binders by place */
        size_t nb = 0, *bd = (size_t *)malloc((f->ndefs + 1) * sizeof *bd);
        for (size_t j = 0; j < f->ndefs; j++) if (d[j].outline && d[j].binding) bd[nb++] = j;
        defs_by = d; qsort(bd, nb, sizeof *bd, by_def_name);
        for (size_t i = 0; i < f->nrefs; i++) {
            ix_ref *x = &r[i];
            long b = x->bind, best = -1;
            size_t lo = 0, hi = f->ndefs;
            if (!x->package) x->package = dups(package_at(x->at.b));
            x->bind = -1;
            if (b >= 0) {
                while (lo < hi) { size_t m = (lo + hi) / 2; if (d[m].name_at.b < (size_t)b) lo = m + 1; else hi = m; }
                if (lo < f->ndefs && d[lo].binding && d[lo].name_at.b == (size_t)b) x->bind = (long)lo;
            }
            if (x->bind < 0 && !x->quoted) {
                lo = 0; hi = nb;
                while (lo < hi) { size_t m = (lo + hi) / 2; if (strcmp(d[bd[m]].name, x->name) < 0) lo = m + 1; else hi = m; }
                for (size_t k = lo; k < nb && !strcmp(d[bd[k]].name, x->name); k++) {
                    size_t j = bd[k];
                    if (d[j].bound.b <= x->at.b && x->at.b < d[j].bound.e && (best < 0 || d[j].bound.e - d[j].bound.b < d[best].bound.e - d[best].bound.b)) best = (long)j;
                }
            }
            if (x->bind < 0) x->bind = best;
            if (!x->quoted) { size_t p = x->at.b; while (p && strchr(" \t\r\n", B[p - 1])) p--; x->op = p && (B[p - 1] == '(' || B[p - 1] == '['); } else x->op = 0;
        }
        free(bd);
    }
}
static int by_node(const void *a, const void *b) { const ix_node *x = (const ix_node *)a, *y = (const ix_node *)b; return x->at.b != y->at.b ? (x->at.b > y->at.b ? 1 : -1) : (x->at.e < y->at.e) - (x->at.e > y->at.e); }
static void build_nodes(ix_file *f) {              /* the data of the text, nested by their spans: the parent of each, in the order of the text */
    size_t k = 0, sp = 0;
    long *st = (long *)malloc((nnodes_raw + 1) * sizeof *st);
    ix_node *r = (ix_node *)malloc((nnodes_raw + 1) * sizeof *r);
    for (size_t i = 0; i < nnodes_raw; i++) r[i].at = nodes_raw[i];
    qsort(r, nnodes_raw, sizeof *r, by_node);
    for (size_t i = 0; i < nnodes_raw; i++) {
        if (k && r[k - 1].at.b == r[i].at.b && r[k - 1].at.e == r[i].at.e) continue;
        r[k] = r[i];
        while (sp && r[st[sp - 1]].at.e < r[k].at.e) sp--;
        r[k].parent = sp ? st[sp - 1] : -1;
        st[sp++] = (long)k++;
    }
    f->nodes = r; f->nnodes = k;
    free(st);
}
static int by_at(const void *a, const void *b) { const feature *x = (const feature *)a, *y = (const feature *)b; return (x->at.b > y->at.b) - (x->at.b < y->at.b); }
static void features_to_file(ix_file *f) {
    qsort(features, nfeatures, sizeof *features, by_at);
    for (size_t i = 0; i < nfeatures; i++) {
        if (i && features[i].at.b == features[i - 1].at.b) continue;
        if (features[i].require) { ix_import *m = (ix_import *)push((void **)&f->imports, &f->nimports, sizeof *m); m->library = dups(features[i].name); m->at = m->last = features[i].at; }
        else if (!f->provide) { f->provide = dups(features[i].name); f->provide_at = features[i].at; }
    }
}
static void analyse(ix_file *f) {
    static const char *const names[4] = { "scheme", "racket", "elisp", "cl" };
    char err[256];
    size_t l, c;
    OUT_T tree;
    if (f->analysed) return;
    f->analysed = 1;
    if (!f->open) load(f);
    if (!f->text) return;
    if (f->dialect < 0) { f->dialect = lsp_svc_dialect(NULL, f->path, f->text, f->n); if (f->dialect < 0) f->dialect = 0; }
    cur = f; B = f->text; dia = f->dialect;
    setenv("LINT_DIALECT", names[dia], 1);              /* the reader of scheme.hbnf asks (lint_elisp) */
    nparts = ntops = nexps = nlibs = nswitches = nfeatures = nnodes_raw = ndocs = nvals = nfevs = 0;
    if (parse_text_n(f->text, f->n, &tree, err, sizeof err, &l, &c)) {
        settle(f);
        build_nodes(f);
        features_to_file(f);
    } else { reset(f); f->analysed = 1; }
    for (size_t i = 0; i < nlibs; i++) free(libs[i].key);
    for (size_t i = 0; i < nswitches; i++) free(switches[i].name);
    for (size_t i = 0; i < nfeatures; i++) free(features[i].name);
    for (size_t i = 0; i < nsigs; i++) free(sigs[i].p);
    nlibs = nswitches = nfeatures = nsigs = 0;
}
static void name_uri(ix_file *f) {                  /* a file that is not open is named by its path, percent-encoded */
    const char *p = f->path;
    char *u = (char *)malloc(7 + 3 * strlen(p) + 1), *q = u;
    if (f->uri) return;
    q += sprintf(q, "file://");
    for (; *p; p++) { unsigned char c = (unsigned char)*p; if (c >= 0x80 || strchr("/-_.~+", c) || isalnum(c)) *q++ = (char)c; else q += sprintf(q, "%%%02X", c); }
    *q = 0; f->uri = u;
}
const ix_file *ix_get(const char *path) { ix_file *f = find(path); if (f) { analyse(f); name_uri(f); } return f; }
ix_file *ix_read(const char *path, char *text, size_t n, int dialect) {      /* open = 1: the text is not read from disk */
    ix_file *f = (ix_file *)calloc(1, sizeof *f);
    f->path = dups(path); f->text = text; f->n = n; f->dialect = dialect; f->open = 1;
    analyse(f); name_uri(f);
    return f;
}
void ix_release(ix_file *f) { release(f); }
static int order(const void *a, const void *b) {
    const ix_file *x = *(ix_file *const *)a, *y = *(ix_file *const *)b;
    if (x->open != y->open) return y->open - x->open;
    return x->open ? (x->seq > y->seq) - (x->seq < y->seq) : strcmp(x->path, y->path);
}
size_t ix_count(void) { return nfiles; }
const ix_file *const *ix_files(size_t *n) {
    qsort(files, nfiles, sizeof *files, order);
    for (size_t i = 0; i < nfiles; i++) { analyse(files[i]); name_uri(files[i]); }
    *n = nfiles;
    return (const ix_file *const *)files;
}

/* ---- the questions ---- */
static const ix_ref *ref_at(const ix_file *f, size_t off) {      /* the mention that has the offset in it (or the quote before 'name) */
    size_t lo = 0, hi = f->nrefs;
    while (lo < hi) { size_t m = (lo + hi) / 2; if (f->refs[m].at.b <= off) lo = m + 1; else hi = m; }
    if (lo && off < f->refs[lo - 1].at.e) return &f->refs[lo - 1];
    return lo < f->nrefs && f->refs[lo].quoted && f->refs[lo].at.b == off + 1 ? &f->refs[lo] : NULL;
}
typedef struct { ix_span at; char *name, *pkg; long def; int local; } sym;
static unsigned bit(int kind) { return 1u << kind; }
static long top_level(const ix_file *f, const char *name, const char *pkg, unsigned kinds) {
    for (size_t i = 0; i < f->ndefs; i++) {
        const ix_def *d = &f->defs[i];
        if (d->outline && d->scope == -1 && !strcmp(d->name, name) && (!pkg || same(pkg, d->package)) && (!kinds || (kinds & bit(d->kind)))) return (long)i;
    }
    return -1;
}
/* what the cursor names (sift's resolve-definition): the binder it is under, else the definition in the file; the file's own is looked for in the kind its
   position asks for (an operator is a function, a value a variable) and then in any; 'name is a class */
static int resolve(const ix_file *f, size_t off, sym *s) {
    const ix_ref *r = ref_at(f, off);
    unsigned mask;
    memset(s, 0, sizeof *s);
    s->def = -1;
    if (!r) return 0;
    s->at = r->at;
    if (r->quoted) { s->def = top_level(f, r->name, NULL, bit(IX_CLASS) | bit(IX_STRUCT) | bit(IX_TYPE)); return 1; }
    s->name = dups(r->name); s->pkg = r->qual ? dups(r->package) : NULL;
    mask = r->op ? bit(IX_FUNCTION) | bit(IX_MACRO) | bit(IX_METHOD) | bit(IX_ALIAS) : bit(IX_VARIABLE) | bit(IX_CONSTANT);
    if (!r->qual && r->bind >= 0) { s->def = r->bind; s->local = 1; return 1; }
    if ((s->def = top_level(f, s->name, s->pkg, mask)) < 0) s->def = top_level(f, s->name, s->pkg, 0);
    return 1;
}
static void unsym(sym *s) { free(s->name); free(s->pkg); }
int ix_symbol_at(const ix_file *f, size_t off, ix_span *at, char **name) {
    sym s;
    if (!resolve(f, off, &s) || !s.name) return 0;
    *at = s.at; *name = s.name; free(s.pkg);
    return 1;
}
size_t ix_definitions_at(const ix_file *f, size_t off, ix_site **out) {
    sym s;
    size_t n = 0, nf;
    const ix_file *const *all;
    *out = NULL;
    if (!resolve(f, off, &s)) return 0;
    if (s.def >= 0) { ix_site *r = (ix_site *)push((void **)out, &n, sizeof **out); r->file = f; r->def = (size_t)s.def; }
    else if (s.name) {
        all = ix_files(&nf);
        for (size_t i = 0; i < nf; i++) {
            if (all[i] == f || all[i]->dialect != f->dialect) continue;
            for (size_t j = 0; j < all[i]->ndefs; j++) {
                const ix_def *d = &all[i]->defs[j];
                if (d->outline && d->scope == -1 && !strcmp(d->name, s.name) && (!s.pkg || same(s.pkg, d->package))) { ix_site *r = (ix_site *)push((void **)out, &n, sizeof **out); r->file = all[i]; r->def = j; }
            }
        }
        { ix_site *lib; size_t k = stdlib_sites(f->dialect, s.name, &lib); for (size_t i = 0; i < k; i++) *(ix_site *)push((void **)out, &n, sizeof **out) = lib[i]; free(lib); }
    }
    unsym(&s);
    return n;
}
/* the mentions of what the cursor names: the ones that refer to its binding, or, of a name that is not bound locally, every mention in the project's files of its
   dialect that is not bound locally to something else (and, of a class, the quoted ones) */
static size_t gather(const ix_file *f, size_t off, int decl, int whole, ix_hit **out) {
    sym s;
    size_t n = 0, nf = 1;
    const ix_file *const *all;
    const ix_file *one[1] = { f };
    const char *pkg;
    int typelike;
    *out = NULL;
    if (!resolve(f, off, &s) || !s.name) return 0;
    pkg = s.def >= 0 && f->defs[s.def].package ? f->defs[s.def].package : s.pkg;
    typelike = s.def >= 0 && !s.local && (f->defs[s.def].kind == IX_CLASS || f->defs[s.def].kind == IX_STRUCT || f->defs[s.def].kind == IX_TYPE);
    all = whole && !s.local ? ix_files(&nf) : one;
    for (size_t i = 0; i < nf; i++) {
        const ix_file *g = all[i];
        if (g->dialect != f->dialect) continue;
        for (size_t j = 0; j < g->nrefs; j++) {
            const ix_ref *r = &g->refs[j];
            int isdecl = 0;
            if (s.local ? r->bind != s.def : (r->bind >= 0 || r->quoted > typelike || strcmp(r->name, s.name) || (pkg && !same(pkg, r->package)))) continue;
            for (size_t q = 0; q < g->ndefs && !isdecl; q++) {
                const ix_def *d = &g->defs[q];
                isdecl = d->outline && d->name_at.b == r->at.b && !strcmp(d->name, s.name) && (!pkg || same(pkg, d->package));
            }
            if (!isdecl && s.local && whole && r->at.b == f->defs[s.def].name_at.b) isdecl = 1;
            if (isdecl && !decl) continue;
            { ix_hit *h = (ix_hit *)push((void **)out, &n, sizeof **out); h->file = g; h->at = r->at; h->decl = isdecl; }
        }
    }
    unsym(&s);
    return n;
}
size_t ix_references(const ix_file *f, size_t off, int decl, ix_hit **out) { return gather(f, off, decl, 1, out); }
size_t ix_highlights(const ix_file *f, size_t off, ix_hit **out) { return gather(f, off, 1, 0, out); }
size_t ix_symbols(const char *query, int prefix, ix_site **out) {
    size_t n = 0, nf, ql = strlen(query);
    const ix_file *const *all = ix_files(&nf);
    *out = NULL;
    for (size_t i = 0; i < nf; i++)
        for (size_t j = 0; j < all[i]->ndefs; j++) {
            const ix_def *d = &all[i]->defs[j];
            size_t nl = strlen(d->name);
            int hit = !ql;
            if (!d->outline || d->scope != -1) continue;
            for (size_t k = 0; !hit && k + ql <= nl && (!prefix || k == 0); k++) hit = strncasecmp(d->name + k, query, ql) == 0;
            if (hit) { ix_site *r = (ix_site *)push((void **)out, &n, sizeof **out); r->file = all[i]; r->def = j; }
        }
    return n;
}

/* ---- the queries of the editor: hover, signature help, inlay hints, completion (sift's analysis.scm) ---- */
static char *grow(char *s, const char *add, size_t n) { size_t l = s ? strlen(s) : 0; s = (char *)realloc(s, l + n + 1); memcpy(s + l, add, n); s[l + n] = 0; return s; }
static const char *sigil(const ix_file *f) { return f->dialect <= 1 ? "#:" : ":"; }
char *ix_label(const ix_file *f, const ix_def *d, size_t i) {      /* sift's parameter-label: a key as the caller writes it, an atom as it is, a pair as written */
    const ix_param *p = &d->params[i];
    char *r = p->kind == IX_KEY ? grow(NULL, sigil(f), strlen(sigil(f))) : NULL;
    ix_span at = p->kind == IX_KEY || p->at.e - p->at.b == p->name.e - p->name.b ? p->name : p->at;
    return grow(r, f->text + at.b, at.e - at.b);
}
char *ix_summary(const ix_file *f, const ix_def *d) {
    char t[96], *r;
    size_t nk = 0;
    if (d->nalts > 1) {                                        /* a case-lambda: what each clause takes, the clauses told in order */
        r = NULL;
        for (size_t k = 0; k < d->nalts; k++) {
            ix_def v = ix_alt_view(d, k);
            char *one;
            v.nalts = 0;
            one = ix_summary(f, &v);
            if (k) r = grow(r, k + 1 == d->nalts ? ", or " : ", ", k + 1 == d->nalts ? 5 : 2);
            r = grow(r, one + (k ? 6 : 0), strlen(one) - (k ? 6 : 0));
            free(one);
        }
        return r;
    }
    if (d->rest) snprintf(t, sizeof t, "takes at least %d argument%s", d->req, d->req == 1 ? "" : "s");
    else if (!d->opt) snprintf(t, sizeof t, "takes %d argument%s", d->req, d->req == 1 ? "" : "s");
    else snprintf(t, sizeof t, "takes %d to %d arguments", d->req, d->req + d->opt);
    r = grow(NULL, t, strlen(t));
    if (d->anykey) return grow(r, ", and any keyword", 17);
    for (size_t i = 0; i < d->nparams; i++) nk += d->params[i].kind == IX_KEY;
    for (size_t i = 0, k = 0; i < d->nparams; i++) {
        if (d->params[i].kind != IX_KEY) continue;
        if (!k++) { snprintf(t, sizeof t, ", and the keyword%s ", nk == 1 ? "" : "s"); r = grow(r, t, strlen(t)); } else r = grow(r, ", ", 2);
        r = grow(r, "`", 1); r = grow(r, f->dialect == 0 ? "#:" : ":", f->dialect == 0 ? 2 : 1); r = grow(r, f->text + d->params[i].name.b, d->params[i].name.e - d->params[i].name.b); r = grow(r, "`", 1);
    }
    return r;
}
/* the comment block that ends on the line above the form (sift's leading-comment), the lines joined, without their semicolons */
static char *leading_comment(const ix_file *f, size_t at) {
    size_t p = at;
    char *r = NULL;
    while (p && f->text[p - 1] != '\n') p--;
    while (p) {
        size_t le = p - 1, ls = le, a, b;
        while (ls && f->text[ls - 1] != '\n') ls--;
        for (a = ls; a < le && strchr(" \t\r", f->text[a]); a++) ;
        for (b = le; b > a && strchr(" \t\r", f->text[b - 1]); b--) ;
        if (a == b || f->text[a] != ';') break;
        while (a < b && f->text[a] == ';') a++;
        while (a < b && strchr(" \t", f->text[a])) a++;
        { char *line = grow(NULL, f->text + a, b - a); if (r) line = grow(line, "\n", 1), line = grow(line, r, strlen(r)); free(r); r = line; }
        p = ls;
    }
    return r;
}
char *ix_docstring(const ix_file *f, const ix_def *d, int comment) {
    size_t b = d->doc.b, e = d->doc.e;
    if (e > b) {                                          /* the value of the string: \n \t \" \\ as the character they write */
        char *r, *w;
        if (e - b >= 2 && f->text[b] == '"' && f->text[e - 1] == '"') { b++; e--; }
        r = w = grow(NULL, f->text + b, e - b);
        for (const char *q = r; *q; q++) *w++ = *q == '\\' && q[1] ? (*++q == 'n' ? '\n' : *q == 't' ? '\t' : *q) : *q;
        *w = 0;
        return r;
    }
    return comment ? leading_comment(f, d->form.b) : NULL;
}

/* the forms: a node is a call when it is a list whose first element is a symbol (not a keyword): `head' is that element */
static long first_kid(const ix_file *f, long i) { return (size_t)i + 1 < f->nnodes && f->nodes[i + 1].parent == i ? i + 1 : -1; }
static size_t skipbg(const ix_file *f, size_t p) {
    while (p < f->n && (strchr(" \t\r\n", f->text[p]) || f->text[p] == ';')) { if (f->text[p] == ';') while (p < f->n && f->text[p] != '\n') p++; else p++; }
    return p;
}
static int is_list(const ix_file *f, long i) { return i >= 0 && (f->text[f->nodes[i].at.b] == '(' || f->text[f->nodes[i].at.b] == '['); }
static int is_symbol(const ix_file *f, long i) {
    const char *t = f->text + f->nodes[i].at.b;
    int kw; char *pkg, *nm;
    if (strchr("'`,", *t) || !(nm = symtok(t, f->nodes[i].at.e - f->nodes[i].at.b, &kw, &pkg))) return 0;
    free(pkg); free(nm);
    return !kw;
}
static int is_call(const ix_file *f, long i, long *head) {
    long h = i >= 0 && is_list(f, i) ? first_kid(f, i) : -1;
    if (h < 0 || f->nodes[h].at.b != skipbg(f, f->nodes[i].at.b + 1) || !is_symbol(f, h)) return 0;
    *head = h;
    return 1;
}
static size_t arguments(const ix_file *f, long call, long **out) {      /* the elements after the head */
    size_t n = 0;
    *out = NULL;
    for (size_t j = (size_t)call + 1; j < f->nnodes && f->nodes[j].at.b < f->nodes[call].at.e; j++)
        if (f->nodes[j].parent == call && f->nodes[j].at.b != f->nodes[call + 1].at.b) { *out = (long *)realloc(*out, (n + 1) * sizeof **out); (*out)[n++] = (long)j; }
    return n;
}
static int is_keyword(const ix_file *f, long i) {
    const char *t = f->text + f->nodes[i].at.b;
    size_t l = f->nodes[i].at.e - f->nodes[i].at.b;
    return (l > 2 && t[0] == '#' && t[1] == ':') || (l > 1 && t[0] == ':' && f->dialect >= 2);
}
static long innermost(const ix_file *f, size_t off) { long r = -1; for (size_t i = 0; i < f->nnodes && f->nodes[i].at.b <= off; i++) if (off < f->nodes[i].at.e) r = (long)i; return r; }
static size_t keyword_position(const ix_file *f, const ix_def *d, long kw) {
    const char *t = f->text + f->nodes[kw].at.b;
    size_t l = f->nodes[kw].at.e - f->nodes[kw].at.b;
    { size_t skip = *t == '#' ? 2 : 1; t += skip; l -= skip; }
    for (size_t i = 0; i < d->nparams; i++) {
        const ix_param *p = &d->params[i];
        if (p->kind == IX_KEY && p->name.e - p->name.b == l && !strncasecmp(f->text + p->name.b, t, l)) return i;
    }
    return 0;
}
size_t ix_nalts(const ix_def *d) { return d->nalts ? d->nalts : 1; }
ix_def ix_alt_view(const ix_def *d, size_t k) {
    ix_def v = *d;
    if (d->nalts && k < d->nalts) { v.req = d->alts[k].req; v.opt = d->alts[k].opt; v.rest = d->alts[k].rest; v.anykey = d->alts[k].anykey; v.params = d->alts[k].params; v.nparams = d->alts[k].nparams; }
    return v;
}
static int alt_fits(const ix_alt *z, size_t n) { return n >= (size_t)z->req && (z->rest || n <= (size_t)(z->req + z->opt)); }
int ix_signature_at(const ix_file *f, size_t off, ix_sighelp *out) {
    long n = innermost(f, off), c = -1, h = -1, *a;
    size_t na, pos = 0, active = 0;
    ix_site *s;
    const ix_def *d;
    int done = 0;
    dia = f->dialect;
    for (long k = n; k >= 0 && c < 0; k = f->nodes[k].parent) if (is_call(f, k, &h) && f->nodes[h].at.e < off) c = k;
    if (c < 0) {                                    /* a call that takes nothing has no argument for the cursor to be in */
        long k = n >= 0 && !is_list(f, n) ? f->nodes[n].parent : n;
        if (k >= 0 && is_call(f, k, &h) && arguments(f, k, &a) == 0) c = k;
    }
    if (c < 0 || !is_call(f, c, &h) || !ix_definitions_at(f, f->nodes[h].at.b, &s)) return 0;
    d = &s[0].file->defs[s[0].def];
    out->file = s[0].file; out->def = d; free(s);
    if (!d->sig) return 0;
    na = arguments(f, c, &a);
    for (size_t k = 0; k < na && !done; k++) {
        long arg = a[k];
        if (is_keyword(f, arg)) {
            if (off <= f->nodes[arg].at.e || (k + 1 < na && off <= f->nodes[a[k + 1]].at.e)) { active = keyword_position(f, d, arg); done = 1; }
            k++;
        } else if (off <= f->nodes[arg].at.e) { active = pos; done = 1; } else pos++;
    }
    if (!done) active = pos;
    out->alt = 0;
    if (d->nalts) {                                       /* the first clause that takes as many arguments as the call has (written so far), else the one that takes the most */
        size_t best = 0, most = 0, given = done ? na : pos + 1;
        for (size_t k = 0; k < d->nalts; k++) {
            const ix_alt *z = &d->alts[k];
            if (alt_fits(z, given)) { best = k; most = (size_t)-1; break; }
            if ((size_t)(z->req + z->opt) + (z->rest ? 1000 : 0) >= most) { most = (size_t)(z->req + z->opt) + (z->rest ? 1000 : 0); best = k; }
        }
        out->alt = best;
    }
    { ix_def v = ix_alt_view(d, out->alt); out->active = !v.nparams ? 0 : active > v.nparams - 1 ? v.nparams - 1 : active; }
    free(a);
    return 1;
}

/* the type an argument states outright (sift's obvious-type): a literal, a quoted list, a call of lambda, list or vector */
static const char *literal_type(const char *t, size_t l) {
    int kw; char *pkg, *nm;
    if (*t == '"') return "string";
    if (l > 1 && t[0] == '#' && t[1] == '\\') return "character";
    if (!strcmp(t, "#t") || !strcmp(t, "#f") || !strncmp(t, "#true", 5) || !strncmp(t, "#false", 6)) return "boolean";
    if (*t != '#' && *t != '|' && (nm = symtok(t, l, &kw, &pkg))) { free(nm); free(pkg); return NULL; }
    return *t != '#' && *t != '|' && (isdigit((unsigned char)*t) || (l > 1 && strchr("+-.", *t))) ? "number" : NULL;
}
static const char *obvious_type(const ix_file *f, long i) {
    const char *t = f->text + f->nodes[i].at.b;
    size_t l = f->nodes[i].at.e - f->nodes[i].at.b;
    int quoted = 0;
    while (l && (strchr("'`,@", *t) || (l > 1 && t[0] == '#' && strchr("'`,", t[1])))) { size_t k = *t == '#' ? 2 : 1; t += k; l -= k; quoted = 1; }
    if (*t == '(' || *t == '[') {
        long h;
        if (quoted) return "list";
        if (is_call(f, i, &h)) {
            const char *n = f->text + f->nodes[h].at.b;
            size_t nl = f->nodes[h].at.e - f->nodes[h].at.b;
            return nl == 6 && !strncmp(n, "lambda", 6) ? "procedure" : nl == 4 && !strncmp(n, "list", 4) ? "list" : nl == 6 && !strncmp(n, "vector", 6) ? "vector" : NULL;
        }
        return NULL;
    }
    return !strncmp(t, "#(", 2) ? "vector" : literal_type(t, l);
}
size_t ix_hints(const ix_file *f, size_t from, size_t to, int kinds, ix_hint **out) {
    size_t n = 0;
    dia = f->dialect;
    *out = NULL;
    for (size_t i = 0; i < f->nnodes; i++) {
        long h, *a;
        size_t na;
        const ix_def *d = NULL;
        ix_site *s = NULL;
        int named = 1, any = 0;
        size_t pos = 0;
        if (!is_call(f, (long)i, &h)) continue;
        na = arguments(f, (long)i, &a);
        for (size_t k = 0; k < na; k++) any |= f->nodes[a[k]].at.b >= from && f->nodes[a[k]].at.b <= to;
        if (any && (kinds & 1) && ix_definitions_at(f, f->nodes[h].at.b, &s) && !s[0].file->defs[s[0].def].lam) d = &s[0].file->defs[s[0].def];
        for (size_t k = 0; any && k < na; k++) {
            long arg = a[k];
            int kw = is_keyword(f, arg), here = f->nodes[arg].at.b >= from && f->nodes[arg].at.b <= to;
            const char *type = (kinds & 2) && here ? obvious_type(f, arg) : NULL;
            if (here && named && !kw && d && pos < d->nparams) {
                const ix_span nm = d->params[pos].name;
                ix_hint *x = (ix_hint *)push((void **)out, &n, sizeof **out);
                x->at = f->nodes[arg].at.b; x->kind = 2; x->label = grow(NULL, s[0].file->text + nm.b, nm.e - nm.b);
            }
            if (type) { ix_hint *x = (ix_hint *)push((void **)out, &n, sizeof **out); x->at = f->nodes[arg].at.b; x->kind = 1; x->label = grow(NULL, type, strlen(type)); }
            if (named && !kw) pos++;
            named = named && !kw;
        }
        free(a); free(s);
    }
    return n;
}

/* completion: the names, local first, ranked by sift's completion-rank: whether the name starts with what is typed, then whether it is the buffer's own, then the name */
typedef struct { char *name; int kind, local; size_t seq; } cand;
static int by_cand(const void *a, const void *b) { const cand *x = (const cand *)a, *y = (const cand *)b; int c = strcmp(x->name, y->name); return c ? c : (x->seq > y->seq) - (x->seq < y->seq); }
static int by_sort(const void *a, const void *b) { return strcmp(((const ix_item *)a)->sort, ((const ix_item *)b)->sort); }
size_t ix_complete(const ix_file *f, size_t off, ix_item **out) {
    static const int lsp_kind[] = { 3, 3, 3, 6, 21, 7, 22, 25, 9, 9, 3, 6 };
    size_t nc = 0, nf, n = 0, p = off > f->n ? f->n : off, seq = 0;
    cand *c = NULL;
    const ix_file *const *all = ix_files(&nf);
    char *needle;
    *out = NULL;
    while (p && (isalnum((unsigned char)f->text[p - 1]) || (unsigned char)f->text[p - 1] >= 0x80 || strchr("-_?!*+/<>=:#", f->text[p - 1]))) p--;
    needle = grow(NULL, f->text + p, off - p);
    for (char *q = needle; *q; q++) *q = (char)tolower((unsigned char)*q);
    for (size_t pass = 0; pass < 2; pass++)
        for (size_t i = 0; i < nf; i++) {
            const ix_file *g = all[i];
            if ((pass == 0) != (g == f) || (g != f && g->dialect != f->dialect)) continue;
            for (size_t j = 0; j < g->ndefs; j++) {
                const ix_def *d = &g->defs[j];
                cand *x;
                if (!d->outline || d->scope != -1) continue;
                x = (cand *)push((void **)&c, &nc, sizeof *c);
                x->name = d->name; x->kind = g->open || g == f ? lsp_kind[d->kind] : 6; x->local = g == f; x->seq = seq++;
            }
        }
    { std_name *lib; size_t k = stdlib_names(f->dialect, needle, &lib); for (size_t i = 0; i < k; i++) { cand *x = (cand *)push((void **)&c, &nc, sizeof *c); x->name = (char *)lib[i].name; x->kind = lsp_kind[lib[i].kind]; x->seq = seq++; } free(lib); }
    qsort(c, nc, sizeof *c, by_cand);
    for (size_t i = 0; i < nc; i++) {
        char *low, rank[2], *sort;
        ix_item *it;
        if (i && !strcmp(c[i].name, c[i - 1].name)) continue;
        low = grow(NULL, c[i].name, strlen(c[i].name));
        for (char *q = low; *q; q++) *q = (char)tolower((unsigned char)*q);
        rank[0] = !*needle ? '1' : !strncmp(low, needle, strlen(needle)) ? '0' : strstr(low, needle) ? '1' : '2';
        rank[1] = c[i].local ? '0' : '1';
        sort = grow(NULL, rank, 2); sort = grow(sort, c[i].name, strlen(c[i].name));
        it = (ix_item *)push((void **)out, &n, sizeof **out);
        it->name = grow(NULL, c[i].name, strlen(c[i].name)); it->kind = c[i].kind; it->sort = sort;
        free(low);
    }
    qsort(*out, n, sizeof **out, by_sort);
    free(c); free(needle);
    return n;
}
