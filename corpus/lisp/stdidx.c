/* stdidx.c -- the standard library index (see stdidx.h).  ISC licence, Copyright (c) 2026 David Walther
   A library is read once per session, when a question first needs it, from the cache if the implementation's binary is the one it was made for:
   $XDG_CACHE_HOME/lispfmt/stdlib/DIALECT-builtins.EXT (what the implementation said of itself, asked once by a script below) and DIALECT.index (the
   names of that file and of the source under the roots, and the file each is in).  Both start with the header grammar/stdlib-meta.hbnf reads. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <dirent.h>
#include <fcntl.h>
#include <limits.h>
#include <unistd.h>
#include "inflate.h"
#include "sources.h"
#include <sys/stat.h>
#include <sys/wait.h>
#include "stdidx.h"

int stdlib_meta_parse(const char *text, size_t n);
enum { CHUNK = 65536, FORMAT = 1, HEADER_BYTES = 65536, MAXFILES = 10000, SOURCE_BYTES = 500000, BUILTIN_BYTES = 16000000, MAXNAMES = 200 };

static const char *const dname[4] = { "scheme", "racket", "elisp", "cl" };
static const char *const program[4] = { "guile", "racket", "emacs", "sbcl" };
static const char *const bext[4] = { "scm", NULL, "el", "lisp" };
static const char *const guile_script =
    "(use-modules (ice-9 documentation) (srfi srfi-13))\n"
    "(define (doc-args doc)\n"
    " (let ((w (string-tokenize (car (string-split doc #\\newline)))))\n"
    "  (and (> (length w) 3) (string=? (cadr w) \"Scheme\")\n"
    "   (let loop ((ws (list-tail w 4)) (req '()) (opt '()) (rest #f) (o #f) (dot #f))\n"
    "    (if (null? ws) `((required . ,(reverse req)) (optional . ,(reverse opt)) (rest . ,rest))\n"
    "     (let* ((t (car ws)) (n (string-delete (char-set #\\[ #\\]) t)) (sym (string->symbol n)))\n"
    "      (cond ((string=? t \".\") (loop (cdr ws) req opt rest o #t))\n"
    "            ((string=? t \"...\") (loop (cdr ws) req opt (or rest 'rest) o dot))\n"
    "            ((string-null? n) (loop (cdr ws) req opt rest (or o (string-index t #\\[)) dot))\n"
    "            (dot (loop (cdr ws) req opt sym o #f))\n"
    "            ((or o (string-index t #\\[)) (loop (cdr ws) req (cons sym opt) rest (not (string-index t #\\])) dot))\n"
    "            (else (loop (cdr ws) (cons sym req) opt rest #f dot))))))))) \n"
    "(with-output-to-file (getenv \"LISPFMT_STDLIB_OUT\") (lambda ()\n"
    " (format #t \";; lispfmt: implementation ~a\\n\" (version))\n"
    " (for-each (lambda (d) (format #t \";; lispfmt: root ~a\\n\" d)) %load-path)\n"
    " (newline)\n"
    " (module-for-each (lambda (name var)\n"
    "  (let* ((v (and (variable-bound? var) (variable-ref var))) (doc (and v (false-if-exception (object-documentation v)))))\n"
    "   (when (and (string? doc) (not (string-null? doc)))\n"
    "    (if (procedure? v)\n"
    "     (let* ((a (or (false-if-exception (procedure-arguments v)) (false-if-exception (doc-args doc)))) (opt (or (and a (assq-ref a 'optional)) '())))\n"
    "      (write `(define (,name ,@(or (and a (assq-ref a 'required)) '()) ,@(if (null? opt) '() (cons #:optional opt)) . ,(if a (or (assq-ref a 'rest) '()) 'args)) ,doc #f))\n"
    "      (newline))\n"
    "     (begin (for-each (lambda (l) (format #t \";; ~a\\n\" l)) (string-split doc #\\newline))\n"
    "      (write (if (false-if-exception (macro? v)) `(define-macro (,name . args) #f) `(define ,name #f))) (newline))))))\n"
    "  (resolve-module '(guile)))))\n";
static const char *const elisp_script =
    "(with-temp-file (getenv \"LISPFMT_STDLIB_OUT\")\n"
    " (insert (format \";; lispfmt: implementation %s\\n\" emacs-version))\n"
    " (dolist (d load-path) (insert (format \";; lispfmt: root %s\\n\" d)))\n"
    " (insert \"\\n\")\n"
    " (mapatoms (lambda (s)\n"
    "  (let ((fdoc (condition-case nil (documentation s) (error nil)))\n"
    "        (vdoc (condition-case nil (documentation-property s 'variable-documentation) (error nil)))\n"
    "        (args (condition-case nil (help-function-arglist s t) (error nil))))\n"
    "   (unless (listp args) (setq args '(&rest args)))\n"
    "   (cond ((and (stringp fdoc) (> (length fdoc) 0))\n"
    "          (insert (format \"(%s %S %s\\n  %S\\n  nil)\\n\\n\" (if (macrop s) \"defmacro\" \"defun\") s (if args (let ((print-quoted nil)) (format \"%S\" args)) \"()\") fdoc)))\n"
    "         ((and (stringp vdoc) (> (length vdoc) 0)) (insert (format \"(defvar %S nil\\n  %S)\\n\\n\" s vdoc))))))))\n";
static const char *const cl_script =
    "(labels ((fix (l) (cond ((null l) nil) ((atom l) (list '&rest l)) (t (cons (car l) (fix (cdr l)))))))\n"
    " (let ((seen (make-hash-table)) (ll (ignore-errors (require :sb-introspect) (find-symbol \"FUNCTION-LAMBDA-LIST\" \"SB-INTROSPECT\"))))\n"
    " (with-open-file (s (sb-ext:posix-getenv \"LISPFMT_STDLIB_OUT\") :direction :output :if-exists :supersede :external-format :utf-8)\n"
    "  (format s \";; lispfmt: implementation ~a~%~%\" (lisp-implementation-version))\n"
    "  (dolist (p '(\"COMMON-LISP\" \"SB-EXT\" \"SB-MOP\" \"SB-THREAD\"))\n"
    "   (do-external-symbols (y (find-package p))\n"
    "    (unless (gethash y seen)\n"
    "     (setf (gethash y seen) t)\n"
    "     (let* ((m (macro-function y)) (f (and (not m) (fboundp y))) (v (and (not m) (not f) (boundp y)))\n"
    "            (doc (or (ignore-errors (documentation y (if v 'variable 'function))) \"\")))\n"
    "      (cond ((or m f) (format s \"(~a ~(~a~) (~{~(~a~)~^ ~})~%  ~s~%  nil)~%~%\" (if m \"defmacro\" \"defun\") y\n"
    "                              (let ((l (if ll (handler-case (funcall ll y) (error () '(&rest args))) '(&rest args)))) (fix l)) doc))\n"
    "            (v (format s \"(defvar ~(~a~) nil~%  ~s)~%~%\" y doc))))))))))\n";
static const char *script_of(int d) { return d == 0 ? guile_script : d == 2 ? elisp_script : d == 3 ? cl_script : NULL; }
/* the arguments that make each implementation run a script given as the last: --noinform is a runtime option of sbcl and comes before the Lisp ones */
static const char *const run_args[4][5] = { { "-q", "--no-auto-compile", "-c", 0 }, { 0 }, { "--batch", "-Q", "--eval", 0 }, { "--noinform", "--non-interactive", "--eval", 0 } };

