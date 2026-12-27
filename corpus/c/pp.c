/* A C99 pretty-printer, on the parser hbnf generates from c99.hbnf.
 *
 *   hbnf corpus/c/c99.hbnf --backend=c --writer --ast > c99.c
 *   cc -include c99.c -o cpp99 corpus/c/pp.c          (or: sh tests/c-pp.sh)
 *   ./cpp99 [-T name]... program.c > pretty.c
 *
 * The parser reads the program into a tree and the generated writer prints the
 * tree back, token by token.  All this file does is say what goes before each
 * token: a newline and an indent, a blank, or nothing.  The grammar is not
 * repeated; the rule a token stands in says what the token is (a `*` of a
 * pointer, of a dereference or of a product).
 *
 * Braces of a function stand on lines of their own, those of other blocks end
 * the line that opens them.  Indentation is four blanks.
 *
 * Comments and the lines that begin with # are white space to c99.hbnf, so they
 * are not in the tree.  They are kept here: the writer puts out the program's own
 * tokens in the program's order, so before each one the source is stepped over
 * the white space in front of the same token, and what stands there is written
 * again.  A comment that ended a line still ends it, one on a line of its own
 * stays on one, and one blank line stays where there was one or more.  Should a
 * token written not be the source's next, nothing is printed: nothing is lost
 * silently.
 *
 * The program is read as it stands, not preprocessed: #include is not followed
 * and macros are not expanded.  The type names of the standard headers, and a few
 * of POSIX, are known all the same (header_types below); -T name makes another
 * one known.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define DEEP 512

typedef struct {
    const char *rule[DEEP];         /* the rules entered and not yet left */
    unsigned char body[DEEP];       /* 1: a statement under if/for/while..., its first token not seen; 2: indented */
    int top;
    int depth;                      /* the indentation */
    unsigned char block[DEEP];      /* each open brace: 1 a block, 0 an initializer's */
    unsigned char func[DEEP];       /* ... 1: a function's body */
    unsigned char tag[DEEP];        /* ... 1: a struct's, union's or enum's */
    int braces;
    int parens, for_at;             /* ( ) nesting; the level of the `for (` we are in, or 0 */
    char prev[8];                   /* the token before, cut short */
    int prev_word;                  /* it ended as a name or number does */
    int glue;                       /* nothing goes before the next token */
    int closed_block;               /* the token before closed a block, of a function when 2 */
    int newline;                    /* the token before ended its line */
    unsigned char isdo[DEEP];       /* the rule at this level began with `do` */
    char out[2 + 4 * 40 + 1];
    const char *src;                /* the source, not yet stepped over */
    char *buf;                      /* what goes before a token, when there are comments */
    size_t len, cap;
    int lost;                       /* a token written was not the source's next */
    int started;                    /* something is written */
} pp_t;

static int is(const char *a, const char *b) { return strcmp(a, b) == 0; }

static int one_of(const char *s, const char *list) {          /* list: words with blanks round them */
    size_t n = strlen(s);
    const char *p = list;
    if (!n) return 0;
    while ((p = strstr(p, s)) != NULL) {
        if (p > list && p[-1] == ' ' && p[n] == ' ') return 1;
        p++;
    }
    return 0;
}

/* the rule `up` levels above the one the token stands in */
static const char *rule(const pp_t *p, int up) {
    int i = p->top - 1 - up;
    return i >= 0 && i < DEEP ? p->rule[i] : "";
}

/* the nearest of the rules that have braces of their own */
static const char *brace_owner(const pp_t *p) {
    int i;
    for (i = (p->top < DEEP ? p->top : DEEP) - 1; i >= 0; i--)
        if (one_of(p->rule[i], " compound-statement struct-or-union-specifier enum-specifier initializer postfix-expression "))
            return p->rule[i];
    return "";
}

