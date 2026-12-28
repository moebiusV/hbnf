/* lispfmt.c -- the formatter for Scheme, Racket, Emacs Lisp and Common Lisp (see lispfmt.1).  The command line and the configuration file are read by
   parsers generated from grammars (grammar/lispfmt-cli.hbnf, grammar/sift-yaml.hbnf) that call the functions at the end of this file as they read;
   the text is formatted by the formatter of its dialect (generated from lisp-fmt.hbnf and the dialect's file, four in one program). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdint.h>
#include <time.h>
#include <fcntl.h>
#include "hbnf_argv.h"
#include "lispfmt.h"
#include "compiler.h"
#include "proc.h"
#include "sources.h"
#include "lsp.h"

const fmt_api_t *fmt_api_scheme(void);
const fmt_api_t *fmt_api_racket(void);
const fmt_api_t *fmt_api_elisp(void);
const fmt_api_t *fmt_api_cl(void);
int lispfmt_cli_parse(const char *joined, size_t len, char *err, size_t errlen, size_t *arg);
/* the three linters (lintwrap.c, one unit each): the findings go to lint_emit; with fix, the text with the fixes made (or NULL) */
typedef int (*lint_fn)(const char *text, size_t n, int fix, char **fixed, char *err, size_t errlen);
int lint_scope(const char *, size_t, int, char **, char *, size_t), lint_pat(const char *, size_t, int, char **, char *, size_t),
    lint_lint(const char *, size_t, int, char **, char *, size_t);
const char *rewrite_text;
int lispfmt_cfg_parse(const char *text, char *err, size_t errlen, size_t *line, size_t *col);

typedef struct { char *name, *value, *src; } setting;     /* src: the file the setting is from, or the command line */
static setting cfg[256], cli[256], srv[256], raw[256];
static int nraw;        /* raw: every key of the files as it was written, for `config show'; the settings of the configuration files (in the order of their layers), of the command line, and those only the language server reads (hover, completion, inlay-hints) */
static int ncfg, ncli, nsrv;
static const char *files[256];
static int nfiles, want_help, want_version, want_write, want_stdin, want_check, want_watch, want_emacs, want_verbose, min_sev, out_json, out_github, out_sarif;
static int cfg_verbose;                                                         /* the key `verbose' */
static int verbose(void) { return want_verbose || cfg_verbose; }
static int want_quiet, color_cli, cfg_quiet = -1, cfg_color, out_null;      /* -q; --no-color (-1) or --color (1); the file's quiet and color; format null */
static char *filter_cli, *filter_cfg;               /* file-filter: the patterns, one to a line */
static const char *config_fmt;                      /* --format=yaml|yml|scheme (for config show) */
static const char *command = "format";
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
    else if (strcmp(key, "indent-rule") == 0 || strcmp(key, "encoding") == 0 || strcmp(key, "stdlib") == 0) { free(v); v = copy(val, n); }      /* a macro's name keeps its case */
    return v;
}
static void put(setting *a, int *n, const char *key, const char *val, size_t vlen) {
    if (*n == 256) die(2, "too many options%s%s", "", "");
    a[*n].name = copy(key, strlen(key)); a[*n].value = value_of(key, val, vlen);
    if (a == cli) { char s[300]; snprintf(s, sizeof s, "command line (--%s)", key); a[*n].src = copy(s, strlen(s)); }
    else a[*n].src = copy(cfg_path ? cfg_path : "", cfg_path ? strlen(cfg_path) : 0);
    (*n)++;
}

/* the options of the linters (sift's keys of the same names) and the selection of checkers: layers, the command line over the files; the value of a list is "(a b)" as the linters read it */
static struct { char *name, *value; int layer; } lopt[256];
static int nlopt, cli_sev = -1, cfg_sev = -1;
static char **sel_only, **sel_not;                  /* the checkers asked for, and those left out (NULL-ended lists) */
static const char *const lint_keys[] = { "line-length", "max-depth", "max-elements", "max-definition-depth", "max-cognitive-complexity", "max-cyclomatic-complexity",
    "max-positional", "inputs-simplification", "loop-keywords", "single-letter-names", "field-macros", "checkers", "exclude-checkers", "brackets", NULL };
static int is_lint_key(const char *k) { for (int i = 0; lint_keys[i]; i++) if (strcmp(k, lint_keys[i]) == 0) return 1; return 0; }
static int is_names_key(const char *k) { return strcmp(k, "single-letter-names") == 0 || strcmp(k, "field-macros") == 0 || strcmp(k, "checkers") == 0 || strcmp(k, "exclude-checkers") == 0; }
/* the names of a value (a name, `a,b`, `[a, b]`, or the `- a` lines of a block) as "(a b)"; quotes are taken off, a comment after a blank is not read */
static char *names_of(const char *v, size_t n, char sep) {
    char *r = (char *)malloc(n + 3);
    size_t k = 0, i = 0;
    int bol = 1, first = 1;
    if (sep == ' ') r[k++] = '(';
    while (i < n) {
        char c = v[i];
        if (c == '\n' || c == '\r') { bol = 1; i++; continue; }
        if (c == ' ' || c == ',' || c == '[' || c == ']') { i++; continue; }
        if (c == '#' && (bol || i == 0 || v[i - 1] == ' ')) { while (i < n && v[i] != '\n' && v[i] != '\r') i++; continue; }
        if (c == '-' && bol && i + 1 < n && v[i + 1] == ' ') { bol = 0; i++; continue; }
        bol = 0;
        if (!first) r[k++] = sep;
        first = 0;
        if (c == '"' || c == '\'') { i++; while (i < n && v[i] != c) r[k++] = v[i++]; i++; }
        else while (i < n && !strchr(" ,[]\n\r", v[i])) r[k++] = v[i++];
    }
    if (sep == ' ') r[k++] = ')';
    r[k] = 0;
    return r;
}
/* a linter option, from a file (layer 0) or from the command line (1); a repeated --checker adds to the names already given */
static void put_lint(int layer, const char *key, const char *val, size_t vlen) {
    char *v;
    if (nlopt == 256) die(2, "too many options%s%s", "", "");
    v = is_names_key(key) ? names_of(val, vlen, ' ') : value_of(key, val, vlen);
    for (int i = 0; layer && i < nlopt; i++) if (lopt[i].layer && strcmp(lopt[i].name, key) == 0 && is_names_key(key)) {
        size_t a = strlen(lopt[i].value), b = strlen(v);
        char *m = (char *)malloc(a + b + 2);
        memcpy(m, lopt[i].value, a - 1); m[a - 1] = 0;
        if (b > 2) { if (a > 2) strcat(m, " "); strcat(m, v + 1); } else strcat(m, ")");
        free(lopt[i].value); free(v); lopt[i].value = m;
        return;
    }
    lopt[nlopt].name = copy(key, strlen(key)); lopt[nlopt].value = v; lopt[nlopt].layer = layer;
    nlopt++;
}
/* the value a linter option has in the end: the command line's, else the last file's */
static const char *lint_value(const char *key) {
    const char *r = NULL;
    for (int l = 0; l < 2; l++) for (int i = 0; i < nlopt; i++) if (lopt[i].layer == l && strcmp(lopt[i].name, key) == 0) r = lopt[i].value;
    return r;
}
/* LINT_OPTIONS="name=value ..." for the linters (the selection of checkers is the program's own) */
static void export_lint_options(void) {
    size_t cap = 64;
    char *b;
    for (int i = 0; i < nlopt; i++) cap += strlen(lopt[i].name) + strlen(lopt[i].value) + 3;
    b = (char *)malloc(cap); b[0] = 0;
    for (int i = 0; lint_keys[i]; i++) {
        const char *v = lint_value(lint_keys[i]);
        if (!v || strcmp(lint_keys[i], "checkers") == 0 || strcmp(lint_keys[i], "exclude-checkers") == 0) continue;
        sprintf(b + strlen(b), "%s%s=%s", b[0] ? " " : "", lint_keys[i], v);
    }
    if (b[0]) setenv("LINT_OPTIONS", b, 1); else unsetenv("LINT_OPTIONS");
    free(b);
}

