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
    for (size_t i = 0; i < f->ndefs; i++) { free(f->defs[i].name); free(f->defs[i].package); }
    for (size_t i = 0; i < f->nrefs; i++) { free(f->refs[i].name); free(f->refs[i].package); }
    for (size_t i = 0; i < f->nimports; i++) free(f->imports[i].library);
    for (size_t i = 0; i < f->nexports; i++) free(f->exports[i]);
    free(f->defs); free(f->refs); free(f->imports); free(f->exports); free(f->lib); free(f->provide);
    f->defs = NULL; f->refs = NULL; f->imports = NULL; f->exports = NULL; f->lib = NULL; f->provide = NULL;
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
static ix_ref *add_ref(const char *s, size_t n, int quoted, long bind) {
    int kw; char *pkg, *name = symtok(s, n, &kw, &pkg);
    ix_ref *r;
    if (!name || kw) { free(name); free(pkg); return NULL; }
    r = (ix_ref *)push((void **)&cur->refs, &cur->nrefs, sizeof *r);
    r->name = name; r->package = pkg; r->qual = pkg != NULL; r->at = span(s, n); r->quoted = quoted; r->bind = bind;
    return r;
}
static void ix_use(const char *s, size_t n) {            /* the innermost binder of that name in the context `bound`: its offset, else none */
    long bind = -1;
    for (unsigned i = hbnf_cx.n; i-- > 0 && bind < 0; ) {
        const hbnf_ce_t *e = &hbnf_cx.e[i];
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
static void hk_def(int kind, const char *s, size_t n) {
    ix_span in = span(s, n), nm;
    ix_def *d;
    int kw; char *pkg, *name;
    if (!part_in(in, 0, &nm) || !(name = symtok(B + nm.b, nm.e - nm.b, &kw, &pkg))) return;
    free(pkg);
    d = (ix_def *)push((void **)&cur->defs, &cur->ndefs, sizeof *d);
    d->name = name; d->kind = kind; d->outline = 1; d->scope = -1; d->name_at = nm; d->form = in;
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
        if (k && d[k - 1].name_at.b == d[i].name_at.b) { free(d[k - 1].name); d[k - 1] = d[i]; continue; }
        d[k++] = d[i];
    }
    f->ndefs = k;
    for (size_t i = 0; i < f->ndefs; i++) {              /* the scope: the definition a definition is written inside, or -1; and what a package says */
        int top = -1;
        d[i].scope = -1;
        for (size_t j = i; j-- > 0 && top < 0; ) if (d[j].outline && d[j].form.b <= d[i].form.b && d[i].form.e <= d[j].form.e && d[j].form.b != d[i].form.b) top = (int)j;
        if (d[i].outline) { d[i].scope = top; d[i].package = dups(package_at(d[i].form.b)); }
    }
    for (size_t i = 0; i < f->ndefs; i++) {              /* a definition written inside a form binds its name there (sift's internal-bindings) */
        int is_top = 0, have = 0;
        ix_span enc = { 0, 0 }, c;
        if (!d[i].outline) continue;
        for (size_t j = 0; j < ntops; j++) if (tops[j].b == d[i].form.b) is_top = 1;
        if (is_top) continue;
        for (size_t j = 0; j < ntops + f->ndefs; j++) {
            c = j < ntops ? tops[j] : d[j - ntops].form;
            if (j >= ntops && (j - ntops == i || !d[j - ntops].outline || c.b == d[i].form.b)) continue;
            if (c.b <= d[i].form.b && d[i].form.e <= c.e && (!have || c.e - c.b < enc.e - enc.b)) { enc = c; have = 1; }
        }
        d[i].binding = 1; d[i].bound = (ix_span){ d[i].form.b, have ? enc.e : d[i].form.e };
    }
    for (size_t i = 0; i < f->nrefs; i++) {              /* a ref's package, and the definition its binder offset names */
        ix_ref *x = &r[i];
        long b = x->bind, best = -1;
        if (!x->package) x->package = dups(package_at(x->at.b));
        x->bind = -1;
        for (size_t j = 0; j < f->ndefs && b >= 0 && x->bind < 0; j++) if (d[j].binding && d[j].name_at.b == (size_t)b) x->bind = (long)j;
        for (size_t j = 0; j < f->ndefs && x->bind < 0 && !x->quoted; j++)
            if (d[j].outline && d[j].binding && d[j].name[0] == x->name[0] && !strcmp(d[j].name, x->name) && d[j].bound.b <= x->at.b && x->at.b < d[j].bound.e
                && (best < 0 || d[j].bound.e - d[j].bound.b < d[best].bound.e - d[best].bound.b)) best = (long)j;
        if (x->bind < 0) x->bind = best;
        if (!x->quoted) { size_t p = x->at.b; while (p && strchr(" \t\r\n", B[p - 1])) p--; x->op = p && (B[p - 1] == '(' || B[p - 1] == '['); } else x->op = 0;
    }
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
    nparts = ntops = nexps = nlibs = nswitches = nfeatures = 0;
    if (parse_text_n(f->text, f->n, &tree, err, sizeof err, &l, &c)) {
        settle(f);
        features_to_file(f);
    } else { reset(f); f->analysed = 1; }
    for (size_t i = 0; i < nlibs; i++) free(libs[i].key);
    for (size_t i = 0; i < nswitches; i++) free(switches[i].name);
    for (size_t i = 0; i < nfeatures; i++) free(features[i].name);
    nlibs = nswitches = nfeatures = 0;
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
static int order(const void *a, const void *b) {
    const ix_file *x = *(ix_file *const *)a, *y = *(ix_file *const *)b;
    if (x->open != y->open) return y->open - x->open;
    return x->open ? (x->seq > y->seq) - (x->seq < y->seq) : strcmp(x->path, y->path);
}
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
