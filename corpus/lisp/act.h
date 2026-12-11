/* act.h -- the code actions that need the tree of a text (sift's analysis.scm refactors and imports.scm sorting), for the language server (lsp.c).
   The tree is read by the grammar scheme-act.hbnf (every datum calls a hook; act.c builds the tree from them); offsets are BYTE offsets.
   One text at a time: act_read makes the tree the other functions look at, until the next act_read. */
#ifndef ACT_H
#define ACT_H
#include <stddef.h>

typedef struct { size_t b, e; char *text; } act_edit;                           /* the span [b, e) of the text is replaced by text */
typedef struct { char *title; const char *kind; act_edit *edit; size_t n; } act_action;

void act_read(int dialect, const char *text, size_t n);                         /* dialect as lsp.h */
int act_top_at(size_t at, size_t *b, size_t *e);                                /* the top-level form that holds `at': 1 and its span, else 0 */
size_t act_extract(size_t at, act_action **out);                                /* refactor.extract: a lambda to a definition or a procedure, an expression to a let or a procedure */
size_t act_inline(size_t at, act_action **out);                                 /* refactor.inline: the call of a procedure of one expression, by the body */
char *act_sort_imports(void);                                                   /* the text with the specs of (import ...) and the #:use-module clauses in order (free it), or NULL if none moves */
void act_free(act_action *a, size_t n);
#endif
