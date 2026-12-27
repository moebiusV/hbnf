/* How the C pretty-printers lay a program out: what goes before each token, and the comments and # lines, which are not
 * in the tree.  Included by pp.c and pp-cpp.c, after the generated parser.  The grammar is not repeated: the rule a token
 * stands in says what the token is (a `*` of a pointer, of a dereference or of a product).
 *
 * Braces of a function stand on lines of their own, those of other blocks end the line that opens them.  Indentation is
 * four blanks.  A comment that ended a line still ends it, one on a line of its own stays on one, and one blank line
 * stays where there was one or more.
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
    const char *end;                /* where the white space and comments to be read end at the latest, or NULL */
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

/* the rule is `name`, or a group of it (name_1) */
static int in(const char *r, const char *name) {
    size_t n = strlen(name);
    return strncmp(r, name, n) == 0 && (!r[n] || r[n] == '_');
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
        if (one_of(p->rule[i], " compound-statement struct-or-union-specifier enum-specifier initializer ") || in(p->rule[i], "postfix-expression"))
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
    else if (is(s, "(")) sep = one_of(top, " postfix-suffix declarator-suffix ") || is(p->prev, "sizeof") || is(p->prev, ")")
                               || (in(top, "postfix-expression") && (p->prev_word || is(p->prev, "]")) && !is(p->prev, "return")) ? "" : " ";
    else if (one_of(s, " ++ -- ") && (is(top, "postfix-suffix") || in(top, "postfix-expression"))) sep = "";
    else if (is(s, ":") && (is(top, "labeled-statement") || is(top, "label"))) sep = "";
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
        opens = !one_of(owner, " initializer postfix-expression ") && !in(owner, "postfix-expression");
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
        sep = line(p, 0, p->depth - ((is(top, "labeled-statement") || is(top, "label")) && !is(s, ":") ? 1 : 0));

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
        ends_line = is(top, "labeled-statement") || is(top, "label");
    }
    /* `;;` of a for, and `(;` */
    if (is(s, ";") && p->for_at && (is(p->prev, ";") || is(p->prev, "("))) sep = "";

    p->closed_block = closed;
    p->newline = ends_line || closed;
    p->glue = glue_next;
    i = (int)strlen(s);
    c = i ? (unsigned char)s[i - 1] : 0;
    p->prev_word = c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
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
static int trivia(const char **src, const char *end, const char **at, size_t *n, int *lines) {
    const char *q = *src, *e, *c;
    *lines = 0;
    for (;;) {
        if (*q == '\n') { (*lines)++; q++; }
        else if (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\v' || *q == '\f') q++;
        else if (*q == '\\' && (q[1] == '\n' || (q[1] == '\r' && q[2] == '\n'))) q += q[1] == '\n' ? 2 : 3;
        else break;
    }
    *at = q;
    *src = q;
    if (end && q >= end) return 0;
    if (q[0] == '/' && q[1] == '*' && (e = strstr(q + 2, "*/")) != NULL) e += 2;
    else if (q[0] == '/' && q[1] == '/') e = q + strcspn(q, "\n");
    else if (q[0] == '#') {
        /* to the end of the line, which a splice, or a comment begun on it, carries over to the next */
        for (e = q; *e && *e != '\n'; e++) {
            if (*e == '\\' && (e[1] == '\n' || (e[1] == '\r' && e[2] == '\n'))) e += e[1] == '\n' ? 1 : 2;
            else if (e[0] == '/' && e[1] == '*' && (c = strstr(e + 2, "*/")) != NULL) e = c + 1;
            else if (e[0] == '/' && e[1] == '/') { e += strcspn(e, "\n");  break; }
            else if (*e == '"' || *e == '\'')
                for (c = e + 1; *c && *c != '\n'; c++) {
                    if (*c == '\\' && c[1]) c++;
                    else if (*c == *e) { e = c;  break; }
                }
        }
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
    while (trivia(&p->src, p->end, &at, &n, lines)) {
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

/* What goes before the token s, with the comments and # lines that stand before it at p->src. */
static const char *before(pp_t *p, const char *s) {
    const char *sep;
    char was[sizeof p->out];
    int cdepth, depth = p->depth, glued = p->glue, first = !p->prev[0], brace = is(p->prev, "{"), any, lines;

    snprintf(was, sizeof was, "%s", spacing(p, 0, s));     /* a copy: line() is called again below */
    sep = was;
    /* a comment before a brace is at the depth outside an opening one, inside a closing one */
    /* ... and before a label, at the label's */
    if (*sep == '\n' && !is(s, "}") && !is(s, "{")) cdepth = (int)strspn(sep + strspn(sep, "\n"), " ") / 4;
    else cdepth = is(s, "{") || is(s, "}") ? depth : p->depth;
    any = comments(p, cdepth, (glued && !brace) || first, sep[0] == '\n' && sep[1] == '\n', &lines);
    p->started = 1;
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
