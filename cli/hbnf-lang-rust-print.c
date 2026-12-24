/* hbnf-lang-rust-print.c -- the pass `print` of languages/rust (languages/rust/print.hbnf), run.  See hbnf-layout.c. */

/* Each generated parser has the entry points parse_text and parse_text_n; with several in one program they take other names. */
#define parse_text lg_rust_print_parse_text
#define parse_text_n lg_rust_print_parse_text_n
#include "../languages/rust/print.c"
#undef parse_text
#undef parse_text_n
#include "hbnf-layout-walk.h"

int hbnf_lang_rust_print(const char *text, size_t len, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave, char *err, size_t errlen) {
    return ly_run(lg_rust_print_parse_text_n, text, len, enter, atom, leave, err, errlen);
}