/* the patterns of a file-filter (one, `a,b`, `[a, b]` or `- a` lines) added to a list, one to a line */
static void add_patterns(char **list, const char *v, size_t n) {
    char *w = names_of(v, n, '\n'), *s;
    size_t a = *list ? strlen(*list) : 0;
    for (s = w; *s; s++) if (*s == ',') *s = '\n';
    *list = (char *)realloc(*list, a + strlen(w) + 2);
    sprintf(*list + a, "%s%s", a ? "\n" : "", w);
    free(w);
}
/* ---- what the command line says (called by the grammar of the command line, as it reads) ---- */
void lispfmt_cli_command(const char *t, size_t n) { command = copy(t, n); }
void lispfmt_cli_flag(const char *t, size_t n) {
    if (is(t, n, "help") || is(t, n, "h")) want_help = 1;
    else if (is(t, n, "version") || is(t, n, "V")) want_version = 1;
    else if (is(t, n, "write") || is(t, n, "w")) want_write = 1;
    else if (is(t, n, "stdin")) want_stdin = 1;
    else if (is(t, n, "check") || is(t, n, "c")) want_check = 1;
    else if (is(t, n, "watch")) want_watch = 1;
    else if (is(t, n, "emacs")) want_emacs = 1;
    else if (is(t, n, "verbose") || is(t, n, "v")) want_verbose = 1;
    else if (is(t, n, "quiet") || is(t, n, "q")) want_quiet = 1;
    else if (is(t, n, "no-color")) color_cli = -1;
    else if (is(t, n, "color")) color_cli = 1;
    else { char *k = copy(t, n); put(cli, &ncli, is(t, n, "alphabetical-sort") ? "sort" : k, "true", 4); free(k); }
}
void lispfmt_cli_valued(const char *t, size_t n) {
    size_t k = 0;
    char *key;
    while (k < n && t[k] != '=' && t[k] != 0) k++;
    key = copy(t, k);
    if (strcmp(key, "config") == 0) config_file = copy(t + k + 1, n - k - 1);
    else if (strcmp(key, "severity") == 0) cli_sev = t[k + 1] == 'i' ? 0 : t[k + 1] == 'w' ? 1 : 2;
    else if (strcmp(key, "file-filter") == 0 || strcmp(key, "p") == 0) add_patterns(&filter_cli, t + k + 1, n - k - 1);
    else if (strcmp(key, "line-length") == 0) put_lint(1, key, t + k + 1, n - k - 1);
    else if (strcmp(key, "checker") == 0) put_lint(1, "checkers", t + k + 1, n - k - 1);
    else if (strcmp(key, "exclude-checker") == 0) put_lint(1, "exclude-checkers", t + k + 1, n - k - 1);
    else if (strcmp(key, "format") == 0) { config_fmt = copy(t + k + 1, n - k - 1); out_json = t[k + 1] == 'j'; out_github = t[k + 1] == 'g'; out_sarif = strcmp(config_fmt, "sarif") == 0; }
    else { put(cli, &ncli, key, t + k + 1, n - k - 1); if (strcmp(key, "brackets") == 0) put_lint(1, key, t + k + 1, n - k - 1); }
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
/* a value as `config show' writes it: a block list (- a, - b) as [a, b], the rest as written */
static char *raw_text(const char *val, size_t vlen) {
    size_t i = 0;
    while (i < vlen && (val[i] == ' ' || val[i] == '\n' || val[i] == '\t')) i++;
    if (i < vlen && val[i] == '-' && (i + 1 == vlen || val[i + 1] == ' ')) {
        char *n = names_of(val, vlen, '\n'), *r = (char *)malloc(strlen(n) * 2 + 3), *w = r;
        *w++ = '[';
        for (char *c = n; *c; c++) { if (*c == '\n') { *w++ = ','; *w++ = ' '; } else *w++ = *c; }
        *w++ = ']'; *w = 0;
        free(n);
        return r;
    }
    return copy(val, vlen);
}
void lispfmt_cfg_entry(const char *key, size_t klen, const char *val, size_t vlen, size_t line, size_t col) {
    char *k = copy(key, klen);
    (void)line; (void)col;
    if (nraw < 256) { raw[nraw].name = copy(key, klen); raw[nraw].value = raw_text(val, vlen); raw[nraw].src = copy(cfg_path ? cfg_path : "", cfg_path ? strlen(cfg_path) : 0); nraw++; }
    if (strcmp(k, "indent-rules") == 0) { if (!is(val, vlen, "[]")) rules_of(val, vlen); }
    else if (strcmp(k, "quiet") == 0) cfg_quiet = is(val, vlen, "true");
    else if (strcmp(k, "color") == 0) cfg_color = is(val, vlen, "always") ? 1 : is(val, vlen, "never") || is(val, vlen, "false") ? -1 : 0;
    else if (strcmp(k, "file-filter") == 0) { free(filter_cfg); filter_cfg = NULL; add_patterns(&filter_cfg, val, vlen); }
    else if (strcmp(k, "format") == 0) { out_null = is(val, vlen, "null"); if (!config_fmt) out_json = is(val, vlen, "json"); }
    else if (strcmp(k, "severity") == 0) { char *v = lower(val[0] == '"' || val[0] == '\'' ? val + 1 : val, 1); cfg_sev = v[0] == 'i' ? 0 : v[0] == 'w' ? 1 : 2; free(v); }
    else if (!strcmp(k, "hover") || !strcmp(k, "completion") || !strcmp(k, "inlay-hints")) put(srv, &nsrv, k, val, vlen);
    else if (!strcmp(k, "stdlib")) { char *v = names_of(val, vlen, '\n'); put(srv, &nsrv, k, v, strlen(v)); free(v); }      /* the directories, one to a line (stdlib.c) */
    else if (is_lint_key(k) && strcmp(k, "brackets") != 0) put_lint(0, k, val, vlen);
    else if (strcmp(k, "force") != 0) { put(cfg, &ncfg, k, val, vlen); if (strcmp(k, "brackets") == 0) put_lint(0, k, val, vlen); }        /* force: a text with a fault is formatted anyway, here */
    free(k);
}
/* the keys of the output this program uses (the others of this kind are read and not used) */
void lispfmt_cfg_ignored(const char *key, size_t klen, const char *val, size_t vlen, size_t line, size_t col) {
    if (nraw < 256) { raw[nraw].name = copy(key, klen); raw[nraw].value = raw_text(val, vlen); raw[nraw].src = copy(cfg_path ? cfg_path : "", cfg_path ? strlen(cfg_path) : 0); nraw++; }
    if (is(key, klen, "quiet") || is(key, klen, "color") || is(key, klen, "file-filter") || is(key, klen, "format")) lispfmt_cfg_entry(key, klen, val, vlen, line, col);
    else if (is(key, klen, "verbose")) cfg_verbose = is(val, vlen, "true");
    else if (is(key, klen, "download-sources") || is(key, klen, "compiler-diagnostics")) { char *k = copy(key, klen); put(srv, &nsrv, k, val, vlen); free(k); }      /* the language server's */
}
void lispfmt_cfg_unknown(const char *key, size_t klen, size_t line, size_t col) {
    if (!cfg_error[0]) snprintf(cfg_error, sizeof cfg_error, "%s:%zu:%zu: unknown configuration key `%.*s'", cfg_path, line, col, (int)klen, key);
}

/* the configuration files met, lowest layer first, for `doctor' and for --watch: the kind (system, user, project, explicit), the path, whether it was read */
static struct { const char *kind; char *path; int read; } layers[16];
static int nlayers, doctor_mode;
static const char *layer_kind = "explicit";
static void layer(const char *path, int read) { if (nlayers < 16) { layers[nlayers].kind = layer_kind; layers[nlayers].path = copy(path, strlen(path)); layers[nlayers++].read = read; } }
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
    layer(path, 1);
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
    snprintf(p, sizeof p, "%s/sift.scm", dir); if (exists(p) && doctor_mode) { layer(p, 0); return 1; }
    snprintf(p, sizeof p, "%s/.sift.scm", dir); if (exists(p) && doctor_mode) { layer(p, 0); return 1; }
    snprintf(p, sizeof p, "%s/sift.scm", dir); if (exists(p)) die(2, "%s is a Scheme configuration file, which this program does not read; use sift.yaml", p, "");
    snprintf(p, sizeof p, "%s/.sift.scm", dir); if (exists(p)) die(2, "%s is a Scheme configuration file, which this program does not read; use sift.yaml", p, "");
    return 0;
}
/* the layers of sift, the lowest first: the system, the user (XDG), the project (the nearest directory up to the repository root) */
static void discover(void) {
    char dir[4096], p[4096];
    const char *x = getenv("XDG_CONFIG_HOME"), *h = getenv("HOME");
    layer_kind = "system";
    snprintf(p, sizeof p, "/etc/sift/config.yaml"); if (exists(p)) load(p); else { snprintf(p, sizeof p, "/etc/sift/config.yml"); if (exists(p)) load(p); }
    if (x && *x) snprintf(dir, sizeof dir, "%s/sift", x); else if (h) snprintf(dir, sizeof dir, "%s/.config/sift", h); else dir[0] = 0;
    layer_kind = "user";
    if (dir[0]) try_dir(dir);
    layer_kind = "project";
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

/* ---- linting: the findings, sift's rules (rules.inc), and the commands ---- */
static const struct { const char *name; int dialects; const char *severity, *code, *description; } rules[] = {
#include "rules.inc"
};
static const char *const dialect_names[4] = { "scheme", "racket", "elisp", "cl" };
typedef struct { size_t line, col; int file; const char *rule; char *msg; size_t seq, coff, clen, blen; } finding;      /* clen, blen: the range the finding names, in characters and in bytes (0: none), from character coff */      /* seq: the order they were found in, which keeps the findings of one place as sift gives them */
static finding *found;
static size_t nfound, capfound;
static int cur_file, cur_dialect;
static const char *const sev_names[3] = { "info", "warning", "error" };
static int sev_of(const char *rule) {
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, rule) == 0) return rules[i].severity[0] == 'i' ? 0 : rules[i].severity[0] == 'w' ? 1 : 2;
    return strcmp(rule, "format") == 0 ? 2 : 1;
}
/* the severity of one finding: a rule's own, but sift's package-summary is an error when there is no summary at all */
static int find_sev(const finding *f) {
    if (strcmp(f->rule, "package-summary") == 0 && (strncmp(f->msg, "the file has no", 15) == 0 || strncmp(f->msg, "the summary after", 17) == 0)) return 2;
    return sev_of(f->rule);
}
/* the checkers named by `checkers' and `exclude-checkers': each must be one of the rules (sift: unknown checker `x'), the lists kept for lint_emit */
static char **names_list(const char *v) {
    char **r = (char **)calloc(64, sizeof *r), *c, *p;
    int k = 0;
    if (!v) v = "()";
    c = copy(v, strlen(v));
    for (p = strtok(c, "() "); p && k < 63; p = strtok(NULL, "() ")) r[k++] = p;
    return r;
}
static void select_checkers(void) {
    sel_only = names_list(lint_value("checkers")); sel_not = names_list(lint_value("exclude-checkers"));
    for (int w = 0; w < 2; w++) for (char **n = w ? sel_not : sel_only; *n; n++) {
        int ok = strcmp(*n, "format") == 0;
        for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, *n) == 0) ok = 1;
        if (!ok) die(2, "unknown checker `%s'; run `lispfmt list-checkers' to see them all%s", *n, "");
    }
}
static int selected(const char *rule) {
    int only = !sel_only || sel_only[0] == NULL;      /* the lists are not made in the language server */
    for (char **n = sel_only; n && *n; n++) if (strcmp(*n, rule) == 0) only = 1;
    for (char **n = sel_not; n && *n; n++) if (strcmp(*n, rule) == 0) return 0;
    return only;
}
/* the fix of a rule is made when its checker is selected (`fix' honours checkers and exclude-checkers) */
int lint_fix_wanted(const char *rule) { return selected(rule); }
void lint_emit(size_t line, size_t col, const char *rule, const char *msg) {
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++)
        if (strcmp(rules[i].name, rule) == 0 && !(rules[i].dialects >> cur_dialect & 1)) return;   /* a rule of other dialects */
    if (sel_only && !selected(rule)) return;
    if (nfound == capfound) found = (finding *)realloc(found, (capfound = capfound ? capfound * 2 : 64) * sizeof *found);
    found[nfound] = (finding){ line, col, cur_file, rule, copy(msg, strlen(msg)), nfound, 0, 0, 0 };
    nfound++;
}
static int by_place(const void *a, const void *b) {
    const finding *x = (const finding *)a, *y = (const finding *)b;
    if (x->file != y->file) return x->file < y->file ? -1 : 1;
    if (x->line != y->line) return x->line < y->line ? -1 : 1;
    if (x->col != y->col) return x->col < y->col ? -1 : 1;
    {   int c = strcmp(x->rule, y->rule); if (c) return c; }
    return x->seq == y->seq ? 0 : x->seq < y->seq ? -1 : 1;
}
/* the same finding found twice (the engines meet at some forms) */
static int same_finding(const finding *x, const finding *y) { return x->file == y->file && x->line == y->line && x->col == y->col && !strcmp(x->rule, y->rule) && !strcmp(x->msg, y->msg); }
static int repeated(size_t i) { for (size_t j = i; j-- > 0 && found[j].file == found[i].file && found[j].line == found[i].line && found[j].col == found[i].col && !strcmp(found[j].rule, found[i].rule); ) if (same_finding(&found[j], &found[i])) return 1; return 0; }
/* a text that grows (every length checked), for the SARIF document and the hook */
typedef struct { char *s; size_t n, cap; } buf;
static void bcat(buf *b, const char *s, size_t n) {
    if (b->n + n + 1 > b->cap) { b->cap = (b->n + n + 1) * 2; b->s = (char *)realloc(b->s, b->cap); if (!b->s) die(2, "no memory%s%s", "", ""); }
    memcpy(b->s + b->n, s, n); b->n += n; b->s[b->n] = 0;
}
static void bs(buf *b, const char *s) { bcat(b, s, strlen(s)); }
static void bu(buf *b, size_t v) { char t[32]; snprintf(t, sizeof t, "%zu", v); bs(b, t); }
/* sift's json-escape: the quote, the backslash, newline, return and tab by name, the other controls as \u00XX */
static void bjson(buf *b, const char *s) {
    bs(b, "\"");
    for (; *s; s++) {
        char t[8];
        if (*s == '"') bs(b, "\\\""); else if (*s == '\\') bs(b, "\\\\"); else if (*s == '\n') bs(b, "\\n"); else if (*s == '\r') bs(b, "\\r"); else if (*s == '\t') bs(b, "\\t");
        else if ((unsigned char)*s < 32) { snprintf(t, sizeof t, "\\u%04x", (unsigned)*s); bs(b, t); }
        else bcat(b, s, 1);
    }
    bs(b, "\"");
}
static void json_str(const char *s) { buf b = { 0, 0, 0 }; bjson(&b, s); fputs(b.s, stdout); free(b.s); }
static const char *code_of(const char *rule) { for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, rule) == 0) return rules[i].code[0] ? rules[i].code : rule; return rule; }