/* ---- the header, read by the generated grammar into M ---- */
typedef struct { char *name; int kind; size_t file; } entry;
typedef struct { char *path; size_t off, len, line; } part;        /* a file, or the len bytes of it from off, which begin on the line `line' (0-based) */
typedef struct { long version, mtime, size; char *program, *name; int kind; size_t off, len, line; char **root; part *file; size_t nroot, nfile; entry *e; size_t ne; } meta;
static meta M;
static char *dupn(const char *s, size_t n) { char *r = (char *)malloc(n + 1); memcpy(r, s, n); r[n] = 0; return r; }
static char *dups(const char *s) { return dupn(s, strlen(s)); }
static void add(void *arr, size_t *n, const void *item, size_t size) { char **a = (char **)arr; *a = (char *)realloc(*a, (*n + 1) * size); memcpy(*a + *n * size, item, size); (*n)++; }
void std_str(int slot, const char *t, size_t n) {
    char *s = dupn(t, n);
    if (slot == ST_PROGRAM) { free(M.program); M.program = s; }
    else if (slot == ST_NAME) { free(M.name); M.name = s; }
    else if (slot == ST_ROOT) add(&M.root, &M.nroot, &s, sizeof s);
    else { part f = { s, M.off, M.len, M.line }; add(&M.file, &M.nfile, &f, sizeof f); }
}
void std_num(int slot, const char *t, size_t n) {
    char digits[24];
    long v;
    memcpy(digits, t, n < 23 ? n : 23); digits[n < 23 ? n : 23] = 0; v = strtol(digits, NULL, 10);
    if (slot == NT_VERSION) M.version = v; else if (slot == NT_MTIME) M.mtime = v; else if (slot == NT_SIZE) M.size = v; else if (slot == NT_KIND) M.kind = (int)v;
    else if (slot == NT_OFFSET) M.off = (size_t)v; else if (slot == NT_LENGTH) M.len = (size_t)v; else if (slot == NT_LINE) M.line = (size_t)v;
    else { entry e = { M.name, M.kind, (size_t)v }; M.name = NULL; add(&M.e, &M.ne, &e, sizeof e); }
}
static void drop(meta *m) {
    for (size_t i = 0; i < m->nroot; i++) free(m->root[i]);
    for (size_t i = 0; i < m->nfile; i++) free(m->file[i].path);
    for (size_t i = 0; i < m->ne; i++) free(m->e[i].name);
    free(m->root); free(m->file); free(m->e); free(m->program); free(m->name);
    memset(m, 0, sizeof *m);
}

