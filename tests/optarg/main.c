/* main.c -- the driver of tests/optarg.sh: the arguments are joined, each preceded by 0x1F, and parsed; the grammar
   prints what it reads (the functions of the toy program); an error is printed with the number of the argument. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    size_t n = 0, off = 0, arg = 0, i;
    char *text, err[512];
    size_t el, ec;
    OUT_T tree;
    for (i = 1; i < (size_t)argc; i++) n += strlen(argv[i]) + 1;
    text = (char *)malloc(n + 1);
    for (i = 1; i < (size_t)argc; i++) { text[off++] = 0x1F; memcpy(text + off, argv[i], strlen(argv[i])); off += strlen(argv[i]); }
    text[off] = 0;
    if (!parse_text(text, &tree, err, sizeof err, &el, &ec)) {
        char *m = err;
        size_t where = 0;
        int k;
        for (k = 0; k < 2 && (m = strchr(m, ':')); k++) m++;       /* "LINE:COL:OFFSET: message" */
        where = m ? (size_t)strtoul(m, &m, 10) : 0;
        for (i = 0; i < where && i < off; i++) if (text[i] == 0x1F) arg++;
        { char *nl = strchr(err, '\n'); if (nl) *nl = 0; }
        printf("error argument %zu:%s\n", arg, m ? m + 1 : err);
        return 1;
    }
    return 0;
}
