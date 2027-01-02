/* hbnf-lang-rust-items.c -- the pass `items` of languages/rust (languages/rust/items.hbnf), run: an item is read and
   written back from its tree.  See hbnf-lang.c. */

/* Each generated parser has the entry points parse_text and parse_text_n; with several in one program they take other names. */
#define parse_text lg_rust_items_parse_text
#define parse_text_n lg_rust_items_parse_text_n
#include "../languages/rust/items.c"
#undef parse_text
#undef parse_text_n
#include <stdlib.h>

int hbnf_lang_rust_items(const char *text, size_t len, char **out, char *err, size_t errlen) {
    item_t tree;
    size_t line, col, n;
    memset(&tree, 0, sizeof tree);
    if (!lg_rust_items_parse_text_n(text, len, &tree, err, errlen, &line, &col)) return 1;
    n = write_item(parse_ctx(), &tree, 0, 0);
    if (!(*out = (char *)malloc(n + 1))) return 1;
    write_item(parse_ctx(), &tree, *out, n + 1);
    return 0;
}
