/* cfg-main.c -- tests/lisp-fmt.sh: the grammar of the configuration file (grammar/sift-yaml.hbnf) with the functions of the program printing what it reads:
   `entry KEY VALUE` (the value's first line), `ignored KEY`, `unknown KEY`, each with its line:column; a refused file prints `error LINE:COL: message`. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int lispfmt_cfg_parse(const char *text, char *err, size_t errlen, size_t *line, size_t *col);
void lispfmt_cfg_entry(const char *k, size_t kn, const char *v, size_t vn, size_t line, size_t col) {
    const char *nl = memchr(v, '\n', vn);
    printf("%zu:%zu entry %.*s %.*s%s\n", line, col, (int)kn, k, (int)(nl ? (size_t)(nl - v) : vn), v, nl ? " ..." : "");
}
void lispfmt_cfg_ignored(const char *k, size_t kn, const char *v, size_t vn, size_t line, size_t col) { (void)v; (void)vn; printf("%zu:%zu ignored %.*s\n", line, col, (int)kn, k); }
void lispfmt_cfg_unknown(const char *k, size_t kn, size_t line, size_t col) { printf("%zu:%zu unknown %.*s\n", line, col, (int)kn, k); }

int main(int argc, char **argv) {
    FILE *f;
    long l;
    char *text, err[512];
    size_t line, col;
    if (argc < 2 || !(f = fopen(argv[1], "rb"))) return 2;
    fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
    text = (char *)malloc((size_t)l + 1);
    if (fread(text, 1, (size_t)l, f) != (size_t)l) return 2;
    text[l] = 0; fclose(f);
    if (lispfmt_cfg_parse(text, err, sizeof err, &line, &col)) { printf("error %zu:%zu: %s\n", line, col, err); return 1; }
    return 0;
}
