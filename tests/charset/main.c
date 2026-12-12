/* main.c -- tests/charset.sh: each file named is read by parse_text_n with its whole length (a NUL is a byte): `ok` or `bad: MESSAGE line:col`. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        FILE *f = fopen(argv[i], "rb");
        long l;
        char *t, err[256] = "";
        size_t el = 0, ec = 0;
        OUT_T tree;
        if (!f) return 2;
        fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
        t = (char *)malloc((size_t)l + 1);
        if (fread(t, 1, (size_t)l, f) != (size_t)l) return 2;
        t[l] = 0; fclose(f);
        if (parse_text_n(t, (size_t)l, &tree, err, sizeof err, &el, &ec)) printf("ok\n");
        else printf("bad: %s %lu:%lu\n", err, (unsigned long)el, (unsigned long)ec);
        free(t);
    }
    return 0;
}
