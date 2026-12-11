/* compiler.c -- see compiler.h.  ISC licence, Copyright (c) 2026 David Walther */
#include <ctype.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#include "compiler.h"
#include "lsindex.h"
#include "proc.h"

int compiler_out_parse(const char *text, size_t n);     /* the generated reader of the output (grammar/compiler-out.hbnf) */
static const size_t output_limit = 1000000, source_limit = 200000;
static const int seconds_given = 120;

struct cd_job { long pid; int fd, dialect; char *dir, *source, *output, *prologue, *out; size_t n, cap; time_t began; int ended, limited; char *text; size_t tn; };

/* ---- what the output says: the state the hooks of the grammar fill ---- */
static struct { char *v[7]; int dialect; const char *text; size_t tn; cd_diag *d; size_t nd, cd;
                int sev; char *msg; int has_form; size_t fline, fcol; char *snip, *sbmsg; } S;

static void set(int slot, const char *t, size_t n) { free(S.v[slot]); S.v[slot] = (char *)malloc(n + 1); memcpy(S.v[slot], t, n); S.v[slot][n] = 0; }
void cd_set(int slot, const char *t, size_t n) { set(slot, t, n); }
static cd_diag *push(void) {
    if (S.nd == S.cd) { S.cd = S.cd ? S.cd * 2 : 8; S.d = (cd_diag *)realloc(S.d, S.cd * sizeof *S.d); }
    memset(&S.d[S.nd], 0, sizeof *S.d);
    return &S.d[S.nd++];
}
static char *trim_dup(const char *t, size_t n) {
    char *r;
    while (n && isspace((unsigned char)*t)) { t++; n--; }
    while (n && isspace((unsigned char)t[n - 1])) n--;
    r = (char *)malloc(n + 1); memcpy(r, t, n); r[n] = 0;
    return r;
}
static int severity_of(const char *w) { return !strncasecmp(w, "error", 5) ? 1 : !strncasecmp(w, "note", 4) ? 3 : 2; }
static void add_at(int sev, const char *msg, size_t line, size_t col) {
    cd_diag *d = push();
    d->severity = sev; d->tool = strdup(S.dialect == 0 ? "guild" : S.dialect == 2 ? "emacs" : "sbcl"); d->message = trim_dup(msg, strlen(msg));
    d->line = d->eline = line; d->col = col; d->ecol = col + 1;
}
static size_t num(const char *s) { return (size_t)strtoul(s ? s : "1", NULL, 10); }
/* guild counts its columns from 0 and emacs from 1; both count lines from 1 (sift takes one off guild's column too, so its ranges start a character early) */
void cd_located(void) { if (S.dialect == 0 || S.dialect == 2) add_at(severity_of(S.v[2]), S.v[3], num(S.v[0]) - 1, S.dialect == 0 ? num(S.v[1]) : num(S.v[1]) - 1); }
void cd_bare(void) { if (S.dialect == 2) add_at(severity_of(S.v[2]), S.v[3], num(S.v[0]) - 1, 0); }

/* SBCL: a block names a condition, not a place; the place is the form it echoed (looked for in the text) or the one a read error says */
static void sb_position(size_t *line, size_t *col) {
    if (S.has_form) { *line = S.fline; *col = S.fcol; return; }
    *line = *col = 0;
    for (int whole = 1; whole >= 0 && S.snip && *S.snip; whole--) {     /* the form as echoed (its lines joined), else its first line: a form of several lines is not echoed as the text has it */
        size_t sl = whole ? strlen(S.snip) : (size_t)(strchr(S.snip, 10) ? strchr(S.snip, 10) - S.snip : (long)strlen(S.snip));
        for (size_t i = 0; sl && i + sl <= S.tn; i++) {
            if (strncasecmp(S.text + i, S.snip, sl)) continue;
            for (size_t k = 0; k < i; k++) if (S.text[k] == '\n') { (*line)++; *col = 0; } else if (((unsigned char)S.text[k] & 0xC0) != 0x80) (*col)++;
            return;
        }
        if (whole && !strchr(S.snip, ' ')) break;
    }
}
static void sb_finish(void) {
    size_t l, c;
    if (!S.sev) return;
    sb_position(&l, &c);
    add_at(S.sev, S.sbmsg ? S.sbmsg : "", l, c);
}
static void sb_reset(int keep_snippet) { S.sev = 0; free(S.sbmsg); S.sbmsg = NULL; S.has_form = 0; if (!keep_snippet) { free(S.snip); S.snip = NULL; } }
static void append(char **to, const char *t) {
    char *a = trim_dup(t, strlen(t)), *r;
    if (*to) { r = (char *)malloc(strlen(*to) + strlen(a) + 2); sprintf(r, "%s %s", *to, a); free(*to); free(a); *to = r; } else *to = a;
}
void cd_sb_caught(void) { sb_finish(); sb_reset(1); S.sev = !strcmp(S.v[4], "ERROR") ? 1 : 2; }
void cd_sb_form(void) { S.has_form = 1; S.fline = num(S.v[5]) - 1; S.fcol = num(S.v[6]); }
void cd_sb_five(const char *t, size_t n) { char *s = (char *)malloc(n + 1); memcpy(s, t, n); s[n] = 0; if (S.sev) append(&S.sbmsg, s); else append(&S.snip, s); free(s); }
void cd_sb_three(const char *t, size_t n) { char *s = (char *)malloc(n + 1); memcpy(s, t, n); s[n] = 0; append(&S.sbmsg, s); free(s); }
void cd_sb_end(void) { sb_finish(); sb_reset(0); }
void cd_sb_block(void) { sb_finish(); sb_reset(0); }          /* a block of the compiler begins: the form echoed after this line is its own */

