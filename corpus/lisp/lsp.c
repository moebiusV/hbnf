/* lsp.c -- `lispfmt lsp': a language server on standard input and output, the subset of the Language Server Protocol that sift's server (src/sift/lsp.scm)
   speaks for what lispfmt does: the findings of the linters as diagnostics, the formatter as textDocument/formatting, and fix-all as a code action.
   The framing (`Content-Length: N', a blank line, the JSON) is read here; the JSON of each message is READ by the parser generated from
   grammar/lsp-json.hbnf, which calls a typed hook of this file for each value the server uses (lspmsg.h: the method, the uri, the position ...); the JSON that is written is plain C.
   The navigation (definition, references, highlights, symbols, rename and the file renames) is answered from the index of the project (lsindex.c).
   Documents are kept whole and replaced whole (sift's `change: 1'), though an incremental change is understood too; positions are UTF-16, as the protocol says. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdarg.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#include "compiler.h"
#include "proc.h"
#include "lsp.h"
#include "lsindex.h"
#include "stdidx.h"
#include "act.h"
#include "lspmsg.h"

int lsp_json_parse(const char *text, size_t len, char *err, size_t errlen);   /* generated/lsp-json.c (compiled as lsp-json.o, with its own parse_text names) */

/* ---- the request: the values of one message, put where the typed hooks of the grammar say ---- */
typedef struct { long line, ch; } lpos;
typedef struct { int has; lpos s, e; } lrange;
typedef struct { lrange range; char *text; } lchange;
typedef struct { char *old, *new_; } lfile;
typedef struct {
    char *id, *method, *uri, *text, *lang, *query, *new_name, *root_uri, *root_path, *folder, **only, **watched;
    int m, version_set, no_decl, watch, progress, in_change, nfolders;
    long version;
    lpos pos;
    lrange range;
    lchange *chg;
    lfile *files;
    size_t nonly, nchg, nfiles, nwatched;
} lreq;
static lreq R;
static lpos *cur;

/* the string of a token as written (quotes in, escapes not decoded) as UTF-8 */
static char *unquote(const char *t, size_t len, size_t *outlen) {
    char *r = (char *)malloc(len + 1);
    size_t k = 0;
    for (size_t i = 1; i + 1 < len; i++) {
        unsigned c = (unsigned char)t[i];
        if (c != '\\') { r[k++] = (char)c; continue; }
        c = (unsigned char)t[++i];
        switch (c) {
        case 'b': r[k++] = '\b'; break;
        case 'f': r[k++] = '\f'; break;
        case 'n': r[k++] = '\n'; break;
        case 'r': r[k++] = '\r'; break;
        case 't': r[k++] = '\t'; break;
        case 'u': {
            unsigned u = 0;
            for (int h = 0; h < 4; h++) { c = (unsigned char)t[i + 1 + h]; u = u * 16 + (c <= '9' ? c - '0' : (c | 32) - 'a' + 10); }
            i += 4;
            if (u >= 0xD800 && u < 0xDC00 && i + 6 < len && t[i + 1] == '\\' && t[i + 2] == 'u') {          /* a surrogate pair is one character */
                unsigned lo = 0;
                for (int h = 0; h < 4; h++) { c = (unsigned char)t[i + 3 + h]; lo = lo * 16 + (c <= '9' ? c - '0' : (c | 32) - 'a' + 10); }
                if (lo >= 0xDC00 && lo < 0xE000) { u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00); i += 6; }
            }
            if (u >= 0xD800 && u < 0xE000) u = 0xFFFD;                                                      /* a lone surrogate */
            if (u < 0x80) r[k++] = (char)u;
            else if (u < 0x800) { r[k++] = (char)(0xC0 | u >> 6); r[k++] = (char)(0x80 | (u & 63)); }
            else if (u < 0x10000) { r[k++] = (char)(0xE0 | u >> 12); r[k++] = (char)(0x80 | (u >> 6 & 63)); r[k++] = (char)(0x80 | (u & 63)); }
            else { r[k++] = (char)(0xF0 | u >> 18); r[k++] = (char)(0x80 | (u >> 12 & 63)); r[k++] = (char)(0x80 | (u >> 6 & 63)); r[k++] = (char)(0x80 | (u & 63)); }
            break;
        }
        default: r[k++] = (char)c;      /* " \ / */
        }
    }
    r[k] = 0;
    *outlen = k;
    return r;
}

static char *own(const char *t, size_t n) { size_t l; return unquote(t, n, &l); }
static void *grow(void *p, size_t n, size_t sz) { return realloc(p, (n + 1) * sz); }
void lsp_id(const char *t, size_t n) { free(R.id); R.id = (char *)memcpy(malloc(n + 1), t, n); R.id[n] = 0; }
void lsp_method(int m) { R.m = m; }
void lsp_str(int slot, const char *t, size_t n) {
    char *v = own(t, n), **to = NULL;
    switch (slot) {
    case S_METHOD: to = &R.method; break;
    case S_URI: to = &R.uri; break;
    case S_TEXT: to = &R.text; break;
    case S_LANG: to = &R.lang; break;
    case S_QUERY: to = &R.query; break;
    case S_NEWNAME: to = &R.new_name; break;
    case S_ROOTURI: to = &R.root_uri; break;
    case S_ROOTPATH: to = &R.root_path; break;
    case S_FOLDER: if (R.nfolders == 1) to = &R.folder; break;               /* the first folder is the root */
    case S_CHTEXT: if (R.nchg) to = &R.chg[R.nchg - 1].text; break;
    case S_OLD: if (R.nfiles) to = &R.files[R.nfiles - 1].old; break;
    case S_NEW: if (R.nfiles) to = &R.files[R.nfiles - 1].new_; break;
    case S_ONLY: R.only = (char **)grow(R.only, R.nonly, sizeof *R.only); R.only[R.nonly++] = v; return;
    case S_WATCHED: R.watched = (char **)grow(R.watched, R.nwatched, sizeof *R.watched); R.watched[R.nwatched++] = v; return;
    }
    if (!to) { free(v); return; }
    free(*to); *to = v;
}
void lsp_num(int what, const char *t, size_t n) {
    char tmp[64];
    double v;
    memcpy(tmp, t, n < 63 ? n : 63); tmp[n < 63 ? n : 63] = 0; v = strtod(tmp, NULL);
    if (what == N_VERSION) { R.version = (long)v; R.version_set = 1; }
    else if (cur) { if (what == N_LINE) cur->line = (long)v; else cur->ch = (long)v; }
}
void lsp_flag(int which, int v) { if (which == F_WATCH) R.watch = v; else if (which == F_PROGRESS) R.progress = v; else R.no_decl = !v; }
void lsp_at(int which) {                                    /* where the next line and character go */
    lrange *r = R.in_change && R.nchg ? &R.chg[R.nchg - 1].range : &R.range;
    if (which == P_POS) cur = &R.pos; else if (which == P_START) cur = &r->s; else if (which == P_END) cur = &r->e; else r->has = 1;
}
void lsp_new(int what) {
    switch (what) {
    case I_CHANGE: R.chg = (lchange *)grow(R.chg, R.nchg, sizeof *R.chg); memset(&R.chg[R.nchg++], 0, sizeof *R.chg); R.in_change = 1; break;
    case I_CHANGE_END: R.in_change = 0; break;
    case I_FILE: R.files = (lfile *)grow(R.files, R.nfiles, sizeof *R.files); memset(&R.files[R.nfiles++], 0, sizeof *R.files); break;
    case I_FOLDER: R.nfolders++; break;
    }
}
static void req_free(void) {
    free(R.id); free(R.method); free(R.uri); free(R.text); free(R.lang); free(R.query); free(R.new_name); free(R.root_uri); free(R.root_path); free(R.folder);
    for (size_t i = 0; i < R.nonly; i++) free(R.only[i]);
    for (size_t i = 0; i < R.nwatched; i++) free(R.watched[i]);
    for (size_t i = 0; i < R.nchg; i++) free(R.chg[i].text);
    for (size_t i = 0; i < R.nfiles; i++) { free(R.files[i].old); free(R.files[i].new_); }
    free(R.only); free(R.watched); free(R.chg); free(R.files);
    memset(&R, 0, sizeof R); cur = NULL;
}
/* read one message into R: 0, or 1 with the reason in err */
static int read_json(const char *text, size_t len, char *err, size_t errlen) {
    req_free();
    if (lsp_json_parse(text, len, err, errlen)) { req_free(); return 1; }
    return 0;
}

