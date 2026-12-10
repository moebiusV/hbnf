/* lispfmt.c -- the formatter for Scheme, Racket, Emacs Lisp and Common Lisp (see lispfmt.1).  The command line and the configuration file are read by
   parsers generated from grammars (grammar/lispfmt-cli.hbnf, grammar/sift-yaml.hbnf) that call the functions at the end of this file as they read;
   the text is formatted by the formatter of its dialect (generated from lisp-fmt.hbnf and the dialect's file, four in one program). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "hbnf_argv.h"
#include "lispfmt.h"

const fmt_api_t *fmt_api_scheme(void);
const fmt_api_t *fmt_api_racket(void);
const fmt_api_t *fmt_api_elisp(void);
const fmt_api_t *fmt_api_cl(void);
int lispfmt_cli_parse(const char *joined, size_t len, char *err, size_t errlen, size_t *arg);
int lispfmt_cfg_parse(const char *text, char *err, size_t errlen, size_t *line, size_t *col);

typedef struct { char *name, *value; } setting;
static setting cfg[256], cli[256];                  /* the settings of the configuration files (in the order of their layers) and of the command line */
static int ncfg, ncli;
static const char *files[256];
static int nfiles, want_help, want_version;
static const char *config_file, *cfg_path;          /* --config, and the file being read */
static char cfg_error[512];                         /* the first thing wrong in it that the grammar does not refuse: an unknown key */

static void die(int status, const char *fmt, const char *a, const char *b) { fprintf(stderr, "lispfmt: "); fprintf(stderr, fmt, a, b); fputc('\n', stderr); exit(status); }
static char *copy(const char *s, size_t n) { char *r = (char *)malloc(n + 1); memcpy(r, s, n); r[n] = 0; return r; }
static char *lower(const char *s, size_t n) { char *r = copy(s, n); for (size_t i = 0; i < n; i++) if (r[i] >= 'A' && r[i] <= 'Z') r[i] = (char)(r[i] + 32); return r; }
static int is(const char *s, size_t n, const char *w) { return strlen(w) == n && strncmp(s, w, n) == 0; }

/* a value without its quotes, and, for the options whose spellings are case-free or have aliases, in the one the formatter takes */
static char *value_of(const char *key, const char *val, size_t n) {
    char *v;
    if (n > 1 && (val[0] == '"' || val[0] == '\'') && val[n - 1] == val[0]) { val++; n -= 2; }
    v = lower(val, n);
    if (strcmp(key, "indent-char") == 0) { if (strcmp(v, "spaces") == 0) strcpy(v, "space"); else if (strcmp(v, "tabs") == 0) strcpy(v, "tab"); }
    else if (strcmp(key, "comment-align") == 0 || strcmp(key, "force") == 0) strcpy(v, strcmp(v, "true") == 0 || strcmp(v, "yes") == 0 || strcmp(v, "on") == 0 ? "true" : "false");
    else if (strcmp(key, "indent-rule") == 0 || strcmp(key, "encoding") == 0) { free(v); v = copy(val, n); }      /* a macro's name keeps its case */
    return v;
}
static void put(setting *a, int *n, const char *key, const char *val, size_t vlen) {
    if (*n == 256) die(2, "too many options%s%s", "", "");
    a[*n].name = copy(key, strlen(key)); a[*n].value = value_of(key, val, vlen); (*n)++;
}

/* ---- what the command line says (called by the grammar of the command line, as it reads) ---- */
void lispfmt_cli_command(const char *t, size_t n) { (void)t; (void)n; }
void lispfmt_cli_flag(const char *t, size_t n) {
    if (is(t, n, "help") || is(t, n, "h")) want_help = 1;
    else if (is(t, n, "version") || is(t, n, "V")) want_version = 1;
    else { char *k = copy(t, n); put(cli, &ncli, is(t, n, "alphabetical-sort") ? "sort" : k, "true", 4); free(k); }
}
void lispfmt_cli_valued(const char *t, size_t n) {
    size_t k = 0;
    char *key;
    while (k < n && t[k] != '=' && t[k] != 0) k++;
    key = copy(t, k);
    if (strcmp(key, "config") == 0) config_file = copy(t + k + 1, n - k - 1);
    else put(cli, &ncli, key, t + k + 1, n - k - 1);
    free(key);
}
void lispfmt_cli_operand(const char *t, size_t n) { if (nfiles == 256) die(2, "too many files%s%s", "", ""); files[nfiles++] = copy(t, n); }