/* ---- SARIF 2.1.0, as sift's warnings->sarif writes it (render.scm): one run, the rules that fired, the files they are in, the results ---- */
static const struct { const char *name, *input, *fix; } examples[] = {
#include "rules-examples.inc"
};
static const char sift_home[] = "https://github.com/jjba23/sift", sift_version[] = "1.45.1";
static void sentence(buf *b, const char *t) { bs(b, t); if (!*t || t[strlen(t) - 1] != '.') bs(b, "."); }
static void indent_block(buf *b, const char *t) { for (; *t; t++) { bcat(b, t, 1); if (*t == '\n') bs(b, "  "); } }
/* the dialects of a rule as sift names them: one name, or `a, b and c' */
static void dialects_sentence(buf *b, int mask) {
    int names[4], k = 0;
    for (int d = 0; d < 4; d++) if (mask >> d & 1) names[k++] = d;
    for (int i = 0; i < k; i++) { if (i) bs(b, i == k - 1 ? " and " : ", "); bs(b, dialect_names[names[i]]); }
}
/* what a SARIF document says of a rule; a finding that is no rule of the linter (`format', a file that could not be read) answers from sift's table of pseudo rules */
typedef struct { const char *id, *name, *desc; int sev, dialects, pseudo; const char *input, *fix; } rinfo;
static rinfo rule_info(const char *name) {
    rinfo r = { name, name, name, 1, 15, 1, NULL, NULL };
    if (strcmp(name, "reader") == 0) r.desc = "the file could not be read as Lisp";
    else if (strcmp(name, "format") == 0) r.desc = "the file is not formatted the way sift would format it";
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, name) == 0) {
        r.id = rules[i].code[0] ? rules[i].code : name; r.desc = rules[i].description; r.dialects = rules[i].dialects; r.pseudo = 0;
        r.sev = rules[i].severity[0] == 'i' ? 0 : rules[i].severity[0] == 'w' ? 1 : 2;
        for (size_t e = 0; e < sizeof examples / sizeof examples[0]; e++) if (strcmp(examples[e].name, name) == 0) { r.input = examples[e].input; r.fix = examples[e].fix; }
        break;
    }
    return r;
}
static const char *sarif_level(int sev) { return sev == 2 ? "error" : sev == 1 ? "warning" : "note"; }
static void sarif_rule(buf *b, const char *name) {
    rinfo r = rule_info(name);
    buf t = { 0, 0, 0 };
    bs(b, "{\"id\":"); bjson(b, r.id);
    bs(b, ",\"name\":"); bjson(b, r.name);
    bs(b, ",\"shortDescription\":{\"text\":"); bjson(b, r.desc); bs(b, "}");
    sentence(&t, r.desc); bs(&t, " Reported in "); dialects_sentence(&t, r.dialects); bs(&t, ".");
    bs(b, ",\"fullDescription\":{\"text\":"); bjson(b, t.s); bs(b, "}");
    t.n = 0; bs(&t, r.desc); bs(&t, "\n\n");
    if (r.input) {
        bs(&t, "Reported, for example, for:\n\n  "); indent_block(&t, r.input); bs(&t, "\n\n");
        if (r.fix) { bs(&t, "which is written:\n\n  "); indent_block(&t, r.fix); bs(&t, "\n\n"); }
    }
    bs(&t, "Rule "); bs(&t, r.id); bs(&t, " is documented with the others at "); bs(&t, sift_home); bs(&t, "/blob/trunk/doc/rules.org.");
    bs(b, ",\"help\":{\"text\":"); bjson(b, t.s); bs(b, "}");
    t.n = 0; bs(&t, sift_home);
    if (!r.pseudo) { bs(&t, "/blob/trunk/doc/rules.org#"); bs(&t, r.id); }
    bs(b, ",\"helpUri\":"); bjson(b, t.s);
    bs(b, ",\"defaultConfiguration\":{\"level\":\""); bs(b, sarif_level(r.sev)); bs(b, "\"}");
    bs(b, ",\"properties\":{\"tags\":[\"sift\"");
    for (int d = 0; d < 4; d++) if (r.dialects >> d & 1) { bs(b, ",\""); bs(b, dialect_names[d]); bs(b, "\""); }
    bs(b, "]}}");
    free(t.s);
}
/* sift's fingerprint: FNV-1a over the code points of the parts joined by newlines, as eight hexadecimal digits; the rule, the file and the message, not the line */
static void fingerprint(buf *b, const char *rule, const char *file, const char *msg) {
    const unsigned char *parts[3] = { (const unsigned char *)rule, (const unsigned char *)file, (const unsigned char *)msg };
    uint32_t h = 0x811c9dc5u;
    char t[16];
    for (int k = 0; k < 3; k++) {
        const unsigned char *p = parts[k];
        if (k) h = (h ^ 10u) * 0x01000193u;
        while (*p) {
            uint32_t cp = *p, need = 0;
            if (cp >= 0xf0 && cp < 0xf8) { cp &= 7; need = 3; } else if (cp >= 0xe0) { cp &= 15; need = 2; } else if (cp >= 0xc0) { cp &= 31; need = 1; }
            p++;
            for (uint32_t i = 0; i < need && (*p & 0xc0) == 0x80; i++) cp = (cp << 6) | (*p++ & 0x3f);
            h = (h ^ cp) * 0x01000193u;
        }
    }
    snprintf(t, sizeof t, "%08x", (unsigned)h); bjson(b, t);
}
static void artifact_uri(buf *b, const char *path) {
    buf t = { 0, 0, 0 };
    if (path[0] == '/' && path[1] != '/') bs(&t, "file://");
    bs(&t, path); bjson(b, t.s); free(t.s);
}
static int by_place(const void *a, const void *b);
static void emit_sarif(const size_t *sel, size_t ns, const char *const *names) {
    buf b = { 0, 0, 0 };
    const char **rl = (const char **)calloc(ns + 1, sizeof *rl), **al = (const char **)calloc(ns + 1, sizeof *al);
    size_t nr = 0, na = 0;
    for (size_t i = 0; i < ns; i++) {                         /* the rules and the files, each once, in the order they come */
        const finding *f = &found[sel[i]];
        size_t k;
        for (k = 0; k < nr && strcmp(rl[k], f->rule) != 0; k++);
        if (k == nr) rl[nr++] = f->rule;
        for (k = 0; k < na && strcmp(al[k], names[f->file]) != 0; k++);
        if (k == na) al[na++] = names[f->file];
    }
    bs(&b, "{\"$schema\":\"https://json.schemastore.org/sarif-2.1.0.json\",\"version\":\"2.1.0\",\"runs\":[{\"tool\":{\"driver\":{\"name\":\"sift\",");
    bs(&b, "\"fullName\":\"sift, a dialect-aware formatter and linter\",\"version\":\""); bs(&b, sift_version);
    bs(&b, "\",\"informationUri\":\""); bs(&b, sift_home); bs(&b, "\",\"rules\":[");
    for (size_t k = 0; k < nr; k++) { if (k) bs(&b, ","); sarif_rule(&b, rl[k]); }
    bs(&b, "]}},\"invocations\":[{\"executionSuccessful\":true}],\"artifacts\":[");
    for (size_t k = 0; k < na; k++) { if (k) bs(&b, ","); bs(&b, "{\"location\":{\"uri\":"); artifact_uri(&b, al[k]); bs(&b, "},\"roles\":[\"analysisTarget\"]}"); }
    bs(&b, "],\"columnKind\":\"unicodeCodePoints\",\"results\":[");
    for (size_t i = 0; i < ns; i++) {
        const finding *f = &found[sel[i]];
        rinfo r = rule_info(f->rule);
        size_t ri = 0, ai = 0;
        buf m = { 0, 0, 0 };
        while (strcmp(rl[ri], f->rule) != 0) ri++;
        while (strcmp(al[ai], names[f->file]) != 0) ai++;
        bs(&m, f->msg); bs(&m, " ["); bs(&m, f->rule); bs(&m, "]");
        if (i) bs(&b, ",");
        bs(&b, "{\"ruleId\":"); bjson(&b, r.id);
        bs(&b, ",\"ruleIndex\":"); bu(&b, ri);
        bs(&b, ",\"level\":\""); bs(&b, sarif_level(find_sev(f))); bs(&b, "\"");
        bs(&b, ",\"message\":{\"text\":"); bjson(&b, m.s); bs(&b, "}");
        bs(&b, ",\"locations\":[{\"physicalLocation\":{\"artifactLocation\":{\"uri\":"); artifact_uri(&b, names[f->file]);
        bs(&b, ",\"index\":"); bu(&b, ai);
        bs(&b, "},\"region\":{\"startLine\":"); bu(&b, f->line); bs(&b, ",\"startColumn\":"); bu(&b, f->col);
        if (f->clen) { bs(&b, ",\"charOffset\":"); bu(&b, f->coff); bs(&b, ",\"charLength\":"); bu(&b, f->clen); }
        bs(&b, "}}}],\"partialFingerprints\":{\"siftFingerprint/v1\":"); fingerprint(&b, r.id, names[f->file], f->msg); bs(&b, "}}");
        free(m.s);
    }
    bs(&b, "]}]}\n");
    fputs(b.s, stdout);
    free(b.s); free(rl); free(al);
}
/* what check and ci say of a file that would change: sift's unified diff (render.scm), the lines the two texts share at the start and at the end taken off, the rest one hunk with three lines around */
typedef struct { const char *p; size_t n; } ln;
static size_t split_lines(const char *t, ln **out) {
    size_t n = 0, cap = 16;
    *out = (ln *)malloc(cap * sizeof **out);
    for (const char *s = t; *s; ) {
        const char *e = strchr(s, '\n');
        if (n == cap) *out = (ln *)realloc(*out, (cap *= 2) * sizeof **out);
        (*out)[n].p = s; (*out)[n++].n = e ? (size_t)(e - s) : strlen(s);
        s = e ? e + 1 : s + strlen(s);
    }
    return n;
}
static int same_line(ln a, ln b) { return a.n == b.n && !memcmp(a.p, b.p, a.n); }
static char *unified_diff(const char *a, const char *b, const char *label) {
    ln *x, *y;
    size_t nx = split_lines(a, &x), ny = split_lines(b, &y), pre = 0, suf = 0, ws, oe, ne, i;
    buf o = { 0, 0, 0 };
    char h[128];
    while (pre < nx && pre < ny && same_line(x[pre], y[pre])) pre++;
    while (suf < nx - pre && suf < ny - pre && same_line(x[nx - 1 - suf], y[ny - 1 - suf])) suf++;
    if (pre + suf == nx && pre + suf == ny) { free(x); free(y); return NULL; }
    ws = pre > 3 ? pre - 3 : 0; oe = nx - suf + 3 < nx ? nx - suf + 3 : nx; ne = ny - suf + 3 < ny ? ny - suf + 3 : ny;
    bs(&o, "--- "); bs(&o, label); bs(&o, "\n+++ "); bs(&o, label);
    snprintf(h, sizeof h, "\n@@ -%zu,%zu +%zu,%zu @@\n", ws + 1, oe - ws, ws + 1, ne - ws); bs(&o, h);
    for (i = ws; i < pre; i++) { bs(&o, " "); bcat(&o, x[i].p, x[i].n); bs(&o, "\n"); }
    for (i = pre; i < nx - suf; i++) { bs(&o, "-"); bcat(&o, x[i].p, x[i].n); bs(&o, "\n"); }
    for (i = pre; i < ny - suf; i++) { bs(&o, "+"); bcat(&o, y[i].p, y[i].n); bs(&o, "\n"); }
    for (i = nx - suf; i < oe; i++) { bs(&o, " "); bcat(&o, x[i].p, x[i].n); bs(&o, "\n"); }
    free(x); free(y);
    return o.s;
}
static char *diffs[4096];                           /* the diff of each file that check or ci found changed */
static char checked[4096];                          /* the files that were read and linted: each has its summary line */
static int use_color(void) { int c = color_cli ? color_cli : cfg_color; return c > 0 || (c == 0 && !getenv("NO_COLOR") && isatty(1)); }
static void paint(int on, const char *code, const char *s, size_t n) { if (on) printf("\033[%sm%.*s\033[0m", code, (int)n, s); else printf("%.*s", (int)n, s); }
/* the human report, a file at a time as sift's: its diff, its findings, and `N file checked, N warnings, N errors' unless -q; the colours when the output is a terminal (or --color), but not under NO_COLOR or --no-color */
static int report_human(const char *const *names, int nsrc, const size_t *sel, size_t shown, int linting) {
    int color = use_color(), total = 0, any = 0, clean;
    size_t p = 0;
    for (int k = 0; k < nsrc; k++) any |= diffs[k] != NULL;
    clean = !shown && !any && strcmp(command, "ci") == 0;
    for (int k = 0; k < nsrc; k++) {
        int w = 0, e = 0;
        if (diffs[k]) {
            const char *d = diffs[k];
            total++;
            if (!out_null) fputs(d, stdout);                    /* never in colour, as sift's */
        }
        for ( ; p < shown && found[sel[p]].file == (size_t)k; p++) {
            const finding *f = &found[sel[p]];
            int sev = find_sev(f);
            total++; w += sev == 1; e += sev == 2;
            if (out_null) continue;
            paint(color, "1", names[k], strlen(names[k]));
            printf(":%zu:%zu: ", f->line, f->col);
            paint(color, sev == 2 ? "31" : sev == 1 ? "33" : "36", sev_names[sev], strlen(sev_names[sev]));
            printf(": [%s] %s\n", f->rule, f->msg);
        }
        if (linting && checked[k] && !want_quiet && cfg_quiet <= 0 && !out_null) {
            char line[96];
            snprintf(line, sizeof line, "1 file checked, %d warning%s, %d error%s", w, w == 1 ? "" : "s", e, e == 1 ? "" : "s");
            paint(color, e ? "31" : w ? "33" : "32", line, strlen(line));
            putchar('\n');
        }
    }
    if (clean && !out_null) fputs("lispfmt: formatting and lint are clean\n", stderr);      /* sift's word for a clean ci */
    return total;
}
/* the report of the whole run: text (file:line:col: severity: [rule] message), json (one array), github (workflow commands) or sarif; the number of findings shown */
static const char *const *sort_names;
static int by_report_file(const void *a, const void *b) {
    size_t x = *(const size_t *)a, y = *(const size_t *)b;
    int c = strcmp(sort_names[found[x].file], sort_names[found[y].file]);
    return c ? c : x == y ? 0 : x < y ? -1 : 1;
}
static int report(const char *const *names, int nsrc, int linting) {
    size_t shown = 0, first = 1, *sel = (size_t *)malloc((nfound + 1) * sizeof *sel);
    if (nfound) qsort(found, nfound, sizeof *found, by_place);
    for (size_t i = 0; i < nfound; i++) if (find_sev(&found[i]) >= min_sev && !repeated(i)) sel[shown++] = i;
    if (out_sarif || out_json) { sort_names = names; qsort(sel, shown, sizeof *sel, by_report_file); }      /* sift lists a JSON or SARIF report by file name, not by the order given */
    if (out_sarif) { emit_sarif(sel, shown, names); free(sel); return (int)shown; }
    if (!out_json && !out_github) { int r = report_human(names, nsrc, sel, shown, linting); free(sel); return r; }
    if (out_json) putchar('[');
    for (size_t k = 0; k < shown; k++) {
        const finding *f = &found[sel[k]];
        int sev = find_sev(f);
        if (out_json) { printf("%s{\"file\":", first ? "" : ","); json_str(names[f->file]); printf(",\"line\":%zu,\"column\":%zu,\"checker\":", f->line, f->col); json_str(f->rule); printf(",\"code\":"); json_str(code_of(f->rule)); printf(",\"severity\":\"%s\",\"message\":", sev_names[sev]); json_str(f->msg); putchar('}'); first = 0; }
        else if (out_github && !strcmp(f->rule, "format")) printf("::error file=%s,line=%zu,title=lispfmt format::%s would be reformatted\n", names[f->file], f->line, names[f->file]);
        else if (out_github) printf("::%s file=%s,line=%zu,col=%zu,title=%s [%s]::%s\n", sev == 2 ? "error" : sev == 1 ? "warning" : "notice", names[f->file], f->line, f->col, code_of(f->rule), f->rule, f->msg);
        else printf("%s:%zu:%zu: %s: [%s] %s\n", names[f->file], f->line, f->col, sev_names[sev], f->rule, f->msg);
    }
    if (out_json) puts("]");
    free(sel);
    return (int)shown;
}
/* every linter on the text; findings are collected (cur_file, cur_dialect say whose) */
#include "ranges.inc"
/* the ranges of the findings made since `from': a finding of a rule that names one gets its offset and length in characters, and its length in bytes */
static void add_ranges(const char *text, size_t n, size_t from) {
    size_t *ls = NULL, nl = 0, capl = 0, cb = 0, cc = 0;      /* the byte offset of each line; the character count up to the byte cb */
    for (size_t i = from; i < nfound; i++) {
        finding *f = &found[i];
        size_t off, b, e;
        if (!f->line) continue;
        if (!nl) { for (size_t k = 0; k <= n; k++) if (k == 0 || text[k - 1] == '\n') { if (nl == capl) ls = (size_t *)realloc(ls, (capl = capl ? capl * 2 : 256) * sizeof *ls); ls[nl++] = k; } }
        if (f->line > nl) continue;
        off = ls[f->line - 1];
        for (size_t c = 1; c < f->col && off < n && text[off] != '\n'; c++) off += ((unsigned char)text[off] >= 0xF0) ? 4 : ((unsigned char)text[off] >= 0xE0) ? 3 : ((unsigned char)text[off] >= 0xC0) ? 2 : 1;
        if (!rg_of(f->rule, text, n, off, &b, &e) || e <= b) continue;
        if (b < cb) { cb = 0; cc = 0; }
        for (; cb < b; cb++) if (((unsigned char)text[cb] & 0xC0) != 0x80) cc++;
        f->coff = cc;
        f->blen = e - b;
        for (size_t k = b; k < e; k++) if (((unsigned char)text[k] & 0xC0) != 0x80) f->clen++;
    }
    free(ls);
}
static int lint_text(const char *text, size_t n, const char *name, char *err, size_t errlen) {
    static const lint_fn engines[3] = { lint_scope, lint_pat, lint_lint };
    char *fixed;
    export_lint_options();
    setenv("LINT_DIALECT", dialect_names[cur_dialect], 1);
    if (strcmp(name, "<stdin>") != 0) setenv("LINT_FILE", name, 1); else unsetenv("LINT_FILE");
    size_t from = nfound;
    for (int e = 0; e < 3; e++) if (engines[e](text, n, 0, &fixed, err, errlen)) { char m[512]; snprintf(m, sizeof m, "%s: %s", name, err); snprintf(err, errlen, "%s", m); return 1; }
    add_ranges(text, n, from);
    return 0;
}
/* the text with every fix made: each linter takes what the one before left, and the round is made again until nothing changes (at most five) */
static char *fix_text(const char *text, size_t *n, char *err, size_t errlen) {
    static const lint_fn engines[3] = { lint_scope, lint_pat, lint_lint };
    char *cur = copy(text, *n);
    export_lint_options();
    setenv("LINT_DIALECT", dialect_names[cur_dialect], 1);
    for (int round = 0; round < 5; round++) {
        int changed = 0;
        for (int e = 0; e < 3; e++) {
            char *fixed;
            size_t m = strlen(cur);
            if (engines[e](cur, m, 1, &fixed, err, errlen)) { free(cur); return NULL; }
            if (fixed && strcmp(fixed, cur) != 0) { free(cur); cur = fixed; changed = 1; } else free(fixed);
        }
        if (!changed) break;
    }
    *n = strlen(cur);
    return cur;
}
/* a file or directory operand: a directory is walked for the files of the four languages (a name that starts with a dot is skipped) */
static const char *list[4096];
static int nlist, list_owned;       /* list_owned: the names were made by expand (free them); else they are the operands */
static void clear_list(void) { if (list_owned) for (int i = 0; i < nlist; i++) free((void *)list[i]); nlist = 0; list_owned = 0; }
static int by_file_name(const void *a, const void *b) { return strcmp(*(const char *const *)a, *(const char *const *)b); }
/* sift's glob (files.scm): `*` anything but a `/`, `**` anything, `?` one character but a `/`, the rest as it is; the whole text */
static int glob_match(const char *p, const char *s) {
    if (!*p) return !*s;
    if (p[0] == '*' && p[1] == '*') { for (p += 2; ; s++) { if (glob_match(p, s)) return 1; if (!*s) return 0; } }
    if (*p == '*') { for (p++; ; s++) { if (glob_match(p, s)) return 1; if (!*s || *s == '/') return 0; } }
    return *s && (*p == '?' ? *s != '/' : *p == *s) && glob_match(p + 1, s + 1);
}
/* a file the walk of a directory (root) reads under the patterns (one to a line): the last that matches decides, a `!` excludes; a pattern with no `/` is matched against the name */
static int filter_ok(const char *patterns, const char *root, const char *path) {
    size_t rl = strlen(root);
    const char *rel = !strncmp(path, root, rl) && path[rl] == '/' ? path + rl + 1 : path, *name = strrchr(path, '/') ? strrchr(path, '/') + 1 : path, *l = patterns;
    int verdict = 0;
    while (*l) {
        const char *e = strchr(l, '\n'), *p = l;
        size_t n = e ? (size_t)(e - l) : strlen(l);
        char *pat;
        int neg = *p == '!';
        p += neg;
        pat = copy(p, n - (size_t)neg);
        if (glob_match(pat, strchr(pat, '/') ? rel : name)) verdict = !neg;
        free(pat);
        l += n + (e != NULL);
    }
    return verdict;
}
static void expand_in(const char *path, const char *root, const char *patterns);
static void expand(const char *path) { expand_in(path, path, filter_cli ? filter_cli : filter_cfg); }
static void expand_in(const char *path, const char *root, const char *patterns) {
    static const char *const ext[] = { ".scm", ".ss", ".sld", ".sls", ".sps", ".rkt", ".rktd", ".rktl", ".el", ".lisp", ".cl", ".asd", ".lsp", ".system", NULL };
    struct stat st;
    DIR *d;
    struct dirent *e;
    int first = nlist;
    if (stat(path, &st) != 0 || !S_ISDIR(st.st_mode)) { if (nlist < 4096) list[nlist++] = copy(path, strlen(path)); return; }
    if (!(d = opendir(path))) return;
    while ((e = readdir(d))) {
        char *p;
        size_t l = strlen(e->d_name), pl = strlen(path);
        if (e->d_name[0] == '.') continue;
        p = (char *)malloc(pl + l + 2); snprintf(p, pl + l + 2, "%s/%s", path, e->d_name);
        if (stat(p, &st) == 0 && S_ISDIR(st.st_mode)) expand_in(p, root, patterns);
        else if (patterns) { if (filter_ok(patterns, root, p) && nlist < 4096) list[nlist++] = p; else free(p); }
        else for (int i = 0; ext[i]; i++) { size_t el = strlen(ext[i]); if (l > el && strcmp(e->d_name + l - el, ext[i]) == 0) { if (nlist < 4096) list[nlist++] = p; break; } }
    }
    closedir(d);
    qsort(list + first, (size_t)(nlist - first), sizeof list[0], by_file_name);   /* the files of a directory in the order of their names */
}
/* the file written to a name of its own and renamed over the old (the mode kept) */
static int write_file(const char *path, const char *text, size_t n) {
    char tmp[4200];
    struct stat st;
    FILE *f;
    snprintf(tmp, sizeof tmp, "%s.lispfmt.%ld", path, (long)getpid());
    if (!(f = fopen(tmp, "wb"))) return -1;
    if (fwrite(text, 1, n, f) != n || fclose(f) != 0) { unlink(tmp); return -1; }
    if (stat(path, &st) == 0) chmod(tmp, st.st_mode & 07777);
    return rename(tmp, path);
}
static void print_checkers(int only) {
    int w = 24;
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if ((int)strlen(rules[i].name) + 2 > w) w = (int)strlen(rules[i].name) + 2;
    printf("%-*s %-9s %-15s %-10s %s\n", w, "NAME", "CODE", "DIALECTS", "SEVERITY", "DESCRIPTION");
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) {
        char dl[64] = "";
        if (only >= 0 && !(rules[i].dialects >> only & 1)) continue;
        if (rules[i].dialects == 15) strcpy(dl, "all");
        else for (int d = 0; d < 4; d++) if (rules[i].dialects >> d & 1) { if (dl[0]) strcat(dl, ","); strcat(dl, dialect_names[d]); }
        printf("%-*s %-9s %-15s %-10s %s\n", w, rules[i].name, rules[i].code, dl, rules[i].severity, rules[i].description);
    }
}