/* ---- writing JSON: plain C ---- */
typedef struct { char *p; size_t n, cap; } sb;
static void put(sb *b, const char *s, size_t n) {
    if (b->n + n + 1 > b->cap) { b->cap = (b->n + n + 1) * 2; b->p = (char *)realloc(b->p, b->cap); }
    memcpy(b->p + b->n, s, n); b->n += n; b->p[b->n] = 0;
}
static void puts_(sb *b, const char *s) { put(b, s, strlen(s)); }
static void putf(sb *b, const char *fmt, long v) { char t[192]; snprintf(t, sizeof t, fmt, v); puts_(b, t); }
static void put_str(sb *b, const char *s, size_t n) {
    put(b, "\"", 1);
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"' || c == '\\') { char e[2] = { '\\', (char)c }; put(b, e, 2); }
        else if (c == '\n') puts_(b, "\\n");
        else if (c == '\r') puts_(b, "\\r");
        else if (c == '\t') puts_(b, "\\t");
        else if (c < 32) { char e[8]; snprintf(e, sizeof e, "\\u%04x", c); puts_(b, e); }
        else put(b, s + i, 1);
    }
    put(b, "\"", 1);
}
static void put_cstr(sb *b, const char *s) { put_str(b, s, strlen(s)); }
static void pf(sb *b, const char *fmt, ...) {            /* printf into the buffer */
    va_list a;
    char tmp[512], *big = NULL;
    int n;
    va_start(a, fmt); n = vsnprintf(tmp, sizeof tmp, fmt, a); va_end(a);
    if (n >= (int)sizeof tmp) { big = (char *)malloc((size_t)n + 1); va_start(a, fmt); vsnprintf(big, (size_t)n + 1, fmt, a); va_end(a); }
    put(b, big ? big : tmp, (size_t)n); free(big);
}
static void send_body(const sb *b) {
    printf("Content-Length: %zu\r\n\r\n", b->n);
    fwrite(b->p, 1, b->n, stdout);
    fflush(stdout);
}
/* a response: id is the node of the request (NULL: null); body is the JSON of the result (or, with error set, of the error) */
static void reply(const char *id, const char *result) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"id\":"); puts_(&b, id ? id : "null"); puts_(&b, ",\"result\":"); puts_(&b, result); put(&b, "}", 1);
    send_body(&b); free(b.p);
}
static void reply_error(const char *id, int code, const char *message) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"id\":"); puts_(&b, id ? id : "null"); putf(&b, ",\"error\":{\"code\":%ld,\"message\":", code); put_cstr(&b, message); puts_(&b, "}}");
    send_body(&b); free(b.p);
}
static void show_message(int type, const char *message) {
    sb b = { 0 };
    putf(&b, "{\"jsonrpc\":\"2.0\",\"method\":\"window/showMessage\",\"params\":{\"type\":%ld,\"message\":", type); put_cstr(&b, message); puts_(&b, "}}");
    send_body(&b); free(b.p);
}
static void log_message(const char *message) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"method\":\"window/logMessage\",\"params\":{\"type\":3,\"message\":"); put_cstr(&b, message); puts_(&b, "}}");
    send_body(&b); free(b.p);
}

/* ---- positions: the protocol counts UTF-16 code units, the text is UTF-8 ---- */
static size_t u8len(unsigned char c) { return c < 0x80 ? 1 : c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1; }
/* a byte offset as line and column (UTF-16 units): from the index of the line starts of its text, made once for each text a message asks about (pos_reset forgets them:
   at every message and when a text is replaced), so a request that writes thousands of ranges does not read the text from its beginning for each */
typedef struct { const char *t; size_t n, nl, *ls; } lidx;
static lidx lx[8];
static unsigned lxn;
static void pos_reset(void) { for (unsigned i = 0; i < 8; i++) { free(lx[i].ls); lx[i].ls = NULL; lx[i].t = NULL; } }
static const lidx *line_index(const char *t) {
    lidx *x = NULL;
    for (unsigned i = 0; i < 8 && !x; i++) if (lx[i].t == t) x = &lx[i];
    if (!x) {
        x = &lx[lxn++ % 8];
        free(x->ls);
        x->t = t; x->n = strlen(t); x->nl = 1;
        for (size_t i = 0; i < x->n; i++) x->nl += t[i] == '\n';
        x->ls = (size_t *)malloc(x->nl * sizeof *x->ls);
        x->ls[0] = 0;
        for (size_t i = 0, k = 1; i < x->n; i++) if (t[i] == '\n') x->ls[k++] = i + 1;
    }
    return x;
}
static size_t line_start(const char *t, size_t n, size_t line) { const lidx *x = line_index(t); return line < x->nl ? x->ls[line] : n; }
/* the offset of a position (line, UTF-16 column), clamped to the line */
static size_t offset_of(const char *t, size_t n, size_t line, size_t col) {
    size_t i = line_start(t, n, line), u = 0;
    while (i < n && t[i] != '\n' && u < col) { size_t l = u8len((unsigned char)t[i]); u += l == 4 ? 2 : 1; i += l; }
    return i > n ? n : i;
}
static void position_of(const char *t, size_t off, size_t *line, size_t *col) {
    const lidx *x = line_index(t);
    size_t lo = 0, hi = x->nl, i;
    if (off > x->n) off = x->n;
    while (hi - lo > 1) { size_t m = lo + (hi - lo) / 2; if (x->ls[m] <= off) lo = m; else hi = m; }
    *line = lo; *col = 0;
    for (i = x->ls[lo]; i < off; ) { size_t l = u8len((unsigned char)t[i]); *col += l == 4 ? 2 : 1; i += l; }
}
static void put_pos(sb *b, size_t line, size_t col) { putf(b, "{\"line\":%ld", (long)line); putf(b, ",\"character\":%ld}", (long)col); }
static void put_range(sb *b, size_t l0, size_t c0, size_t l1, size_t c1) { puts_(b, "{\"start\":"); put_pos(b, l0, c0); puts_(b, ",\"end\":"); put_pos(b, l1, c1); put(b, "}", 1); }
static void put_whole(sb *b, const char *t, size_t n) { size_t l, c; position_of(t, n, &l, &c); put_range(b, 0, 0, l, c); }

/* ---- documents ---- */
typedef struct { char *uri, *text, *published; size_t n; long version; int has_version, dialect; char *ctext; cd_diag *cdiag; size_t ncdiag; int cdialect, cnotice; } doc;       /* ctext: the text the compiler's findings (cdiag) are about */
static doc *docs;
static size_t ndocs, capdocs;
static doc *find_doc(const char *uri) { for (size_t i = 0; i < ndocs; i++) if (strcmp(docs[i].uri, uri) == 0) return &docs[i]; return NULL; }
static char *dup_n(const char *s, size_t n) { char *r = (char *)malloc(n + 1); memcpy(r, s, n); r[n] = 0; return r; }

/* the path a file: URI names (percent escapes decoded), or the text unchanged */
static char *path_of_uri(const char *uri) {
    size_t n = strlen(uri), k = 0;
    char *r = (char *)malloc(n + 1);
    const char *s = strncmp(uri, "file://", 7) == 0 ? uri + 7 : uri;
    for (; *s; s++) {
        if (*s == '%' && s[1] && s[2]) { char h[3] = { s[1], s[2], 0 }, *e; long v = strtol(h, &e, 16); if (!*e) { r[k++] = (char)v; s += 2; continue; } }
        r[k++] = *s;
    }
    r[k] = 0;
    return r;
}

/* the text of the buffer as the editor has it: no NUL (the linters read C strings) */
static void set_text(doc *d, const char *t, size_t n) {
    pos_reset();
    free(d->text);
    d->text = dup_n(t, n); d->n = strlen(d->text);
}

/* ---- the findings, as diagnostics ---- */
static const char *rules_page = "https://github.com/jjba23/sift/blob/trunk/doc/rules.org";
static void publish(const char *uri, int has_version, long version, const char *diagnostics) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":"); put_cstr(&b, uri);
    if (has_version) putf(&b, ",\"version\":%ld", version);
    puts_(&b, ",\"diagnostics\":"); puts_(&b, diagnostics); puts_(&b, "}}");
    send_body(&b); free(b.p);
}
static size_t finding_offset(const char *t, size_t n, const lsp_finding *f) {           /* where a finding is: its line and its column in characters */
    size_t off = line_start(t, n, f->line - 1);
    for (size_t k = 1; k < f->col && off < n && t[off] != '\n'; k++) off += u8len((unsigned char)t[off]);
    return off > n ? n : off;
}
static size_t finding_end(const doc *d, size_t off) { return off < d->n ? (off + u8len((unsigned char)d->text[off]) > d->n ? d->n : off + u8len((unsigned char)d->text[off])) : off; }
static size_t offset_of_chars(const char *t, size_t n, size_t line, size_t col) {          /* where the character `col' of `line' is: the compilers count characters */
    size_t off = line_start(t, n, line);
    for (size_t k = 0; k < col && off < n && t[off] != '\n'; k++) off += u8len((unsigned char)t[off]);
    return off > n ? n : off;
}
/* one finding as a diagnostic: the character it starts at */
static void put_diag(sb *b, const doc *d, const lsp_finding *f) {
    size_t off = finding_offset(d->text, d->n, f), l0, c0, l1, c1;
    position_of(d->text, off, &l0, &c0); position_of(d->text, f->blen && off + f->blen <= d->n ? off + f->blen : finding_end(d, off), &l1, &c1);
    puts_(b, "{\"range\":"); put_range(b, l0, c0, l1, c1);
    putf(b, ",\"severity\":%ld,\"code\":", f->severity == 2 ? 1 : f->severity == 1 ? 2 : 3); put_cstr(b, f->code);
    puts_(b, ",\"codeDescription\":{\"href\":"); { sb h = { 0 }; puts_(&h, rules_page); put(&h, "#", 1); puts_(&h, f->code); put_cstr(b, h.p); free(h.p); }
    puts_(b, "},\"source\":\"lispfmt\",\"message\":"); put_cstr(b, f->msg); put(b, "}", 1);
}
/* a finding of the compiler, as a diagnostic: its line and its column in characters */
static void put_cdiag(sb *b, const doc *d, const cd_diag *c) {
    size_t off = offset_of_chars(d->text, d->n, c->line, c->col), l0, c0, l1, c1;
    position_of(d->text, off, &l0, &c0);
    position_of(d->text, finding_end(d, off), &l1, &c1);
    puts_(b, "{\"range\":"); put_range(b, l0, c0, l1, c1);
    putf(b, ",\"severity\":%ld,\"code\":", (long)c->severity); put_cstr(b, c->tool);
    puts_(b, ",\"source\":"); put_cstr(b, c->tool); puts_(b, ",\"message\":"); put_cstr(b, c->message); put(b, "}", 1);
}
/* the findings of the text of a document, as the array an editor expects (free it) */
static char *diagnostics_of(doc *d, char *err, size_t errlen) {
    lsp_finding *f;
    size_t nf, i;
    sb b = { 0 };
    char *path = path_of_uri(d->uri);
    int bad = lsp_svc_lint(d->dialect, path, d->text, d->n, &f, &nf, err, errlen);
    free(path);
    if (bad) { free(b.p); return NULL; }
    put(&b, "[", 1);
    for (i = 0; i < nf; i++) { if (i) put(&b, ",", 1); put_diag(&b, d, &f[i]); }
    if (d->ctext && d->cdialect == d->dialect && !strcmp(d->ctext, d->text)) for (size_t k = 0; k < d->ncdiag; k++) { if (i || k) put(&b, ",", 1); put_cdiag(&b, d, &d->cdiag[k]); }
    put(&b, "]", 1);
    lsp_svc_free(f, nf);
    return b.p;
}
/* tell the editor what is found in a document; the same text as the last report is not reported again unless force says the findings may differ */
static void publish_doc(doc *d, int force) {
    char err[512], *ds;
    if (!force && d->published && strcmp(d->published, d->text) == 0) return;
    ds = diagnostics_of(d, err, sizeof err);
    if (!ds) { show_message(1, err); return; }
    free(d->published); d->published = dup_n(d->text, d->n);
    publish(d->uri, d->has_version, d->version, ds);
    free(ds);
}

