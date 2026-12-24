/* hbnf-lang-rust-ir.c -- the pass `ir` of languages/rust (languages/rust/ir.hbnf), run.  See hbnf-layout.c. */

/* Each generated parser has the entry points parse_text and parse_text_n; with several in one program they take other names. */
#define parse_text lg_rust_ir_parse_text
#define parse_text_n lg_rust_ir_parse_text_n
#include "../languages/rust/ir.c"
#undef parse_text
#undef parse_text_n
#include "hbnf-layout-walk.h"

int hbnf_lang_rust_ir(const char *text, size_t len, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave, char *err, size_t errlen) {
    return ly_run(lg_rust_ir_parse_text_n, text, len, enter, atom, leave, err, errlen);
}
