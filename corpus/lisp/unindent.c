/* unindent.c -- write a Scheme file with the leading blanks of every line taken off, except for a line that
   begins inside a string or a block comment.  The formatter has to put them back: tests/lisp-fmt.sh runs it over
   a project that was formatted by sift and compares the result with the original.   cc -o unindent unindent.c */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    FILE *f;
    long n, i = 0;
    char *t;
    int in_str = 0, depth = 0, bol = 1;
    if (argc < 2 || !(f = fopen(argv[1], "rb"))) { fprintf(stderr, "usage: unindent FILE\n"); return 2; }
    fseek(f, 0, SEEK_END); n = ftell(f); fseek(f, 0, SEEK_SET);
    t = (char *)malloc((size_t)n + 1);
    if (fread(t, 1, (size_t)n, f) != (size_t)n) return 2;
    t[n] = 0; fclose(f);
    while (i < n) {
        char c;
        if (bol && !in_str && depth == 0) { while (i < n && (t[i] == ' ' || t[i] == '\t')) i++; bol = 0; if (i >= n) break; }
        c = t[i];
        if (in_str) {
            putchar(c);
            if (c == '\\' && i + 1 < n) { putchar(t[i + 1]); i += 2; continue; }
            if (c == '"') in_str = 0;
            i++; continue;
        }
        if (depth > 0) {
            if (t[i] == '#' && t[i + 1] == '|') { depth++; fputs("#|", stdout); i += 2; continue; }
            if (t[i] == '|' && t[i + 1] == '#') { depth--; fputs("|#", stdout); i += 2; continue; }
            putchar(c); i++; continue;
        }
        if (c == '\n') { putchar(c); bol = 1; i++; continue; }
        if (c == ';') { while (i < n && t[i] != '\n') putchar(t[i++]); continue; }
        if (c == '#' && t[i + 1] == '\\') { fwrite(t + i, 1, 3, stdout); i += 3; continue; }
        if (c == '#' && t[i + 1] == '|') { depth = 1; fputs("#|", stdout); i += 2; continue; }
        if (c == '"') in_str = 1;
        putchar(c); i++;
    }
    return 0;
}