/* ---- the server ---- */
static int started, initialized_, shut, client_progress;

static char root_name[4096];      /* the root being served, for the log */
static int watchers;       /* the client registers file watchers when asked */
/* the extensions of the four languages, as the file operations and the watchers name the files */
static const char *const extensions[] = { ".scm", ".ss", ".sld", ".sls", ".sps", ".rkt", ".rktd", ".rktl", ".el", ".lisp", ".cl", ".asd", ".lsp", ".system" };
static void put_filters(sb *b) {
    put(b, "[", 1);
    for (size_t i = 0; i < 2 * sizeof extensions / sizeof *extensions; i++)
        pf(b, "%s{\"scheme\":\"file\",\"pattern\":{\"glob\":\"**/*%s%s\"}}", i ? "," : "", extensions[i % (sizeof extensions / sizeof *extensions)], i >= sizeof extensions / sizeof *extensions ? ".gz" : "");
    put(b, "]", 1);
}
static void on_initialize(const char *id) {
    const char *uri = R.folder, *path = R.root_path;
    sb b = { 0 };
    lsp_svc_init();
    stdlib_report(log_message);
    stdlib_configure(lsp_svc_option("stdlib"), lsp_svc_option("download-sources") && !strcmp(lsp_svc_option("download-sources"), "true"));
    if (!uri) uri = R.root_uri;
    if (uri && strncmp(uri, "file://", 7) == 0) { char *r = path_of_uri(uri); ix_root(r); snprintf(root_name, sizeof root_name, "%s", r); free(r); } else { ix_root(path); snprintf(root_name, sizeof root_name, "%s", path ? path : ""); }
    watchers = R.watch; client_progress = R.progress;
    pf(&b, "{\"capabilities\":{\"textDocumentSync\":{\"openClose\":true,\"change\":1,\"save\":{\"includeText\":false}},"
        "\"documentFormattingProvider\":true,"
        "\"codeActionProvider\":{\"codeActionKinds\":[\"quickfix\",\"refactor.extract\",\"refactor.inline\",\"refactor.rewrite\",\"source.fixAll\",\"source.fixAll.lispfmt\",\"source.organizeImports\",\"source.optimizeImports.lispfmt\",\"source.sortImports.lispfmt\"],\"resolveProvider\":false},"
        "\"definitionProvider\":true,\"referencesProvider\":true,\"documentHighlightProvider\":true,\"documentSymbolProvider\":true,\"workspaceSymbolProvider\":true,"
        "\"renameProvider\":{\"prepareProvider\":true},\"positionEncoding\":\"utf-16\","
        "\"hoverProvider\":true,\"inlayHintProvider\":{\"resolveProvider\":false},\"completionProvider\":{\"resolveProvider\":false,\"triggerCharacters\":[\"#\",\":\"]},"
        "\"signatureHelpProvider\":{\"triggerCharacters\":[\" \",\"(\"],\"retriggerCharacters\":[\" \"]},"
        "\"experimental\":{\"lispfmt\":{\"indexStatus\":true,\"indexStatusNotification\":\"lispfmt/indexStatus\"}},"
        "\"workspace\":{\"fileOperations\":{\"willRename\":{\"filters\":");
    put_filters(&b);
    puts_(&b, "},\"didRename\":{\"filters\":"); put_filters(&b);
    puts_(&b, "}}}},\"serverInfo\":{\"name\":\"lispfmt\",\"version\":\"0.1\"}}");
    reply(id, b.p); free(b.p);
    started = 1;
    { char m[4200]; snprintf(m, sizeof m, "lispfmt 0.1: serving %s", root_name[0] ? root_name : "the open buffers"); log_message(m); }
}
/* the index is made before any request is answered, so it is always ready: said in the server's own notification, as sift's `sift/indexStatus' is */
static void index_status(void) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"method\":\"lispfmt/indexStatus\",\"params\":{\"state\":\"ready\",\"done\":");
    pf(&b, "%zu,\"total\":%zu}}", ix_count(), ix_count());
    send_body(&b); free(b.p);
}
/* once the client says it is ready: the Lisp files are watched, so that the index hears of a file that changes on disk */
static void register_watchers(void) {
    sb b = { 0 };
    if (!watchers) return;
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"id\":\"lispfmt-register-watchers\",\"method\":\"client/registerCapability\",\"params\":{\"registrations\":[{\"id\":\"lispfmt-watch-lisp-files\",\"method\":\"workspace/didChangeWatchedFiles\",\"registerOptions\":{\"watchers\":[");
    for (size_t i = 0; i < sizeof extensions / sizeof *extensions; i++) pf(&b, "%s{\"globPattern\":\"**/*%s\"}", i ? "," : "", extensions[i]);
    puts_(&b, "]}}]}}");
    send_body(&b); free(b.p);
}

static int dialect_for(const char *language, const char *uri, const char *text, size_t n) {
    char *path = path_of_uri(uri);
    int d = lsp_svc_dialect(language, path, text, n);
    free(path);
    return d < 0 ? 0 : d;           /* sift's last answer: a buffer it cannot place is Scheme */
}

/* ---- the compiler's second opinion: one compile at a time, in a process of its own that the loop of the input reads, a later report for the text it was asked about ---- */
static cd_job *cjob;
static char *cjob_uri, *cjob_text;
static int cjob_dialect;
typedef struct { char *uri, *text; int dialect; } cpend;
static cpend *cqueue;
static size_t ncqueue;
static int compiler_sync(void) { return getenv("LISPFMT_SYNC") != NULL || getenv("LISPFMT_COMPILER_SYNC") != NULL; }       /* the tests: the report is waited for, so the order of the messages is the same each run */
static void start_next(void);
static int enabled(const char *key) { const char *v = lsp_svc_option(key); return !v || (strcmp(v, "false") && strcmp(v, "no") && strcmp(v, "off")); }
static void job_done(void) {
    cd_diag *found = NULL;
    size_t nf = 0;
    int status = cd_finish(cjob, &found, &nf);
    doc *d = find_doc(cjob_uri);
    static const char *const names[4] = { "scheme", "racket", "elisp", "cl" };
    cjob = NULL;
    if (d && status == CD_FAILED && d->cnotice != status) {         /* one notice for a buffer and a status: a compiler that cannot read the project is one fact about the session */
        char m[300];
        snprintf(m, sizeof m, "lispfmt: the %s compiler could not read this buffer (a package or a dependency is missing); its diagnostics are skipped until it can", names[cjob_dialect]);
        d->cnotice = status;
        log_message(m);
    }
    if (d && status == CD_OK) d->cnotice = 0;
    if (d && status != CD_UNAVAILABLE && !strcmp(d->text, cjob_text) && d->dialect == cjob_dialect) {
        for (size_t k = 0; k < d->ncdiag; k++) { free(d->cdiag[k].tool); free(d->cdiag[k].message); }
        free(d->cdiag); free(d->ctext);
        d->cdiag = found; d->ncdiag = nf; d->ctext = dup_n(cjob_text, strlen(cjob_text)); d->cdialect = cjob_dialect;
        found = NULL; nf = 0;
        publish_doc(d, 1);
    }
    cd_free(found, nf);
    free(cjob_uri); free(cjob_text); cjob_uri = cjob_text = NULL;
    start_next();
}
static void start_next(void) {
    while (!cjob && ncqueue) {
        cpend p = cqueue[0];
        doc *d = find_doc(p.uri);
        char *path;
        memmove(cqueue, cqueue + 1, --ncqueue * sizeof *cqueue);
        if (d && !strcmp(d->text, p.text) && d->dialect == p.dialect) {
            path = path_of_uri(p.uri);
            cjob = cd_start(p.dialect, p.text, strlen(p.text), path, root_name);
            free(path);
        }
        if (cjob) { cjob_uri = p.uri; cjob_text = p.text; cjob_dialect = p.dialect; } else { free(p.uri); free(p.text); }
    }
}
static void drain_job(void) { while (cjob) { if (cd_pump(cjob)) job_done(); } }
/* only an open or a save asks: a compile is a process, and a process for each keystroke is a server that spends its time starting compilers; a text compiled before, or being compiled, is not asked again */
static void queue_compile(doc *d) {
    if (!enabled("compiler-diagnostics") || d->n > 200000 || !cd_available(d->dialect)) return;
    if (d->ctext && d->cdialect == d->dialect && !strcmp(d->ctext, d->text)) return;
    if (cjob && !strcmp(cjob_uri, d->uri) && !strcmp(cjob_text, d->text) && cjob_dialect == d->dialect) return;
    for (size_t i = 0; i < ncqueue; i++) if (!strcmp(cqueue[i].uri, d->uri)) { free(cqueue[i].text); cqueue[i].text = dup_n(d->text, d->n); cqueue[i].dialect = d->dialect; start_next(); if (compiler_sync()) drain_job(); return; }
    cqueue = (cpend *)realloc(cqueue, (ncqueue + 1) * sizeof *cqueue);
    cqueue[ncqueue].uri = dup_n(d->uri, strlen(d->uri)); cqueue[ncqueue].text = dup_n(d->text, d->n); cqueue[ncqueue].dialect = d->dialect; ncqueue++;
    start_next();
    if (compiler_sync()) drain_job();
}
static void stop_warm(void);
static void stop_compiler(void) {
    stop_warm();
    if (cjob) { cd_cancel(cjob); cjob = NULL; free(cjob_uri); free(cjob_text); cjob_uri = cjob_text = NULL; }
    for (size_t i = 0; i < ncqueue; i++) { free(cqueue[i].uri); free(cqueue[i].text); }
    ncqueue = 0;
}

