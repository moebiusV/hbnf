/* main.c -- tests/parsen.sh: each file named is read by parse_text_n with its whole length and by parse_text (up to its first NUL):
   `ok N` or `bad N` for each (N is the entry point's name: n or text). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        FILE *f = fopen(argv[i], "rb");
        long l;
        char *t, err[256];
        size_t el, ec;
        OUT_T tree;
        if (!f) return 2;
        fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
        t = (char *)malloc((size_t)l + 1);
        if (fread(t, 1, (size_t)l, f) != (size_t)l) return 2;
        t[l] = 0; fclose(f);
        printf("%s n %s\n", argv[i], parse_text_n(t, (size_t)l, &tree, err, sizeof err, &el, &ec) ? "ok" : "bad");
        printf("%s text %s\n", argv[i], parse_text(t, &tree, err, sizeof err, &el, &ec) ? "ok" : "bad");
        free(t);
    }
    return 0;
}
