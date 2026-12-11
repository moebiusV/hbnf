/* lint.c -- the driver of a Lisp grammar that only says things (scheme-scope.hbnf): built after the generated parser,
   reads the file named and parses it; what the grammar finds it writes to stderr itself.  Exit 1 on a parse error. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

char *sc_apply(const char *text) __attribute__((weak));
#include "lintemit.inc"

int main(int argc, char **argv) {
    FILE *f;
    long l;
    char *b, err[512];
    size_t el, ec;
    OUT_T tree;
    if (argc < 2 || !(f = fopen(argv[1], "rb"))) { fprintf(stderr, "usage: lint FILE\n"); return 2; }
    fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
    b = (char *)malloc((size_t)l + 1);
    if (fread(b, 1, (size_t)l, f) != (size_t)l) return 2;
    b[l] = 0; fclose(f);
    if (memchr(b, 0, (size_t)l)) { fprintf(stderr, "%s: contains a NUL byte; not read\n", argv[1]); return 1; }
    if (!parse_text(b, &tree, err, sizeof err, &el, &ec)) { fprintf(stderr, "%s: %s\n", argv[1], err); return 1; }
    if (argc > 2 && strcmp(argv[2], "--fix") == 0 && sc_apply) { fputs(sc_apply(b), stdout); return 0; }
    return 0;
}