/* ---- the standard library, read ahead: at `initialized' a process of its own fetches the sources the setting names by URL and reads the four libraries (the work a first question would do), and says each step;
   a client that has work-done progress is shown it as progress, any other as lines of the log (sift's warm-standard-libraries!) ---- */
static int warm_fd = -1, warm_wfd = -1, warm_held, warm_ended, warm_libs;
static long warm_pid;
static char warm_buf[16384];
static size_t warm_n;
static const char *const progress_token = "sift-standard-library";
static void progress_send(const char *value) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"method\":\"$/progress\",\"params\":{\"token\":\""); puts_(&b, progress_token); puts_(&b, "\",\"value\":"); puts_(&b, value); puts_(&b, "}}");
    send_body(&b); free(b.p);
}
static void progress_kind(const char *kind, const char *message) {
    sb v = { 0 };
    puts_(&v, "{\"kind\":\""); puts_(&v, kind); put(&v, "\"", 1);
    if (!strcmp(kind, "begin")) puts_(&v, ",\"title\":\"Indexing the standard library\",\"cancellable\":false"); else { puts_(&v, ",\"message\":"); put_cstr(&v, message); }
    put(&v, "}", 1);
    progress_send(v.p); free(v.p);
}
static void warm_report(const char *line) {                         /* in the process: one line to the server */
    char c[1024];
    size_t l;
    snprintf(c, sizeof c - 1, "R %s", line);
    for (char *p = c; *p; p++) if (*p == '\n') *p = ' ';
    l = strlen(c); c[l] = '\n';
    if (write(warm_wfd, c, l + 1) < 0) _exit(1);
}
static void warm_child(void) {
    static const char *const names[4] = { "scheme", "racket", "elisp", "cl" };
    int libs = 0;
    char m[64], e[32];
    stdlib_hold_urls(0);
    stdlib_report(warm_report);
    for (int d = 0; d < 4; d++) {
        char *s;
        snprintf(m, sizeof m, "indexing the %s library", names[d]);
        warm_report(m);
        if ((s = stdlib_warm(d))) { warm_report(s); free(s); libs++; }
    }
    snprintf(e, sizeof e, "E %d\n", libs);
    if (write(warm_wfd, e, strlen(e)) < 0) _exit(1);
    _exit(0);
}
static void start_warm(void) {
    int p[2];
    pid_t c;
    if (!enabled("stdlib") || pipe(p) < 0) return;
    if (client_progress) {
        sb b = { 0 };
        puts_(&b, "{\"jsonrpc\":\"2.0\",\"id\":\"sift-progress-create-"); puts_(&b, progress_token); puts_(&b, "\",\"method\":\"window/workDoneProgress/create\",\"params\":{\"token\":\""); puts_(&b, progress_token); puts_(&b, "\"}}");
        send_body(&b); free(b.p);
    }
    fflush(stdout); fflush(stderr);
    c = fork();
    if (c < 0) { close(p[0]); close(p[1]); return; }
    if (c == 0) { close(p[0]); warm_wfd = p[1]; warm_child(); }
    close(p[1]);
    warm_fd = p[0]; warm_pid = (long)c; warm_n = 0; warm_ended = 0; warm_libs = 0;
    stdlib_report(NULL);                                             /* the process says it; this one reads the cache it made */
    if (client_progress) progress_kind("begin", "");
}
static void warm_line(const char *l) {
    if (l[0] == 'R' && l[1] == ' ') { if (client_progress) progress_kind("report", l + 2); else log_message(l + 2); }
    else if (l[0] == 'E') { char m[64]; warm_libs = atoi(l + 2); warm_ended = 1; snprintf(m, sizeof m, "indexed %d librar%s", warm_libs, warm_libs == 1 ? "y" : "ies"); if (client_progress) progress_kind("end", m); }
}
static void warm_done(void) {
    close(warm_fd); warm_fd = -1;
    proc_wait(warm_pid);
    if (!warm_ended && client_progress) progress_kind("end", "indexing failed");
    if (warm_held) { warm_held = 0; stdlib_hold_urls(0);  stdlib_report(NULL); stdlib_reload(); }       /* the sources are in the cache now */
}
static int warm_pump(void) {                                           /* what has arrived: 1 when the process is done */
    ssize_t k = read(warm_fd, warm_buf + warm_n, sizeof warm_buf - 1 - warm_n);
    char *nl;
    if (k <= 0) { if (warm_n) { warm_buf[warm_n] = 0; warm_line(warm_buf); warm_n = 0; } warm_done(); return 1; }
    warm_n += (size_t)k; warm_buf[warm_n] = 0;
    while ((nl = strchr(warm_buf, '\n'))) { *nl = 0; warm_line(warm_buf); warm_n -= (size_t)(nl + 1 - warm_buf); memmove(warm_buf, nl + 1, warm_n + 1); }
    if (warm_n >= sizeof warm_buf - 1) warm_n = 0;
    return 0;
}
static void stop_warm(void) { if (warm_fd >= 0) { close(warm_fd); warm_fd = -1; kill((pid_t)warm_pid, SIGKILL); proc_wait(warm_pid); } }

static void index_doc(const doc *d) { pos_reset(); char *pa = path_of_uri(d->uri); ix_set(pa, d->text, d->n, d->dialect, d->uri); free(pa); }
static void on_open(void) {
    const char *uri = R.uri, *text = R.text, *lang = R.lang;
    doc *d;
    char msg[600];
    if (!uri) return;
    if (!text) text = "";
    if (!(d = find_doc(uri))) {
        if (ndocs == capdocs) docs = (doc *)realloc(docs, (capdocs = capdocs ? capdocs * 2 : 8) * sizeof *docs);
        d = &docs[ndocs++];
        memset(d, 0, sizeof *d);
        d->uri = dup_n(uri, strlen(uri));
    }
    set_text(d, text, strlen(text));
    d->has_version = R.version_set; d->version = R.version;
    d->dialect = dialect_for(lang, uri, d->text, d->n);
    index_doc(d);
    free(d->published); d->published = NULL;
    { static const char *const names[4] = { "scheme", "racket", "elisp", "cl" }; snprintf(msg, sizeof msg, "lispfmt: opened %s as %s", uri, names[d->dialect]); log_message(msg); }
    publish_doc(d, 1);
    queue_compile(d);
}
static void on_change(void) {
    doc *d = R.uri ? find_doc(R.uri) : NULL;
    if (!d || !R.nchg) return;
    for (size_t i = 0; i < R.nchg; i++) {
        const lchange *c = &R.chg[i];
        const char *text = c->text;
        if (!text) continue;
        if (!c->range.has) { set_text(d, text, strlen(text)); continue; }
        {   /* an incremental change: the range is replaced */
            size_t a = offset_of(d->text, d->n, (size_t)c->range.s.line, (size_t)c->range.s.ch);
            size_t z = offset_of(d->text, d->n, (size_t)c->range.e.line, (size_t)c->range.e.ch), tl = strlen(text);
            char *r;
            if (a > z) { size_t t = a; a = z; z = t; }
            r = (char *)malloc(d->n - (z - a) + tl + 1);
            memcpy(r, d->text, a); memcpy(r + a, text, tl); memcpy(r + a + tl, d->text + z, d->n - z); r[d->n - (z - a) + tl] = 0;
            pos_reset(); free(d->text); d->text = r; d->n = strlen(r);
        }
    }
    d->has_version = R.version_set; d->version = R.version;
    index_doc(d);
    publish_doc(d, 0);
}
static void on_close(void) {
    const char *uri = R.uri;
    doc *d = uri ? find_doc(uri) : NULL;
    if (!uri) return;
    if (d) { char *pa = path_of_uri(uri); ix_close(pa); free(pa); free(d->uri); free(d->text); free(d->published); free(d->ctext); for (size_t k = 0; k < d->ncdiag; k++) { free(d->cdiag[k].tool); free(d->cdiag[k].message); } free(d->cdiag); *d = docs[--ndocs]; }
    publish(uri, 0, 0, "[]");        /* an editor keeps the findings it was last given until it is told they are gone */
}
static void on_save(void) {
    const char *uri = R.uri;
    doc *d = uri ? find_doc(uri) : NULL;
    if (d) { publish_doc(d, 1); queue_compile(d); }
}