/* ---- files ---- */
static char *slurp(const char *path, size_t limit, int part, size_t *n) {      /* the file, or what gzip would make of it when it ends in .gz (read here, no process); NULL if it cannot be read or is over the limit (part: its first limit bytes) */
    size_t cap = 1 << 16, len = 0, k;
    char *b = (char *)malloc(cap);
    int gz = strlen(path) > 3 && !strcmp(path + strlen(path) - 3, ".gz");
    FILE *f = fopen(path, "rb");
    while (f && (k = fread(b + len, 1, cap - len, f)) > 0) { len += k; if (!gz && len > limit) break; if (len == cap) b = (char *)realloc(b, cap *= 2); }
    if (f) fclose(f);
    if (!f) { free(b); return NULL; }
    if (gz) {
        unsigned char *o;
        size_t on;
        int whole;
        if (inflate_gzip((const unsigned char *)b, len, limit + 1, &o, &on, &whole)) { free(b); return NULL; }
        free(b); b = (char *)o; len = on;
    }
    if (len > limit && !part) { free(b); return NULL; }
    if (len > limit) len = limit;
    b = (char *)realloc(b, len + 1); b[len] = 0; *n = len;
    return b;
}
static int header_of(const char *path, size_t cap, meta *m) {          /* the header of a cache file (its first cap bytes) into *m: 1 if it is one */
    size_t n;
    char *t = slurp(path, cap, 1, &n), *cut;
    int ok;
    memset(m, 0, sizeof *m);
    if (!t) return 0;
    if ((cut = strstr(t, "\n\n"))) n = (size_t)(cut - t) + 1;                 /* the rest of a file is source */
    M = *m; ok = stdlib_meta_parse(t, n); *m = M; memset(&M, 0, sizeof M);
    free(t);
    if (!ok || m->version != FORMAT) { drop(m); return 0; }
    return 1;
}
static char *cache_dir(void) {                                          /* $XDG_CACHE_HOME/lispfmt/stdlib, made; NULL if there is nowhere */
    const char *x = getenv("XDG_CACHE_HOME"), *h = getenv("HOME");
    char *d = (char *)malloc(PATH_MAX), *p;
    if (x && *x) snprintf(d, PATH_MAX, "%s/lispfmt/stdlib", x); else if (h && *h) snprintf(d, PATH_MAX, "%s/.cache/lispfmt/stdlib", h); else { free(d); return NULL; }
    for (p = d + 1; (p = strchr(p, '/')); *p++ = '/') { *p = 0; mkdir(d, 0777); }
    mkdir(d, 0777);
    return d;
}
static char *which(const char *name) {
    const char *path = getenv("PATH"), *e;
    char *r = (char *)malloc(PATH_MAX);
    for (; path && *path; path = *e ? e + 1 : e) {
        e = strchrnul(path, ':');
        snprintf(r, PATH_MAX, "%.*s/%s", (int)(e - path), path, name);
        if (e > path && access(r, X_OK) == 0) { struct stat st; if (stat(r, &st) == 0 && S_ISREG(st.st_mode)) return r; }
    }
    free(r);
    return NULL;
}
static FILE *temp_in(const char *dir, char *name) { int fd; snprintf(name, PATH_MAX, "%s/.tmp-XXXXXX", dir); fd = mkstemp(name); return fd < 0 ? NULL : fdopen(fd, "wb"); }