/* ---- indent-rules: the indentation table of a dialect (sift's, in the -indent.inc files); an entry of -1 is a form whose clauses are laid out another way, which sift's table does not list as a column count ---- */
typedef struct { const char *name; int cols; } indent_entry;
static const indent_entry indent_scheme[] = {
#include "scheme-indent.inc"
}, indent_racket[] = {
#include "racket-indent.inc"
}, indent_elisp[] = {
#include "elisp-indent.inc"
}, indent_cl[] = {
#include "cl-indent.inc"
};
int lispfmt_indent_known(const char *dialect, const char *name, size_t n) {
    const indent_entry *t = !strcmp(dialect, "racket") ? indent_racket : !strcmp(dialect, "elisp") ? indent_elisp : !strcmp(dialect, "cl") ? indent_cl : indent_scheme;
    size_t m = !strcmp(dialect, "racket") ? sizeof indent_racket / sizeof *t : !strcmp(dialect, "elisp") ? sizeof indent_elisp / sizeof *t : !strcmp(dialect, "cl") ? sizeof indent_cl / sizeof *t : sizeof indent_scheme / sizeof *t;
    for (size_t i = 0; i < m; i++) if (strlen(t[i].name) == n && !strncmp(t[i].name, name, n)) return 1;
    return 0;
}
static int cmd_indent_rules(void) {
    static const indent_entry *const tab[4] = { indent_scheme, indent_racket, indent_elisp, indent_cl };
    static const size_t len[4] = { sizeof indent_scheme / sizeof *indent_scheme, sizeof indent_racket / sizeof *indent_racket, sizeof indent_elisp / sizeof *indent_elisp, sizeof indent_cl / sizeof *indent_cl };
    static const char *const prop[4] = { "scheme-indent-function", "racket-indent-function", "lisp-indent-function", "common-lisp-indent-function" };
    int d = 0;
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") == 0) d = dialect_named(cli[i].value);
    if (want_emacs) printf(";; sift's %s indentation, for Emacs\n", dialect_names[d]);
    for (size_t i = 0; i < len[d]; i++) {
        if (tab[d][i].cols < 0) continue;
        if (want_emacs) printf("(put '%s '%s %d)\n", tab[d][i].name, prop[d], tab[d][i].cols > 0 ? tab[d][i].cols - 1 : 0);
        else printf("%s %d\n", tab[d][i].name, tab[d][i].cols);
    }
    return 0;
}

