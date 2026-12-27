#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void)
{
    uint32_t x = UINT32_MAX;
    size_t n = strlen("a") + offsetof(FILE, _flags);
    char *p = malloc(n + 1);
    bool ok = p != NULL && x > 0;
    if (ok)
        fprintf(stderr, "%zu\n", n);
    free(p);
    return ok ? EXIT_SUCCESS : EXIT_FAILURE;
}
