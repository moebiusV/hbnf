/* lsp.c -- `lispfmt lsp': a language server on standard input and output, the subset of the Language Server Protocol that sift's server (src/sift/lsp.scm)
   speaks for what lispfmt does: the findings of the linters as diagnostics, the formatter as textDocument/formatting, and fix-all as a code action.
   The framing (`Content-Length: N', a blank line, the JSON) is read here; the JSON of each message is READ by the parser generated from
   grammar/lsp-json.hbnf, which calls lsp_json_event as it reads (the tree of the message is built from those calls); the JSON that is written is plain C.
   Documents are kept whole and replaced whole (sift's `change: 1'), though an incremental change is understood too; positions are UTF-16, as the protocol says. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "lsp.h"

int lsp_json_parse(const char *text, size_t len, char *err, size_t errlen);   /* generated/lsp-json.c (compiled as lsp-json.o, with its own parse_text names) */

/* ---- the tree of a message ---- */
typedef struct jn {
    char type;                        /* o object, a array, s string, n number, t true, f false, z null */
    char *s;                          /* a string, decoded (NUL-terminated; the length is in slen) */
    size_t slen;
    double num;
    struct jn **kid;                  /* the members of an object (with key) or the elements of an array */
    char **key;
    size_t n, cap;
} jn;

static void jn_free(jn *j) {
    if (!j) return;
    for (size_t i = 0; i < j->n; i++) { jn_free(j->kid[i]); if (j->key) free(j->key[i]); }
    free(j->kid); free(j->key); free(j->s); free(j);
}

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

/* the builder: the grammar calls lsp_json_event, which makes the nodes */
static jn *b_root, *b_stack[512];
static int b_depth;
static char *b_key;
static int b_overflow;

static jn *node(char type) { jn *j = (jn *)calloc(1, sizeof *j); j->type = type; return j; }
static void attach(jn *v) {
    jn *top;
    if (!b_depth) { if (!b_root) b_root = v; else jn_free(v); return; }
    top = b_stack[b_depth - 1];
    if (top->n == top->cap) {
        top->cap = top->cap ? top->cap * 2 : 4;
        top->kid = (jn **)realloc(top->kid, top->cap * sizeof *top->kid);
        top->key = (char **)realloc(top->key, top->cap * sizeof *top->key);
    }
    top->kid[top->n] = v;
    top->key[top->n++] = top->type == 'o' ? b_key : NULL;
    b_key = NULL;
}
void lsp_json_event(int kind, const char *t, size_t len) {
    jn *v;
    switch (kind) {
    case '{': case '[':
        v = node(kind == '{' ? 'o' : 'a');
        attach(v);
        if (b_depth == 512) { b_overflow = 1; return; }
        b_stack[b_depth++] = v;
        break;
    case '}': case ']': if (b_depth) b_depth--; break;
    case 'k': free(b_key); { size_t l; b_key = unquote(t, len, &l); } break;
    case 's': v = node('s'); v->s = unquote(t, len, &v->slen); attach(v); break;
    case 'n': { char tmp[64]; size_t l = len < 63 ? len : 63; memcpy(tmp, t, l); tmp[l] = 0; v = node('n'); v->num = strtod(tmp, NULL); attach(v); break; }
    case 't': case 'f': case 'z': attach(node((char)kind)); break;
    }
}

/* the tree of one message (free it with jn_free), or NULL with the reason in err */
static jn *read_json(const char *text, size_t len, char *err, size_t errlen) {
    jn *r;
    b_root = NULL; b_depth = 0; b_key = NULL; b_overflow = 0;
    if (lsp_json_parse(text, len, err, errlen)) { jn_free(b_root); free(b_key); b_root = NULL; return NULL; }
    if (b_overflow) { snprintf(err, errlen, "the JSON is nested too deeply"); jn_free(b_root); free(b_key); b_root = NULL; return NULL; }
    r = b_root; b_root = NULL; free(b_key); b_key = NULL;
    return r;
}