/* ---- install-hooks: a pre-commit hook that runs `lispfmt ci .'; written to a name of its own and put in place without replacing a hook that is there (unless --force) ---- */
/* is DIR one of the directories in GIT_CEILING_DIRECTORIES? (git does not go up into one while looking for a repository) */
static int at_git_ceiling(const char *dir) {
    const char *c = getenv("GIT_CEILING_DIRECTORIES");
    size_t len = strlen(dir);
    while (c && *c) {
        const char *e = strchr(c, ':');
        size_t n = e ? (size_t)(e - c) : strlen(c);
        const char *next = e ? e + 1 : NULL;
        while (n > 1 && c[n - 1] == '/') n--;
        if (n == len && c[0] == '/' && strncmp(c, dir, n) == 0) return 1;
        c = next;
    }
    return 0;
}
static char *git_hooks_dir(void) {
    char dir[4096], p[8192];
    if (!getcwd(dir, sizeof dir)) return NULL;
    for (;;) {
        struct stat st;
        char *s;
        snprintf(p, sizeof p, "%s/.git", dir);
        if (stat(p, &st) == 0) {
            size_t n;
            char *t, *e, *g, *r;
            if (S_ISDIR(st.st_mode)) { strncat(p, "/hooks", sizeof p - strlen(p) - 1); return copy(p, strlen(p)); }
            /* a worktree or a submodule: `.git' is a file `gitdir: PATH'; the hooks are in the common directory of the repository */
            if (!(t = slurp(p, &n))) return NULL;
            t = (char *)realloc(t, n + 1); t[n] = 0;
            if (strncmp(t, "gitdir:", 7) != 0) { free(t); return NULL; }
            g = t + 7; while (*g == ' ') g++;
            if ((e = strchr(g, '\n'))) *e = 0;
            r = (char *)malloc(strlen(dir) + strlen(g) + 64);
            if (g[0] == '/') strcpy(r, g); else sprintf(r, "%s/%s", dir, g);
            { char cp[8192]; size_t cn; char *c;
              snprintf(cp, sizeof cp, "%s/commondir", r);
              if ((c = slurp(cp, &cn))) {
                  char *ce;
                  c = (char *)realloc(c, cn + 1); c[cn] = 0;
                  if ((ce = strchr(c, '\n'))) *ce = 0;
                  if (c[0] == '/') snprintf(cp, sizeof cp, "%s", c); else snprintf(cp, sizeof cp, "%s/%s", r, c);
                  free(c); free(r); r = copy(cp, strlen(cp)); r = (char *)realloc(r, strlen(r) + 8);
              } }
            strcat(r, "/hooks");
            free(t);
            return r;
        }
        if (!(s = strrchr(dir, '/')) || s == dir) return NULL;
        *s = 0;
        if (at_git_ceiling(dir)) return NULL;
    }
}
static int cmd_install_hooks(void) {
    static const char script[] = "#!/bin/sh\n# installed by `lispfmt install-hooks'; remove this file to stop it\n# running, or set LISPFMT to the program you want it to run.\nlispfmt=${LISPFMT:-lispfmt}\nexec \"$lispfmt\" ci .\n";
    char *hooks = git_hooks_dir(), path[8300], tmp[8400];
    struct stat st;
    int force = 0, fd;
    size_t done = 0;
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "force") == 0) force = 1;
    if (!hooks) die(2, "no git repository here; run this inside one%s%s", "", "");
    snprintf(path, sizeof path, "%s/pre-commit", hooks);
    if (lstat(path, &st) == 0 && !force) die(2, "%s already exists; move it away, or pass --force to replace it", path, "");
    if (stat(hooks, &st) != 0 && mkdir(hooks, 0777) != 0) die(2, "cannot make %s", hooks, "");
    snprintf(tmp, sizeof tmp, "%s.lispfmt.%ld", path, (long)getpid());
    if ((fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0755)) < 0) die(2, "cannot write %s", tmp, "");
    fchmod(fd, 0755);
    while (done < sizeof script - 1) { ssize_t w = write(fd, script + done, sizeof script - 1 - done); if (w <= 0) { close(fd); unlink(tmp); die(2, "cannot write %s", tmp, ""); } done += (size_t)w; }
    if (fsync(fd) != 0 || close(fd) != 0) { unlink(tmp); die(2, "cannot write %s", tmp, ""); }
    if (force) { if (rename(tmp, path) != 0) { unlink(tmp); die(2, "cannot replace %s", path, ""); } }
    else {                                         /* link fails if a hook came into being since the look: that one is never replaced */
        int r = link(tmp, path);
        unlink(tmp);
        if (r != 0) die(2, "%s already exists; move it away, or pass --force to replace it", path, "");
    }
    printf("installed %s\n", path);
    free(hooks);
    return 0;
}

