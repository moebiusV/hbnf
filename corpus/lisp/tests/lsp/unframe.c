/* unframe.c -- tests/lsp/run.sh: the frames the language server wrote (`Content-Length: N', a blank line, N bytes) read from standard input and written one body to a line;
   a frame whose header is not one, or whose body is shorter than it says, prints `BAD FRAME' and ends with status 1. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void) {
    char line[256];
    for (;;) {
        long n = -1;
        char *body;
        for (;;) {
            if (!fgets(line, sizeof line, stdin)) return 0;
            if (strcmp(line, "\r\n") == 0) break;
            if (strncmp(line, "Content-Length: ", 16) == 0) n = strtol(line + 16, NULL, 10);
            else { puts("BAD FRAME (header)"); return 1; }
        }
        if (n < 0) { puts("BAD FRAME (no length)"); return 1; }
        body = (char *)malloc((size_t)n + 1);
        if (fread(body, 1, (size_t)n, stdin) != (size_t)n) { puts("BAD FRAME (short)"); return 1; }
        fwrite(body, 1, (size_t)n, stdout); putchar('\n');
        free(body);
    }
}
