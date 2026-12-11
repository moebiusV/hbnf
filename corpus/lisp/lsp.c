/* lsp.c -- `lispfmt lsp': a language server on standard input and output, the subset of the Language Server Protocol that sift's server (src/sift/lsp.scm)
   speaks for what lispfmt does: the findings of the linters as diagnostics, the formatter as textDocument/formatting, and fix-all as a code action.
   The framing (`Content-Length: N', a blank line, the JSON) is read here; the JSON of each message is READ by the parser generated from
   grammar/lsp-json.hbnf, which calls lsp_json_event as it reads (the tree of the message is built from those calls); the JSON that is written is plain C.
   The navigation (definition, references, highlights, symbols, rename and the file renames) is answered from the index of the project (lsindex.c).
   Documents are kept whole and replaced whole (sift's `change: 1'), though an incremental change is understood too; positions are UTF-16, as the protocol says. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdarg.h>
#include "lsp.h"
#include "lsindex.h"
#include "act.h"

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
static void pf(sb *b, const char *fmt, ...) {            /* printf into the buffer */
    va_list a;
    char tmp[512], *big = NULL;
    int n;
    va_start(a, fmt); n = vsnprintf(tmp, sizeof tmp, fmt, a); va_end(a);
    if (n >= (int)sizeof tmp) { big = (char *)malloc((size_t)n + 1); va_start(a, fmt); vsnprintf(big, (size_t)n + 1, fmt, a); va_end(a); }
    put(b, big ? big : tmp, (size_t)n); free(big);
}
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
static size_t finding_offset(const char *t, size_t n, const lsp_finding *f) {           /* where a finding is: its line and its column in characters */
    size_t off = line_start(t, n, f->line - 1);
    for (size_t k = 1; k < f->col && off < n && t[off] != '\n'; k++) off += u8len((unsigned char)t[off]);
    return off > n ? n : off;
}
static size_t finding_end(const doc *d, size_t off) { return off < d->n ? (off + u8len((unsigned char)d->text[off]) > d->n ? d->n : off + u8len((unsigned char)d->text[off])) : off; }
/* one finding as a diagnostic: the character it starts at */
static void put_diag(sb *b, const doc *d, const lsp_finding *f) {
    size_t off = finding_offset(d->text, d->n, f), l0, c0, l1, c1;
    position_of(d->text, off, &l0, &c0); position_of(d->text, finding_end(d, off), &l1, &c1);
    puts_(b, "{\"range\":"); put_range(b, l0, c0, l1, c1);
    putf(b, ",\"severity\":%ld,\"code\":", f->severity == 2 ? 1 : f->severity == 1 ? 2 : 3); put_cstr(b, f->code);
    puts_(b, ",\"codeDescription\":{\"href\":"); { sb h = { 0 }; puts_(&h, rules_page); put(&h, "#", 1); puts_(&h, f->code); put_cstr(b, h.p); free(h.p); }
    puts_(b, "},\"source\":\"lispfmt\",\"message\":"); put_cstr(b, f->msg); put(b, "}", 1);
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

static int watchers;       /* the client registers file watchers when asked */
/* the extensions of the four languages, as the file operations and the watchers name the files */
static const char *const extensions[] = { ".scm", ".ss", ".sld", ".sls", ".sps", ".rkt", ".rktd", ".rktl", ".el", ".lisp", ".cl", ".asd", ".lsp", ".system" };
static void put_filters(sb *b) {
    put(b, "[", 1);
    for (size_t i = 0; i < 2 * sizeof extensions / sizeof *extensions; i++)
        pf(b, "%s{\"scheme\":\"file\",\"pattern\":{\"glob\":\"**/*%s%s\"}}", i ? "," : "", extensions[i % (sizeof extensions / sizeof *extensions)], i >= sizeof extensions / sizeof *extensions ? ".gz" : "");
    put(b, "]", 1);
}
static void on_initialize(const jn *id, const jn *p) {
    const jn *folders = ref(p, "workspaceFolders"), *first = folders && folders->type == 'a' && folders->n ? folders->kid[0] : NULL;
    const char *uri = str_of(ref(first, "uri")), *path = str_of(ref(p, "rootPath"));
    sb b = { 0 };
    lsp_svc_init();
    if (!uri) uri = str_of(ref(p, "rootUri"));
    if (uri && strncmp(uri, "file://", 7) == 0) { char *r = path_of_uri(uri); ix_root(r); free(r); } else ix_root(path);
    watchers = ref(ref(ref(ref(p, "capabilities"), "workspace"), "didChangeWatchedFiles"), "dynamicRegistration") && ref(ref(ref(ref(p, "capabilities"), "workspace"), "didChangeWatchedFiles"), "dynamicRegistration")->type == 't';
    pf(&b, "{\"capabilities\":{\"textDocumentSync\":{\"openClose\":true,\"change\":1,\"save\":{\"includeText\":false}},"
        "\"documentFormattingProvider\":true,"
        "\"codeActionProvider\":{\"codeActionKinds\":[\"quickfix\",\"refactor.extract\",\"refactor.inline\",\"refactor.rewrite\",\"source.fixAll\",\"source.fixAll.lispfmt\",\"source.organizeImports\",\"source.optimizeImports.lispfmt\",\"source.sortImports.lispfmt\"],\"resolveProvider\":false},"
        "\"definitionProvider\":true,\"referencesProvider\":true,\"documentHighlightProvider\":true,\"documentSymbolProvider\":true,\"workspaceSymbolProvider\":true,"
        "\"renameProvider\":{\"prepareProvider\":true},\"positionEncoding\":\"utf-16\","
        "\"hoverProvider\":true,\"inlayHintProvider\":{\"resolveProvider\":false},\"completionProvider\":{\"resolveProvider\":false,\"triggerCharacters\":[\"#\",\":\"]},"
        "\"signatureHelpProvider\":{\"triggerCharacters\":[\" \",\"(\"],\"retriggerCharacters\":[\" \"]},"
        "\"workspace\":{\"fileOperations\":{\"willRename\":{\"filters\":");
    put_filters(&b);
    puts_(&b, "},\"didRename\":{\"filters\":"); put_filters(&b);
    puts_(&b, "}}}},\"serverInfo\":{\"name\":\"lispfmt\",\"version\":\"0.1\"}}");
    reply(id, b.p); free(b.p);
    started = 1;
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

static void index_doc(const doc *d) { char *pa = path_of_uri(d->uri); ix_set(pa, d->text, d->n, d->dialect, d->uri); free(pa); }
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
    index_doc(d);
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
    index_doc(d);
    publish_doc(d, 0);
}
static void on_close(const jn *p) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
    doc *d = uri ? find_doc(uri) : NULL;
    if (!uri) return;
    if (d) { char *pa = path_of_uri(uri); ix_close(pa); free(pa); free(d->uri); free(d->text); free(d->published); *d = docs[--ndocs]; }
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
static size_t number_of(const jn *j) { return is_number(j) ? (size_t)j->num : 0; }
static char *fix_only_unused_imports(const doc *d) {            /* the text with the unused imports gone (free it); NULL if the setting is off */
    char err[512];
    return lsp_svc_flag("optimize-imports") ? lsp_svc_fix_only(d->dialect, d->text, d->n, "unused-import", err, sizeof err) : NULL;
}
static void on_code_action(const jn *id, const jn *p) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
    const jn *only = ref(ref(p, "context"), "only"), *r = ref(p, "range");
    doc *d = uri ? find_doc(uri) : NULL;
    char err[512], *path, *pruned, *sorted;
    size_t start, end, fb, fe, nact, i;
    int organize;
    lsp_finding *f;
    act_action *act;
    sb b = { 0 };
    if (!d) { reply(id, "[]"); return; }
    start = offset_of(d->text, d->n, number_of(ref(ref(r, "start"), "line")), number_of(ref(ref(r, "start"), "character")));
    end = offset_of(d->text, d->n, number_of(ref(ref(r, "end"), "line")), number_of(ref(ref(r, "end"), "character")));
    puts_(&b, "[");
    if (only_accepts(only, "quickfix")) {       /* the findings the range touches, else those on the line of its start; each that has a fix */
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
    if (only_accepts(only, "refactor.extract")) { nact = act_extract(end, &act); for (i = 0; i < nact; i++) put_action(&b, d, act[i].title, act[i].kind, NULL, act[i].edit, act[i].n); act_free(act, nact); }
    if (only_accepts(only, "refactor.inline")) { nact = act_inline(end, &act); for (i = 0; i < nact; i++) put_action(&b, d, act[i].title, act[i].kind, NULL, act[i].edit, act[i].n); act_free(act, nact); }
    if (only_accepts(only, "refactor.rewrite") && act_top_at(start, &fb, &fe)) {      /* the definition alone, formatted: only a top-level form, only if it reads and changes */
        char *frag = (char *)malloc(fe - fb + 1), *out;
        memcpy(frag, d->text + fb, fe - fb); frag[fe - fb] = 0;
        out = lsp_svc_format(d->dialect, frag, fe - fb, err, sizeof err);
        if (out && strcmp(out, frag)) { act_edit e = { fb, fe, out }; put_action(&b, d, "lispfmt: format this definition", "refactor.rewrite", NULL, &e, 1); }
        free(out); free(frag);
    }
    organize = only && only->type == 'a' && only->n && only_accepts(only, "source.organizeImports");
    pruned = organize || only_accepts(only, "source.optimizeImports.lispfmt") ? fix_only_unused_imports(d) : NULL;
    if (pruned && only_accepts(only, "source.optimizeImports.lispfmt") && strcmp(pruned, d->text)) put_whole_action(&b, d, "lispfmt: optimize imports", "source.optimizeImports.lispfmt", pruned);
    sorted = lsp_svc_flag("sort-imports") ? act_sort_imports() : NULL;
    if (sorted && only_accepts(only, "source.sortImports.lispfmt")) put_whole_action(&b, d, "lispfmt: sort imports", "source.sortImports.lispfmt", sorted);
    free(sorted);
    if (organize) {        /* the standard "organize imports": remove, then sort; asked for by name or by `source' */
        const char *text = pruned ? pruned : d->text;
        act_read(d->dialect, text, strlen(text));
        sorted = lsp_svc_flag("sort-imports") ? act_sort_imports() : NULL;
        if (sorted || pruned) { const char *t = sorted ? sorted : pruned; if (strcmp(t, d->text)) put_whole_action(&b, d, "lispfmt: organize imports", "source.organizeImports", t); }
        free(sorted);
    }
    free(pruned);
    if (only_accepts(only, "source.fixAll.lispfmt")) {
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
static const ix_file *file_of(const jn *p, size_t *off) {
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
    const jn *pos = ref(p, "position");
    const ix_file *f;
    char *path;
    if (!uri) return NULL;
    path = path_of_uri(uri); f = ix_get(path); free(path);
    if (!f || !f->text) return NULL;
    *off = offset_of(f->text, f->n, is_number(ref(pos, "line")) ? (size_t)ref(pos, "line")->num : 0, is_number(ref(pos, "character")) ? (size_t)ref(pos, "character")->num : 0);
    return f;
}
static void on_definition(const jn *id, const jn *p) {
    size_t off, n;
    const ix_file *f = file_of(p, &off);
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
static void on_references(const jn *id, const jn *p) {
    size_t off, n = 0;
    const ix_file *f = file_of(p, &off);
    const jn *inc = ref(ref(p, "context"), "includeDeclaration");
    ix_hit *h = NULL;
    sb b = { 0 };
    if (f) n = ix_references(f, off, !inc || inc->type != 'f', &h);
    put_hits(&b, h, n, 0);
    reply(id, b.p); free(b.p); free(h);
}
static void on_highlight(const jn *id, const jn *p) {
    size_t off, n = 0;
    const ix_file *f = file_of(p, &off);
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
    for (size_t j = 0, c = 0; j < f->ndefs; j++) if (f->defs[j].outline && f->defs[j].scope == (int)i) { if (c++) put(b, ",", 1); put_outline(b, f, j); }
    put(b, "]}", 2);
}
static void on_symbols(const jn *id, const jn *p) {
    size_t off;
    const ix_file *f = file_of(p, &off);
    sb b = { 0 };
    put(&b, "[", 1);
    for (size_t i = 0, c = 0; f && i < f->ndefs; i++) if (f->defs[i].outline && f->defs[i].scope == -1) { if (c++) put(&b, ",", 1); put_outline(&b, f, i); }
    put(&b, "]", 1);
    reply(id, b.p); free(b.p);
}
static void on_workspace_symbol(const jn *id, const jn *p) {
    const char *q = str_of(ref(p, "query"));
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
static void on_prepare_rename(const jn *id, const jn *p) {
    size_t off;
    const ix_file *f = file_of(p, &off);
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
static void on_rename(const jn *id, const jn *p) {
    size_t off, n;
    const ix_file *f = file_of(p, &off);
    const char *new_name = str_of(ref(p, "newName"));
    const char *uri = str_of(ref(ref(p, "textDocument"), "uri"));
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
static int enabled(const char *key) { const char *v = lsp_svc_option(key); return !v || (strcmp(v, "false") && strcmp(v, "no") && strcmp(v, "off")); }
static void on_hover(const jn *id, const jn *p) {
    static const char *const kinds[] = { "function", "macro", "method", "variable", "constant", "class", "struct", "type", "package", "module", "alias", "parameter" };
    static const char *const dialects[] = { "scheme", "racket", "elisp", "cl" };
    size_t off, n = 0;
    const ix_file *f = enabled("hover") ? file_of(p, &off) : NULL;
    ix_site *s = NULL;
    sb md = { 0 }, b = { 0 };
    if (f) n = ix_definitions_at(f, off, &s);
    if (n) {                                    /* a symbol first: what a jump would land on, with the arity and the words that document it */
        const ix_file *g = s[0].file;
        const ix_def *d = &g->defs[s[0].def];
        char *sum = (d->kind == IX_FUNCTION || d->kind == IX_METHOD) && d->sig ? ix_summary(g, d) : NULL, *doc = ix_docstring(g, d, 1);
        pf(&md, "**%s** \xe2\x80\x94 %s\n\n```%s\n", d->name, kinds[d->kind], dialects[f->dialect]);
        detail_of(&md, g, d); puts_(&md, "\n```");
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
static void on_completion(const jn *id, const jn *p) {
    size_t off, n = 0;
    const ix_file *f = enabled("completion") ? file_of(p, &off) : NULL;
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
static void on_signature(const jn *id, const jn *p) {
    size_t off;
    const ix_file *f = file_of(p, &off);
    ix_sighelp h;
    sb label = { 0 }, params = { 0 }, b = { 0 };
    char *sum, *doc;
    if (!f || !ix_signature_at(f, off, &h)) { reply(id, "null"); return; }
    puts_(&label, "("); puts_(&label, h.def->name);
    for (size_t i = 0; i < h.def->nparams; i++) {
        char *l = ix_label(h.file, h.def, i);
        puts_(&label, " "); puts_(&label, l);
        if (i) put(&params, ",", 1);
        puts_(&params, "{\"label\":"); put_cstr(&params, l); put(&params, "}", 1);
        free(l);
    }
    puts_(&label, ")");
    sum = ix_summary(h.file, h.def); doc = ix_docstring(h.file, h.def, 0);
    puts_(&b, "{\"signatures\":[{\"label\":"); put_cstr(&b, label.p); puts_(&b, ",\"parameters\":["); puts_(&b, params.p ? params.p : "");
    puts_(&b, "],\"documentation\":{\"kind\":\"markdown\",\"value\":"); put_cstr(&b, doc ? doc : sum);
    pf(&b, "}}],\"activeSignature\":0,\"activeParameter\":%ld}", (long)h.active);
    reply(id, b.p); free(b.p); free(label.p); free(params.p); free(sum); free(doc);
}
static void on_inlay(const jn *id, const jn *p) {
    size_t off, n = 0, a = 0, z = 0;
    const char *opt = lsp_svc_option("inlay-hints");
    int kinds = !opt ? 1 : (strstr(opt, "parameters") != NULL) | (strstr(opt, "types") != NULL) << 1;
    const ix_file *f = kinds ? file_of(p, &off) : NULL;
    const jn *r = ref(p, "range");
    ix_hint *h = NULL;
    sb b = { 0 };
    if (f) {
        a = offset_of(f->text, f->n, is_number(ref(ref(r, "start"), "line")) ? (size_t)ref(ref(r, "start"), "line")->num : 0, is_number(ref(ref(r, "start"), "character")) ? (size_t)ref(ref(r, "start"), "character")->num : 0);
        z = offset_of(f->text, f->n, is_number(ref(ref(r, "end"), "line")) ? (size_t)ref(ref(r, "end"), "line")->num : 0, is_number(ref(ref(r, "end"), "character")) ? (size_t)ref(ref(r, "end"), "character")->num : 0);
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
static void on_will_rename(const jn *id, const jn *p) {
    const jn *files = ref(p, "files");
    edit *e = NULL;
    char **keep = NULL;
    size_t n = 0, nall, nkeep = 0;
    sb b = { 0 };
    for (size_t k = 0; files && files->type == 'a' && k < files->n; k++) {
        const char *ou = str_of(ref(files->kid[k], "oldUri")), *nu = str_of(ref(files->kid[k], "newUri"));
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
static void on_did_rename(const jn *p) {
    const jn *files = ref(p, "files");
    for (size_t k = 0; files && files->type == 'a' && k < files->n; k++) {
        const char *ou = str_of(ref(files->kid[k], "oldUri")), *nu = str_of(ref(files->kid[k], "newUri"));
        char *a = ou ? path_of_uri(ou) : NULL, *c = nu ? path_of_uri(nu) : NULL;
        if (a) ix_touch(a);
        if (c) ix_touch(c);
        free(a); free(c);
    }
}
static void on_watched(const jn *p) {
    const jn *ch = ref(p, "changes");
    for (size_t k = 0; ch && ch->type == 'a' && k < ch->n; k++) {
        const char *uri = str_of(ref(ch->kid[k], "uri"));
        if (uri && strncmp(uri, "file://", 7) == 0) { char *a = path_of_uri(uri); ix_touch(a); free(a); }
    }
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
    if (strcmp(method, "initialize") == 0) on_initialize(idn, p);
    else if (strcmp(method, "initialized") == 0) { initialized_ = 1; register_watchers(); }
    else if (strcmp(method, "shutdown") == 0) { shut = 1; reply(idn, "null"); }
    else if (strcmp(method, "textDocument/didOpen") == 0) on_open(p);
    else if (strcmp(method, "textDocument/didChange") == 0) on_change(p);
    else if (strcmp(method, "textDocument/didClose") == 0) on_close(p);
    else if (strcmp(method, "textDocument/didSave") == 0) on_save(p);
    else if (strcmp(method, "textDocument/formatting") == 0) on_formatting(idn, p);
    else if (strcmp(method, "textDocument/codeAction") == 0) on_code_action(idn, p);
    else if (strncmp(method, "$/", 2) == 0) { if (request) reply_error(idn, -32601, "lispfmt does not answer $/ requests"); }      /* $/cancelRequest, $/setTrace */
    else if (strcmp(method, "textDocument/definition") == 0) on_definition(idn, p);
    else if (strcmp(method, "textDocument/references") == 0) on_references(idn, p);
    else if (strcmp(method, "textDocument/documentHighlight") == 0) on_highlight(idn, p);
    else if (strcmp(method, "textDocument/documentSymbol") == 0) on_symbols(idn, p);
    else if (strcmp(method, "workspace/symbol") == 0) on_workspace_symbol(idn, p);
    else if (strcmp(method, "textDocument/prepareRename") == 0) on_prepare_rename(idn, p);
    else if (strcmp(method, "textDocument/rename") == 0) on_rename(idn, p);
    else if (strcmp(method, "textDocument/hover") == 0) on_hover(idn, p);
    else if (strcmp(method, "textDocument/completion") == 0) on_completion(idn, p);
    else if (strcmp(method, "textDocument/signatureHelp") == 0) on_signature(idn, p);
    else if (strcmp(method, "textDocument/inlayHint") == 0) on_inlay(idn, p);
    else if (strcmp(method, "workspace/willRenameFiles") == 0) on_will_rename(idn, p);
    else if (strcmp(method, "workspace/didRenameFiles") == 0) on_did_rename(p);
    else if (strcmp(method, "workspace/didChangeWatchedFiles") == 0) on_watched(p);
    else if (strcmp(method, "workspace/didChangeConfiguration") == 0) { }  /* the configuration is read once */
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