static void on_formatting(const char *id) {
    const char *uri = R.uri;
    doc *d = uri ? find_doc(uri) : NULL;
    char err[512], *out, *path;
    lsp_finding *f;
    size_t nf;
    int bad;
    if (!d) { reply(id, "[]"); return; }
    /* a buffer that does not read is left alone, and the reader is told why: Format Document that does nothing, with no reason, is the worst answer */
    path = path_of_uri(d->uri);
    bad = lsp_svc_lint(d->dialect, path, d->text, d->n, &f, &nf, err, sizeof err);
    free(path);
    if (!bad) {
        for (size_t i = 0; i < nf; i++) if (strcmp(f[i].rule, "unmatched-parens") == 0) {
            snprintf(err, sizeof err, "lispfmt cannot format this buffer: %zu:%zu: %s", f[i].line, f[i].col, f[i].msg);
            lsp_svc_free(f, nf); show_message(1, err); reply(id, "[]"); return;
        }
        lsp_svc_free(f, nf);
    }
    if (!(out = lsp_svc_format(d->dialect, d->text, d->n, err, sizeof err))) {
        char m[640]; snprintf(m, sizeof m, "lispfmt cannot format this buffer: %s", err); show_message(1, m); reply(id, "[]"); return;
    }
    if (strlen(out) == d->n && memcmp(out, d->text, d->n) == 0) reply(id, "[]");
    else {
        sb b = { 0 };
        puts_(&b, "[{\"range\":"); put_whole(&b, d->text, d->n); puts_(&b, ",\"newText\":"); put_cstr(&b, out); puts_(&b, "}]");
        reply(id, b.p); free(b.p);
    }
    free(out);
}

/* does a request for the kind `requested' (context.only) want an action of `kind': the same kind, or a prefix on a whole segment */
static int kind_matches(const char *requested, const char *kind) {
    size_t l = strlen(requested);
    return strcmp(requested, kind) == 0 || (strncmp(requested, kind, l) == 0 && kind[l] == '.');
}
static int only_accepts(const char *kind) {
    if (!R.nonly) return 1;       /* no preference: everything */
    for (size_t i = 0; i < R.nonly; i++) if (kind_matches(R.only[i], kind) || kind_matches(kind, R.only[i])) return 1;
    return 0;
}
/* ---- code actions (sift's lsp.scm): the fixes of the findings under the range, then what act.c makes of the tree (extract, inline), the format of the definition
   under the cursor, the imports, and fix-all; `only' filters them by kind ---- */
static void put_action(sb *b, const doc *d, const char *title, const char *kind, const lsp_finding *diag, const act_edit *e, size_t n) {
    if (b->n > 1) put(b, ",", 1);
    puts_(b, "{\"title\":"); put_cstr(b, title); puts_(b, ",\"kind\":"); put_cstr(b, kind);
    if (diag) { puts_(b, ",\"diagnostics\":["); put_diag(b, d, diag); put(b, "]", 1); }
    puts_(b, ",\"edit\":{\"documentChanges\":[{\"textDocument\":{\"uri\":"); put_cstr(b, d->uri);
    if (d->has_version) putf(b, ",\"version\":%ld", d->version);
    puts_(b, "},\"edits\":[");
    for (size_t i = 0; i < n; i++) {
        size_t l0, c0, l1, c1;
        position_of(d->text, e[i].b, &l0, &c0); position_of(d->text, e[i].e, &l1, &c1);
        if (i) put(b, ",", 1);
        puts_(b, "{\"range\":"); put_range(b, l0, c0, l1, c1); puts_(b, ",\"newText\":"); put_cstr(b, e[i].text); put(b, "}", 1);
    }
    puts_(b, "]}]}}");
}
static void put_whole_action(sb *b, const doc *d, const char *title, const char *kind, const char *text) {       /* sift answers a buffer-wide change as one edit of everything */
    act_edit e = { 0, d->n, (char *)text };
    put_action(b, d, title, kind, NULL, &e, 1);
}
static size_t at_of(const char *t, size_t n, lpos p) { return offset_of(t, n, (size_t)p.line, (size_t)p.ch); }
static char *fix_only_unused_imports(const doc *d) {            /* the text with the unused imports gone (free it); NULL if the setting is off */
    char err[512];
    return lsp_svc_flag("optimize-imports") ? lsp_svc_fix_only(d->dialect, d->text, d->n, "unused-import", err, sizeof err) : NULL;
}
static void on_code_action(const char *id) {
    const char *uri = R.uri;
    doc *d = uri ? find_doc(uri) : NULL;
    char err[512], *path, *pruned, *sorted;
    size_t start, end, fb, fe, nact, i;
    int organize;
    lsp_finding *f;
    act_action *act;
    sb b = { 0 };
    if (!d) { reply(id, "[]"); return; }
    start = at_of(d->text, d->n, R.range.s);
    end = at_of(d->text, d->n, R.range.e);
    puts_(&b, "[");
    if (only_accepts("quickfix")) {       /* the findings the range touches, else those on the line of its start; each that has a fix */
        size_t nf, line, touching = 0;
        path = path_of_uri(d->uri);
        if (!lsp_svc_lint(d->dialect, path, d->text, d->n, &f, &nf, err, sizeof err)) {
            position_of(d->text, start, &line, &i);
            for (i = 0; i < nf; i++) touching += finding_offset(d->text, d->n, &f[i]) <= end && finding_end(d, finding_offset(d->text, d->n, &f[i])) >= start;
            for (i = 0; i < nf; i++) {
                size_t o = finding_offset(d->text, d->n, &f[i]);
                char *rep, *title;
                if (touching ? !(o <= end && finding_end(d, o) >= start) : f[i].line - 1 != line) continue;
                if (lsp_svc_quickfix(d->dialect, d->text, d->n, f[i].line, f[i].col, f[i].rule, &fb, &fe, &rep)) continue;
                { act_edit e = { fb, fe, rep }; title = (char *)malloc(strlen(f[i].code) + strlen(f[i].msg) + 16); sprintf(title, "lispfmt %s: %s", f[i].code, f[i].msg); put_action(&b, d, title, "quickfix", &f[i], &e, 1); free(title); }
                free(rep);
            }
            lsp_svc_free(f, nf);
        }
        free(path);
    }
    act_read(d->dialect, d->text, d->n);
    if (only_accepts("refactor.extract")) { nact = act_extract(end, &act); for (i = 0; i < nact; i++) put_action(&b, d, act[i].title, act[i].kind, NULL, act[i].edit, act[i].n); act_free(act, nact); }
    if (only_accepts("refactor.inline")) { nact = act_inline(end, &act); for (i = 0; i < nact; i++) put_action(&b, d, act[i].title, act[i].kind, NULL, act[i].edit, act[i].n); act_free(act, nact); }
    if (only_accepts("refactor.rewrite") && act_top_at(start, &fb, &fe)) {      /* the definition alone, formatted: only a top-level form, only if it reads and changes */
        char *frag = (char *)malloc(fe - fb + 1), *out;
        memcpy(frag, d->text + fb, fe - fb); frag[fe - fb] = 0;
        out = lsp_svc_format(d->dialect, frag, fe - fb, err, sizeof err);
        if (out && strcmp(out, frag)) { act_edit e = { fb, fe, out }; put_action(&b, d, "lispfmt: format this definition", "refactor.rewrite", NULL, &e, 1); }
        free(out); free(frag);
    }
    organize = R.nonly && only_accepts("source.organizeImports");
    pruned = organize || only_accepts("source.optimizeImports.lispfmt") ? fix_only_unused_imports(d) : NULL;
    if (pruned && only_accepts("source.optimizeImports.lispfmt") && strcmp(pruned, d->text)) put_whole_action(&b, d, "lispfmt: optimize imports", "source.optimizeImports.lispfmt", pruned);
    sorted = lsp_svc_flag("sort-imports") ? act_sort_imports() : NULL;
    if (sorted && only_accepts("source.sortImports.lispfmt")) put_whole_action(&b, d, "lispfmt: sort imports", "source.sortImports.lispfmt", sorted);
    free(sorted);
    if (organize) {        /* the standard "organize imports": remove, then sort; asked for by name or by `source' */
        const char *text = pruned ? pruned : d->text;
        act_read(d->dialect, text, strlen(text));
        sorted = lsp_svc_flag("sort-imports") ? act_sort_imports() : NULL;
        if (sorted || pruned) { const char *t = sorted ? sorted : pruned; if (strcmp(t, d->text)) put_whole_action(&b, d, "lispfmt: organize imports", "source.organizeImports", t); }
        free(sorted);
    }
    free(pruned);
    if (only_accepts("source.fixAll.lispfmt")) {
        char *fixed = lsp_svc_fix(d->dialect, d->text, d->n, err, sizeof err);
        if (fixed && strcmp(fixed, d->text)) put_whole_action(&b, d, "lispfmt: fix every safe finding in this buffer", "source.fixAll.lispfmt", fixed);
        free(fixed);
    }
    puts_(&b, "]");
    reply(id, b.p);
    free(b.p);
}

