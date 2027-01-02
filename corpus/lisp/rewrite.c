/* rewrite.c -- the driver of a Lisp grammar that rewrites (scheme-lint.hbnf): built after the generated parser (build.sh), reads the file named,
   parses it (the rules of the grammar say what they find, and make their fixes as they go) and writes the text the last rewrite left, or the file
   as it was when nothing was rewritten.  Exit 1 on a parse error. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

const char *rewrite_text;   /* the text as read, for a grammar that says where (scheme-pat.hbnf) */
#include "lintemit.inc"

int main(int argc, char **argv) {
    FILE *f;
    long l;
    char *b, err[512];
    size_t el, ec;
    OUT_T tree;
    hbnf_ctx *hbnf_x;
    if (argc < 2 || !(f = fopen(argv[1], "rb"))) { fprintf(stderr, "usage: rewrite FILE\n"); return 2; }
    fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
    b = (char *)malloc((size_t)l + 1);
    if (fread(b, 1, (size_t)l, f) != (size_t)l) return 2;
    b[l] = 0; fclose(f);
    if (memchr(b, 0, (size_t)l)) { fprintf(stderr, "%s: contains a NUL byte; not read\n", argv[1]); return 1; }
    rewrite_text = b;
    if (!parse_text(b, &tree, err, sizeof err, &el, &ec)) { fprintf(stderr, "%s: %s\n", argv[1], err); return 1; }
    hbnf_x = parse_ctx();
    fputs(hbnf_rr_count(hbnf_x) ? hbnf_x->rw.rr_buf : b, stdout);
    return 0;
}
