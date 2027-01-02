/* The Nth allocation fails, for every N a parse makes: parse_ctx_text returns false and says "out of memory", the same context then
   parses the text, and parse_ctx_free gives everything back (the leak checker).  Built after the generated parser with
   -DOUT_T=<root type> -Wl,--wrap=malloc,--wrap=realloc,--wrap=mmap. */
#include <stdio.h>
#include <sys/mman.h>
#include <sys/types.h>

void *__real_mmap(void *a, size_t n, int prot, int flags, int fd, off_t off);
void *__wrap_mmap(void *a, size_t n, int prot, int flags, int fd, off_t off);
void *__real_malloc(size_t n);
void *__real_realloc(void *p, size_t n);
void *__wrap_malloc(size_t n);
void *__wrap_realloc(void *p, size_t n);

static long left = -1;   /* allocations before the one that fails; -1: none does */

static int fails(void) {
    if (left < 0) return 0;
    if (left == 0) return 1;
    left--;
    return 0;
}
void *__wrap_malloc(size_t n) { return fails() ? NULL : __real_malloc(n); }
void *__wrap_realloc(void *p, size_t n) { return fails() ? NULL : __real_realloc(p, n); }
void *__wrap_mmap(void *a, size_t n, int prot, int flags, int fd, off_t off) {
    return fails() ? MAP_FAILED : __real_mmap(a, n, prot, flags, fd, off);
}

int main(int argc, char **argv) {
    static char text[1 << 22];
    FILE *f = argc == 2 ? fopen(argv[1], "rb") : NULL;
    size_t len;
    long n, failed = 0;

    if (!f) return 2;
    len = fread(text, 1, sizeof text - 1, f);
    fclose(f);
    for (n = 0; ; n++) {
        hbnf_ctx *x = parse_ctx_new();
        OUT_T out;
        size_t line, col;
        int ok, reached;

        if (!x) return 2;
        left = n;
        ok = parse_ctx_text(x, text, len, &out);
        reached = left == 0;
        left = -1;
        if (!ok) {
            if (strcmp(parse_ctx_error(x, &line, &col), "out of memory")) {
                printf("allocation %ld: %s\n", n, parse_ctx_error(x, &line, &col));
                return 1;
            }
            failed++;
            if (!parse_ctx_text(x, text, len, &out)) {
                printf("allocation %ld: the next parse fails: %s\n", n, parse_ctx_error(x, &line, &col));
                return 1;
            }
        }
        parse_ctx_free(x);
        if (!reached) break;
    }
    printf("%ld allocations failed in turn\n", failed);
    return failed == 0;   /* a run that failed nothing tested nothing */
}
