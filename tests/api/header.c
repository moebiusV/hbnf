/* A program that knows the parser of corpus/json/json.hbnf only by the file --header wrote. */
#include "json.h"
#include <stdio.h>
#include <string.h>

int main(void) {
    const char *good = "{\"a\": [1, 2]}", *bad = "{\"a\": }";
    hbnf_ctx *x = parse_ctx_new();
    json_t out;
    size_t line = 0, col = 0;

    if (!x || !parse_ctx_text(x, good, strlen(good), &out)) return 1;
    if (parse_ctx_text(x, bad, strlen(bad), &out)) return 2;
    if (!*parse_ctx_error(x, &line, &col)) return 3;
    if (line != 1 || col != 7) { printf("error at %zu:%zu\n", line, col); return 4; }
    parse_ctx_free(x);
    return 0;
}
