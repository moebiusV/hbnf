/* hbnf-make -- reads project.conf and writes its Makefile to standard output. */
#include "make.c"

int main(int argc, char **argv) {
    const char *file = argc > 1 ? argv[1] : "project.conf";
    static char text[1 << 16];
    char err[2048];
    size_t line, col, n;
    makefile_t out;
    FILE *f = fopen(file, "rb");
    if (!f) { perror(file); return 1; }
    n = fread(text, 1, sizeof text - 1, f);
    if (ferror(f) || !feof(f)) { fprintf(stderr, "%s: cannot read it whole\n", file); return 1; }
    fclose(f);
    text[n] = 0;
    memset(&out, 0, sizeof out);
    if (!parse_text(text, &out, err, sizeof err, &line, &col)) {
        fprintf(stderr, "%s: %s\n", file, err);
        return 1;
    }
    fwrite(hbnf_sp(out.str), 1, hbnf_sn(out.str), stdout);
    return 0;
}