static jn *ref(const jn *o, const char *key) {
    if (!o || o->type != 'o') return NULL;
    for (size_t i = 0; i < o->n; i++) if (strcmp(o->key[i], key) == 0) return o->kid[i];
    return NULL;
}
static const char *str_of(const jn *j) { return j && j->type == 's' ? j->s : NULL; }
static int is_number(const jn *j) { return j && j->type == 'n'; }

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
static void put_node(sb *b, const jn *j) {          /* a value written again (the id of a request is answered as it came) */
    char t[64];
    if (!j) { puts_(b, "null"); return; }
    switch (j->type) {
    case 's': put_str(b, j->s, j->slen); break;
    case 'n': if (j->num == (double)(long)j->num) putf(b, "%ld", (long)j->num); else { snprintf(t, sizeof t, "%.17g", j->num); puts_(b, t); } break;
    case 't': puts_(b, "true"); break;
    case 'f': puts_(b, "false"); break;
    case 'z': puts_(b, "null"); break;
    default:
        put(b, j->type == 'o' ? "{" : "[", 1);
        for (size_t i = 0; i < j->n; i++) { if (i) put(b, ",", 1); if (j->type == 'o') { put_cstr(b, j->key[i]); put(b, ":", 1); } put_node(b, j->kid[i]); }
        put(b, j->type == 'o' ? "}" : "]", 1);
    }
}