/* ---- config show|explain|trust, and doctor ---- */
static const struct { const char *key, *type, *def, *flag, *desc; } config_keys[] = {
#include "configkeys.inc"
};
/* what this program does with a key of sift's configuration */
static const char *const used_keys[] = { "dialect", "style", "indent", "indent-char", "indent-rules", "brackets", "blank-lines", "comment-align", "force", "hover", "completion", "inlay-hints", "stdlib", NULL };
static const char *const ignored_keys[] = { "line-length", "inputs-simplification", "max-depth", "max-elements", "max-definition-depth", "max-cognitive-complexity", "max-cyclomatic-complexity",
    "max-positional", "single-letter-names", "field-macros", "download-sources", "compiler-diagnostics", "optimize-imports", "sort-imports",
    "file-filter", "checkers", "exclude-checkers", "severity", "format", "color", "quiet", "verbose", "loop-keywords", NULL };
static int in_list(const char *const *l, const char *k) { for (; *l; l++) if (strcmp(*l, k) == 0) return 1; return 0; }
/* the settings this program shows: key, default (as the yaml file says it), how the scheme form writes it (b boolean or false, s symbol, n number, q string) */
static const struct { const char *key, *def; char kind; } shown_keys[] = {
    { "dialect", "false", 's' }, { "style", "community", 's' }, { "indent", "2", 'n' }, { "indent-char", "space", 's' }, { "indent-rules", "[]", 'r' }, { "brackets", "false", 's' },
    { "blank-lines", "preserve", 's' }, { "comment-align", "false", 'b' }, { "force", "false", 'b' } };
static int last_of(const setting *a, int n, const char *key) { int r = -1; for (int i = 0; i < n; i++) if (strcmp(a[i].name, key) == 0) r = i; return r; }
/* the value of a key as it stands (the command line over the files over the default), and where it comes from */
static const char *value_for(const char *key, const char *def, const char **src) {
    int i = last_of(cli, ncli, key);
    if (i >= 0) { *src = cli[i].src; return cli[i].value; }
    if ((i = last_of(cfg, ncfg, key)) >= 0) { *src = cfg[i].src; return cfg[i].value; }
    if ((i = last_of(raw, nraw, key)) >= 0) { *src = raw[i].src; return raw[i].value; }
    *src = "default";
    return def;
}
static void scheme_value(buf *b, const char *v, char kind) {
    if (strcmp(v, "true") == 0) bs(b, "#t"); else if (strcmp(v, "false") == 0) bs(b, "#f");
    else if (kind == 'q') bjson(b, v); else bs(b, v);
}
/* the indent rules of the files and the command line as `(name . spec)', in the order given; sources go to *src (the last one) */
static void rules_value(buf *b, const char **src) {
    int k = 0;
    *src = "default";
    bs(b, "(");
    for (int pass = 0; pass < 2; pass++) {
        const setting *a = pass ? cli : cfg;
        int n = pass ? ncli : ncfg;
        for (int i = 0; i < n; i++) if (strcmp(a[i].name, "indent-rule") == 0) {
            const char *eq = strchr(a[i].value, '=');
            if (k++) bs(b, " ");
            bs(b, "("); bcat(b, a[i].value, eq ? (size_t)(eq - a[i].value) : strlen(a[i].value)); bs(b, " . "); bs(b, eq ? eq + 1 : ""); bs(b, ")");
            *src = a[i].src;
        }
    }
    bs(b, ")");
}
static int cmd_config(void) {
    const char *sub = nfiles ? files[0] : NULL;
    if (!sub) die(2, "config needs a subcommand: show, explain or trust%s%s", "", "");
    if (strcmp(sub, "show") == 0) {
        int scheme = 0;
        if (config_fmt && strcmp(config_fmt, "yaml") != 0 && strcmp(config_fmt, "yml") != 0 && strcmp(config_fmt, "scheme") != 0) die(2, "config show --format is yaml or scheme%s%s", "", "");
        scheme = config_fmt && strcmp(config_fmt, "scheme") == 0;
        if (config_file) load(config_file); else discover();
        if (scheme) puts("(");
        for (size_t k = 0; k < sizeof config_keys / sizeof *config_keys; k++) {
            buf b = { 0, 0, 0 };
            const char *src, *v, *key = config_keys[k].key, *tp = config_keys[k].type;
            char kind = strcmp(tp, "rules") == 0 ? 'r' : strcmp(tp, "boolean") == 0 ? 'b' : strcmp(tp, "integer") == 0 ? 'n' : strcmp(tp, "names") == 0 || strcmp(tp, "hints") == 0 || strcmp(tp, "patterns") == 0 || strcmp(tp, "stdlib") == 0 ? 'l' : 's';
            char *def = copy(config_keys[k].def, strlen(config_keys[k].def));
            if (!strcmp(def, "#f")) strcpy(def, "false"); else if (!strcmp(def, "#t")) strcpy(def, "true"); else if (!strcmp(def, "()")) strcpy(def, "[]");
            else if (def[0] == '(') { for (char *c = def; *c; c++) if (*c == ' ') { c[0] = ','; memmove(c + 2, c + 1, strlen(c)); c[1] = ' '; c++; } def[0] = '['; def[strlen(def) - 1] = ']'; }
            if (kind == 'r') {
                bs(&b, scheme ? "" : "[");
                { buf r = { 0, 0, 0 }; rules_value(&r, &src);
                  if (scheme) bs(&b, r.s);
                  else { size_t m = strlen(r.s); if (m > 2) { bcat(&b, r.s + 1, m - 2); for (size_t i = 0; i < b.n; i++) if (b.s[i] == ')' && i + 1 < b.n && b.s[i + 1] == ' ') { memmove(b.s + i + 2, b.s + i + 1, b.n - i); b.s = (char *)realloc(b.s, b.n + 3); b.s[i + 1] = ','; b.n++; i++; } } }
                  free(r.s); }
                if (!scheme) bs(&b, "]");
                if (scheme && strcmp(b.s, "") == 0) bs(&b, "()");
            } else {
                v = value_for(key, def, &src);
                if (!strcmp(key, "verbose") && want_verbose) { v = "true"; src = "command line (--verbose)"; }
                if (scheme && kind == 'l' && v[0] == '[') {                 /* [a, b] is (a b) */
                    char *l = copy(v, strlen(v));
                    for (char *c = l; *c; c++) if (*c == '[') *c = '('; else if (*c == ']') *c = ')'; else if (*c == ',') memmove(c, c + 1, strlen(c));
                    bs(&b, l); free(l);
                } else if (scheme) scheme_value(&b, v, kind == 'b' || kind == 'n' ? kind : 's'); else bs(&b, v);
            }
            if (scheme) printf("  (%s . %s)%s%s\n", key, b.s, want_verbose ? "  ; " : "", want_verbose ? src : "");
            else printf("%s: %s%s%s\n", key, b.s, want_verbose ? "   # " : "", want_verbose ? src : "");
            free(b.s); free(def);
        }
        if (scheme) puts(")");
        else if (want_verbose) puts("\n# provenance: defaults < system < user < project < command line");
        return 0;
    }
    if (strcmp(sub, "explain") == 0) {
        if (nfiles < 2) die(2, "config explain needs a key%s%s", "", "");
        for (size_t i = 0; i < sizeof config_keys / sizeof *config_keys; i++) if (strcmp(config_keys[i].key, files[1]) == 0) {
            printf("%s\n  %s\n  type:    %s\n  default: %s\n  flag:    %s\n", config_keys[i].key, config_keys[i].desc, config_keys[i].type, config_keys[i].def, config_keys[i].flag ? config_keys[i].flag : "none (config-only)");
            printf("  lispfmt: %s\n", in_list(used_keys, config_keys[i].key) ? "reads this key and uses it" : in_list(ignored_keys, config_keys[i].key) ? "reads this key and ignores it (it is for sift's linter, server or output)" : "does not read this key; a file that has it is refused");
            return 0;
        }
        if (strcmp(files[1], "encoding") == 0) { puts("encoding\n  The codepage of the text: utf-8, latin1, euc-jp, shift_jis, gbk or big5; the text is read and written as it is (an addition of lispfmt).\n  type:    encoding\n  default: utf-8\n  flag:    --encoding\n  lispfmt: reads this key and uses it"); return 0; }
        die(2, "unknown configuration key `%s'", files[1], "");
    }
    if (strcmp(sub, "trust") == 0) {
        size_t l;
        if (nfiles < 2) die(2, "config trust needs a file%s%s", "", "");
        if (!exists(files[1])) die(2, "no such file: %s", files[1], "");
        l = strlen(files[1]);
        if (l > 4 && strcmp(files[1] + l - 4, ".scm") == 0) die(2, "%s is a Scheme configuration file, which this program does not read (it would have to run it); use sift.yaml; nothing was trusted", files[1], "");
        printf("%s is data, which this program always reads; there is nothing to trust (lispfmt keeps no list of trusted projects)\n", files[1]);
        return 0;
    }
    die(2, "unknown config subcommand `%s'", sub, "");
    return 2;
}
static int cmd_doctor(void) {
    const char *src;
    int none = 1;
    doctor_mode = 1;
    if (config_file) load(config_file); else discover();
    min_sev = cli_sev >= 0 ? cli_sev : cfg_sev >= 0 ? cfg_sev : 0;
    printf("lispfmt 0.1\n  rules       %zu\n  dialects    scheme, racket, elisp, cl\n\nCompilers\n", sizeof rules / sizeof rules[0]);
    for (int d = 0; d < 4; d += d == 0 ? 2 : 1) printf("  %s %s\n", dialect_names[d], cd_available(d) ? "available" : "not found");           /* scheme, elisp, cl: what asks them (guild, emacs, sbcl) */
    { char *cache = source_cache(); printf("\nSources\n  cache       %s\n  downloaded  %zu\n  tools       %s%s%s\n\nConfiguration\n", cache ? cache : "none", cache ? source_count() : 0,
        proc_exists("curl") ? "curl" : "", proc_exists("curl") && proc_exists("tar") ? ", " : "", proc_exists("tar") ? "tar" : ""); free(cache); }
    for (int i = 0; i < nlayers; i++) {
        printf("  %-8s %s%s\n", layers[i].kind, layers[i].path, layers[i].read ? "" : "  (not read: lispfmt does not read Scheme configuration; use sift.yaml)");
        none = 0;
    }
    if (none) puts("  no file found; the defaults are in effect");
    puts("\nSettings that are not the default");
    none = 1;
    for (size_t k = 0; k < sizeof shown_keys / sizeof *shown_keys; k++) {
        buf b = { 0, 0, 0 };
        if (shown_keys[k].kind == 'r') { rules_value(&b, &src); if (strcmp(b.s, "()") != 0) { printf("  indent-rules: %s  # %s\n", b.s, src); none = 0; } }
        else {
            const char *v = value_for(shown_keys[k].key, shown_keys[k].def, &src);
            if (strcmp(v, shown_keys[k].def) != 0) { scheme_value(&b, v, shown_keys[k].kind); printf("  %s: %s  # %s\n", shown_keys[k].key, b.s, src); none = 0; }
        }
        free(b.s);
    }
    if (min_sev) { printf("  severity: %s  # command line (--severity)\n", sev_names[min_sev]); none = 0; }
    if (out_json || out_github || out_sarif) { printf("  format: %s  # command line (--format)\n", config_fmt); none = 0; }
    if (none) puts("  none");
    { const char *d = value_for("dialect", "false", &src);
      printf("\nDialect\n  %s\n", strcmp(d, "false") != 0 ? (strcmp(src, "default") && strncmp(src, "command line", 12) == 0 ? "from the command line" : "from the configuration") : "decided for each file: its extension, the interpreter on its first line, a marker in its first 200 lines"); }
    puts("\nTry `lispfmt ci .' to check a tree, or `lispfmt explain RULE' to read a rule.");
    return 0;
}