/* ---- navigation: answered from the index of the project (lsindex.c) ---- */
static void put_spant(sb *b, const char *text, ix_span s) { size_t l0, c0, l1, c1; position_of(text, s.b, &l0, &c0); position_of(text, s.e, &l1, &c1); put_range(b, l0, c0, l1, c1); }
static void put_span(sb *b, const ix_file *f, ix_span s) { put_spant(b, f->text, s); }
static void put_loc(sb *b, const ix_file *f, ix_span s) { puts_(b, "{\"uri\":"); put_cstr(b, f->uri); puts_(b, ",\"range\":"); put_span(b, f, s); put(b, "}", 1); }
/* the file of the buffer a request names, and the offset of the position it gives */
static const ix_file *file_of(size_t *off) {
    const char *uri = R.uri;
    const ix_file *f;
    char *path;
    if (!uri) return NULL;
    path = path_of_uri(uri); f = ix_get(path); free(path);
    if (!f || !f->text) return NULL;
    *off = at_of(f->text, f->n, R.pos);
    return f;
}
static void on_definition(const char *id) {
    size_t off, n;
    const ix_file *f = file_of(&off);
    ix_site *s;
    sb b = { 0 };
    n = f ? ix_definitions_at(f, off, &s) : 0;
    put(&b, "[", 1);
    for (size_t i = 0; i < n; i++) { if (i) put(&b, ",", 1); put_loc(&b, s[i].file, s[i].file->defs[s[i].def].name_at); }
    put(&b, "]", 1);
    reply(id, b.p); free(b.p); if (n) free(s);
}
static void put_hits(sb *b, const ix_hit *h, size_t n, int highlight) {
    put(b, "[", 1);
    for (size_t i = 0; i < n; i++) {
        if (i) put(b, ",", 1);
        if (highlight) { puts_(b, "{\"range\":"); put_span(b, h[i].file, h[i].at); pf(b, ",\"kind\":%d}", h[i].decl ? 3 : 2); }
        else put_loc(b, h[i].file, h[i].at);
    }
    put(b, "]", 1);
}
static void on_references(const char *id) {
    size_t off, n = 0;
    const ix_file *f = file_of(&off);
    ix_hit *h = NULL;
    sb b = { 0 };
    if (f) n = ix_references(f, off, !R.no_decl, &h);
    put_hits(&b, h, n, 0);
    reply(id, b.p); free(b.p); free(h);
}
static void on_highlight(const char *id) {
    size_t off, n = 0;
    const ix_file *f = file_of(&off);
    ix_hit *h = NULL;
    sb b = { 0 };
    if (f) n = ix_highlights(f, off, &h);
    put_hits(&b, h, n, 1);
    reply(id, b.p); free(b.p); free(h);
}
static int symbol_kind(int kind) {          /* LSP's SymbolKind */
    static const int k[] = { 12, 12, 6, 13, 14, 5, 23, 26, 4, 2, 12, 13 };    /* function macro method variable constant class struct type package module alias parameter */
    return k[kind];
}
static void detail_of(sb *out, const ix_file *f, const ix_def *d) {      /* the first line of the form, trimmed, at most 120 characters (sift's symbol-detail) */
    size_t s = d->form.b, t = s, chars = 0, q;
    while (t < d->form.e && f->text[t] != '\n') t++;
    while (s < t && (f->text[s] == ' ' || f->text[s] == '\t')) s++;
    while (t > s && strchr(" \t\r", f->text[t - 1])) t--;
    for (q = s; q < t; q++) if (((unsigned char)f->text[q] & 0xC0) != 0x80 && ++chars > 120) break;
    if (q < t) {
        for (q = s, chars = 0; q < t && (((unsigned char)f->text[q] & 0xC0) == 0x80 || ++chars <= 119); q++) ;
        put(out, f->text + s, q - s); puts_(out, "\xe2\x80\xa6");
    } else put(out, f->text + s, t - s);
}
static void put_outline(sb *b, const ix_file *f, size_t i) {          /* one entry, with the definitions written inside it */
    const ix_def *d = &f->defs[i];
    sb det = { 0 };
    detail_of(&det, f, d);
    puts_(b, "{\"name\":"); put_cstr(b, d->name);
    puts_(b, ",\"detail\":"); put_cstr(b, det.p ? det.p : ""); free(det.p);
    pf(b, ",\"kind\":%d,\"range\":", symbol_kind(d->kind)); put_span(b, f, d->form);
    puts_(b, ",\"selectionRange\":"); put_span(b, f, d->name_at);
    puts_(b, ",\"children\":[");
    for (size_t j = i + 1, c = 0; j < f->ndefs && f->defs[j].name_at.b < d->form.e; j++) if (f->defs[j].outline && f->defs[j].scope == (int)i) { if (c++) put(b, ",", 1); put_outline(b, f, j); }
    put(b, "]}", 2);
}
static void on_symbols(const char *id) {
    size_t off;
    const ix_file *f = file_of(&off);
    sb b = { 0 };
    put(&b, "[", 1);
    for (size_t i = 0, c = 0; f && i < f->ndefs; i++) if (f->defs[i].outline && f->defs[i].scope == -1) { if (c++) put(&b, ",", 1); put_outline(&b, f, i); }
    put(&b, "]", 1);
    reply(id, b.p); free(b.p);
}
static void on_workspace_symbol(const char *id) {
    const char *q = R.query;
    ix_site *s;
    size_t n = ix_symbols(q ? q : "", 0, &s);
    sb b = { 0 };
    put(&b, "[", 1);
    for (size_t i = 0; i < n; i++) {
        const ix_def *d = &s[i].file->defs[s[i].def];
        if (i) put(&b, ",", 1);
        puts_(&b, "{\"name\":"); put_cstr(&b, d->name); pf(&b, ",\"kind\":%d,\"location\":", symbol_kind(d->kind)); put_loc(&b, s[i].file, d->name_at); put(&b, "}", 1);
    }
    put(&b, "]", 1);
    reply(id, b.p); free(b.p); if (n) free(s);
}
static void on_prepare_rename(const char *id) {
    size_t off;
    const ix_file *f = file_of(&off);
    ix_span at;
    char *name;
    sb b = { 0 };
    if (!f || !ix_symbol_at(f, off, &at, &name)) { reply(id, "null"); return; }
    puts_(&b, "{\"range\":"); put_span(&b, f, at); puts_(&b, ",\"placeholder\":"); put_cstr(&b, name); put(&b, "}", 1);
    reply(id, b.p); free(b.p); free(name);
}
/* a WorkspaceEdit from the hits (or, for a file rename, the edits), the edits of one file together; `own' is the buffer whose version the edit names */
typedef struct { const char *uri, *src; ix_span at; const char *text; } edit;      /* the file (its uri and the text the span is in), the span, what replaces it */
static void put_workspace_edit(sb *b, const edit *e, size_t n, const doc *own) {
    puts_(b, "{\"documentChanges\":[");
    for (size_t i = 0, c = 0; i < n; i++) {
        int seen = 0;
        for (size_t j = 0; j < i; j++) seen |= !strcmp(e[j].uri, e[i].uri);
        if (seen) continue;
        if (c++) put(b, ",", 1);
        puts_(b, "{\"textDocument\":{\"uri\":"); put_cstr(b, e[i].uri);
        if (own && own->has_version && strcmp(own->uri, e[i].uri) == 0) pf(b, ",\"version\":%ld", own->version);
        puts_(b, "},\"edits\":[");
        for (size_t j = i, k = 0; j < n; j++) if (!strcmp(e[j].uri, e[i].uri)) { if (k++) put(b, ",", 1); puts_(b, "{\"range\":"); put_spant(b, e[j].src, e[j].at); puts_(b, ",\"newText\":"); put_cstr(b, e[j].text); put(b, "}", 1); }
        puts_(b, "]}");
    }
    puts_(b, "]}");
}
static int valid_symbol_name(const char *s) { if (!*s) return 0; for (; *s; s++) if (strchr(" \t\r\n()[]{}\"'`,;|#", *s)) return 0; return 1; }
static void on_rename(const char *id) {
    size_t off, n;
    const ix_file *f = file_of(&off);
    const char *new_name = R.new_name;
    const char *uri = R.uri;
    ix_span at;
    char *name, msg[400];
    ix_hit *h;
    edit *e;
    sb b = { 0 };
    if (!f || !ix_symbol_at(f, off, &at, &name)) { reply(id, "null"); return; }
    free(name);
    if (!new_name || !valid_symbol_name(new_name)) { snprintf(msg, sizeof msg, "lispfmt: `%.200s' is not a name a symbol can have", new_name ? new_name : ""); reply_error(id, -32602, msg); return; }
    n = ix_references(f, off, 1, &h);
    e = (edit *)malloc((n + 1) * sizeof *e);
    for (size_t i = 0; i < n; i++) e[i] = (edit){ h[i].file->uri, h[i].file->text, h[i].at, new_name };
    put_workspace_edit(&b, e, n, uri ? find_doc(uri) : NULL);
    reply(id, b.p); free(b.p); free(e); free(h);
}

/* ---- what an editor asks about a place: hover, completion, signature help, inlay hints (the index answers, lsindex.c; this writes the JSON) ---- */
/* a name a form binds, hovered: the form that binds it (its first line is the detail, as sift's symbol-detail has it) and whether it is a parameter
   (a define or lambda formal) or a variable (a let, do or named-let binder): the nearest enclosing list whose head is a binding form */