/* the implementation, asked once to write down what it documents: the script's output under a temporary name, then its header and the output in the file, renamed into place */
static int ask(int d, const char *prog, const struct stat *st, const char *dir, const char *final) {
    char t1[PATH_MAX], t2[PATH_MAX];
    const char *a[8], *const *r = run_args[d];
    int i = 0, ok, c;
    FILE *in, *out = NULL, *o1 = temp_in(dir, t1);
    pid_t pid;
    if (!o1) return 0;
    fclose(o1);
    a[i++] = prog;
    for (; *r; r++) a[i++] = *r;
    a[i++] = script_of(d); a[i] = NULL;
    if ((pid = fork()) == 0) {
        int z = open("/dev/null", O_RDWR);
        dup2(z, 0); dup2(z, 1); dup2(z, 2);                                 /* the server's standard output is its protocol */
        setenv("LISPFMT_STDLIB_OUT", t1, 1); alarm(120);
        execv(prog, (char *const *)a); _exit(127);
    }
    ok = pid > 0 && waitpid(pid, &i, 0) == pid && WIFEXITED(i) && WEXITSTATUS(i) == 0;
    if (ok && (in = fopen(t1, "rb")) && (out = temp_in(dir, t2))) {
        fprintf(out, ";; lispfmt: version %d\n;; lispfmt: program %s\n;; lispfmt: stamp %ld %ld\n", FORMAT, prog, (long)st->st_mtime, (long)st->st_size);
        while ((c = getc(in)) != EOF) putc(c, out);
        fclose(in);
        ok = fclose(out) == 0 && rename(t2, final) == 0;
        if (!ok) unlink(t2);
    } else ok = 0;
    unlink(t1);
    return ok;
}

