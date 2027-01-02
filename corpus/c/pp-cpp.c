/* A GNU C99 pretty-printer that reads the program with its preprocessor, on the parser hbnf generates from gnu99-cpp.hbnf.
 *
 *   hbnf corpus/c/gnu99-cpp.hbnf --backend=c --writer --ast > gnu99.c
 *   cc -include gnu99.c -o ppcpp corpus/c/pp-cpp.c        (or: sh tests/c-cpp.sh)
 *   ./ppcpp [-c] [-I dir] [-D name[=value]] [-U name] program.c > pretty.c
 * A program that includes <stddef.h> or <stdarg.h> needs the compiler's own headers: -I "$(gcc -print-file-name=include)".
 *
 * The program is parsed as gcc would read it: headers are included, macros expanded, conditionals obeyed.  What is written
 * is the program as it stands, laid out: its #include and #define lines, its macro uses and the branches not taken are
 * not expanded.  The tree gives the layout.  For each token of the tree the parser says where it came from (hbnf_source_span):
 * one of a header's is passed over, those of a macro's expansion stand for the one use, written once, and what of the
 * program lies between two tokens is kept: comments and # lines laid out, anything else (a branch not taken, a macro that
 * expands to nothing) just as it was.
 */
#include "pp-layout.c"

typedef struct {
    pp_t pp;                        /* the layout; pp.buf holds what goes before the token at hand */
    const char *read;               /* the text the tree was read from, not yet stepped over */
    const char *text;               /* the program */
    size_t done;                    /* how much of the program is written */
    char *out;
    size_t len, cap;
} cpp_t;

static void emit(cpp_t *c, const char *s, size_t n) {
    hbnf_readyplus(&c->out, &c->cap, c->len, n + 1);
    memcpy(c->out + c->len, s, n);
    c->len += n;
    c->out[c->len] = 0;
}

static int word(int ch) { return ch == '_' || (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z'); }

/* whether the program from done to `to` is only white space, comments and # lines */
static int only_trivia(const cpp_t *c, size_t to) {
    const char *q = c->text + c->done, *at;
    size_t n;
    int lines;
    while (trivia(&q, c->text + to, &at, &n, &lines)) { }
    return q >= c->text + to;
}

static const char *layout(void *ctx, int ev, const char *s) {
    cpp_t *c = ctx;
    pp_t *p = &c->pp;
    const char *at, *sep;
    hbnf_ctx *hbnf_x = parse_ctx();   /* what the parse left */
    size_t n, from, to, tn;
    int lines;

    if (ev != 0) return spacing(p, ev, s);
    if (p->lost) return "";
    if (!c->read) c->read = hbnf_text_read(hbnf_x);
    while (trivia(&c->read, NULL, &at, &tn, &lines)) { }
    n = strlen(s);
    if (strncmp(c->read, s, n) != 0) { p->lost = 1;  return ""; }
    at = c->read;
    c->read += n;
    if (!hbnf_source_span(hbnf_x, at, n, &from, &to)) return "";                  /* a header's */

    if (from < c->done) {                                            /* more of a macro use that is written */
        spacing(p, 0, s);                                            /* it still opens and closes blocks */
        if (to > c->done) { emit(c, c->text + c->done, to - c->done);  c->done = to; }
        return "";
    }
    if (only_trivia(c, from)) {
        p->src = c->text + c->done;
        p->end = c->text + from;
        sep = before(p, s);
        if (!*sep && c->len && word((unsigned char)c->out[c->len - 1]) && word((unsigned char)c->text[from])) sep = " ";
        /* lines kept whole end their own line, and a # line is not indented */
        if (c->len && c->out[c->len - 1] == '\n' && *sep == '\n') sep++;
        emit(c, sep, strlen(sep));
        if (c->text[from] == '#') while (c->len && c->out[c->len - 1] == ' ') c->out[--c->len] = 0;
    } else {
        spacing(p, 0, s);
        p->started = 1;
        emit(c, c->text + c->done, from - c->done);
    }
    emit(c, c->text + from, to - from);
    c->done = to;
    return "";
}

/* Parse the program and lay it out; NULL when it does not parse. */
static char *pretty(const char *text, char *err, size_t errlen) {
    static struct translation_unit_list tree;
    size_t line_, col, end;
    cpp_t st;
    int lines;

    memset(&tree, 0, sizeof tree);
    if (!parse_text(text, &tree, err, errlen, &line_, &col)) return NULL;
    memset(&st, 0, sizeof st);
    st.text = text;
    parse_ctx()->write_layout = layout;
    parse_ctx()->write_layout_ctx = &st;
    emit(&st, "", 0);
    if (write_translation_unit(parse_ctx(), &tree, NULL, 0) == (size_t)-1) { snprintf(err, errlen, "%s", parse_ctx()->write_error); return NULL; }
    if (st.pp.lost) {
        snprintf(err, errlen, "what is written is not the tokens that were read, after: %.60s", st.len > 60 ? st.out + st.len - 60 : st.out);
        return NULL;
    }
    end = strlen(text);
    if (only_trivia(&st, end)) {
        st.pp.src = text + st.done;
        st.pp.end = NULL;
        st.pp.started = st.len != 0;
        comments(&st.pp, 0, st.len == 0, 0, &lines);
        emit(&st, st.pp.buf ? st.pp.buf : "", st.pp.len);
        emit(&st, "\n", 1);
    } else
        emit(&st, text + st.done, end - st.done);
    free(st.pp.buf);
    return st.out;
}

int main(int argc, char **argv) {
    char err[2048], *a, *b;
    const char *path = NULL;
    FILE *f;
    int check = 0, i;

    for (i = 1; i < argc; i++) {
        const char *a_ = argv[i];
        if (is(a_, "-c")) check = 1;                /* print it twice over, as a test */
        else if (a_[0] == '-' && (a_[1] == 'I' || a_[1] == 'D' || a_[1] == 'U')) {
            const char *v = a_[2] ? a_ + 2 : i + 1 < argc ? argv[++i] : NULL;
            if (!v) { fprintf(stderr, "pp-cpp: %s wants a value\n", a_); return 2; }
            if (a_[1] == 'I') cpp_add_incdir(v);
            else if (a_[1] == 'D') cpp_command_define(v);
            else cpp_command_undef(v);
        } else path = a_;
    }
    if (!path) { fputs("usage: ppcpp [-c] [-I dir] [-D name[=value]] [-U name] program.c\n", stderr); return 2; }
    f = fopen(path, "rb");
    if (!f) { perror(path); return 2; }
    cpp_file = path;                               /* where `#include "..."` looks */
    a = pretty(slurp(f), err, sizeof err);
    if (!a) { fprintf(stderr, "pp-cpp: %s\n", err); return 1; }
    if (check) {                                   /* what it printed must read, and print the same */
        b = pretty(a, err, sizeof err);
        if (!b) { fprintf(stderr, "pp-cpp: the output does not parse: %s\n%s", err, a); return 1; }
        if (strcmp(a, b)) { fprintf(stderr, "pp-cpp: not idempotent\n--- first\n%s--- second\n%s", a, b); return 1; }
    }
    fputs(a, stdout);
    return 0;
}
