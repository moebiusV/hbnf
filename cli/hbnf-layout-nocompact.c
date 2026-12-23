/* hbnf-layout-nocompact.c -- the layout `nocompact` (layouts/nocompact/ir.hbnf), run.  See hbnf-layout.c. */

/* Each layout's generated parser has the entry points parse_text and parse_text_n; with several in one program they take other names.
   These two #defines are the only ones, and are used for nothing else. */
#define parse_text ly_nocompact_parse_text
#define parse_text_n ly_nocompact_parse_text_n
#include "../layouts/nocompact/ir.c"
#undef parse_text
#undef parse_text_n
#include "hbnf-layout-walk.h"

int hbnf_layout_nocompact(const char *text, size_t len, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave, char *err, size_t errlen) {
    return ly_run(ly_nocompact_parse_text_n, text, len, enter, atom, leave, err, errlen);
}
