/* inflate.h -- read a gzip file in memory.  ISC licence, Copyright (c) 2026 David Walther */
#ifndef LISPFMT_INFLATE_H
#define LISPFMT_INFLATE_H
#include <stddef.h>
/* The bytes a gzip file (in, n) holds, up to `limit' of them: 0 and *out (malloc'd, *outn bytes, *whole 1 when that is all of it, 0 when the limit cut it);
   else 1 (not a gzip file, or damaged).  No process is made and nothing is read but the memory given. */
int inflate_gzip(const unsigned char *in, size_t n, size_t limit, unsigned char **out, size_t *outn, int *whole);
#endif