/* ---- running a command on the files ---- */
static const fmt_api_t *(*const apis[4])(void) = { fmt_api_scheme, fmt_api_racket, fmt_api_elisp, fmt_api_cl };
static int run_command(void) {
    size_t len_unused;
    char err[512];
    const char *dialect = NULL;
    static const char *names[4096];
    int formatting = strcmp(command, "format") == 0 || strcmp(command, "check") == 0 || strcmp(command, "ci") == 0;
    int linting = strcmp(command, "lint") == 0 || strcmp(command, "ci") == 0;
    int fixing = strcmp(command, "fix") == 0, status = 0, nsrc;
    (void)len_unused;
    for (size_t i = 0; i < nfound; i++) free(found[i].msg);
    nfound = 0;
    for (int i = 0; i < 4096; i++) { free(diffs[i]); diffs[i] = NULL; checked[i] = 0; }
    cfg_quiet = -1; cfg_color = 0; out_null = 0; cfg_verbose = 0;
    for (int i = 0; i < ncfg; i++) { free(cfg[i].name); free(cfg[i].value); free(cfg[i].src); }
    for (int i = 0; i < nlayers; i++) free(layers[i].path);
    ncfg = 0; nlayers = 0;
    for (int i = 0; i < nraw; i++) { free(raw[i].name); free(raw[i].value); free(raw[i].src); }
    nraw = 0;
    if (!config_fmt) out_json = 0;
    if (config_file) load(config_file); else discover();
    if (config_fmt) out_null = strcmp(config_fmt, "null") == 0;       /* the command line's format over the file's */
    min_sev = cli_sev >= 0 ? cli_sev : cfg_sev >= 0 ? cfg_sev : 0;
    select_checkers();
    for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") == 0) dialect = cfg[i].value;
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") == 0) dialect = cli[i].value;
    clear_list();
    if (want_stdin || !nfiles) { list[0] = nfiles ? files[0] : NULL; nlist = 1; }
    else { list_owned = 1; for (int i = 0; i < nfiles; i++) expand(files[i]); }
    nsrc = nlist;
    for (int k = 0; k < nsrc; k++) {
        const char *path = list[k], *label = path ? path : "<stdin>";
        size_t n;
        char *text = slurp(want_stdin || !nfiles ? NULL : path, &n), *out = NULL;
        const fmt_api_t *api;
        int d;
        names[k] = label;
        if (!text) { fprintf(stderr, "lispfmt: cannot read %s: %s\n", label, strerror(errno)); status = 2; continue; }
        text = (char *)realloc(text, n + 1); text[n] = 0;
        if (memchr(text, 0, n)) { fprintf(stderr, "lispfmt: %s: contains a NUL byte; not read\n", label); status = 2; free(text); continue; }
        d = dialect ? dialect_named(dialect) : detect(path, text, n);
        if (d < 0) { fprintf(stderr, "lispfmt: %s: cannot tell the dialect; say --dialect=scheme, racket, elisp or cl\n", label); status = 2; free(text); continue; }
        cur_file = k; cur_dialect = d;
        if (verbose() && formatting) {          /* sift's emit-verbose: what is done to each file, on standard error */
            const char *style = "community";
            for (int i = 0; i < ncfg; i++) if (!strcmp(cfg[i].name, "style")) style = cfg[i].value;
            for (int i = 0; i < ncli; i++) if (!strcmp(cli[i].name, "style")) style = cli[i].value;
            if (!fixing) fprintf(stderr, "lispfmt: formatting %s (%s, %s)\n", label, dialect_names[d], style);
        }
        api = apis[d]();
        for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") != 0 && api->option(cfg[i].name, cfg[i].value)) die(2, "the configuration holds an option the formatter does not have: %s%s", cfg[i].name, "");
        for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") != 0 && api->option(cli[i].name, cli[i].value)) die(2, "option %s does not have the value %s", cli[i].name, cli[i].value);
        if (fixing) {
            size_t m = n;
            if (!(out = fix_text(text, &m, err, sizeof err))) { fprintf(stderr, "lispfmt: %s: %s\n", label, err); status = 2; continue; }
            if (want_write && path && !want_stdin) { if (m != n || memcmp(out, text, n)) { if (write_file(path, out, m)) { fprintf(stderr, "lispfmt: cannot write %s: %s\n", path, strerror(errno)); status = 2; } else if (verbose()) fprintf(stderr, "lispfmt: applied fixes to %s\n", path); } }
            else fwrite(out, 1, m, stdout);
            continue;
        }
        if (linting && lint_text(text, n, label, err, sizeof err)) { fprintf(stderr, "lispfmt: %s\n", err); status = 2; continue; }
        checked[k] = 1;
        if (formatting) {
            out = api->run(text, n, err, sizeof err);
            if (!out) { fprintf(stderr, "lispfmt: %s: %s\n", label, err); status = status ? status : 1; continue; }
            if (strcmp(command, "format") == 0 && !want_check) {
                if (want_write && path && !want_stdin) { if (strlen(out) != n || memcmp(out, text, n)) { if (write_file(path, out, strlen(out))) { fprintf(stderr, "lispfmt: cannot write %s: %s\n", path, strerror(errno)); status = 2; } else if (verbose()) fprintf(stderr, "lispfmt: wrote %s\n", path); } }
                else fputs(out, stdout);
            } else if (strlen(out) != n || memcmp(out, text, n)) {
                if (strcmp(command, "format") == 0) { printf("%s\n", label); status = status ? status : 1; }   /* format --check: the files that would change */
                else { diffs[k] = unified_diff(text, out, label); if (out_json || out_github || out_sarif) lint_emit(1, 1, "format", "the file is not formatted the way lispfmt would format it"); }       /* a machine reads a finding, a person the diff */
            } else if (verbose()) fprintf(stderr, "lispfmt: %s is already formatted\n", label);
        }
    }
    if ((linting || strcmp(command, "check") == 0 || strcmp(command, "ci") == 0) && report(names, nsrc, linting) && status == 0) status = 1;
    return status;
}

/* ---- --watch: what the run read (the files, the configuration) is looked at again every interval (stat: the time of change and the size, as sift's watch.scm does), and the run is made again when it differs ---- */
typedef struct { char *path; long long sec, nsec, size; int ok; } stamp;
static size_t snap(stamp **out) {
    size_t n = 0, cap = (size_t)nlist + (size_t)nlayers + 1;
    stamp *s = (stamp *)calloc(cap, sizeof *s);
    for (int i = 0; i < nlist + nlayers; i++) {
        const char *p = i < nlist ? list[i] : layers[i - nlist].path;
        struct stat st;
        s[n].path = copy(p, strlen(p));
        if (stat(p, &st) == 0) { s[n].ok = 1; s[n].sec = st.st_mtim.tv_sec; s[n].nsec = st.st_mtim.tv_nsec; s[n].size = st.st_size; }
        n++;
    }
    *out = s;
    return n;
}
static void snap_free(stamp *s, size_t n) { for (size_t i = 0; i < n; i++) free(s[i].path); free(s); }
static int differs(const stamp *a, const stamp *b) { return a->ok != b->ok || a->sec != b->sec || a->nsec != b->nsec || a->size != b->size || strcmp(a->path, b->path) != 0; }
static void watch_loop(void) {
    const char *r = getenv("LISPFMT_WATCH_ROUNDS"), *iv = getenv("LISPFMT_WATCH_INTERVAL_MS");
    long rounds = r ? atol(r) : -1, ms = iv && atol(iv) > 0 ? atol(iv) : 500;
    stamp *before, *after;
    size_t nb, na;
    int nsrc;
    nb = snap(&before); nsrc = nlist;
    for (;;) {
        char what[1024] = "";
        int changed = 0;
        fprintf(stderr, "lispfmt: %d file%s watched; waiting for a change (Ctrl-C to stop)\n", nsrc, nsrc == 1 ? "" : "s");
        fflush(stdout); fflush(stderr);
        for (;;) {
            struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
            if (rounds == 0) { snap_free(before, nb); return; }
            if (rounds > 0) rounds--;
            nanosleep(&ts, NULL);
            clear_list();                                   /* what the command would read now: a new file is noticed, and a directory is walked again */
            if (!want_stdin && nfiles) { list_owned = 1; for (int i = 0; i < nfiles; i++) expand(files[i]); }
            na = snap(&after);
            { size_t m = nb > na ? nb : na, shown = 0, more = 0;
              what[0] = 0;
              if (nb != na) changed = 1;
              for (size_t i = 0; i < m; i++) {
                  const char *p = i < na ? after[i].path : before[i].path;
                  if (i >= nb || i >= na || differs(&before[i], &after[i])) {
                      changed = 1;
                      if (shown < 3) { if (shown) strncat(what, ", ", sizeof what - strlen(what) - 1); strncat(what, p, sizeof what - strlen(what) - 1); shown++; } else more++;
                  }
              }
              if (more) snprintf(what + strlen(what), sizeof what - strlen(what), " and %zu more", more);
            }
            if (changed) break;
            snap_free(after, na);
        }
        snap_free(before, nb);
        fprintf(stderr, "lispfmt: %s changed; running again\n", what[0] ? what : "the list of files");
        fflush(stderr);
        run_command();
        fflush(stdout); fflush(stderr);
        snap_free(after, na);
        nb = snap(&before); nsrc = nlist;
    }
}