static void read_output(int dialect, const char *out, const char *text, size_t tn, cd_diag **d, size_t *n) {
    memset(&S, 0, sizeof S);
    S.dialect = dialect; S.text = text; S.tn = tn;
    compiler_out_parse(out, strlen(out));
    sb_finish();
    for (int i = 0; i < 7; i++) free(S.v[i]);
    free(S.snip); free(S.sbmsg);
    *d = S.d; *n = S.nd;
}

/* ---- asking one ---- */
int cd_available(int dialect) { return dialect == 0 || dialect == 2 || dialect == 3 ? proc_exists(cd_tool(dialect)) : 0; }
const char *cd_tool(int dialect) { return dialect == 0 ? "guild" : dialect == 2 ? "emacs" : dialect == 3 ? "sbcl" : ""; }

static char *quoted(const char *t) {                     /* a double-quoted string a Lisp reads: backslash and quote are the two to mark */
    char *r = (char *)malloc(2 * strlen(t) + 3), *p = r;
    *p++ = '"';
    for (; *t; t++) { if (*t == '\\' || *t == '"') *p++ = '\\'; *p++ = *t; }
    *p++ = '"'; *p = 0;
    return r;
}
static int exists_dir(const char *p) { return access(p, F_OK) == 0; }
/* the project's own `defpackage' forms, each evaluated under ignore-errors: a file is compiled in the package its `in-package' names, defined in another file */
static char *package_prologue(void) {
    size_t nf, cap = 0, len = 0, seen = 0;
    const ix_file *const *fs = ix_files(&nf);
    char *r = NULL;
    for (size_t i = 0; i < nf && seen < 80; i++) {
        const ix_file *f = fs[i];
        if (f->dialect != 3) continue;
        seen++;
        for (size_t k = 0; k < f->ndefs; k++) {
            const ix_def *d = &f->defs[k];
            size_t l = d->form.e - d->form.b;
            if (d->kind != IX_PACKAGE || l < 11 || strncasecmp(f->text + d->form.b, "(defpackage", 11)) continue;
            if (len + l + 40 > cap) { cap = (len + l + 40) * 2; r = (char *)realloc(r, cap); }
            len += (size_t)sprintf(r + len, "(ignore-errors (eval '%.*s))\n", (int)l, f->text + d->form.b);
        }
    }
    return r;
}
static void put_file(const char *path, const char *t, size_t n) { FILE *f = fopen(path, "wb"); if (f) { fwrite(t, 1, n, f); fclose(f); } }

