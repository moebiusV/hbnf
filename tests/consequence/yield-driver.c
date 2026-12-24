/* yield-driver.c: parses the text on the command line with the grammar (root `doc`) and prints what the root yields. */
#include <stdio.h>

int main(int argc, char **argv) {
    static doc_t v;
    char err[512];
    size_t l, c;
    if (argc < 2) return 2;
    if (!parse_text(argv[1], &v, err, sizeof err, &l, &c)) { fputs("error", stdout); return 0; }
    #ifdef HBNF_VIEWS_DRIVER
    printf("%.*s", (int)hbnf_sn(v.str), hbnf_sp(v.str));
#else
    fputs(v.str ? v.str : "no text", stdout);
#endif
    return 0;
}