static int binder_form(const ix_file *f, const ix_def *d, ix_span *form, int *param) {
    static const char *const params[] = { "define", "define*", "define-public", "define-inlinable", "define-syntax-rule", "lambda", "lambda*", "case-lambda", "defun", "defmacro", "defsubst",
        "cl-defun", "cl-defmacro", "cl-defsubst", "defmethod", "cl-defmethod", "defgeneric", "cl-defgeneric", "named-lambda", "λ", NULL };
    static const char *const vars[] = { "let", "let*", "letrec", "letrec*", "let-values", "let*-values", "do", "do*", "flet", "labels", "macrolet", "cl-flet", "cl-labels", "cl-letf",
        "dolist", "dotimes", "let-syntax", "letrec-syntax", "with-slots", "destructuring-bind", "multiple-value-bind", "pcase-let", "pcase-let*", "if-let", "when-let", "and-let*", NULL };
    size_t *st = (size_t *)malloc((d->name_at.b + 1) * sizeof *st), top = 0;
    int found = 0;
    for (size_t i = 0; i < d->name_at.b; i++) {                 /* the lists open around the name, outermost first */
        char c = f->text[i];
        if (c == '"') { for (i++; i < d->name_at.b && f->text[i] != '"'; i++) if (f->text[i] == '\\') i++; }
        else if (c == ';') { while (i < d->name_at.b && f->text[i] != '\n') i++; }
        else if (c == '#' && f->text[i + 1] == '\\') i += 2;
        else if (c == '(' || c == '[') st[top++] = i;
        else if ((c == ')' || c == ']') && top) top--;
    }
    while (top && !found) {
        size_t a = st[--top], p = a + 1, q, e = a;
        while (p < f->n && strchr(" \t\r\n", f->text[p])) p++;
        for (q = p; q < f->n && !strchr(" \t\r\n()[]\"';", f->text[q]); q++) ;
        for (int k = 0; params[k] && !found; k++) if (strlen(params[k]) == q - p && !memcmp(f->text + p, params[k], q - p)) { *param = 1; found = 1; }
        for (int k = 0; vars[k] && !found; k++) if (strlen(vars[k]) == q - p && !memcmp(f->text + p, vars[k], q - p)) { *param = 0; found = 1; }
        if (found) { int dd = 0; for (e = a; e < f->n; e++) { char c = f->text[e]; if (c == '"') { for (e++; e < f->n && f->text[e] != '"'; e++) if (f->text[e] == '\\') e++; } else if (c == ';') { while (e < f->n && f->text[e] != '\n') e++; } else if (c == '(' || c == '[') dd++; else if ((c == ')' || c == ']') && --dd == 0) { e++; break; } } form->b = a; form->e = e; }
    }
    free(st);
    return found;
}
static void on_hover(const char *id) {
    static const char *const kinds[] = { "function", "macro", "method", "variable", "constant", "class", "struct", "type", "package", "module", "alias", "parameter" };
    static const char *const dialects[] = { "scheme", "racket", "elisp", "cl" };
    size_t off, n = 0;
    const ix_file *f = enabled("hover") ? file_of(&off) : NULL;
    ix_site *s = NULL;
    sb md = { 0 }, b = { 0 };
    if (f) n = ix_definitions_at(f, off, &s);
    if (n) {                                    /* a symbol first: what a jump would land on, with the arity and the words that document it */
        const ix_file *g = s[0].file;
        const ix_def *d = &g->defs[s[0].def];
        char *sum = (d->kind == IX_FUNCTION || d->kind == IX_METHOD) && d->sig ? ix_summary(g, d) : NULL, *doc = ix_docstring(g, d, 1);
        ix_def shown = *d;
        int kind = (int)d->kind, isparam = 1;
        if (d->binding && !d->outline && d->kind == IX_PARAMETER && binder_form(g, d, &shown.form, &isparam)) {
            kind = isparam ? IX_PARAMETER : IX_VARIABLE;
            memset(&shown.doc, 0, sizeof shown.doc);                       /* a name that a form binds is documented as that form is: its docstring, else the comment above it */
            for (size_t k = 0; k < g->ndefs; k++) if (!g->defs[k].binding && g->defs[k].form.b == shown.form.b) { shown.doc = g->defs[k].doc; break; }
            free(doc); doc = ix_docstring(g, &shown, 1);
        }
        pf(&md, "**%s** \xe2\x80\x94 %s\n\n```%s\n", d->name, kinds[kind], dialects[f->dialect]);
        detail_of(&md, g, &shown); puts_(&md, "\n```");
        if (sum) { puts_(&md, "\n\n"); puts_(&md, sum); }
        if (doc) { puts_(&md, "\n\n"); puts_(&md, doc); }
        free(sum); free(doc);
    } else if (f) {                             /* then the rule of the finding under the cursor */
        lsp_finding *fi;
        size_t nf;
        char err[256];
        if (!lsp_svc_lint(f->dialect, f->path, f->text, f->n, &fi, &nf, err, sizeof err)) {
            for (size_t i = 0; i < nf && !md.p; i++) {
                size_t at = finding_offset(f->text, f->n, &fi[i]);
                const char *desc = lsp_svc_describe(fi[i].rule);
                if (at <= off && off <= at + 1) pf(&md, "**lispfmt %s \xe2\x80\x94 %s**\n\n%s\n\n[Rule %s](%s#%s)", fi[i].code, fi[i].rule, desc ? desc : fi[i].msg, fi[i].code, rules_page, fi[i].code);
            }
            lsp_svc_free(fi, nf);
        }
    }
    if (!md.p) { reply(id, "null"); free(s); return; }
    puts_(&b, "{\"contents\":{\"kind\":\"markdown\",\"value\":"); put_cstr(&b, md.p); puts_(&b, "}}");
    reply(id, b.p); free(b.p); free(md.p); free(s);
}
static void on_completion(const char *id) {
    size_t off, n = 0;
    const ix_file *f = enabled("completion") ? file_of(&off) : NULL;
    ix_item *it = NULL;
    sb b = { 0 };
    if (f) n = ix_complete(f, off, &it);
    put(&b, "[", 1);
    for (size_t i = 0; i < n; i++) {
        if (i) put(&b, ",", 1);
        puts_(&b, "{\"label\":"); put_cstr(&b, it[i].name); pf(&b, ",\"kind\":%d,\"sortText\":", it[i].kind); put_cstr(&b, it[i].sort); put(&b, "}", 1);
        free(it[i].name); free(it[i].sort);
    }
    put(&b, "]", 1);
    reply(id, b.p); free(b.p); free(it);
}
static void on_signature(const char *id) {
    size_t off;
    const ix_file *f = file_of(&off);
    ix_sighelp h;
    sb label = { 0 }, params = { 0 }, b = { 0 };
    char *sum, *doc;
    if (!f || !ix_signature_at(f, off, &h)) { reply(id, "null"); return; }
    doc = ix_docstring(h.file, h.def, 0);
    puts_(&b, "{\"signatures\":[");
    for (size_t k = 0; k < ix_nalts(h.def); k++) {                /* one signature for each clause of a case-lambda, else the one */
        ix_def v = ix_alt_view(h.def, k);
        label.p = NULL; label.n = label.cap = 0; params.p = NULL; params.n = params.cap = 0;
        puts_(&label, "("); puts_(&label, v.name);
        for (size_t i = 0; i < v.nparams; i++) {
            char *l = ix_label(h.file, &v, i);
            puts_(&label, " "); puts_(&label, l);
            if (i) put(&params, ",", 1);
            puts_(&params, "{\"label\":"); put_cstr(&params, l); put(&params, "}", 1);
            free(l);
        }
        puts_(&label, ")");
        sum = ix_summary(h.file, &v);
        if (k) put(&b, ",", 1);
        puts_(&b, "{\"label\":"); put_cstr(&b, label.p); puts_(&b, ",\"parameters\":["); puts_(&b, params.p ? params.p : "");
        puts_(&b, "],\"documentation\":{\"kind\":\"markdown\",\"value\":"); put_cstr(&b, doc ? doc : sum);
        puts_(&b, "}}");
        free(label.p); free(params.p); free(sum);
    }
    pf(&b, "],\"activeSignature\":%ld,\"activeParameter\":%ld}", (long)h.alt, (long)h.active);
    reply(id, b.p); free(b.p); free(doc);
}
static void on_inlay(const char *id) {
    size_t off, n = 0, a = 0, z = 0;
    const char *opt = lsp_svc_option("inlay-hints");
    int kinds = !opt ? 1 : (strstr(opt, "parameters") != NULL) | (strstr(opt, "types") != NULL) << 1;
    const ix_file *f = kinds ? file_of(&off) : NULL;
    ix_hint *h = NULL;
    sb b = { 0 };
    if (f) {
        a = at_of(f->text, f->n, R.range.s);
        z = at_of(f->text, f->n, R.range.e);
        n = ix_hints(f, a, z, kinds, &h);
    }
    put(&b, "[", 1);
    for (size_t i = 0; i < n; i++) {
        size_t l, c;
        position_of(f->text, h[i].at, &l, &c);
        if (i) put(&b, ",", 1);
        puts_(&b, "{\"position\":"); put_pos(&b, l, c); puts_(&b, ",\"label\":"); { sb t = { 0 }; pf(&t, " %s ", h[i].label); put_cstr(&b, t.p); free(t.p); }
        pf(&b, ",\"kind\":%d,\"paddingLeft\":false,\"paddingRight\":false}", h[i].kind);
        free(h[i].label);
    }
    put(&b, "]", 1);
    reply(id, b.p); free(b.p); free(h);
}

