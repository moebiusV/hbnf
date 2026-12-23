/* print.c -- tests/layout-ir.sh: read the IR text on the standard input through the layout named on the command line, and print the tree in
   the form HBNF_IR.Image prints (one node to a line when it has children, two blanks of indent to a level, atoms quoted and escaped as
   hbnf-ir(5) says), so that the output can be compared with the input byte for byte.  Built with the files of cli/hbnf-layout*.c. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int hbnf_layout_run(const char *name, const char *text, size_t len, void (*enter)(const char *, size_t),
                    void (*atom)(const char *, size_t, int), void (*leave)(void), char *err, size_t errlen);

static int depth;

static void put_sym(const char *s, size_t n) {
    size_t i;
    if (n == 0) { fputs("\\e", stdout); return; }
    for (i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c == '!' || (c >= '#' && c <= '\'') || (c >= '*' && c <= ':') || (c >= '<' && c <= '[') || (c >= ']' && c <= '~') || c >= 128)
            putchar(c);
        else
            printf("\\x%02x", c);
    }
}

static void put_str(const char *s, size_t n) {
    size_t i;
    putchar('"');
    for (i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"') fputs("\\\"", stdout);
        else if (c == '\\') fputs("\\\\", stdout);
        else if (c == '\n') fputs("\\n", stdout);
        else if (c == '\t') fputs("\\t", stdout);
        else if (c == '\r') fputs("\\r", stdout);
        else if (c < 32 || c == 127) printf("\\x%02x", c);
        else putchar(c);
    }
    putchar('"');
}

static void on_enter(const char *op, size_t n) {
    if (depth > 0) printf("\n%*s", depth * 2, "");
    printf("(%.*s", (int)n, op);
    depth++;
}
static void on_atom(const char *s, size_t n, int quoted) {
    putchar(' ');
    if (quoted) put_str(s, n); else put_sym(s, n);
}
static void on_leave(void) {
    putchar(')');
    if (--depth == 0) putchar('\n');
}

int main(int argc, char **argv) {
    size_t cap = 1 << 16, len = 0, got;
    char *text = (char *)malloc(cap), err[1024];
    if (argc != 2) { fputs("usage: print LAYOUT < ir\n", stderr); return 2; }
    while ((got = fread(text + len, 1, cap - len, stdin)) > 0) {
        len += got;
        if (len == cap) text = (char *)realloc(text, cap *= 2);
    }
    if (hbnf_layout_run(argv[1], text, len, on_enter, on_atom, on_leave, err, sizeof err)) {
        char *nl = strchr(err, '\n');
        if (nl) *nl = 0;
        fprintf(stderr, "layout %s refused the text: %s\n", argv[1], err);
        return 1;
    }
    return 0;
}