/* ---- what a configuration file says ---- */
/* a list of `- [name, spec]` lines becomes one indent-rule each */
static void rules_of(const char *v, size_t n) {
    const char *e = v + n;
    while (v < e) {
        const char *lb = memchr(v, '[', (size_t)(e - v)), *comma, *rb;
        if (!lb || !(comma = memchr(lb, ',', (size_t)(e - lb))) || !(rb = memchr(comma, ']', (size_t)(e - comma)))) break;
        { const char *a = lb + 1, *b = comma, *c = comma + 1, *d = rb;
          char *rule;
          while (a < b && *a == ' ') a++;
          while (b > a && b[-1] == ' ') b--;
          while (c < d && *c == ' ') c++;
          while (d > c && d[-1] == ' ') d--;
          rule = (char *)malloc((size_t)(b - a) + (size_t)(d - c) + 2);
          memcpy(rule, a, (size_t)(b - a)); rule[b - a] = '=';
          memcpy(rule + (b - a) + 1, c, (size_t)(d - c)); rule[(b - a) + 1 + (d - c)] = 0;
          put(cfg, &ncfg, "indent-rule", rule, strlen(rule)); free(rule); }
        v = rb + 1;
    }
}
void lispfmt_cfg_entry(const char *key, size_t klen, const char *val, size_t vlen, size_t line, size_t col) {
    char *k = copy(key, klen);
    (void)line; (void)col;
    if (strcmp(k, "indent-rules") == 0) { if (!is(val, vlen, "[]")) rules_of(val, vlen); }
    else if (strcmp(k, "force") != 0) put(cfg, &ncfg, k, val, vlen);        /* force: a text with a fault is formatted anyway, here */
    free(k);
}
void lispfmt_cfg_ignored(const char *key, size_t klen, size_t line, size_t col) { (void)key; (void)klen; (void)line; (void)col; }
void lispfmt_cfg_unknown(const char *key, size_t klen, size_t line, size_t col) {
    if (!cfg_error[0]) snprintf(cfg_error, sizeof cfg_error, "%s:%zu:%zu: unknown configuration key `%.*s'", cfg_path, line, col, (int)klen, key);
}

static char *slurp(const char *path, size_t *n) {
    FILE *f = path && strcmp(path, "-") != 0 ? fopen(path, "rb") : stdin;
    size_t cap = 1 << 16, len = 0, k;
    char *b;
    if (!f) return NULL;
    b = (char *)malloc(cap);
    while ((k = fread(b + len, 1, cap - len, f)) > 0) { len += k; if (len == cap) b = (char *)realloc(b, cap *= 2); }
    if (f != stdin) fclose(f);
    *n = len;
    return b;
}
static void load(const char *path) {
    size_t n, line, col;
    char *t = slurp(path, &n), err[512];
    if (!t) die(2, "cannot read %s%s", path, "");
    t = (char *)realloc(t, n + 1); t[n] = 0;
    cfg_path = path; cfg_error[0] = 0;
    if (memchr(t, 0, n)) die(2, "%s: the file holds a NUL byte%s", path, "");
    if (lispfmt_cfg_parse(t, err, sizeof err, &line, &col)) { fprintf(stderr, "lispfmt: %s:%zu:%zu: %s\n", path, line, col, err); exit(2); }
    if (cfg_error[0]) die(2, "%s%s", cfg_error, "");
    free(t);
}
static int exists(const char *p) { struct stat st; return stat(p, &st) == 0; }
/* the configuration file of a directory: the first of the names sift reads; a Scheme one (code) is not read */
static int try_dir(const char *dir) {
    static const char *const names[] = { "sift.yaml", "sift.yml", ".sift.yaml", ".sift.yml", NULL };
    char p[4096];
    for (int i = 0; names[i]; i++) { snprintf(p, sizeof p, "%s/%s", dir, names[i]); if (exists(p)) { load(p); return 1; } }
    snprintf(p, sizeof p, "%s/sift.scm", dir); if (exists(p)) die(2, "%s is a Scheme configuration file, which this program does not read; use sift.yaml", p, "");
    snprintf(p, sizeof p, "%s/.sift.scm", dir); if (exists(p)) die(2, "%s is a Scheme configuration file, which this program does not read; use sift.yaml", p, "");
    return 0;
}
/* the layers of sift, the lowest first: the system, the user (XDG), the project (the nearest directory up to the repository root) */
static void discover(void) {
    char dir[4096], p[4096];
    const char *x = getenv("XDG_CONFIG_HOME"), *h = getenv("HOME");
    snprintf(p, sizeof p, "/etc/sift/config.yaml"); if (exists(p)) load(p); else { snprintf(p, sizeof p, "/etc/sift/config.yml"); if (exists(p)) load(p); }
    if (x && *x) snprintf(dir, sizeof dir, "%s/sift", x); else if (h) snprintf(dir, sizeof dir, "%s/.config/sift", h); else dir[0] = 0;
    if (dir[0]) try_dir(dir);
    if (!getcwd(dir, sizeof dir)) return;
    for (;;) {
        char *s;
        if (try_dir(dir)) break;
        snprintf(p, sizeof p, "%s/.git", dir);
        if (exists(p) || !(s = strrchr(dir, '/'))) break;
        if (s == dir) { if (dir[1]) dir[1] = 0; else break; try_dir(dir); break; }
        *s = 0;
    }
}