static const char *line(pp_t *p, int blank, int depth) {
    int n = depth < 0 ? 0 : depth > 40 ? 40 : depth;
    char *o = p->out;
    *o++ = '\n';
    if (blank) *o++ = '\n';
    memset(o, ' ', 4 * (size_t)n);
    o[4 * n] = 0;
    return p->out;
}

/* what goes before the token s, comments aside */
static const char *spacing(pp_t *p, int ev, const char *s) {
    const char *sep, *top;
    int c, i, opens = -1, ends_line = 0, glue_next = 0, closed = 0;

    if (ev == 1) {
        if (p->top < DEEP) {
            p->rule[p->top] = s;
            /* rule(p, 0) is the parent: a group of it has its name, then _1 */
            p->body[p->top] = is(s, "statement") && (!strncmp(rule(p, 0), "selection-statement", 19)
                                                     || !strncmp(rule(p, 0), "iteration-statement", 19));
        }
        if (p->top < DEEP) p->isdo[p->top] = 0;
        p->top++;
        return NULL;
    }
    if (ev == 2) {
        if (p->top) p->top--;
        if (p->top < DEEP && p->body[p->top] == 2) p->depth--;
        return NULL;
    }
    if (ev == 3) return NULL;

    top = rule(p, 0);
    c = (unsigned char)s[0];

    /* what goes before */
    if (!p->prev[0]) sep = "";
    else if (p->newline) sep = NULL;                                  /* a new line: the indent is set below */
    else if (is(p->prev, ",") && (is(s, ".") || is(s, "["))) sep = " ";   /* a designator */
    else if (p->glue || one_of(s, " ) ] , ; . -> ")) sep = "";
    else if (is(s, "[")) sep = "";
    else if (is(s, "(")) sep = one_of(top, " postfix-suffix declarator-suffix ") || is(p->prev, "sizeof") || is(p->prev, ")") ? "" : " ";
    else if (one_of(s, " ++ -- ") && is(top, "postfix-suffix")) sep = "";
    else if (is(s, ":") && is(top, "labeled-statement")) sep = "";
    else sep = " ";

    /* a statement under if, else, for, while, do, switch that is not a block goes on a line of its own */
    for (i = (p->top < DEEP ? p->top : DEEP) - 1; i >= 0; i--)
        if (p->body[i] == 1) {
            p->body[i] = 0;
            if (!is(s, "{") && !(is(s, "if") && is(p->prev, "else"))) {
                p->body[i] = 2;
                p->depth++;
                sep = NULL;
            }
            break;
        }

    if (is(s, "}")) {
        int block = p->braces > 0 && p->braces <= DEEP && p->block[p->braces - 1];
        int func = block && p->func[p->braces - 1];
        if (p->braces) p->braces--;
        if (block) {
            p->depth--;
            sep = is(p->prev, "{") && !func ? "" : line(p, 0, p->depth);
            closed = func ? 2 : p->tag[p->braces] ? 3 : 1;
        } else sep = "";
    } else if (is(s, "{")) {
        const char *owner = brace_owner(p);
        opens = !one_of(owner, " initializer postfix-expression ");
        if (!sep) sep = line(p, 0, p->depth);
        if (p->braces < DEEP) {
            p->block[p->braces] = (unsigned char)opens;
            p->func[p->braces] = (unsigned char)(opens && p->depth == 0 && is(owner, "compound-statement"));
            p->tag[p->braces] = (unsigned char)(opens && !is(owner, "compound-statement"));
            if (p->func[p->braces]) sep = line(p, 0, 0);
        }
        p->braces++;
        if (opens) p->depth++;
    } else if (p->closed_block) {
        if (is(s, ";") || is(s, ",") || is(s, ")")) sep = "";
        else if (is(s, "else") || p->closed_block == 3 || (is(s, "while") && p->top && p->top <= DEEP && p->isdo[p->top - 1])) sep = " ";
        else if (p->closed_block == 2 || (p->depth == 0 && p->newline)) sep = line(p, 1, p->depth);
    } else if (is(s, "else")) {
        sep = line(p, 0, p->depth);
    }
    if (!sep)
        sep = line(p, 0, p->depth - (is(top, "labeled-statement") && !is(s, ":") ? 1 : 0));

    /* what follows */
    if (is(s, "do") && p->top && p->top <= DEEP) p->isdo[p->top - 1] = 1;
    if (is(s, "(")) {
        p->parens++;
        if (is(p->prev, "for")) p->for_at = p->parens;
        glue_next = 1;
    } else if (is(s, ")")) {
        if (p->for_at == p->parens) p->for_at = 0;
        if (p->parens) p->parens--;
        if (is(top, "cast-expression")) glue_next = 1;
    } else if (one_of(s, " [ . -> ")) {
        glue_next = 1;
    } else if (is(top, "unary-operator") || (one_of(s, " ++ -- & * + - ~ ! ") && is(top, "unary-expression")) || (c == '*' && is(top, "pointer"))) {
        glue_next = 1;
    } else if (is(s, ";")) {
        ends_line = !p->for_at;
    } else if (is(s, "{")) {
        ends_line = opens == 1;
        glue_next = 1;
    } else if (is(s, ":")) {
        ends_line = is(top, "labeled-statement");
    }
    /* `;;` of a for, and `(;` */
    if (is(s, ";") && p->for_at && (is(p->prev, ";") || is(p->prev, "("))) sep = "";

    p->closed_block = closed;
    p->newline = ends_line || closed;
    p->glue = glue_next;
    snprintf(p->prev, sizeof p->prev, "%s", s);
    return sep;
}

