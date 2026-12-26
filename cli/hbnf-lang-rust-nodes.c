/* hbnf-lang-rust-nodes.c -- the pass `nodes` of languages/rust (languages/rust/nodes.hbnf), run.  See hbnf-lang.c. */

/* Each generated parser has the entry points parse_text and parse_text_n; with several in one program they take other names. */
#define parse_text lg_rust_nodes_parse_text
#define parse_text_n lg_rust_nodes_parse_text_n
#include "../languages/rust/nodes.c"
#undef parse_text
#undef parse_text_n
#include <stdlib.h>
#include <string.h>

/* The root of a pass yields its whole output as text: a copy of it, for the caller to free. */
int hbnf_lang_rust_nodes(const char *text, size_t len, char **out, char *err, size_t errlen) {
    top_t tree;
    size_t line, col;
    memset(&tree, 0, sizeof tree);
    if (!lg_rust_nodes_parse_text_n(text, len, &tree, err, errlen, &line, &col)) return 1;
    *out = strdup(tree.str ? tree.str : "");
    return *out ? 0 : 1;
}