/* ---- where the source is ---- */
static char **roots; static size_t nroots;
static void root_add(const char *p) {                                    /* a directory, as it really is, once; the roots inside another are dropped later */
    char r[PATH_MAX];
    struct stat st;
    if (!p || !*p || !realpath(p, r) || stat(r, &st) || !S_ISDIR(st.st_mode)) return;
    for (size_t i = 0; i < nroots; i++) if (!strcmp(roots[i], r)) return;
    { char *c = dups(r); add(&roots, &nroots, &c, sizeof c); }
}
static void root_join(const char *dir, const char *sub) { char p[PATH_MAX]; if (snprintf(p, sizeof p, "%s/%s", dir, sub) < (int)sizeof p) root_add(p); }
static void roots_under(const char *dir, const char *a, const char *b) {   /* DIR/VERSION/A and DIR/VERSION/B for every version directory */
    struct dirent **l;
    int n = scandir(dir, &l, NULL, alphasort);
    for (int i = 0; i < n; i++) {
        char p[PATH_MAX];
        if (l[i]->d_name[0] != '.') { snprintf(p, sizeof p, "%s/%s", dir, l[i]->d_name); root_join(p, a); root_join(p, b); }
        free(l[i]);
    }
    if (n >= 0) free(l);
}
static void discover(int d, const char *prog, const meta *b) {            /* the source of a dialect: Guile's and Emacs's own load paths (in b), else by convention */
    const char *home = getenv("HOME"), *xdg = getenv("XDG_DATA_DIRS"), *xh = getenv("XDG_DATA_HOME"), *pl = getenv("PLTCOLLECTS");
    char prefix[PATH_MAX], p[PATH_MAX];
    if (!realpath(prog, prefix)) snprintf(prefix, sizeof prefix, "%s", prog);          /* /bin/racket is /usr/bin/racket */
    for (int k = 0; k < 2; k++) { char *s = strrchr(prefix, '/'); if (s) *s = 0; }           /* /usr/bin/racket: /usr */
    if (b) for (size_t i = 0; i < b->nroot; i++) root_add(b->root[i]);
    if (d == 1) {
        root_join(prefix, "share/racket/collects"); root_join(prefix, "share/racket/pkgs");
        if (home) { snprintf(p, sizeof p, "%s/.local/share/racket", home); roots_under(p, "collects", "pkgs"); snprintf(p, sizeof p, "%s/.racket", home); roots_under(p, "collects", "pkgs"); }
        for (const char *s = pl; s && *s; ) { const char *e = strchrnul(s, ':'); char *c = dupn(s, (size_t)(e - s)); root_add(c); free(c); s = *e ? e + 1 : e; }
    } else if (d == 3) {
        static const char *const home_dirs[] = { ".quicklisp/dists/quicklisp/software", "quicklisp/dists/quicklisp/software", "quicklisp/local-projects", ".roswell/lisp/quicklisp/dists/quicklisp/software", ".local/share/common-lisp/source", 0 };
        root_join(prefix, "lib/sbcl/contrib"); root_join(prefix, "share/common-lisp/source");
        for (const char *s = xdg && *xdg ? xdg : "/usr/local/share:/usr/share"; *s; ) { const char *e = strchrnul(s, ':'); snprintf(p, sizeof p, "%.*s/common-lisp/source", (int)(e - s), s); root_add(p); s = *e ? e + 1 : e; }
        if (xh && *xh) root_join(xh, "common-lisp/source");
        for (int i = 0; home && home_dirs[i]; i++) root_join(home, home_dirs[i]);
    }
}
static void nested_out(void) {                                           /* /share/guile/3.0 and /share/guile name one library: the parent is kept */
    size_t k = 0;
    for (size_t i = 0; i < nroots; i++) {
        int in = 0;
        for (size_t j = 0; j < nroots; j++) { size_t l = strlen(roots[j]); in |= j != i && l < strlen(roots[i]) && !strncmp(roots[j], roots[i], l) && roots[i][l] == '/'; }
        if (in) free(roots[i]); else roots[k++] = roots[i];
    }
    nroots = k;
}
static int source_of(const char *path, int d) {                         /* a file of the dialect, a compressed one by what it is under the .gz */
    size_t l = strlen(path);
    char *b = dups(path);
    int r;
    if (l > 3 && !strcmp(b + l - 3, ".gz")) b[l - 3] = 0;
    r = ix_dialect_of_path(b) == d;
    free(b);
    return r;
}
static size_t walk(int d, char ***out) {                                 /* the files under the roots, breadth first, none in a dot directory, at most MAXFILES */
    size_t n = 0, q = 0, nq = 0;
    char **queue = NULL;
    *out = NULL;
    for (size_t i = 0; i < nroots; i++) { char *c = dups(roots[i]); add(&queue, &nq, &c, sizeof c); }
    for (; q < nq && n < MAXFILES; q++) {
        struct dirent **l;
        int m = scandir(queue[q], &l, NULL, alphasort);
        for (int i = 0; i < m; i++) {
            char *p = (char *)malloc(strlen(queue[q]) + strlen(l[i]->d_name) + 2);
            struct stat st;
            sprintf(p, "%s/%s", queue[q], l[i]->d_name);
            if (l[i]->d_name[0] == '.' || stat(p, &st)) free(p);
            else if (S_ISDIR(st.st_mode)) add(&queue, &nq, &p, sizeof p);
            else if (n < MAXFILES && source_of(p, d)) add(out, &n, &p, sizeof p); else free(p);
            free(l[i]);
        }
        if (m >= 0) free(l);
    }
    for (size_t i = 0; i < nq; i++) free(queue[i]);
    free(queue);
    return n;
}

/* ---- a library ---- */
typedef struct { int state; meta m; ix_file **read; } lib;      /* state 0 not tried, 1 ready, 2 there is none */
static lib L[4];
static char *builtins_path[4];
static int is_builtin(int d, const char *path) { return builtins_path[d] && !strcmp(path, builtins_path[d]); }
static char **res_url, **res_tree; static size_t nres;                  /* the URLs of the setting resolved so far, and the trees they gave */
static int hold_urls;                                                    /* the sources named by URL are left to a process of the server's */
static char *saved_setting;
static int download_ok;                                                  /* download-sources */
static void (*report_fn)(const char *);                                 /* where the fetching of a source says what it does */
static int mode = 1;                                                     /* 0 off, 1 as found, 2 the roots of the setting */
static char **cfg_roots; static size_t ncfg;