/* ---- file renames: the module a file names (Scheme) or the feature it provides (Emacs Lisp) is kept in step with its name ---- */
static char *base_of(const char *path, int hyphens) {          /* the file name without the directory, the extension and .gz; with hyphens for underscores */
    const char *s = strrchr(path, '/'), *d;
    char *r;
    size_t n;
    s = s ? s + 1 : path; n = strlen(s);
    if (n > 3 && !strcmp(s + n - 3, ".gz")) n -= 3;
    d = memchr(s, '.', n) ? s + n : s + n;
    for (size_t i = n; i > 0; i--) if (s[i - 1] == '.') { d = s + i - 1; break; }
    if (d < s + n && d > s) n = (size_t)(d - s);
    r = (char *)malloc(n + 1); memcpy(r, s, n); r[n] = 0;
    if (hyphens) for (char *q = r; *q; q++) if (*q == '_') *q = '-';
    return r;
}
static void on_will_rename(const char *id) {
    edit *e = NULL;
    char **keep = NULL;
    size_t n = 0, nall, nkeep = 0;
    sb b = { 0 };
    for (size_t k = 0; k < R.nfiles; k++) {
        const char *ou = R.files[k].old, *nu = R.files[k].new_;
        char *op, *np, *ob, *nb;
        const ix_file *f;
        const char *old_name = NULL;
        if (!ou || !nu) continue;
        op = path_of_uri(ou); np = path_of_uri(nu);
        f = ix_get(op);
        ob = base_of(op, 0);
        nb = base_of(np, f && f->dialect == 0);
        if (f && f->text && f->dialect == 0 && f->lib && strcmp(nb, ob) && f->lib_last.e - f->lib_last.b == strlen(ob) && !memcmp(f->text + f->lib_last.b, ob, strlen(ob))) old_name = f->lib;      /* (define-module (a b)) in b.scm */
        if (f && f->text && f->dialect == 2 && strcmp(f->provide ? f->provide : ob, nb)) old_name = f->provide ? f->provide : ob;                                                                /* (provide 'b) in b.el */
        if (old_name) {
            const ix_file *const *all = ix_files(&nall);
            e = (edit *)realloc(e, (n + 1) * sizeof *e);
            if (f->dialect == 0) e[n++] = (edit){ nu, f->text, f->lib_last, nb };       /* the file's own edit is written against the name it is moving to */
            else if (f->provide) e[n++] = (edit){ nu, f->text, f->provide_at, nb };
            for (size_t i = 0; i < nall; i++)
                for (size_t j = 0; all[i] != f && all[i]->dialect == f->dialect && all[i]->text && strcmp(all[i]->path, np) && j < all[i]->nimports; j++)
                    if (!strcmp(all[i]->imports[j].library, old_name)) { e = (edit *)realloc(e, (n + 1) * sizeof *e); e[n++] = (edit){ all[i]->uri, all[i]->text, all[i]->imports[j].last, nb }; }
        }
        free(op); free(np); free(ob);
        keep = (char **)realloc(keep, (nkeep + 1) * sizeof *keep); keep[nkeep++] = nb;           /* nb is the new text of the edits: kept until the reply is written */
    }
    if (n) { put_workspace_edit(&b, e, n, NULL); reply(id, b.p); free(b.p); } else reply(id, "null");
    for (size_t i = 0; i < nkeep; i++) free(keep[i]);
    free(keep); free(e);
}
static void on_did_rename(void) {
    for (size_t k = 0; k < R.nfiles; k++) {
        const char *ou = R.files[k].old, *nu = R.files[k].new_;
        char *a = ou ? path_of_uri(ou) : NULL, *c = nu ? path_of_uri(nu) : NULL;
        if (a) ix_touch(a);
        if (c) ix_touch(c);
        free(a); free(c);
    }
}
static void on_watched(void) {
    for (size_t k = 0; k < R.nwatched; k++) {
        const char *uri = R.watched[k];
        if (uri && strncmp(uri, "file://", 7) == 0) { char *a = path_of_uri(uri); ix_touch(a); free(a); }
    }
}

/* one message (in R): 1 to stop (an `exit'), else 0 */
static int handle(void) {
    const char *id = R.id;
    pos_reset();
    int request = id != NULL;
    char msg[300];
    if (!R.m) return 0;                                      /* an answer to a request of ours (there are none): nothing to do */
    if (R.m == M_EXIT) return 1;
    if (!started && request && R.m != M_SHUTDOWN && R.m != M_INITIALIZE) { reply_error(id, -32002, "lispfmt: the server has not been initialized"); return 0; }
    switch (R.m) {
    case M_INITIALIZE: on_initialize(id); break;
    case M_INITIALIZED: initialized_ = 1; index_status(); register_watchers(); warm_held = lsp_svc_option("download-sources") && !strcmp(lsp_svc_option("download-sources"), "true"); if (warm_held) stdlib_hold_urls(1); stdlib_report(NULL); log_message(watchers ? "lispfmt: watching the project's Lisp files and its configuration" : "lispfmt: this client does not watch files; a save is the only news I get about the project"); stdlib_report(log_message); start_warm(); if (compiler_sync()) while (warm_fd >= 0) warm_pump(); break;
    case M_SHUTDOWN: shut = 1; reply(id, "null"); break;
    case M_OPEN: on_open(); break;
    case M_CHANGE: on_change(); break;
    case M_CLOSE: on_close(); break;
    case M_SAVE: on_save(); break;
    case M_FORMATTING: on_formatting(id); break;
    case M_CODE_ACTION: on_code_action(id); break;
    case M_DOLLAR: if (request) reply_error(id, -32601, "lispfmt does not answer $/ requests"); break;      /* $/cancelRequest, $/setTrace */
    case M_DEFINITION: on_definition(id); break;
    case M_REFERENCES: on_references(id); break;
    case M_HIGHLIGHT: on_highlight(id); break;
    case M_SYMBOLS: on_symbols(id); break;
    case M_WORKSPACE_SYMBOL: on_workspace_symbol(id); break;
    case M_PREPARE_RENAME: on_prepare_rename(id); break;
    case M_RENAME: on_rename(id); break;
    case M_HOVER: on_hover(id); break;
    case M_COMPLETION: on_completion(id); break;
    case M_SIGNATURE: on_signature(id); break;
    case M_INLAY: on_inlay(id); break;
    case M_WILL_RENAME: on_will_rename(id); break;
    case M_DID_RENAME: on_did_rename(); break;
    case M_WATCHED: on_watched(); break;
    case M_CONFIGURATION: break;                             /* the configuration is read once */
    default: if (request) { snprintf(msg, sizeof msg, "lispfmt does not answer `%.200s'", R.method ? R.method : ""); reply_error(id, -32601, msg); }
    }
    return 0;
}

/* ---- the framing ---- */
/* the input, read by the descriptor so that the loop can also read the compiler that is working: this waits for bytes of the editor and, meanwhile, reads the compiler's output and reports what it said */
static unsigned char ibuf[65536];
static size_t ipos, ilen;
static int ieof;
static int fill(void) {
    while (ipos >= ilen && !ieof) {
        struct pollfd p[3] = { { 0, POLLIN, 0 }, { cjob ? cd_fd(cjob) : -1, POLLIN, 0 }, { warm_fd, POLLIN, 0 } };
        int r = poll(p, 3, cjob ? 1000 : -1);
        ssize_t k;
        if (r < 0 && errno != EINTR) { ieof = 1; break; }
        if (cjob && cd_expired(cjob)) { cd_cancel(cjob); cjob = NULL; free(cjob_uri); free(cjob_text); cjob_uri = cjob_text = NULL; start_next(); continue; }
        if (r <= 0) continue;
        if (cjob && p[1].revents && cd_pump(cjob)) job_done();
        if (warm_fd >= 0 && p[2].revents) warm_pump();
        if (!(p[0].revents & (POLLIN | POLLHUP | POLLERR))) continue;
        k = read(0, ibuf, sizeof ibuf);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) ieof = 1; else { ipos = 0; ilen = (size_t)k; }
    }
    return ipos < ilen;
}
static int in_getc(void) { return fill() ? ibuf[ipos++] : EOF; }
static size_t in_read(char *to, size_t n) { size_t got = 0; while (got < n && fill()) { size_t k = ilen - ipos < n - got ? ilen - ipos : n - got; memcpy(to + got, ibuf + ipos, k); ipos += k; got += k; } return got; }
/* the next message's text (free it), its length in *len; NULL at the end of the input, and, with *bad set, a reason in err when a frame is not one */
static char *read_frame(size_t *len, char *err, size_t errlen, int *bad) {
    long want = -1;
    char line[1024];
    char *body;
    *bad = 0;
    for (;;) {
        size_t k = 0;
        int c;
        while ((c = in_getc()) != EOF && c != '\n') if (k < sizeof line - 1) line[k++] = (char)c;
        if (c == EOF && !k) return NULL;
        while (k && line[k - 1] == '\r') k--;
        line[k] = 0;
        if (!k) {
            if (want < 0) { *bad = 1; snprintf(err, errlen, "a message without a Content-Length"); return NULL; }
            break;
        }
        if (strncasecmp(line, "Content-Length:", 15) == 0) want = strtol(line + 15, NULL, 10);
        if (c == EOF) return NULL;
    }
    if (want < 0 || want > (64L << 20)) { *bad = 1; snprintf(err, errlen, "a Content-Length that is not one"); return NULL; }
    body = (char *)malloc((size_t)want + 1);
    { size_t got = in_read(body, (size_t)want);
      if (got < (size_t)want) { *bad = 2; snprintf(err, errlen, "the message was %ld bytes long and %zu arrived", want, got); free(body); return NULL; } }
    body[want] = 0;
    *len = (size_t)want;
    return body;
}

/* the server, until the editor says `exit' (0 after a `shutdown', 1 without one) or the input ends (0) */
int lispfmt_lsp(void) {
    for (;;) {
        char err[512];
        size_t len;
        int bad;
        char *body = read_frame(&len, err, sizeof err, &bad);
        int stop;
        if (!body) {
            stop_compiler();
            if (!bad) return 0;
            if (bad == 2) { reply_error(NULL, -32700, err); return 0; }
            reply_error(NULL, -32700, err);
            continue;
        }
        bad = read_json(body, len, err, sizeof err);
        free(body);
        if (bad) { char msg[600]; snprintf(msg, sizeof msg, "the message is not JSON: %s", err); reply_error(NULL, -32700, msg); continue; }
        stop = handle();
        req_free();
        if (stop) { stop_compiler(); return shut ? 0 : 1; }
    }
}
