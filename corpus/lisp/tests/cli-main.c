/* cli-main.c -- tests/lisp-fmt.sh: the command-line grammar of the formatter (grammar/lispfmt-cli.hbnf) with the functions of the program
   printing what it reads (name and value split at the first `=` or NUL); a refused line prints `error argument N: message`. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "hbnf_argv.h"

int lispfmt_cli_parse(const char *joined, size_t len, char *err, size_t errlen, size_t *arg);
void lispfmt_cli_command(const char *t, size_t n) { printf("command %.*s\n", (int)n, t); }
void lispfmt_cli_flag(const char *t, size_t n) { printf("flag %.*s\n", (int)n, t); }
void lispfmt_cli_valued(const char *t, size_t n) {
    size_t i = 0;
    while (i < n && t[i] != '=' && t[i] != 0) i++;
    printf("valued %.*s %.*s\n", (int)i, t, (int)(i < n ? n - i - 1 : 0), t + i + (i < n));
}
void lispfmt_cli_operand(const char *t, size_t n) { printf("operand [%.*s]\n", (int)n, t); }

int main(int argc, char **argv) {
    size_t len, arg = 0;
    char *text = hbnf_argv_join(argc, argv, &len), err[512];
    if (!text) return 2;
    if (lispfmt_cli_parse(text, len, err, sizeof err, &arg)) { printf("error argument %zu: %s\n", arg, err); return 1; }
    return 0;
}