static int by_entry(const void *a, const void *b) { const entry *x = (const entry *)a, *y = (const entry *)b; int c = strcmp(x->name, y->name); return c ? c : (x->file > y->file) - (x->file < y->file); }
static size_t files_in(const meta *m) { size_t k = 0; for (size_t i = 0; i < m->nfile; i++) if (!i || strcmp(m->file[i].path, m->file[i - 1].path)) k++; return k; }      /* the files of an index (a file may be several parts) */
static int same_roots(const meta *m) { if (m->nroot != nroots) return 0; for (size_t i = 0; i < nroots; i++) if (strcmp(m->root[i], roots[i])) return 0; return 1; }
static void index_part(int d, char *text, size_t len, part p, meta *m) {      /* what one file (or part of one; the text is the file's, it is taken) defines at its top level */
    size_t base = m->nfile;
    ix_file *f;
    p.path = dups(p.path);
    add(&m->file, &m->nfile, &p, sizeof p);
    if (!text) return;
    f = ix_read(p.path, text, len, d);
    for (size_t j = 0; j < f->ndefs; j++) {
        const ix_def *x = &f->defs[j];
        entry e = { NULL, x->kind, base };
        if (!x->outline || x->scope != -1 || strpbrk(x->name, " \t\r\n")) continue;
        e.name = dups(x->name); add(&m->e, &m->ne, &e, sizeof e);
    }
    ix_release(f);
}
static char *read_part(const part *p, size_t limit, size_t *n) {         /* the text of a part, behind as many newlines as lines come before it, so that its positions are the file's */
    FILE *in;
    char *t;
    if (!p->len) return slurp(p->path, limit, 0, n);
    if (!(in = fopen(p->path, "rb"))) return NULL;
    t = (char *)malloc(p->line + p->len + 1);
    memset(t, '\n', p->line);
    if (fseek(in, (long)p->off, SEEK_SET) || fread(t + p->line, 1, p->len, in) != p->len) { free(t); t = NULL; } else { t[p->line + p->len] = 0; *n = p->line + p->len; }
    fclose(in);
    return t;
}
static void index_files(int d, char **paths, size_t n, meta *m) {
    for (size_t i = 0; i < n; i++) {
        size_t len, off = 0, line = 0;
        char *text = slurp(paths[i], is_builtin(d, paths[i]) ? BUILTIN_BYTES : SOURCE_BYTES, 0, &len);
        part p = { paths[i], 0, 0, 0 };
        if (!text || !is_builtin(d, paths[i])) { index_part(d, text, len, p, m); continue; }
        while (off < len) {                                             /* what the implementation wrote is cut at a blank line every CHUNK bytes: a file is read in time that grows with its definitions' square */
            char *cut = off + CHUNK < len ? (char *)memmem(text + off + CHUNK, len - off - CHUNK, "\n\n", 2) : NULL;
            size_t end = cut ? (size_t)(cut - text) + 2 : len, k;
            char *t = (char *)malloc(line + end - off + 1);
            memset(t, '\n', line); memcpy(t + line, text + off, end - off); t[line + end - off] = 0;
            p.off = off; p.len = end - off; p.line = line;
            index_part(d, t, line + end - off, p, m);
            for (k = off; k < end; k++) line += text[k] == '\n';
            off = end;
        }
        free(text);
    }
    qsort(m->e, m->ne, sizeof *m->e, by_entry);
}
static void write_index(const char *dir, const char *final, const char *prog, const struct stat *st, const meta *m) {
    char t[PATH_MAX];
    FILE *o = temp_in(dir, t);
    if (!o) return;
    fprintf(o, ";; lispfmt: version %d\n;; lispfmt: program %s\n;; lispfmt: stamp %ld %ld\n", FORMAT, prog, (long)st->st_mtime, (long)st->st_size);
    for (size_t i = 0; i < m->nroot; i++) fprintf(o, ";; lispfmt: root %s\n", m->root[i]);
    for (size_t i = 0; i < m->nfile; i++) fprintf(o, ";; lispfmt: file %zu %zu %zu %s\n", m->file[i].off, m->file[i].len, m->file[i].line, m->file[i].path);
    for (size_t i = 0; i < m->ne; i++) fprintf(o, ";; lispfmt: def %s %d %zu\n", m->e[i].name, m->e[i].kind, m->e[i].file);
    if (fclose(o) || rename(t, final)) unlink(t);
}
static int load(int d) {
    lib *l = &L[d];
    char *prog = which(program[d]), *dir = cache_dir(), bpath[PATH_MAX] = "", ipath[PATH_MAX] = "", **paths;
    struct stat st;
    meta b, idx;
    size_t n;
    if (l->state) return l->state == 1;
    l->state = 2;
    memset(&b, 0, sizeof b); memset(&idx, 0, sizeof idx);
    if (!mode || (prog && stat(prog, &st))) { free(prog); free(dir); return 0; }
    if (prog && dir) {
        snprintf(ipath, sizeof ipath, "%s/%s.index", dir, dname[d]);
        if (script_of(d)) {                                              /* what the implementation knows of itself: asked once for each binary */
            snprintf(bpath, sizeof bpath, "%s/%s-builtins.%s", dir, dname[d], bext[d]);
            if (!(header_of(bpath, HEADER_BYTES, &b) && b.program && !strcmp(b.program, prog) && b.mtime == st.st_mtime && b.size == st.st_size)) {
                drop(&b);
                if (!ask(d, prog, &st, dir, bpath) || !header_of(bpath, HEADER_BYTES, &b)) { bpath[0] = 0; drop(&b); }
            }
        }
    }
    roots = NULL; nroots = 0;
    if (mode == 2) {
        int skipped = 0;
        for (size_t i = 0; i < ncfg; i++) {
            if (source_url(cfg_roots[i])) {
                if (hold_urls) continue;                         /* the server fetches it in a process of its own */
                /* a source named by URL is a root once it is fetched (download-sources), else it is left out */
                char *t = NULL;
                if (download_ok) {                                   /* each URL is resolved once for the setting: the four libraries share the answer */
                    for (size_t z = 0; z < nres && !t; z++) if (!strcmp(res_url[z], cfg_roots[i])) t = dups(res_tree[z]);
                    if (!t && (t = source_resolve(cfg_roots[i], 1, report_fn))) { char *u = dups(cfg_roots[i]), *w = dups(t); size_t a = nres, b = nres; add(&res_url, &a, &u, sizeof u); add(&res_tree, &b, &w, sizeof w); nres = a; }
                }
                if (t) { root_add(t); free(t); } else if (!download_ok) skipped = 1;
            } else root_add(cfg_roots[i]);
        }
        if (skipped && report_fn) report_fn("sources: URLs in stdlib need download-sources: true");
    }
    else if (prog) discover(d, prog, bpath[0] ? &b : NULL);
    nested_out();
    n = walk(d, &paths);                                                     /* the files under the roots now: a package installed since the cache was made changes their number */
    if (prog && dir && header_of(ipath, BUILTIN_BYTES, &idx) && idx.program && !strcmp(idx.program, prog) && idx.mtime == st.st_mtime && idx.size == st.st_size && same_roots(&idx)
        && files_in(&idx) == n + (bpath[0] ? 1 : 0)
        && (!bpath[0] || (idx.nfile && !strcmp(idx.file[idx.nfile - 1].path, bpath)))) {
        l->m = idx;
        for (size_t i = 0; i < n; i++) free(paths[i]);
        free(paths);
    } else {
        drop(&idx);
        if (bpath[0]) { char *p = dups(bpath); add(&paths, &n, &p, sizeof p); free(builtins_path[d]); builtins_path[d] = dups(bpath); }
        for (size_t i = 0; i < nroots; i++) { char *c = dups(roots[i]); add(&l->m.root, &l->m.nroot, &c, sizeof c); }
        index_files(d, paths, n, &l->m);
        if (prog && dir) write_index(dir, ipath, prog, &st, &l->m);
        for (size_t i = 0; i < n; i++) free(paths[i]);
        free(paths);
    }
    if (bpath[0] && !builtins_path[d]) builtins_path[d] = dups(bpath);
    for (size_t i = 0; i < nroots; i++) free(roots[i]);
    free(roots); roots = NULL; nroots = 0;
    drop(&b); free(prog); free(dir);
    l->read = (ix_file **)calloc(l->m.nfile + 1, sizeof *l->read);
    l->state = l->m.ne ? 1 : 2;
    return l->state == 1;
}

