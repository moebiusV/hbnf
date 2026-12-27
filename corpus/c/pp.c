/* A C99 pretty-printer, on the parser hbnf generates from c99.hbnf.
 *
 *   hbnf corpus/c/c99.hbnf --backend=c --writer --ast > c99.c
 *   cc -include c99.c -o cpp99 corpus/c/pp.c          (or: sh tests/c-pp.sh)
 *   ./cpp99 program.c > pretty.c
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
 * What it reads is what c99.hbnf reads: C99 with no preprocessor lines.
 * Comments are white space to that grammar and are not written back.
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

static const char *layout(void *ctx, int ev, const char *s) {
    pp_t *p = ctx;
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

/* Parse text and write it as the printer lays it out; NULL when it does not parse. */
static char *pretty(const char *text, char *err, size_t errlen) {
    static struct translation_unit_list tree;
    size_t line_, col, n;
    char *out;
    pp_t st;

    memset(&tree, 0, sizeof tree);
    if (!parse_text(text, &tree, err, errlen, &line_, &col)) return NULL;
    hbnf_write_layout = layout;
    hbnf_write_layout_ctx = &st;
    memset(&st, 0, sizeof st);                 /* the first pass measures, the second writes */
    n = write_translation_unit(&tree, NULL, 0);
    if (n == (size_t)-1) { snprintf(err, errlen, "%s", hbnf_write_error); return NULL; }
    out = malloc(n + 2);
    if (!out) exit(2);
    memset(&st, 0, sizeof st);
    write_translation_unit(&tree, out, n + 1);
    out[n] = '\n';
    out[n + 1] = 0;
    return out;
}

int main(int argc, char **argv) {
    char err[512], *a, *b;
    FILE *f = stdin;
    int check = 0, i;
    const char *path = NULL;

    for (i = 1; i < argc; i++) {
        if (is(argv[i], "-c")) check = 1;           /* print it twice over, as a test */
        else path = argv[i];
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
