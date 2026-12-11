/* inflate.c -- DEFLATE (RFC 1951) in a gzip wrapper (RFC 1952), read in memory.  ISC licence, Copyright (c) 2026 David Walther.
   Canonical Huffman codes are decoded by counting the codes of each length (the way RFC 1951 3.2.2 builds them); every read is checked against the
   end of the input and every write against the limit. */
#include <stdlib.h>
#include <string.h>
#include "inflate.h"

typedef struct { const unsigned char *in; size_t n, pos; unsigned long bits; int nbits; unsigned char *out; size_t len, cap, limit; int cut, bad; } state;
typedef struct { unsigned short count[16], symbol[288]; } huffman;

static int need(state *s, int k) {
    while (s->nbits < k) {
        if (s->pos >= s->n) { s->bad = 1; return 0; }
        s->bits |= (unsigned long)s->in[s->pos++] << s->nbits; s->nbits += 8;
    }
    return 1;
}
static unsigned take(state *s, int k) {
    unsigned v;
    if (!k) return 0;
    if (!need(s, k)) return 0;
    v = (unsigned)(s->bits & ((1UL << k) - 1)); s->bits >>= k; s->nbits -= k;
    return v;
}
static void put(state *s, unsigned char c) {
    if (s->len >= s->limit) { s->cut = 1; return; }
    if (s->len == s->cap) { s->cap *= 2; s->out = (unsigned char *)realloc(s->out, s->cap); }
    s->out[s->len++] = c;
}
static void build(huffman *h, const unsigned char *lengths, int n) {
    unsigned short offs[16];
    memset(h->count, 0, sizeof h->count);
    for (int i = 0; i < n; i++) h->count[lengths[i]]++;
    offs[1] = 0;
    for (int l = 1; l < 15; l++) offs[l + 1] = (unsigned short)(offs[l] + h->count[l]);
    for (int i = 0; i < n; i++) if (lengths[i]) h->symbol[offs[lengths[i]]++] = (unsigned short)i;
}
static int decode(state *s, const huffman *h) {
    int code = 0, first = 0, index = 0;
    for (int l = 1; l <= 15; l++) {
        int c;
        code |= (int)take(s, 1);
        if (s->bad) return -1;
        c = h->count[l];
        if (code - c < first) return h->symbol[index + (code - first)];
        index += c; first += c; first <<= 1; code <<= 1;
    }
    s->bad = 1;
    return -1;
}
static const unsigned short lbase[29] = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
static const unsigned char lextra[29] = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
static const unsigned short dbase[30] = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 };
static const unsigned char dextra[30] = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };

static void codes(state *s, const huffman *lit, const huffman *dist) {
    for (;;) {
        int sym = decode(s, lit);
        if (s->bad || s->cut) return;
        if (sym < 256) put(s, (unsigned char)sym);
        else if (sym == 256) return;
        else {
            unsigned len, d;
            int ds;
            sym -= 257;
            if (sym >= 29) { s->bad = 1; return; }
            len = lbase[sym] + take(s, lextra[sym]);
            ds = decode(s, dist);
            if (s->bad || ds < 0 || ds >= 30) { s->bad = 1; return; }
            d = dbase[ds] + take(s, dextra[ds]);
            if (s->bad || d > s->len) { s->bad = 1; return; }
            for (unsigned i = 0; i < len && !s->cut; i++) put(s, s->out[s->len - d]);
        }
        if (s->cut) return;
    }
}
static void block_fixed(state *s) {
    static huffman lit, dist;
    static int made;
    if (!made) {
        unsigned char l[288];
        int i;
        for (i = 0; i < 144; i++) l[i] = 8;
        for (; i < 256; i++) l[i] = 9;
        for (; i < 280; i++) l[i] = 7;
        for (; i < 288; i++) l[i] = 8;
        build(&lit, l, 288);
        for (i = 0; i < 30; i++) l[i] = 5;
        build(&dist, l, 30);
        made = 1;
    }
    codes(s, &lit, &dist);
}
static void block_dynamic(state *s) {
    static const unsigned char order[19] = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };
    unsigned char lengths[320];
    huffman lencode, lit, dist;
    int nlen = (int)take(s, 5) + 257, ndist = (int)take(s, 5) + 1, ncode = (int)take(s, 4) + 4, i = 0;
    if (s->bad || nlen > 286 || ndist > 30) { s->bad = 1; return; }
    memset(lengths, 0, sizeof lengths);
    for (int k = 0; k < ncode; k++) lengths[order[k]] = (unsigned char)take(s, 3);
    build(&lencode, lengths, 19);
    while (i < nlen + ndist && !s->bad) {
        int sym = decode(s, &lencode);
        if (sym < 0) return;
        if (sym < 16) lengths[i++] = (unsigned char)sym;
        else {
            int rep, val = 0;
            if (sym == 16) { if (!i) { s->bad = 1; return; } val = lengths[i - 1]; rep = 3 + (int)take(s, 2); }
            else if (sym == 17) rep = 3 + (int)take(s, 3);
            else rep = 11 + (int)take(s, 7);
            if (i + rep > nlen + ndist) { s->bad = 1; return; }
            while (rep--) lengths[i++] = (unsigned char)val;
        }
    }
    if (s->bad) return;
    {   unsigned char l2[320];
        memcpy(l2, lengths, (size_t)nlen);
        build(&lit, l2, nlen);
        memcpy(l2, lengths + nlen, (size_t)ndist);
        build(&dist, l2, ndist);
    }
    codes(s, &lit, &dist);
}
int inflate_gzip(const unsigned char *in, size_t n, size_t limit, unsigned char **out, size_t *outn, int *whole) {
    state s;
    size_t p = 10;
    int last = 0, flags;
    *out = NULL; *outn = 0; *whole = 0;
    if (n < 18 || in[0] != 0x1f || in[1] != 0x8b || in[2] != 8) return 1;
    flags = in[3];
    if (flags & 4) { if (p + 2 > n) return 1; p += 2 + (size_t)(in[p] | in[p + 1] << 8); }
    if (flags & 8) { while (p < n && in[p]) p++; p++; }
    if (flags & 16) { while (p < n && in[p]) p++; p++; }
    if (flags & 2) p += 2;
    if (p >= n) return 1;
    memset(&s, 0, sizeof s);
    s.in = in; s.n = n; s.pos = p; s.limit = limit; s.cap = 1 << 16;
    s.out = (unsigned char *)malloc(s.cap);
    while (!last && !s.bad && !s.cut) {
        unsigned type;
        last = (int)take(&s, 1);
        type = take(&s, 2);
        if (s.bad) break;
        if (type == 0) {
            unsigned len;
            s.bits = 0; s.nbits = 0;
            if (s.pos + 4 > s.n) { s.bad = 1; break; }
            len = s.in[s.pos] | (unsigned)s.in[s.pos + 1] << 8;
            s.pos += 4;
            if (s.pos + len > s.n) { s.bad = 1; break; }
            for (unsigned i = 0; i < len && !s.cut; i++) put(&s, s.in[s.pos + i]);
            s.pos += len;
        } else if (type == 1) block_fixed(&s);
        else if (type == 2) block_dynamic(&s);
        else s.bad = 1;
    }
    if (s.bad) { free(s.out); return 1; }
    *out = s.out; *outn = s.len; *whole = !s.cut;
    return 0;
}
