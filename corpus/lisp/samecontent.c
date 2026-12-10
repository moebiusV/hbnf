/* samecontent.c -- say whether two files hold the same text apart from blanks and the kind of bracket: a formatter
   may move blanks and write the clauses of cond with square brackets, and nothing else.  Exit 0 if they do.
   cc -o samecontent samecontent.c */
#include <stdio.h>
#include <stdlib.h>

static int next(FILE *f) {
    int c;
    while ((c = fgetc(f)) != EOF) {
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f') continue;
        return c == '[' || c == '{' ? '(' : c == ']' || c == '}' ? ')' : c;
    }
    return EOF;
}

int main(int argc, char **argv) {
    FILE *a, *b;
    int x, y;
    if (argc < 3 || !(a = fopen(argv[1], "rb")) || !(b = fopen(argv[2], "rb"))) { fprintf(stderr, "usage: samecontent FILE FILE\n"); return 2; }
    do { x = next(a); y = next(b); if (x != y) return 1; } while (x != EOF);
    return 0;
}