/* ---- comments and # lines ------------------------------------------------------- */

static void put(pp_t *p, const char *s, size_t n) {
    if (p->len + n + 1 > p->cap) {
        p->cap = 2 * (p->len + n) + 64;
        p->buf = realloc(p->buf, p->cap);
        if (!p->buf) exit(2);
    }
    memcpy(p->buf + p->len, s, n);
    p->len += n;
    p->buf[p->len] = 0;
}
static void puts_(pp_t *p, const char *s) { put(p, s, strlen(s)); }

/* The next comment or # line of the source (as c99-words.hbnf has them), past the white space; *lines is the number of
   line ends passed.  0: a token or the end is next. */
static int trivia(const char **src, const char **at, size_t *n, int *lines) {
    const char *q = *src, *e;
    *lines = 0;
    for (;;) {
        if (*q == '\n') { (*lines)++; q++; }
        else if (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\v' || *q == '\f') q++;
        else if (*q == '\\' && (q[1] == '\n' || (q[1] == '\r' && q[2] == '\n'))) q += q[1] == '\n' ? 2 : 3;
        else break;
    }
    *at = q;
    *src = q;
    if (q[0] == '/' && q[1] == '*' && (e = strstr(q + 2, "*/")) != NULL) e += 2;
    else if ((q[0] == '/' && q[1] == '/') || q[0] == '#') {
        for (e = q; *e && *e != '\n'; e++)
            if (q[0] == '#' && *e == '\\' && (e[1] == '\n' || (e[1] == '\r' && e[2] == '\n'))) e += e[1] == '\n' ? 1 : 2;
    } else return 0;
    *src = e;
    while (e > q && e[-1] == '\r') e--;
    *n = (size_t)(e - q);
    return 1;
}

/* Puts the comments in front of the next token into p->buf, each where it stood: after what is written, or on a line of
   its own at the depth given.  *lines is the number of line ends between the last of them and the token.  Returns 0 for
   none, 1 when the token may follow on the same line, 2 when it may not. */
static int comments(pp_t *p, int depth, int glued, int blank, int *lines) {
    const char *at;
    size_t n;
    int any = 0;
    p->len = 0;
    while (trivia(&p->src, &at, &n, lines)) {
        int own = *lines > 0 || *at == '#';
        if (own && (p->started || any)) {       /* the blank line of the layout goes above the first of them */
            puts_(p, line(p, *lines > 1 || blank, *at == '#' ? 0 : depth));
            blank = 0;
        }
        else if (!own && !glued) puts_(p, " ");
        put(p, at, n);
        any = *at == '#' || at[1] == '/' ? 2 : 1;
        glued = 0;
    }
    return any;
}

static const char *layout(void *ctx, int ev, const char *s) {
    pp_t *p = ctx;
    const char *sep;
    char was[sizeof p->out];
    int cdepth, depth = p->depth, glued = p->glue, first = !p->prev[0], brace = is(p->prev, "{"), any, lines;
    size_t n;

    if (ev != 0) return spacing(p, ev, s);
    snprintf(was, sizeof was, "%s", spacing(p, ev, s));    /* a copy: line() is called again below */
    sep = was;
    /* a comment before a brace is at the depth outside an opening one, inside a closing one */
    /* ... and before a label, at the label's */
    if (*sep == '\n' && !is(s, "}") && !is(s, "{")) cdepth = (int)strspn(sep + strspn(sep, "\n"), " ") / 4;
    else cdepth = is(s, "{") || is(s, "}") ? depth : p->depth;
    any = comments(p, cdepth, (glued && !brace) || first, sep[0] == '\n' && sep[1] == '\n', &lines);
    p->started = 1;
    n = strlen(s);
    if (strncmp(p->src, s, n) != 0) p->lost = 1;
    else p->src += n;

    if (!any) {
        if (*sep == '\n' && sep[1] != '\n' && lines > 1 && !is(s, "}")) puts_(p, "\n");    /* keep a blank line */
        puts_(p, sep);
        return p->buf;
    }
    if (*sep == '\n' || any == 2 || lines) {                /* the token begins a line */
        if (*sep == '\n') {
            if (lines > 1) puts_(p, "\n");
            puts_(p, sep + (sep[1] == '\n'));
        } else puts_(p, line(p, lines > 1, p->depth));
        p->newline = 0;
    } else if (!is(s, ")") && !is(s, "]") && !is(s, ",") && !is(s, ";"))
        puts_(p, " ");
    return p->buf;
}

static char *slurp(FILE *f) {
    size_t n = 0, cap = 1 << 16, got;
    char *b = malloc(cap);
    if (!b) exit(2);
    while ((got = fread(b + n, 1, cap - n - 1, f)) > 0) {
        n += got;
        if (n + 1 >= cap) { cap *= 2; b = realloc(b, cap); if (!b) exit(2); }
    }
    b[n] = 0;
    return b;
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
    prelude = realloc(prelude, prelude_len + n + 16);
    if (!prelude) exit(2);
    prelude_len += (size_t)sprintf(prelude + prelude_len, "typedef int %.*s;", (int)n, name);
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
    char *full = malloc(prelude_len + len + 1);
    if (!full) exit(2);
    memcpy(full, prelude, prelude_len);
    memcpy(full + prelude_len, text, len + 1);
    memset(&tree, 0, sizeof tree);
    if (!parse_text(full, &tree, err, errlen, &line_, &col)) return NULL;
    for (k = 0; k < prelude_decls && tree.head; k++) tree.head = tree.head->_link;
    hbnf_write_layout = layout;
    hbnf_write_layout_ctx = &st;
    memset(&st, 0, sizeof st);                 /* the first pass measures, the second writes */
    st.src = text;
    n = write_translation_unit(&tree, NULL, 0);
    if (n == (size_t)-1) { snprintf(err, errlen, "%s", hbnf_write_error); return NULL; }
    out = malloc(n + 1);
    if (!out) exit(2);
    free(st.buf);
    memset(&st, 0, sizeof st);
    st.src = text;
    write_translation_unit(&tree, out, n + 1);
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
    out = realloc(out, n + st.len + 1);
    if (!out) exit(2);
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