void stdlib_report(void (*report)(const char *)) { report_fn = report; }
void stdlib_hold_urls(int hold) { hold_urls = hold; }
void stdlib_configure(const char *setting, int download) {
    download_ok = download;
    if (setting != saved_setting) { char *c = setting ? dupn(setting, strlen(setting)) : NULL; free(saved_setting); saved_setting = c; }
    for (size_t i = 0; i < ncfg; i++) free(cfg_roots[i]);
    free(cfg_roots); cfg_roots = NULL; ncfg = 0;
    for (size_t i = 0; i < nres; i++) { free(res_url[i]); free(res_tree[i]); }
    free(res_url); free(res_tree); res_url = res_tree = NULL; nres = 0;
    for (int d = 0; d < 4; d++) { for (size_t i = 0; i < L[d].m.nfile && L[d].read; i++) if (L[d].read[i]) ix_release(L[d].read[i]); free(L[d].read); drop(&L[d].m); memset(&L[d], 0, sizeof L[d]); free(builtins_path[d]); builtins_path[d] = NULL; }
    mode = 1;
    if (!setting || !strcmp(setting, "true")) return;
    if (!strcmp(setting, "false")) { mode = 0; return; }
    mode = 2;
    for (const char *s = setting; *s; ) { const char *e = strchrnul(s, '\n'); char *c = dupn(s, (size_t)(e - s)); add(&cfg_roots, &ncfg, &c, sizeof c); s = *e ? e + 1 : e; }
}