/* ---- the dialect: the name given, or what the file says (sift's order: the extension, the interpreter on the first line, a marker in the first 200 lines) ---- */
static int dialect_named(const char *name) {
    static const char *const sets[4][4] = { { "scheme", "guile", 0, 0 }, { "racket", "rkt", 0, 0 }, { "elisp", "emacs-lisp", "emacs", 0 }, { "cl", "common-lisp", "lisp", 0 } };
    for (int d = 0; d < 4; d++) for (int i = 0; sets[d][i]; i++) if (strcmp(name, sets[d][i]) == 0) return d;
    return -1;
}
static int detect(const char *path, const char *t, size_t n) {
    static const char *const ext[][6] = { { ".scm", ".ss", ".sld", ".sls", ".sps", 0 }, { ".rkt", ".rktd", ".rktl", 0 }, { ".el", 0 }, { ".lisp", ".cl", ".asd", ".lsp", ".system", 0 } };
    static const char *const mark[][3] = { { "(define-module", "(use-modules", 0 }, { "#lang", 0 }, { "lexical-binding", 0 }, { "(in-package", "(defpackage", 0 } };
    size_t pl = path ? strlen(path) : 0, lines = 0, i;
    if (strncmp(t, "#!", 2) == 0) {
        const char *e = memchr(t, '\n', n);
        size_t l = e ? (size_t)(e - t) : n;
        char *line = copy(t, l);
        int d = strstr(line, "racket") ? 1 : strstr(line, "guile") || strstr(line, "scheme") ? 0 : strstr(line, "emacs") ? 2 : strstr(line, "sbcl") || strstr(line, "clisp") ? 3 : -1;
        free(line);
        if (d >= 0) return d;
    }
    for (int d = 0; d < 4; d++) for (int k = 0; ext[d][k]; k++) { size_t el = strlen(ext[d][k]); if (pl > el && strcmp(path + pl - el, ext[d][k]) == 0) return d; }
    for (i = 0; i < n && lines < 200; i++) {
        if (t[i] == '\n') lines++;
        for (int d = 0; d < 4; d++) for (int k = 0; mark[d][k]; k++) { size_t ml = strlen(mark[d][k]); if (i + ml <= n && memcmp(t + i, mark[d][k], ml) == 0) return d; }
    }
    return -1;
}

int main(int argc, char **argv) {
    static const fmt_api_t *(*const apis[4])(void) = { fmt_api_scheme, fmt_api_racket, fmt_api_elisp, fmt_api_cl };
    size_t len, arg, n;
    char *joined = hbnf_argv_join(argc, argv, &len), err[512], *text, *out;
    const char *dialect = NULL, *file;
    const fmt_api_t *api;
    int d;
    if (!joined) die(2, "no memory%s%s", "", "");
    if (lispfmt_cli_parse(joined, len, err, sizeof err, &arg)) { fprintf(stderr, "lispfmt: argument %zu: %s\n", arg, err); return 2; }
    if (want_help) {
        puts("usage: lispfmt [OPTION]... [FILE]\n\nFormat a Scheme, Racket, Emacs Lisp or Common Lisp FILE (standard input if none) on standard output.\n\n"
             "  --dialect=NAME        scheme, racket, elisp or cl (else from the name, the first line or the text of the file)\n"
             "  --style=STYLE         community, or dangling (each closer on a line of its own)\n"
             "  --indent=N            the indentation width (2)           --indent-char=space|tab\n"
             "  --indent-rule=NAME=SPEC   a macro's own indentation: a column count, body or align\n"
             "  --brackets=square|parens|preserve    --blank-lines=preserve|one\n"
             "  --comment-align       put the comments of consecutive lines in one column\n"
             "  --sort                put the top-level definitions in alphabetical order\n"
             "  --encoding=NAME       utf-8, latin1, euc-jp, shift_jis, gbk or big5: the text is read and written as it is\n"
             "  --config=FILE         read only this configuration file (else sift.yaml, as sift looks for it)\n"
             "  -h, --help            -V, --version");
        return 0;
    }
    if (want_version) { puts("lispfmt 0.1"); return 0; }
    if (nfiles > 1) die(2, "one file at a time (there is no --write yet)%s%s", "", "");
    file = nfiles ? files[0] : NULL;
    if (config_file) load(config_file); else discover();
    for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") == 0) dialect = cfg[i].value;
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") == 0) dialect = cli[i].value;
    text = slurp(file, &n);
    if (!text) die(2, "cannot read %s%s", file, "");
    d = dialect ? dialect_named(dialect) : detect(file, text, n);
    if (d < 0) die(2, "%s: cannot tell the dialect; say --dialect=scheme, racket, elisp or cl%s", file ? file : "standard input", "");
    api = apis[d]();
    for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") != 0 && api->option(cfg[i].name, cfg[i].value)) die(2, "the configuration holds an option the formatter does not have: %s%s", cfg[i].name, "");
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") != 0 && api->option(cli[i].name, cli[i].value)) die(2, "option %s does not have the value %s", cli[i].name, cli[i].value);
    out = api->run(text, n, err, sizeof err);
    if (!out) { fprintf(stderr, "lispfmt: %s: %s\n", file ? file : "standard input", err); return 1; }
    fputs(out, stdout);
    return 0;
}
