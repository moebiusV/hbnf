/* The readings a parse chose: the names of the nodes of the kinds `...-decl` and `...-expr`, in the order of the text, on one line;
   "bad" when the text is refused.  Built after the generated parser (ast tools) with -DOUT_T=<root> -DWALK=<walk function>. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *slurp(const char *path) {
    FILE *f = fopen(path, "rb");
    char *b;
    long l;
    size_t n;
    if (!f) return NULL;
    fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
    b = (char *)malloc((size_t)l + 1);
    n = fread(b, 1, (size_t)l, f);
    b[n] = 0;
    fclose(f);
    return b;
}

static int show(const void *n, node_kind_t kind, int enter, void *ctx) {
    const char *name = node_kind_name(kind);
    size_t l = strlen(name);
    int *first = ctx;
    (void)n;
    if (!enter) return WALK_CONTINUE;
    if ((l > 5 && strcmp(name + l - 5, "-decl") == 0) || (l > 5 && strcmp(name + l - 5, "-expr") == 0)) {
        printf("%s%s", *first ? "" : " ", name);
        *first = 0;
    }
    return WALK_CONTINUE;
}

int main(int argc, char **argv) {
    int i;
    for (i = 1; i < argc; i++) {
        char *text = slurp(argv[i]);
        char err[1024];
        size_t line, col;
        OUT_T tree;
        int first = 1;
        if (!text) { printf("bad\n"); continue; }
        if (!parse_text(text, &tree, err, sizeof err, &line, &col)) { printf("bad\n"); free(text); continue; }
        WALK(&tree, show, &first);
        if (first) printf("none");
        printf("\n");
        free(text);
    }
    return 0;
}
