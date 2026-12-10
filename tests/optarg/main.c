/* main.c -- the driver of tests/optarg.sh: the arguments are made one text (each followed by NUL) and read with parse_text_n; the grammar
   prints what it reads (the functions of the toy program); an error is printed with the number of the argument. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "hbnf_argv.h"

int main(int argc, char **argv) {
    size_t len, el, ec;
    char *text = hbnf_argv_join(argc, argv, &len), err[512];
    OUT_T tree;
    if (!text) return 2;
    if (!parse_text_n(text, len, &tree, err, sizeof err, &el, &ec)) {
        char *m = err;
        int k;
        for (k = 0; k < 2 && (m = strchr(m, ':')); k++) m++;       /* "LINE:COL:OFFSET: message" */
        { size_t where = m ? (size_t)strtoul(m, &m, 10) : 0;
          char *nl = strchr(err, '\n');
          if (nl) *nl = 0;
          printf("error argument %zu:%s\n", hbnf_argv_number(text, where), m ? m + 1 : err); }
        return 1;
    }
    return 0;
}
