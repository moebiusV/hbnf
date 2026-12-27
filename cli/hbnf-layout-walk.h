/* hbnf-layout-walk.h -- what every layout's C file shares: the tree a layout's generated parser leaves, walked and handed to the caller.
   Included after the generated parser (layouts/NAME/ir.c), whose types it uses; the rules of every layout are called `form`, `op`, `value`. */
#include <stdbool.h>
#include "hbnf_skalibs.h"

typedef void (*ly_enter_fn)(const char *op, size_t n);
typedef void (*ly_atom_fn)(const char *s, size_t n, int quoted);
typedef void (*ly_leave_fn)(void);

static int ly_hex(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : 0; }

/* A token, a symbol or a string in double quotes, with its escapes read (hbnf-ir(5)); the bytes go to a buffer the caller frees. */
static char *ly_decode(hbnf_str tok, size_t *out_n, int *quoted) {
    const char *s = hbnf_sp(tok);
    size_t n = hbnf_sn(tok), i = 0, at = 0;
    char *buf = (char *)hbnf_new(n + 1, 1);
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

static void ly_walk(const form_t *nd, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave) {
    const struct form_1_s *v;
    const struct form_2_s *k;
    size_t n;
    int q;
    char *buf = ly_decode(nd->op, &n, &q);
    enter(buf, n);
    free(buf);
    for (v = nd->form_1.head; v; v = v->_link) {
        buf = ly_decode(v->value, &n, &q);
        atom(buf, n, q);
        free(buf);
    }
    for (k = nd->form_2.head; k; k = k->_link) ly_walk(&k->form, enter, atom, leave);
    leave();
}


/* Read text with the parser of the layout (its entry point, which the layout's file names), and walk the tree. */
static int ly_run(bool (*parse)(const char *, size_t, top_t *, char *, size_t, size_t *, size_t *), const char *text, size_t len,
                  ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave, char *err, size_t errlen) {
    top_t tree;
    size_t line, col;
    if (!parse(text, len, &tree, err, errlen, &line, &col)) return 1;
    ly_walk(&tree, enter, atom, leave);
    return 0;
}