cd_job *cd_start(int dialect, const char *text, size_t n, const char *file, const char *root) {
    cd_job *j;
    const char *tmp = getenv("TMPDIR"), *ext = dialect == 0 ? "scm" : dialect == 2 ? "el" : "lisp";
    char templ[PATH_MAX], *argv[24], *paths[6], *script = NULL, *eval = NULL, *prologue = NULL, *loads[4], src[PATH_MAX + 32], outp[PATH_MAX + 32];
    int na = 0, np = 0, fd;
    long pid;
    if (!cd_available(dialect) || n > source_limit) return NULL;
    snprintf(templ, sizeof templ, "%s/lispfmt-compile-XXXXXX", tmp && *tmp ? tmp : "/tmp");
    if (!mkdtemp(templ)) return NULL;
    j = (cd_job *)calloc(1, sizeof *j);
    j->dialect = dialect; j->dir = strdup(templ); j->text = (char *)malloc(n + 1); memcpy(j->text, text, n); j->text[n] = 0; j->tn = n;
    snprintf(src, sizeof src, "%s/buffer.%s", templ, ext); snprintf(outp, sizeof outp, "%s/%s", templ, dialect == 2 ? "buffer.elc" : dialect == 0 ? "buffer.go" : "buffer.fasl");
    j->source = strdup(src); j->output = strdup(outp);
    put_file(src, text, n);
    if (file && *file) { char *d = strdup(file), *s = strrchr(d, '/'); if (s) { *s = 0; if (*d && exists_dir(d)) paths[np++] = strdup(d); } free(d); }
    if (root && *root && exists_dir(root)) {
        char sub[PATH_MAX + 8];
        paths[np++] = strdup(root);
        snprintf(sub, sizeof sub, "%s/src", root);
        if (exists_dir(sub)) paths[np++] = strdup(sub);
    }
    for (int a = 0; a < np; a++) for (int b = a + 1; b < np; ) if (!strcmp(paths[a], paths[b])) { free(paths[b]); paths[b] = paths[--np]; } else b++;
    if (dialect == 0) {
        argv[na++] = "guild"; argv[na++] = "compile"; argv[na++] = "-o"; argv[na++] = j->output;
        for (int i = 0; i < np; i++) { argv[na++] = "-L"; argv[na++] = paths[i]; }
        argv[na++] = j->source;
    } else if (dialect == 2) {
        char *qo = quoted(j->output), *qs = quoted(j->source);
        size_t cap = 256 + strlen(qo) + strlen(qs);
        for (int i = 0; i < np; i++) cap += strlen(paths[i]) * 2 + 40;
        script = (char *)malloc(cap);
        sprintf(script, "(progn (setq byte-compile-dest-file-function (lambda (f) %s))\n", qo);
        for (int i = 0; i < np; i++) { char *q = quoted(paths[i]); sprintf(script + strlen(script), "(add-to-list 'load-path %s)", q); free(q); }
        sprintf(script + strlen(script), "\n(byte-compile-file %s))", qs);
        free(qo); free(qs);
        argv[na++] = "emacs"; argv[na++] = "--batch"; argv[na++] = "-Q"; argv[na++] = "--eval"; argv[na++] = script;
    } else {
        char *qo = quoted(j->output), *qs = quoted(j->source);
        eval = (char *)malloc(strlen(qo) + strlen(qs) + 64);
        sprintf(eval, "(compile-file %s :output-file %s)", qs, qo);
        free(qo); free(qs);
        argv[na++] = "sbcl"; argv[na++] = "--noinform"; argv[na++] = "--non-interactive"; argv[na++] = "--disable-debugger";
        if ((prologue = package_prologue())) {
            snprintf(src, sizeof src, "%s/prologue.lisp", templ);
            put_file(src, prologue, strlen(prologue));
            j->prologue = strdup(src);
            argv[na++] = "--load"; argv[na++] = j->prologue;
        }
        argv[na++] = "--eval"; argv[na++] = eval;
    }
    (void)loads;
    argv[na] = NULL;
    fd = -1; pid = 0;
    if (proc_spawn(argv, &fd, &pid) < 0) { cd_cancel(j); j = NULL; }
    else { j->fd = fd; j->pid = pid; j->began = time(NULL); j->cap = 8192; j->out = (char *)malloc(j->cap + 1); }
    for (int i = 0; i < np; i++) free(paths[i]);
    free(script); free(eval); free(prologue);
    return j;
}
int cd_fd(const cd_job *j) { return j->fd; }
int cd_expired(const cd_job *j) { return time(NULL) - j->began > seconds_given; }
int cd_pump(cd_job *j) {
    ssize_t k;
    if (j->ended) return 1;
    if (j->n == j->cap) { j->cap *= 2; j->out = (char *)realloc(j->out, j->cap + 1); }
    k = read(j->fd, j->out + j->n, j->cap - j->n);
    if (k <= 0) { j->ended = 1; return 1; }
    j->n += (size_t)k;
    if (j->n >= output_limit) { j->n = output_limit; j->limited = j->ended = 1; kill((pid_t)j->pid, SIGKILL); return 1; }
    return 0;
}
static void cleanup(cd_job *j) {
    if (j->fd > 0) close(j->fd);
    if (j->source) unlink(j->source);
    if (j->output) unlink(j->output);
    if (j->prologue) unlink(j->prologue);
    if (j->dir) rmdir(j->dir);
    free(j->source); free(j->output); free(j->prologue); free(j->dir); free(j->out); free(j->text); free(j);
}
void cd_cancel(cd_job *j) { if (!j) return; if (j->pid) { kill((pid_t)j->pid, SIGKILL); proc_wait(j->pid); } cleanup(j); }
static int has(const char *out, const char *needle) { return strstr(out, needle) != NULL; }
int cd_finish(cd_job *j, cd_diag **out, size_t *n) {
    int status = CD_OK;
    *out = NULL; *n = 0;
    while (!j->ended) cd_pump(j);
    j->out[j->n] = 0;
    proc_wait(j->pid); j->pid = 0;
    if (j->dialect == 3 ? (has(j->out, "PACKAGE-DOES-NOT-EXIST") || has(j->out, "does not designate any package") || has(j->out, "Unhandled ") || has(j->out, "debugger invoked"))
                        : (has(j->out, "Unhandled ") || has(j->out, "debugger invoked") || has(j->out, "fatal error") || has(j->out, "cannot open load file") || has(j->out, "No such file or directory")))
        status = CD_FAILED;
    else read_output(j->dialect, j->out, j->text, j->tn, out, n);
    cleanup(j);
    return status;
}
void cd_free(cd_diag *d, size_t n) { for (size_t i = 0; i < n; i++) { free(d[i].tool); free(d[i].message); } free(d); }
