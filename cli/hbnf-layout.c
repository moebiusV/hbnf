/* hbnf-layout.c -- a layout of the Parser IR, run (ROADMAP 3.2, E1).
 *
 * The IR is text (hbnf-ir(5)).  A layout is a grammar over that text, made into C by hbnf and kept in the tree (layouts/NAME/ir.c, made by
 * scripts/gen-layouts.sh); it reads the text, with the rewrites the grammar holds (`=>`), and this file walks the tree it leaves and hands
 * it to the caller, one call for each node and atom, so that the Ada side builds its own tree without a reader of its own.
 *
 *   hbnf_layout_run (name, text, len, enter, atom, leave, err, errlen) returns 0 when it ran, else 1 with a message in err.
 */

/* Two generated parsers are in the program (the one that reads a grammar's command line, cli/hbnf-cli.c, and this layout's), and their
   entry points would clash: these two #defines give the layout's other names, and are used for nothing else. */
#define parse_text ly_parse_text
#define parse_text_n ly_parse_text_n
#include "../layouts/ast/ir.c"
#undef parse_text
#undef parse_text_n

typedef void (*ly_enter_fn)(const char *op, size_t n);
typedef void (*ly_atom_fn)(const char *s, size_t n, int quoted);
typedef void (*ly_leave_fn)(void);

static int ly_hex(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : 0; }

/* A token, a symbol or a string in double quotes, with its escapes read (hbnf-ir(5)); the bytes go to a buffer the caller frees. */
static char *ly_decode(hbnf_str tok, size_t *out_n, int *quoted) {
    const char *s = hbnf_sp(tok);
    size_t n = hbnf_sn(tok), i = 0, at = 0;
    char *buf = (char *)malloc(n + 1);
    *quoted = n >= 2 && s[0] == '"';
    if (*quoted) { i = 1; n--; }
    while (i < n) {
        if (s[i] == '\\' && i + 1 < n) {
            char c = s[i + 1];
            if (c == 'e') { i += 2; continue; }
            if (c == 'x' && i + 3 < n) { buf[at++] = (char)(ly_hex(s[i + 2]) * 16 + ly_hex(s[i + 3])); i += 4; continue; }
            buf[at++] = c == 'n' ? '\n' : c == 't' ? '\t' : c == 'r' ? '\r' : c;
            i += 2;
            continue;
        }
        buf[at++] = s[i++];
    }
    *out_n = at;
    return buf;
}

static void ly_walk(const node_t *nd, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave) {
    const struct node_1_s *v;
    const struct node_2_s *k;
    size_t n;
    int q;
    char *buf = ly_decode(nd->op, &n, &q);
    enter(buf, n);
    free(buf);
    for (v = nd->node_1.head; v; v = v->_link) {
        buf = ly_decode(v->value, &n, &q);
        atom(buf, n, q);
        free(buf);
    }
    for (k = nd->node_2.head; k; k = k->_link) ly_walk(&k->node, enter, atom, leave);
    leave();
}

int hbnf_layout_run(const char *name, const char *text, size_t len, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave,
                    char *err, size_t errlen) {
    top_t tree;
    size_t line, col;
    if (strcmp(name, "ast") != 0) {
        snprintf(err, errlen, "no layout named `%s`", name);
        return 1;
    }
    if (!ly_parse_text_n(text, len, &tree, err, errlen, &line, &col)) return 1;
    ly_walk(&tree, enter, atom, leave);
    return 0;
}