void stdlib_reload(void) { stdlib_configure(saved_setting, download_ok); }
char *stdlib_warm(int d) {
    char *r;
    size_t names = 0;
    if (d < 0 || d > 3 || !load(d)) return NULL;
    for (size_t i = 0; i < L[d].m.ne; i++) names += !i || strcmp(L[d].m.e[i].name, L[d].m.e[i - 1].name);
    if (!names) return NULL;
    r = (char *)malloc(strlen(dname[d]) + strlen(program[d]) + 48);
    sprintf(r, "%s: %s, %zu names", dname[d], program[d], names);
    return r;
}
size_t stdlib_names(int d, const char *typed, std_name **out) {
    size_t n = 0;
    *out = NULL;
    if (!*typed || d < 0 || d > 3 || !load(d)) return 0;
    for (int pass = 0; pass < 2; pass++)
        for (size_t i = 0; i < L[d].m.ne && n < MAXNAMES; i++) {
            const char *name = L[d].m.e[i].name;
            int prefix = !strncasecmp(name, typed, strlen(typed));
            std_name x = { name, L[d].m.e[i].kind };
            if (i && !strcmp(name, L[d].m.e[i - 1].name)) continue;
            if (pass ? !prefix && strcasestr(name, typed) : prefix) add(out, &n, &x, sizeof x);
        }
    return n;
}

static int rank_of(int d, const ix_site *s) { return is_builtin(d, s->file->path) ? 2 : s->file->defs[s->def].sig ? 0 : 1; }
size_t stdlib_sites(int d, const char *name, ix_site **out) {
    size_t n = 0, lo = 0, hi;
    *out = NULL;
    if (d < 0 || d > 3 || !load(d)) return 0;
    for (hi = L[d].m.ne; lo < hi; ) { size_t m = (lo + hi) / 2; if (strcmp(L[d].m.e[m].name, name) < 0) lo = m + 1; else hi = m; }
    for (size_t i = lo; i < L[d].m.ne && !strcmp(L[d].m.e[i].name, name); i++) {
        size_t fi = L[d].m.e[i].file, len;
        ix_file *f;
        if (i > lo && L[d].m.e[i - 1].file == fi) continue;
        if (!L[d].read[fi]) {
            char *text = read_part(&L[d].m.file[fi], SOURCE_BYTES, &len);
            if (!text) continue;
            L[d].read[fi] = ix_read(L[d].m.file[fi].path, text, len, d);
        }
        f = L[d].read[fi];
        for (size_t j = 0; j < f->ndefs; j++)
            if (f->defs[j].outline && f->defs[j].scope == -1 && !strcmp(f->defs[j].name, name)) { ix_site s = { f, j }; add(out, &n, &s, sizeof s); }
    }
    for (size_t i = 1; i < n; i++) {                                     /* a stable sort by rank */
        ix_site s = (*out)[i];
        size_t j = i;
        for (; j && rank_of(d, &(*out)[j - 1]) > rank_of(d, &s); j--) (*out)[j] = (*out)[j - 1];
        (*out)[j] = s;
    }
    return n;
}