static void send_body(const sb *b) {
    printf("Content-Length: %zu\r\n\r\n", b->n);
    fwrite(b->p, 1, b->n, stdout);
    fflush(stdout);
}
/* a response: id is the node of the request (NULL: null); body is the JSON of the result (or, with error set, of the error) */
static void reply(const jn *id, const char *result) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"id\":"); put_node(&b, id); puts_(&b, ",\"result\":"); puts_(&b, result); put(&b, "}", 1);
    send_body(&b); free(b.p);
}
static void reply_error(const jn *id, int code, const char *message) {
    sb b = { 0 };
    puts_(&b, "{\"jsonrpc\":\"2.0\",\"id\":"); put_node(&b, id); putf(&b, ",\"error\":{\"code\":%ld,\"message\":", code); put_cstr(&b, message); puts_(&b, "}}");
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
static size_t line_start(const char *t, size_t n, size_t line) {
    size_t i = 0;
    while (line-- > 0) { const char *e = memchr(t + i, '\n', n - i); if (!e) return n; i = (size_t)(e - t) + 1; }
    return i;
}
/* the offset of a position (line, UTF-16 column), clamped to the line */
static size_t offset_of(const char *t, size_t n, size_t line, size_t col) {
    size_t i = line_start(t, n, line), u = 0;
    while (i < n && t[i] != '\n' && u < col) { size_t l = u8len((unsigned char)t[i]); u += l == 4 ? 2 : 1; i += l; }
    return i > n ? n : i;
}
static void position_of(const char *t, size_t off, size_t *line, size_t *col) {
    size_t i = 0;
    *line = 0; *col = 0;
    while (i < off) {
        if (t[i] == '\n') { (*line)++; *col = 0; i++; }
        else { size_t l = u8len((unsigned char)t[i]); *col += l == 4 ? 2 : 1; i += l; }
    }
}
static void put_pos(sb *b, size_t line, size_t col) { putf(b, "{\"line\":%ld", (long)line); putf(b, ",\"character\":%ld}", (long)col); }
static void put_range(sb *b, size_t l0, size_t c0, size_t l1, size_t c1) { puts_(b, "{\"start\":"); put_pos(b, l0, c0); puts_(b, ",\"end\":"); put_pos(b, l1, c1); put(b, "}", 1); }
static void put_whole(sb *b, const char *t, size_t n) { size_t l, c; position_of(t, n, &l, &c); put_range(b, 0, 0, l, c); }

/* ---- documents ---- */
typedef struct { char *uri, *text, *published; size_t n; long version; int has_version, dialect; } doc;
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
    for (i = 0; i < nf; i++) {
        size_t ls = line_start(d->text, d->n, f[i].line - 1), off = ls, k, l0, c0, l1, c1;
        for (k = 1; k < f[i].col && off < d->n && d->text[off] != '\n'; k++) off += u8len((unsigned char)d->text[off]);
        if (off > d->n) off = d->n;
        position_of(d->text, off, &l0, &c0);
        if (off < d->n) position_of(d->text, off + u8len((unsigned char)d->text[off]) > d->n ? d->n : off + u8len((unsigned char)d->text[off]), &l1, &c1);
        else { l1 = l0; c1 = c0; }
        if (i) put(&b, ",", 1);
        puts_(&b, "{\"range\":"); put_range(&b, l0, c0, l1, c1);
        putf(&b, ",\"severity\":%ld,\"code\":", f[i].severity == 2 ? 1 : f[i].severity == 1 ? 2 : 3); put_cstr(&b, f[i].code);
        puts_(&b, ",\"codeDescription\":{\"href\":"); { sb h = { 0 }; puts_(&h, rules_page); put(&h, "#", 1); puts_(&h, f[i].code); put_cstr(&b, h.p); free(h.p); }
        puts_(&b, "},\"source\":\"lispfmt\",\"message\":"); put_cstr(&b, f[i].msg); put(&b, "}", 1);
    }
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
static int started, initialized_, shut;

static void on_initialize(const jn *id) {
    lsp_svc_init();
    reply(id,
        "{\"capabilities\":{\"textDocumentSync\":{\"openClose\":true,\"change\":1,\"save\":{\"includeText\":false}},"
        "\"documentFormattingProvider\":true,"
        "\"codeActionProvider\":{\"codeActionKinds\":[\"source.fixAll\",\"source.fixAll.lispfmt\"],\"resolveProvider\":false},"
        "\"positionEncoding\":\"utf-16\"},"
        "\"serverInfo\":{\"name\":\"lispfmt\",\"version\":\"0.1\"}}");
    started = 1;
}

static int dialect_for(const char *language, const char *uri, const char *text, size_t n) {
    char *path = path_of_uri(uri);
    int d = lsp_svc_dialect(language, path, text, n);
    free(path);
    return d < 0 ? 0 : d;           /* sift's last answer: a buffer it cannot place is Scheme */
}

static void on_open(const jn *p) {
    const jn *item = ref(p, "textDocument");
    const char *uri = str_of(ref(item, "uri")), *text = str_of(ref(item, "text")), *lang = str_of(ref(item, "languageId"));
    const jn *ver = ref(item, "version");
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
    d->has_version = is_number(ver); d->version = d->has_version ? (long)ver->num : 0;
    d->dialect = dialect_for(lang, uri, d->text, d->n);
    free(d->published); d->published = NULL;
    { static const char *const names[4] = { "scheme", "racket", "elisp", "cl" }; snprintf(msg, sizeof msg, "lispfmt: opened %s as %s", uri, names[d->dialect]); log_message(msg); }
    publish_doc(d, 1);
}
static void on_change(const jn *p) {
    const jn *td = ref(p, "textDocument"), *changes = ref(p, "contentChanges"), *ver = ref(td, "version");
    const char *uri = str_of(ref(td, "uri"));
    doc *d = uri ? find_doc(uri) : NULL;
    if (!d || !changes || changes->type != 'a') return;
    for (size_t i = 0; i < changes->n; i++) {
        const jn *c = changes->kid[i], *range = ref(c, "range");
        const char *text = str_of(ref(c, "text"));
        if (!text) continue;
        if (!range) { set_text(d, text, strlen(text)); continue; }
        {   /* an incremental change: the range is replaced */
            const jn *s = ref(range, "start"), *e = ref(range, "end");
            size_t a = offset_of(d->text, d->n, is_number(ref(s, "line")) ? (size_t)ref(s, "line")->num : 0, is_number(ref(s, "character")) ? (size_t)ref(s, "character")->num : 0);
            size_t z = offset_of(d->text, d->n, is_number(ref(e, "line")) ? (size_t)ref(e, "line")->num : 0, is_number(ref(e, "character")) ? (size_t)ref(e, "character")->num : 0), tl = strlen(text);
            char *r;
            if (a > z) { size_t t = a; a = z; z = t; }
            r = (char *)malloc(d->n - (z - a) + tl + 1);
            memcpy(r, d->text, a); memcpy(r + a, text, tl); memcpy(r + a + tl, d->text + z, d->n - z); r[d->n - (z - a) + tl] = 0;
            free(d->text); d->text = r; d->n = strlen(r);
        }
    }
    d->has_version = is_number(ver); d->version = d->has_version ? (long)ver->num : 0;
    publish_doc(d, 0);
}
static void on_close(const jn *p) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
    doc *d = uri ? find_doc(uri) : NULL;
    if (!uri) return;
    if (d) { free(d->uri); free(d->text); free(d->published); *d = docs[--ndocs]; }
    publish(uri, 0, 0, "[]");        /* an editor keeps the findings it was last given until it is told they are gone */
}
static void on_save(const jn *p) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
    doc *d = uri ? find_doc(uri) : NULL;
    if (d) publish_doc(d, 1);
}

