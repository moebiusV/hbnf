/* cli-main.c -- tests/lisp-fmt.sh: the command-line grammar of the formatter (grammar/lispfmt-cli.hbnf) with the functions of the program
   printing what it reads (name and value split at the first `=` or 0x1F); a refused line prints `error argument N: message`. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int lispfmt_cli_parse(const char *joined, char *err, size_t errlen, size_t *arg);
void lispfmt_cli_command(const char *t, size_t n) { printf("command %.*s\n", (int)n, t); }
void lispfmt_cli_flag(const char *t, size_t n) { printf("flag %.*s\n", (int)n, t); }
void lispfmt_cli_valued(const char *t, size_t n) {
    size_t i = 0;
    while (i < n && t[i] != '=' && t[i] != 0x1F) i++;
    printf("valued %.*s %.*s\n", (int)i, t, (int)(i < n ? n - i - 1 : 0), t + i + (i < n));
}
void lispfmt_cli_operand(const char *t, size_t n) { printf("operand [%.*s]\n", (int)n, t); }

int main(int argc, char **argv) {
    size_t n = 1, off = 0, arg = 0, i;
    char *text, err[512];
    for (i = 1; i < (size_t)argc; i++) n += strlen(argv[i]) + 1;
    text = (char *)malloc(n);
    for (i = 1; i < (size_t)argc; i++) { text[off++] = 0x1F; memcpy(text + off, argv[i], strlen(argv[i])); off += strlen(argv[i]); }
    text[off] = 0;
    if (lispfmt_cli_parse(text, err, sizeof err, &arg)) { printf("error argument %zu: %s\n", arg, err); return 1; }
    return 0;
}
