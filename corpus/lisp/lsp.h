/* lsp.h -- between lispfmt.c (which holds the configuration, the dialects, the formatters and the linters) and lsp.c (the language server): what the
   server asks of the program.  Every function takes the dialect as 0 scheme, 1 racket, 2 elisp, 3 cl. */
#ifndef LSP_H
#define LSP_H
#include <stddef.h>

typedef struct { size_t line, col; const char *rule, *code; int severity; char *msg; size_t blen; } lsp_finding;   /* line and column from 1, the column in characters; severity 0 info, 1 warning, 2 error; blen: the bytes the finding names from its place, 0 for one character */

int lispfmt_lsp(void);                                                         /* the server on standard input and output: the exit status */
void lsp_svc_init(void);                                                       /* read the configuration (once) */
int lsp_svc_dialect(const char *language, const char *path, const char *text, size_t n);   /* the dialect of a document, or -1 */
char *lsp_svc_format(int dialect, const char *text, size_t n, char *err, size_t errlen);    /* the formatted text (free it), or NULL with the reason in err */
char *lsp_svc_fix(int dialect, const char *text, size_t n, char *err, size_t errlen);       /* the text with every fix made (free it), or NULL */
char *lsp_svc_fix_only(int dialect, const char *text, size_t n, const char *rule, char *err, size_t errlen);   /* the text with the fixes of one rule made (free it), or NULL */
int lsp_svc_lint(int dialect, const char *name, const char *text, size_t n, lsp_finding **out, size_t *count, char *err, size_t errlen);   /* 0, and the findings in order (free them with lsp_svc_free); else 1 */
int lsp_svc_quickfix(int dialect, const char *text, size_t n, size_t line, size_t col, const char *rule, size_t *b, size_t *e, char **rep);   /* the fix of the one finding at line:col: [*b, *e) is replaced by *rep (free it); 1 if it has none */
int lsp_svc_flag(const char *key);                                             /* a boolean setting (optimize-imports, sort-imports): 0 when the configuration says it is off */
void lsp_svc_free(lsp_finding *f, size_t count);
const char *lsp_svc_option(const char *key);                                   /* a setting of the configuration (the command line's over the files'), or NULL */
const char *lsp_svc_describe(const char *rule);                                /* what a rule is for (rules.inc), or NULL */
#endif
