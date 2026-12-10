/* fmt.c -- the driver of the Lisp formatters: built after the generated parser (cat parser.c fmt.c), reads the
   file named, parses it (the rewrites of the grammar format it as they go) and writes the text the last rewrite
   left, or the file as it was when nothing needed a rewrite.  Exit 1 on a parse error. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* the state a formatter grammar keeps is cleared before a parse; a grammar with none defines no fmt_reset */
void fmt_reset(const char *text) __attribute__((weak));
int fmt_set_option(const char *name, const char *value) __attribute__((weak));
char *fmt_pre(char *text) __attribute__((weak));        /* sort: the text with its definitions in order, before the parse */
char *fmt_post(const char *text) __attribute__((weak));       /* the blanks of comment-align, after the parse */

int main(int argc, char **argv) {
    FILE *f;
    long l;
    char *b, err[512];
    size_t el, ec;
    OUT_T tree;
    int i;
    const char *file = NULL;
    for (i = 1; i < argc; i++) {         /* --name=value: the options of sift's formatter */
        char *eq;
        if (strncmp(argv[i], "--", 2) != 0) { file = argv[i]; continue; }
        eq = strchr(argv[i], '=');
        if (!fmt_set_option) { fprintf(stderr, "usage: fmt [--option[=value]] FILE\n"); return 2; }
        { char name[64]; size_t k = eq ? (size_t)(eq - argv[i] - 2) : strlen(argv[i]) - 2;        /* a bare --name is --name=true */
          if (k >= sizeof name) return 2;
          memcpy(name, argv[i] + 2, k); name[k] = 0;
          if (fmt_set_option(name, eq ? eq + 1 : "true")) { fprintf(stderr, "fmt: unknown option %s\n", argv[i]); return 2; } }
    }
    if (!file || !(f = fopen(file, "rb"))) { fprintf(stderr, "usage: fmt [--style=dangling] FILE\n"); return 2; }
    fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
    b = (char *)malloc((size_t)l + 1);
    if (fread(b, 1, (size_t)l, f) != (size_t)l) return 2;
    b[l] = 0; fclose(f);
    /* the generated parser reads a text that ends at the first NUL (parse_text_n is not built): it would stop there and
       the rest of the file would be lost, so a file with a NUL byte is refused */
    if (memchr(b, 0, (size_t)l)) { fprintf(stderr, "%s: contains a NUL byte; not formatted\n", file); return 1; }
    if (fmt_pre) b = fmt_pre(b);
    if (fmt_reset) fmt_reset(b);
    if (!parse_text(b, &tree, err, sizeof err, &el, &ec)) { fprintf(stderr, "%s: %s\n", file, err); return 1; }
    { const char *out = hbnf_rr_count() ? hbnf_rr_buf : b;
      fputs(fmt_post ? fmt_post(out) : out, stdout); }
    return 0;
}
