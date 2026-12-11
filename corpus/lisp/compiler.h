/* compiler.h -- the compiler's second opinion (sift's compiler.scm): the implementation a dialect has (guild for Scheme, emacs for Emacs Lisp, sbcl for Common Lisp) is asked
   about the text of a buffer, on a temporary copy of it, and what it prints is read as diagnostics (grammar/compiler-out.hbnf).  The compiler runs as a process of its own
   that the caller reads from a file descriptor, so the language server goes on answering while it works.  ISC licence, Copyright (c) 2026 David Walther */
#ifndef LISPFMT_COMPILER_H
#define LISPFMT_COMPILER_H
#include <stddef.h>

typedef struct { int severity; char *tool, *message; size_t line, col, eline, ecol; } cd_diag;     /* severity: 1 error, 2 warning, 3 note; positions from 0, in characters */
enum { CD_OK, CD_UNAVAILABLE, CD_FAILED };       /* the compiler ran; there is none; it could not get as far as reading the buffer (a package or a dependency is missing) */
typedef struct cd_job cd_job;

int cd_available(int dialect);                  /* 0 Scheme, 1 Racket, 2 Emacs Lisp, 3 Common Lisp: the program is on PATH (Racket has none) */
const char *cd_tool(int dialect);               /* "guild", "emacs", "sbcl" */
/* Start the compiler on `text' (a copy is written to a directory of its own; nothing is written into the project).  `file' is the buffer's path, `root' the project's: both are put on
   the load path.  NULL when it cannot be started. */
cd_job *cd_start(int dialect, const char *text, size_t n, const char *file, const char *root);
int cd_fd(const cd_job *job);                   /* where its output is read from */
int cd_pump(cd_job *job);                       /* read what has arrived: 1 when the output is at its end (or too long), else 0 */
int cd_expired(const cd_job *job);              /* it has run for longer than the compiler is given */
/* Wait for it, read its output as findings (*out, free with cd_free), clean up and free the job; the status. */
int cd_finish(cd_job *job, cd_diag **out, size_t *n);
void cd_cancel(cd_job *job);                    /* kill it, clean up and free the job */
void cd_free(cd_diag *d, size_t n);

/* what the generated reader of the output (grammar/compiler-out.hbnf) tells compiler.c */
void cd_set(int slot, const char *text, size_t len);
void cd_located(void);
void cd_bare(void);
void cd_sb_caught(void);
void cd_sb_form(void);
void cd_sb_five(const char *text, size_t len);
void cd_sb_three(const char *text, size_t len);
void cd_sb_end(void);
void cd_sb_block(void);
#endif
