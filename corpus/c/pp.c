/* A C99 pretty-printer, on the parser hbnf generates from c99.hbnf.
 *
 *   hbnf corpus/c/c99.hbnf --backend=c --writer --ast > c99.c
 *   cc -include c99.c -o cpp99 corpus/c/pp.c          (or: sh tests/c-pp.sh)
 *   ./cpp99 [-T name]... program.c > pretty.c
 *
 * The parser reads the program into a tree and the generated writer prints the
 * tree back, token by token; pp-layout.c says what goes before each.
 *
 * Comments and the lines that begin with # are white space to c99.hbnf, so they
 * are not in the tree.  They are kept here: the writer puts out the program's own
 * tokens in the program's order, so before each one the source is stepped over
 * the white space in front of the same token, and what stands there is written
 * again.  Should a token written not be the source's next, nothing is printed:
 * nothing is lost silently.
 *
 * The program is read as it stands, not preprocessed: #include is not followed
 * and macros are not expanded.  The type names of the standard headers, and a few
 * of POSIX, are known all the same (header_types below); -T name makes another
 * one known.
 */
#include "pp-layout.c"

static const char *layout(void *ctx, int ev, const char *s) {
    pp_t *p = ctx;
    const char *r;
    size_t n;

    if (ev != 0) return spacing(p, ev, s);
    r = before(p, s);
    n = strlen(s);
    if (strncmp(p->src, s, n) != 0) p->lost = 1;
    else p->src += n;
    return r;
}

/* ---- the type names of headers not read ---------------------------------------- */

static const char header_types[] =
    "size_t ssize_t ptrdiff_t wchar_t wint_t wctype_t wctrans_t mbstate_t bool "
    "int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t "
    "int_least8_t int_least16_t int_least32_t int_least64_t uint_least8_t uint_least16_t uint_least32_t uint_least64_t "
    "int_fast8_t int_fast16_t int_fast32_t int_fast64_t uint_fast8_t uint_fast16_t uint_fast32_t uint_fast64_t "
    "intptr_t uintptr_t intmax_t uintmax_t imaxdiv_t div_t ldiv_t lldiv_t float_t double_t fenv_t fexcept_t "
    "FILE fpos_t va_list jmp_buf sig_atomic_t time_t clock_t off_t pid_t uid_t gid_t mode_t ";

/* They are made known to the parser by declarations in front of the program, on its first line so that the line numbers
   stay; pretty takes the declarations out of the tree again. */
static char *prelude;
static size_t prelude_len, prelude_decls;

static void declare(const char *name, size_t n) {
    static size_t cap;

    hbnf_readyplus(&prelude, &cap, prelude_len, n + 16);
    prelude_len += (size_t)snprintf(prelude + prelude_len, cap - prelude_len, "typedef int %.*s;", (int)n, name);
    prelude_decls++;
}

static int is_name(const char *s) {
    size_t i;
    for (i = 0; s[i]; i++)
        if (!(s[i] == '_' || (s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z') || (i && s[i] >= '0' && s[i] <= '9')))
            return 0;
    return i > 0;
}

/* Parse text and write it as the printer lays it out; NULL when it does not parse. */
static char *pretty(const char *text, char *err, size_t errlen) {
    static struct translation_unit_list tree;
    size_t line_, col, n;
    char *out;
    pp_t st;

    size_t len = strlen(text), k;
    char *full = hbnf_new(prelude_len + len + 1, 1);
    memcpy(full, prelude, prelude_len);
    memcpy(full + prelude_len, text, len + 1);
    memset(&tree, 0, sizeof tree);
    if (!parse_text(full, &tree, err, errlen, &line_, &col)) return NULL;
    for (k = 0; k < prelude_decls && tree.head; k++) tree.head = tree.head->_link;
    parse_ctx()->write_layout = layout;
    parse_ctx()->write_layout_ctx = &st;
    memset(&st, 0, sizeof st);                 /* the first pass measures, the second writes */
    st.src = text;
    n = write_translation_unit(parse_ctx(), &tree, NULL, 0);
    if (n == (size_t)-1) { snprintf(err, errlen, "%s", parse_ctx()->write_error); return NULL; }
    out = hbnf_new(n + 1, 1);
    free(st.buf);
    memset(&st, 0, sizeof st);
    st.src = text;
    write_translation_unit(parse_ctx(), &tree, out, n + 1);
    out[n] = 0;

    /* the comments after the last token, and the end of the last line */
    {
        int lines;
        st.started = n != 0;
        comments(&st, 0, n == 0, 0, &lines);
    }
    if (st.lost || *st.src) {
        snprintf(err, errlen, "what is written is not the program's tokens, at byte %zu", (size_t)(st.src - text));
        return NULL;
    }
    put(&st, "\n", 1);
    out = hbnf_renew(out, n + st.len + 1, 1);
    memcpy(out + n, st.buf, st.len + 1);
    free(st.buf);
    return out;
}

int main(int argc, char **argv) {
    char err[512], *a, *b;
    FILE *f = stdin;
    int check = 0, i;
    const char *path = NULL, *t;

    for (t = header_types; *t; t += strcspn(t, " ") + 1) declare(t, strcspn(t, " "));
    for (i = 1; i < argc; i++) {
        if (is(argv[i], "-c")) check = 1;           /* print it twice over, as a test */
        else if (is(argv[i], "-T") && i + 1 < argc) {
            if (!is_name(argv[++i])) { fprintf(stderr, "pp: -T wants a name, not %s\n", argv[i]); return 2; }
            declare(argv[i], strlen(argv[i]));
        } else path = argv[i];
    }
    if (path) {
        f = fopen(path, "rb");
        if (!f) { perror(path); return 2; }
    }
    a = pretty(slurp(f), err, sizeof err);
    if (!a) { fprintf(stderr, "pp: %s\n", err); return 1; }
    if (check) {                      /* what it printed must read, and print the same */
        b = pretty(a, err, sizeof err);
        if (!b) { fprintf(stderr, "pp: the output does not parse: %s\n%s", err, a); return 1; }
        if (strcmp(a, b)) { fprintf(stderr, "pp: not idempotent\n--- first\n%s--- second\n%s", a, b); return 1; }
    }
    fputs(a, stdout);
    return 0;
}
