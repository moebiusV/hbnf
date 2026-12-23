/* hbnf-layout-ast.c -- the layout `ast` (layouts/ast/ir.hbnf), run.  See hbnf-layout.c. */

/* Each layout's generated parser has the entry points parse_text and parse_text_n; with several in one program they take other names.
   These two #defines are the only ones, and are used for nothing else. */
#define parse_text ly_ast_parse_text
#define parse_text_n ly_ast_parse_text_n
#include "../layouts/ast/ir.c"
#undef parse_text
#undef parse_text_n
#include "hbnf-layout-walk.h"

int hbnf_layout_ast(const char *text, size_t len, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave, char *err, size_t errlen) {
    return ly_run(ly_ast_parse_text_n, text, len, enter, atom, leave, err, errlen);
}