static void on_formatting(const jn *id, const jn *p) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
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
static int only_accepts(const jn *only, const char *kind) {
    if (!only || only->type != 'a' || !only->n) return 1;       /* no preference: everything */
    for (size_t i = 0; i < only->n; i++) { const char *r = str_of(only->kid[i]); if (r && (kind_matches(r, kind) || kind_matches(kind, r))) return 1; }
    return 0;
}
static void on_code_action(const jn *id, const jn *p) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
    doc *d = uri ? find_doc(uri) : NULL;
    char err[512], *fixed;
    sb b = { 0 };
    if (!d || !only_accepts(ref(ref(p, "context"), "only"), "source.fixAll.lispfmt")) { reply(id, "[]"); return; }
    fixed = lsp_svc_fix(d->dialect, d->text, d->n, err, sizeof err);
    if (!fixed || strcmp(fixed, d->text) == 0) { free(fixed); reply(id, "[]"); return; }
    puts_(&b, "[{\"title\":\"lispfmt: fix every safe finding in this buffer\",\"kind\":\"source.fixAll.lispfmt\",\"edit\":{\"documentChanges\":[{\"textDocument\":{\"uri\":");
    put_cstr(&b, d->uri);
    if (d->has_version) putf(&b, ",\"version\":%ld", d->version);
    puts_(&b, "},\"edits\":[{\"range\":"); put_whole(&b, d->text, d->n); puts_(&b, ",\"newText\":"); put_cstr(&b, fixed); puts_(&b, "}]}]}}]");
    reply(id, b.p);
    free(b.p); free(fixed);
}

/* one message: 1 to stop (an `exit'), else 0 */
static int handle(const jn *m) {
    const jn *idn = ref(m, "id"), *p = ref(m, "params");
    const char *method = str_of(ref(m, "method"));
    int request = idn != NULL;
    char msg[300];
    if (!method) return 0;                                   /* an answer to a request of ours (there are none): nothing to do */
    if (strcmp(method, "exit") == 0) return 1;
    if (!started && request && strcmp(method, "shutdown") != 0 && strcmp(method, "initialize") != 0) { reply_error(idn, -32002, "lispfmt: the server has not been initialized"); return 0; }
    if (strcmp(method, "initialize") == 0) on_initialize(idn);
    else if (strcmp(method, "initialized") == 0) initialized_ = 1;
    else if (strcmp(method, "shutdown") == 0) { shut = 1; reply(idn, "null"); }
    else if (strcmp(method, "textDocument/didOpen") == 0) on_open(p);
    else if (strcmp(method, "textDocument/didChange") == 0) on_change(p);
    else if (strcmp(method, "textDocument/didClose") == 0) on_close(p);
    else if (strcmp(method, "textDocument/didSave") == 0) on_save(p);
    else if (strcmp(method, "textDocument/formatting") == 0) on_formatting(idn, p);
    else if (strcmp(method, "textDocument/codeAction") == 0) on_code_action(idn, p);
    else if (strncmp(method, "$/", 2) == 0) { if (request) reply_error(idn, -32601, "lispfmt does not answer $/ requests"); }      /* $/cancelRequest, $/setTrace */
    else if (strcmp(method, "workspace/didChangeConfiguration") == 0 || strcmp(method, "workspace/didChangeWatchedFiles") == 0) { }  /* the configuration is read once */
    else if (request) { snprintf(msg, sizeof msg, "lispfmt does not answer `%.200s'", method); reply_error(idn, -32601, msg); }
    return 0;
}

/* ---- the framing ---- */
/* the next message's text (free it), its length in *len; NULL at the end of the input, and, with *bad set, a reason in err when a frame is not one */
static char *read_frame(size_t *len, char *err, size_t errlen, int *bad) {
    long want = -1;
    char line[1024];
    char *body;
    *bad = 0;
    for (;;) {
        size_t k = 0;
        int c;
        while ((c = getchar()) != EOF && c != '\n') if (k < sizeof line - 1) line[k++] = (char)c;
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
    { size_t got = fread(body, 1, (size_t)want, stdin);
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
        jn *m;
        int stop;
        if (!body) {
            if (!bad) return 0;
            if (bad == 2) { reply_error(NULL, -32700, err); return 0; }
            reply_error(NULL, -32700, err);
            continue;
        }
        m = read_json(body, len, err, sizeof err);
        free(body);
        if (!m) { char msg[600]; snprintf(msg, sizeof msg, "the message is not JSON: %s", err); reply_error(NULL, -32700, msg); continue; }
        stop = m->type == 'o' ? handle(m) : 0;
        jn_free(m);
        if (stop) return shut ? 0 : 1;
    }
}