int main(int argc, char **argv) {
    size_t len, arg;
    char *joined = hbnf_argv_join(argc, argv, &len), err[512];
    int status;
    if (!joined) die(2, "no memory%s%s", "", "");
    if (lispfmt_cli_parse(joined, len, err, sizeof err, &arg)) { fprintf(stderr, "lispfmt: argument %zu: %s\n", arg, err); return 2; }
    if (want_help) {
        puts("usage: lispfmt [COMMAND] [OPTION]... [FILE-OR-DIR]...\n\n"
             "Format and lint Scheme, Racket, Emacs Lisp and Common Lisp (standard input if no FILE or --stdin).  Nothing is written to a file unless --write says so.\n\n"
             "commands:  format (the default: the formatted text on standard output)   lint   check (is it formatted?)   fix (lint --fix)\n"
             "           ci (check and lint; exit 1 if either finds something)   list-checkers [--dialect=NAME]   explain RULE   version\n"
             "           doctor (what ran, what it read, what it decided)   install-hooks [--force] (a git pre-commit hook that runs `lispfmt ci .')\n"
             "           indent-rules [--dialect=NAME] [--emacs]   config show [--format=yaml|scheme] [--verbose] | config explain KEY | config trust FILE\n\n"
             "  --dialect=NAME        scheme, racket, elisp or cl (else from the name, the first line or the text of the file)\n"
             "  --write, -w           format and fix: write the files; --check, -c: format only says whether it would change a file\n"
             "  --severity=LEVEL      info, warning or error: show the findings of at least that level     --format=text|json|github|sarif\n"
             "  --watch               run again whenever a file read (or the configuration) changes: format, lint, check, fix, ci\n"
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
    if (want_version || strcmp(command, "version") == 0) { puts("lispfmt 0.1"); return 0; }
    if (strcmp(command, "lsp") == 0) return lispfmt_lsp();
    if (config_fmt && !out_json && !out_github && !out_sarif && strcmp(config_fmt, "text") != 0 && strcmp(config_fmt, "human") != 0 && strcmp(config_fmt, "null") != 0 && strcmp(command, "config") != 0)
        die(2, "--format=%s is for `config show'", config_fmt, "");
    if (want_watch && strcmp(command, "format") && strcmp(command, "lint") && strcmp(command, "check") && strcmp(command, "fix") && strcmp(command, "ci"))
        die(2, "--watch re-runs a command that reads files: format, lint, check, fix or ci%s%s", "", "");
    if (strcmp(command, "list-checkers") == 0) {
        int only = -1;
        for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") == 0) only = dialect_named(cli[i].value);
        print_checkers(only);
        return 0;
    }
    if (strcmp(command, "explain") == 0) {
        if (!nfiles) die(2, "explain needs a checker name%s%s", "", "");
        for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, files[0]) == 0) {
            printf("CODE\n%s\n\nNAME\n%s\n\nDESCRIPTION\n%s\n\nDIALECTS\n", rules[i].code, rules[i].name, rules[i].description);
            if (rules[i].dialects == 15) puts("all dialects: scheme, racket, elisp, cl");
            else { for (int d = 0, k = 0; d < 4; d++) if (rules[i].dialects >> d & 1) printf("%s%s", k++ ? ", " : "", dialect_names[d]); putchar('\n'); }
            printf("\nSEVERITY\n%s\n", rules[i].severity);
            return 0;
        }
        die(2, "unknown checker `%s'; run `lispfmt list-checkers' to see them all%s", files[0], "");
    }
    if (strcmp(command, "indent-rules") == 0) return cmd_indent_rules();
    if (strcmp(command, "install-hooks") == 0) return cmd_install_hooks();
    if (strcmp(command, "doctor") == 0) return cmd_doctor();
    if (strcmp(command, "config") == 0) return cmd_config();
    if (strcmp(command, "format") && strcmp(command, "check") && strcmp(command, "ci") && strcmp(command, "lint") && strcmp(command, "fix")) die(2, "unknown command %s%s", command, "");
    if (want_watch) {
        if (want_stdin) die(2, "--watch waits for files to change; --stdin is read once%s%s", "", "");
        if (!nfiles) die(2, "--watch needs a file or a directory to watch%s%s", "", "");
    }
    status = run_command();
    if (!want_watch) return status;
    fflush(stdout);
    watch_loop();
    return 0;
}
/* ---- what the language server (lsp.c) asks of the program: the same configuration, dialects, formatters and linters as the commands above ---- */
static int svc_ready;
void lsp_svc_init(void) {
    if (svc_ready) return;
    svc_ready = 1;
    if (config_file) load(config_file); else discover();
}
int lsp_svc_dialect(const char *language, const char *path, const char *text, size_t n) {
    const char *dialect = NULL;
    int d;
    for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") == 0) dialect = cfg[i].value;
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") == 0) dialect = cli[i].value;
    if (dialect && (d = dialect_named(dialect)) >= 0) return d;
    if (language && (d = dialect_named(language)) >= 0) return d;
    return detect(path, text, n);
}
static const fmt_api_t *svc_api(int d) {
    static const fmt_api_t *(*const apis[4])(void) = { fmt_api_scheme, fmt_api_racket, fmt_api_elisp, fmt_api_cl };
    const fmt_api_t *api = apis[d]();
    cur_dialect = d;
    for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") != 0) api->option(cfg[i].name, cfg[i].value);
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") != 0) api->option(cli[i].name, cli[i].value);
    return api;
}
char *lsp_svc_format(int d, const char *text, size_t n, char *err, size_t errlen) { return svc_api(d)->run(text, n, err, errlen); }
char *lsp_svc_fix(int d, const char *text, size_t n, char *err, size_t errlen) { svc_api(d); return fix_text(text, &n, err, errlen); }
/* the text with the fixes of one rule made (free it) */
char *lsp_svc_fix_only(int d, const char *text, size_t n, const char *rule, char *err, size_t errlen) { char *r; svc_api(d); setenv("SC_ONLY", rule, 1); r = fix_text(text, &n, err, errlen); unsetenv("SC_ONLY"); return r; }
int lsp_svc_lint(int d, const char *name, const char *text, size_t n, lsp_finding **out, size_t *count, char *err, size_t errlen) {
    size_t k = 0;
    lsp_finding *r;
    svc_api(d);
    nfound = 0; cur_file = 0;
    *out = NULL; *count = 0;
    if (lint_text(text, n, name, err, errlen)) return 1;
    if (nfound) qsort(found, nfound, sizeof *found, by_place);
    r = (lsp_finding *)malloc((nfound + 1) * sizeof *r);
    for (size_t i = 0; i < nfound; i++) {
        const finding *f = &found[i];
        if (i && by_place(f, f - 1) == 0) { free(f->msg); continue; }
        r[k++] = (lsp_finding){ f->line, f->col, f->rule, code_of(f->rule), find_sev(f), f->msg, f->blen };
    }
    nfound = 0;
    *out = r; *count = k;
    return 0;
}
/* the fix of the one finding of `rule' at line:col (the linters run with SC_AT and SC_ONLY, once each): the span of the text it changes, [*b, *e), and what takes the place (free it); 1 if it has none */
int lsp_svc_quickfix(int d, const char *text, size_t n, size_t line, size_t col, const char *rule, size_t *b, size_t *e, char **rep) {
    static const lint_fn engines[3] = { lint_scope, lint_pat, lint_lint };
    char at[64], err[512], *fixed = NULL;
    size_t m = 0, p = 0, s = 0;
    svc_api(d);
    export_lint_options();
    setenv("LINT_DIALECT", dialect_names[cur_dialect], 1);
    snprintf(at, sizeof at, "%zu:%zu", line, col);
    setenv("SC_AT", at, 1); setenv("SC_ONLY", rule, 1);
    for (int i = 0; i < 3 && !fixed; i++) {
        char *f;
        if (engines[i](text, n, 1, &f, err, sizeof err)) break;
        if (f && strlen(f) == n && memcmp(f, text, n) == 0) free(f); else fixed = f;
    }
    unsetenv("SC_AT"); unsetenv("SC_ONLY");
    nfound = 0;
    if (!fixed) return 1;
    m = strlen(fixed);
    while (p < n && p < m && text[p] == fixed[p]) p++;
    while (s < n - p && s < m - p && text[n - 1 - s] == fixed[m - 1 - s]) s++;
    while (p > 0 && ((unsigned char)text[p] & 0xC0) == 0x80) p--;                                   /* not inside a character */
    while (s > 0 && p + s <= m && n - s < n && ((unsigned char)text[n - s] & 0xC0) == 0x80) s--;
    *b = p; *e = n - s; *rep = copy(fixed + p, m - s - p);
    free(fixed);
    return 0;
}
/* a boolean setting of the configuration (optimize-imports, sort-imports): off when it says false, no, off or #f */
int lsp_svc_flag(const char *key) { const char *src, *v = value_for(key, "true", &src); return !(strcmp(v, "false") == 0 || strcmp(v, "no") == 0 || strcmp(v, "off") == 0 || strcmp(v, "#f") == 0); }
void lsp_svc_free(lsp_finding *f, size_t count) { for (size_t i = 0; i < count; i++) free(f[i].msg); free(f); }
const char *lsp_svc_option(const char *key) { int i = last_of(srv, nsrv, key); return i >= 0 ? srv[i].value : NULL; }
const char *lsp_svc_describe(const char *rule) { for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, rule) == 0) return rules[i].description; return NULL; }
