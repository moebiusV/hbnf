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
#include "hbnf_argv.h"
#include "lispfmt.h"

const fmt_api_t *fmt_api_scheme(void);
const fmt_api_t *fmt_api_racket(void);
const fmt_api_t *fmt_api_elisp(void);
const fmt_api_t *fmt_api_cl(void);
int lispfmt_cli_parse(const char *joined, size_t len, char *err, size_t errlen, size_t *arg);
/* the four linters (lintwrap.c, one unit each): the findings go to lint_emit; with fix, the text with the fixes made (or NULL) */
typedef int (*lint_fn)(const char *text, size_t n, int fix, char **fixed, char *err, size_t errlen);
int lint_scope(const char *, size_t, int, char **, char *, size_t), lint_pat(const char *, size_t, int, char **, char *, size_t),
    lint_shadow(const char *, size_t, int, char **, char *, size_t), lint_lint(const char *, size_t, int, char **, char *, size_t);
const char *rewrite_text;
int lispfmt_cfg_parse(const char *text, char *err, size_t errlen, size_t *line, size_t *col);

typedef struct { char *name, *value; } setting;
static setting cfg[256], cli[256];                  /* the settings of the configuration files (in the order of their layers) and of the command line */
static int ncfg, ncli;
static const char *files[256];
static int nfiles, want_help, want_version, want_write, want_stdin, want_check, min_sev, out_json, out_github;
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
    else if (strcmp(key, "indent-rule") == 0 || strcmp(key, "encoding") == 0) { free(v); v = copy(val, n); }      /* a macro's name keeps its case */
    return v;
}
static void put(setting *a, int *n, const char *key, const char *val, size_t vlen) {
    if (*n == 256) die(2, "too many options%s%s", "", "");
    a[*n].name = copy(key, strlen(key)); a[*n].value = value_of(key, val, vlen); (*n)++;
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
static char *names_of(const char *v, size_t n) {
    char *r = (char *)malloc(n + 3);
    size_t k = 0, i = 0;
    int bol = 1, first = 1;
    r[k++] = '(';
    while (i < n) {
        char c = v[i];
        if (c == '\n' || c == '\r') { bol = 1; i++; continue; }
        if (c == ' ' || c == ',' || c == '[' || c == ']') { i++; continue; }
        if (c == '#' && (bol || i == 0 || v[i - 1] == ' ')) { while (i < n && v[i] != '\n' && v[i] != '\r') i++; continue; }
        if (c == '-' && bol && i + 1 < n && v[i + 1] == ' ') { bol = 0; i++; continue; }
        bol = 0;
        if (!first) r[k++] = ' ';
        first = 0;
        if (c == '"' || c == '\'') { i++; while (i < n && v[i] != c) r[k++] = v[i++]; i++; }
        else while (i < n && !strchr(" ,[]\n\r", v[i])) r[k++] = v[i++];
    }
    r[k++] = ')'; r[k] = 0;
    return r;
}
/* a linter option, from a file (layer 0) or from the command line (1); a repeated --checker adds to the names already given */
static void put_lint(int layer, const char *key, const char *val, size_t vlen) {
    char *v;
    if (nlopt == 256) die(2, "too many options%s%s", "", "");
    v = is_names_key(key) ? names_of(val, vlen) : value_of(key, val, vlen);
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

/* ---- what the command line says (called by the grammar of the command line, as it reads) ---- */
void lispfmt_cli_command(const char *t, size_t n) { command = copy(t, n); }
void lispfmt_cli_flag(const char *t, size_t n) {
    if (is(t, n, "help") || is(t, n, "h")) want_help = 1;
    else if (is(t, n, "version") || is(t, n, "V")) want_version = 1;
    else if (is(t, n, "write") || is(t, n, "w")) want_write = 1;
    else if (is(t, n, "stdin")) want_stdin = 1;
    else if (is(t, n, "check") || is(t, n, "c")) want_check = 1;
    else { char *k = copy(t, n); put(cli, &ncli, is(t, n, "alphabetical-sort") ? "sort" : k, "true", 4); free(k); }
}
void lispfmt_cli_valued(const char *t, size_t n) {
    size_t k = 0;
    char *key;
    while (k < n && t[k] != '=' && t[k] != 0) k++;
    key = copy(t, k);
    if (strcmp(key, "config") == 0) config_file = copy(t + k + 1, n - k - 1);
    else if (strcmp(key, "severity") == 0) cli_sev = t[k + 1] == 'i' ? 0 : t[k + 1] == 'w' ? 1 : 2;
    else if (strcmp(key, "line-length") == 0) put_lint(1, key, t + k + 1, n - k - 1);
    else if (strcmp(key, "checker") == 0) put_lint(1, "checkers", t + k + 1, n - k - 1);
    else if (strcmp(key, "exclude-checker") == 0) put_lint(1, "exclude-checkers", t + k + 1, n - k - 1);
    else if (strcmp(key, "format") == 0) { out_json = t[k + 1] == 'j'; out_github = t[k + 1] == 'g'; }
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
void lispfmt_cfg_entry(const char *key, size_t klen, const char *val, size_t vlen, size_t line, size_t col) {
    char *k = copy(key, klen);
    (void)line; (void)col;
    if (strcmp(k, "indent-rules") == 0) { if (!is(val, vlen, "[]")) rules_of(val, vlen); }
    else if (strcmp(k, "severity") == 0) { char *v = lower(val[0] == '"' || val[0] == '\'' ? val + 1 : val, 1); cfg_sev = v[0] == 'i' ? 0 : v[0] == 'w' ? 1 : 2; free(v); }
    else if (is_lint_key(k) && strcmp(k, "brackets") != 0) put_lint(0, k, val, vlen);
    else if (strcmp(k, "force") != 0) { put(cfg, &ncfg, k, val, vlen); if (strcmp(k, "brackets") == 0) put_lint(0, k, val, vlen); }        /* force: a text with a fault is formatted anyway, here */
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

/* ---- linting: the findings, sift's rules (rules.inc), and the commands ---- */
static const struct { const char *name; int dialects; const char *severity, *code, *description; } rules[] = {
#include "rules.inc"
};
static const char *const dialect_names[4] = { "scheme", "racket", "elisp", "cl" };
typedef struct { size_t line, col; int file; const char *rule; char *msg; } finding;
static finding *found;
static size_t nfound, capfound;
static int cur_file, cur_dialect;
static const char *const sev_names[3] = { "info", "warning", "error" };
static int sev_of(const char *rule) {
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, rule) == 0) return rules[i].severity[0] == 'i' ? 0 : rules[i].severity[0] == 'w' ? 1 : 2;
    return strcmp(rule, "format") == 0 ? 2 : 1;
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
    int only = sel_only[0] == NULL;
    for (char **n = sel_only; *n; n++) if (strcmp(*n, rule) == 0) only = 1;
    for (char **n = sel_not; *n; n++) if (strcmp(*n, rule) == 0) return 0;
    return only;
}
void lint_emit(size_t line, size_t col, const char *rule, const char *msg) {
    for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++)
        if (strcmp(rules[i].name, rule) == 0 && !(rules[i].dialects >> cur_dialect & 1)) return;   /* a rule of other dialects */
    if (sel_only && !selected(rule)) return;
    if (nfound == capfound) found = (finding *)realloc(found, (capfound = capfound ? capfound * 2 : 64) * sizeof *found);
    found[nfound++] = (finding){ line, col, cur_file, rule, copy(msg, strlen(msg)) };
}
static int by_place(const void *a, const void *b) {
    const finding *x = (const finding *)a, *y = (const finding *)b;
    if (x->file != y->file) return x->file < y->file ? -1 : 1;
    if (x->line != y->line) return x->line < y->line ? -1 : 1;
    if (x->col != y->col) return x->col < y->col ? -1 : 1;
    return strcmp(x->rule, y->rule);
}
static void json_str(const char *s) { putchar('"'); for (; *s; s++) { if (*s == '"' || *s == '\\') printf("\\%c", *s); else if (*s == '\n') fputs("\\n", stdout); else if ((unsigned char)*s < 32) printf("\\u%04x", *s); else putchar(*s); } putchar('"'); }
static const char *code_of(const char *rule) { for (size_t i = 0; i < sizeof rules / sizeof rules[0]; i++) if (strcmp(rules[i].name, rule) == 0) return rules[i].code[0] ? rules[i].code : rule; return rule; }
/* the report of the whole run: text (file:line:col: severity: [rule] message), json (one array) or github (workflow commands); the number of findings shown */
static int report(const char *const *names) {
    size_t shown = 0, first = 1;
    qsort(found, nfound, sizeof *found, by_place);
    if (out_json) putchar('[');
    for (size_t i = 0; i < nfound; i++) {
        const finding *f = &found[i];
        int sev = sev_of(f->rule);
        if (sev < min_sev || (i && by_place(f, f - 1) == 0)) continue;
        shown++;
        if (out_json) { printf("%s{\"file\":", first ? "" : ","); json_str(names[f->file]); printf(",\"line\":%zu,\"column\":%zu,\"checker\":", f->line, f->col); json_str(f->rule); printf(",\"code\":"); json_str(code_of(f->rule)); printf(",\"severity\":\"%s\",\"message\":", sev_names[sev]); json_str(f->msg); putchar('}'); first = 0; }
        else if (out_github) printf("::%s file=%s,line=%zu,col=%zu,title=%s [%s]::%s\n", sev == 2 ? "error" : sev == 1 ? "warning" : "notice", names[f->file], f->line, f->col, code_of(f->rule), f->rule, f->msg);
        else printf("%s:%zu:%zu: %s: [%s] %s\n", names[f->file], f->line, f->col, sev_names[sev], f->rule, f->msg);
    }
    if (out_json) puts("]");
    return (int)shown;
}
/* every linter on the text; findings are collected (cur_file, cur_dialect say whose) */
static int lint_text(const char *text, size_t n, const char *name, char *err, size_t errlen) {
    static const lint_fn engines[4] = { lint_scope, lint_pat, lint_shadow, lint_lint };
    char *fixed;
    export_lint_options();
    setenv("LINT_DIALECT", dialect_names[cur_dialect], 1);
    if (strcmp(name, "<stdin>") != 0) setenv("LINT_FILE", name, 1); else unsetenv("LINT_FILE");
    for (int e = 0; e < 4; e++) if (engines[e](text, n, 0, &fixed, err, errlen)) { char m[512]; snprintf(m, sizeof m, "%s: %s", name, err); snprintf(err, errlen, "%s", m); return 1; }
    return 0;
}
/* the text with every fix made: each linter takes what the one before left, and the round is made again until nothing changes (at most five) */
static char *fix_text(const char *text, size_t *n, char *err, size_t errlen) {
    static const lint_fn engines[4] = { lint_scope, lint_pat, lint_shadow, lint_lint };
    char *cur = copy(text, *n);
    export_lint_options();
    setenv("LINT_DIALECT", dialect_names[cur_dialect], 1);
    for (int round = 0; round < 5; round++) {
        int changed = 0;
        for (int e = 0; e < 4; e++) {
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
static int nlist;
static int by_name(const void *a, const void *b) { return strcmp(*(const char *const *)a, *(const char *const *)b); }
static void expand(const char *path) {
    static const char *const ext[] = { ".scm", ".ss", ".sld", ".sls", ".sps", ".rkt", ".rktd", ".rktl", ".el", ".lisp", ".cl", ".asd", ".lsp", ".system", NULL };
    struct stat st;
    DIR *d;
    struct dirent *e;
    int first = nlist;
    if (stat(path, &st) != 0 || !S_ISDIR(st.st_mode)) { if (nlist < 4096) list[nlist++] = path; return; }
    if (!(d = opendir(path))) return;
    while ((e = readdir(d))) {
        char *p;
        size_t l = strlen(e->d_name), pl = strlen(path);
        if (e->d_name[0] == '.') continue;
        p = (char *)malloc(pl + l + 2); snprintf(p, pl + l + 2, "%s/%s", path, e->d_name);
        if (stat(p, &st) == 0 && S_ISDIR(st.st_mode)) expand(p);
        else for (int i = 0; ext[i]; i++) { size_t el = strlen(ext[i]); if (l > el && strcmp(e->d_name + l - el, ext[i]) == 0) { if (nlist < 4096) list[nlist++] = p; break; } }
    }
    closedir(d);
    qsort(list + first, (size_t)(nlist - first), sizeof list[0], by_name);   /* the files of a directory in the order of their names */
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

int main(int argc, char **argv) {
    static const fmt_api_t *(*const apis[4])(void) = { fmt_api_scheme, fmt_api_racket, fmt_api_elisp, fmt_api_cl };
    size_t len, arg;
    char *joined = hbnf_argv_join(argc, argv, &len), err[512];
    const char *dialect = NULL;
    const char *names[4096];
    int formatting, linting, fixing, status = 0, nsrc;
    if (!joined) die(2, "no memory%s%s", "", "");
    if (lispfmt_cli_parse(joined, len, err, sizeof err, &arg)) { fprintf(stderr, "lispfmt: argument %zu: %s\n", arg, err); return 2; }
    if (want_help) {
        puts("usage: lispfmt [COMMAND] [OPTION]... [FILE-OR-DIR]...\n\n"
             "Format and lint Scheme, Racket, Emacs Lisp and Common Lisp (standard input if no FILE or --stdin).  Nothing is written to a file unless --write says so.\n\n"
             "commands:  format (the default: the formatted text on standard output)   lint   check (is it formatted?)   fix (lint --fix)\n"
             "           ci (check and lint; exit 1 if either finds something)   list-checkers [--dialect=NAME]   explain RULE   version\n\n"
             "  --dialect=NAME        scheme, racket, elisp or cl (else from the name, the first line or the text of the file)\n"
             "  --write, -w           format and fix: write the files; --check, -c: format only says whether it would change a file\n"
             "  --severity=LEVEL      info, warning or error: show the findings of at least that level     --format=text|json|github\n"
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
    formatting = strcmp(command, "format") == 0 || strcmp(command, "check") == 0 || strcmp(command, "ci") == 0;
    linting = strcmp(command, "lint") == 0 || strcmp(command, "ci") == 0;
    fixing = strcmp(command, "fix") == 0;
    if (!formatting && !linting && !fixing) die(2, "unknown command %s%s", command, "");
    if (config_file) load(config_file); else discover();
    min_sev = cli_sev >= 0 ? cli_sev : cfg_sev >= 0 ? cfg_sev : 0;
    select_checkers();
    for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") == 0) dialect = cfg[i].value;
    for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") == 0) dialect = cli[i].value;
    if (want_stdin || !nfiles) { list[0] = nfiles ? files[0] : NULL; nlist = 1; }
    else for (int i = 0; i < nfiles; i++) expand(files[i]);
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
        if (memchr(text, 0, n)) { fprintf(stderr, "lispfmt: %s: contains a NUL byte; not read\n", label); status = 2; continue; }
        d = dialect ? dialect_named(dialect) : detect(path, text, n);
        if (d < 0) { fprintf(stderr, "lispfmt: %s: cannot tell the dialect; say --dialect=scheme, racket, elisp or cl\n", label); status = 2; continue; }
        cur_file = k; cur_dialect = d;
        api = apis[d]();
        for (int i = 0; i < ncfg; i++) if (strcmp(cfg[i].name, "dialect") != 0 && api->option(cfg[i].name, cfg[i].value)) die(2, "the configuration holds an option the formatter does not have: %s%s", cfg[i].name, "");
        for (int i = 0; i < ncli; i++) if (strcmp(cli[i].name, "dialect") != 0 && api->option(cli[i].name, cli[i].value)) die(2, "option %s does not have the value %s", cli[i].name, cli[i].value);
        if (fixing) {
            size_t m = n;
            if (!(out = fix_text(text, &m, err, sizeof err))) { fprintf(stderr, "lispfmt: %s: %s\n", label, err); status = 2; continue; }
            if (want_write && path && !want_stdin) { if (m != n || memcmp(out, text, n)) { if (write_file(path, out, m)) { fprintf(stderr, "lispfmt: cannot write %s: %s\n", path, strerror(errno)); status = 2; } } }
            else fwrite(out, 1, m, stdout);
            continue;
        }
        if (linting && lint_text(text, n, label, err, sizeof err)) { fprintf(stderr, "lispfmt: %s\n", err); status = 2; continue; }
        if (formatting) {
            out = api->run(text, n, err, sizeof err);
            if (!out) { fprintf(stderr, "lispfmt: %s: %s\n", label, err); status = status ? status : 1; continue; }
            if (strcmp(command, "format") == 0 && !want_check) {
                if (want_write && path && !want_stdin) { if (strlen(out) != n || memcmp(out, text, n)) if (write_file(path, out, strlen(out))) { fprintf(stderr, "lispfmt: cannot write %s: %s\n", path, strerror(errno)); status = 2; } }
                else fputs(out, stdout);
            } else if (strlen(out) != n || memcmp(out, text, n)) {
                if (strcmp(command, "format") == 0) { printf("%s\n", label); status = status ? status : 1; }   /* format --check: the files that would change */
                else lint_emit(1, 1, "format", "the file is not formatted the way lispfmt would format it");
            }
        }
    }
    if ((linting || strcmp(command, "check") == 0 || strcmp(command, "ci") == 0) && report(names) && status == 0) status = 1;
    return status;
}
