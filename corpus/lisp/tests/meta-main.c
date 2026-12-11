/* meta-main.c -- tests/lisp-fmt.sh: the grammar of the cache's header (grammar/stdlib-meta.hbnf) with the program's hooks printing what they are told:
   `str SLOT TEXT`, `num SLOT NUMBER`, then `ok` if the text is a header, or just `refused`.  The text is cut at its first blank line as stdidx.c cuts it. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "stdidx.h"

int stdlib_meta_parse(const char *text, size_t n);
static char said[16384];          /* what the hooks were told (a refused text is read again, and says it twice: it is shown only when the text is a header) */
void std_str(int slot, const char *t, size_t n) { snprintf(said + strlen(said), sizeof said - strlen(said), "str %d %.*s\n", slot, (int)n, t); }
void std_num(int slot, const char *t, size_t n) { snprintf(said + strlen(said), sizeof said - strlen(said), "num %d %.*s\n", slot, (int)n, t); }

int main(int argc, char **argv) {
    FILE *f;
    long l;
    char *text, *cut;
    size_t n;
    if (argc < 2 || !(f = fopen(argv[1], "rb"))) return 2;
    fseek(f, 0, SEEK_END); l = ftell(f); fseek(f, 0, SEEK_SET);
    text = (char *)malloc((size_t)l + 1);
    if (fread(text, 1, (size_t)l, f) != (size_t)l) return 2;
    text[l] = 0; fclose(f);
    n = (size_t)l;
    if ((cut = strstr(text, "\n\n"))) n = (size_t)(cut - text) + 1;
    if (stdlib_meta_parse(text, n)) printf("%sok\n", said); else puts("refused");
    return 0;
}
