/* hbnf_tape.h: a tape of 64-bit words for a grammar that reads a document with %emit and builds no
   tree (corpus/json/json-tape.hbnf, corpus/toml/toml-tape.hbnf).  Include it in the grammar's
   prologue, after an enum of the grammar's own tags (1 to 255) and two macros that say which of
   them hold a link (TAPE_IS_OPENER) and which a text (TAPE_IS_TEXT); the test drivers use them.

   One word for each value or key: the tag in the top byte.  A text (a string, a number, a key)
   holds its length (16 bits) and where it starts in the input (40 bits); a text of 65535 bytes or
   more says 65535 there and has its length in the word after.  A part that holds others (an
   object, an array, a table) holds the tape position after it, so a reader can skip it; a tag
   alone (a literal) holds nothing.

   The tape belongs to the parser's context, of which it is the first member: every function here
   is given the context.  Code in the grammar has it as hbnf_x; a reader of what parse_text wrote
   takes it from parse_ctx () (with --prefix, that name has it too), and reads
   tape_of (x)->w[0 .. tape_of (x)->n - 1].  The tape grows from parse to parse until tape_clear. */
#ifndef HBNF_TAPE_H
#define HBNF_TAPE_H
#include <setjmp.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#define TAPE_TAG(t) ((uint64_t) (t) << 56)
#define TAPE_LONG 0xFFFFu
/* tape_hard is the room tape_reserve took; cap is how much of it is backed with pages so far (a window of
   32768 words, 256 KiB, ahead of the writes, backed in one call each: not one page fault for each page).  The
   fast path checks cap alone; where the room is not reserved, hard is 0 and cap is all of it. */
typedef struct {
    uint64_t *w;
    size_t n, cap, hard;
    const char *ibase;   /* the text of the template being read, or 0 (HBNF_TAPE_INLINE) */
    jmp_buf *oom;        /* where a tape that cannot grow goes: the parse's entry; 0: abort */
} hbnf_tape;
static inline hbnf_tape *tape_of (hbnf_ctx *x) { return (hbnf_tape *) x; }
static inline size_t tape_len (hbnf_ctx *x) { return tape_of (x)->n; }
static inline void tape_clear (hbnf_ctx *x) { tape_of (x)->n = 0; }
#if defined(MADV_POPULATE_WRITE)
enum { TAPE_WINDOW = 1 << 15 };
static void tape_populate (const uint64_t *tape, size_t from, size_t to)
{
    uintptr_t a = ((uintptr_t) (tape + from)) & ~(uintptr_t) 4095, b = ((uintptr_t) (tape + to) + 4095) & ~(uintptr_t) 4095;
    madvise ((void *) a, b - a, MADV_POPULATE_WRITE);
}
#endif

/* A tape that outgrows its room doubles; this is the way out of the fast path, not the usual one. */
static __attribute__((noinline, unused)) void tape_grow (hbnf_ctx *x)
{
    hbnf_tape *tp = tape_of (x);
    size_t cap;
    uint64_t *t;
#if defined(MADV_POPULATE_WRITE)
    if (tp->cap < tp->hard) {
        cap = tp->cap + TAPE_WINDOW;
        if (cap > tp->hard) cap = tp->hard;
        tape_populate (tp->w, tp->cap, cap);
        tp->cap = cap;
        return;
    }
#endif
    cap = tp->cap ? tp->cap * 2 : 1 << 16;
    t = cap > (size_t) -1 / sizeof *t ? NULL : (uint64_t *) realloc (tp->w, cap * sizeof *t);
    if (!t) {
        if (tp->oom) longjmp (*tp->oom, 1);   /* the tape stands as it was */
        abort ();
    }
    tp->w = t;
    tp->cap = tp->hard = cap;
}

/* Room for a document of this many bytes, before the parse: a quarter word a byte is more
   than the usual document needs.  The room starts on a 2 MiB boundary, so the kernel can back it with huge
   pages where it has them; it does not ask for them unless -DHBNF_HUGEPAGES (see the arena of a generated
   parser: on a fragmented host the request makes every fault try to compact memory and a parse takes
   three to eight times as long). */
__attribute__((unused)) static void tape_reserve (hbnf_ctx *x, size_t input_bytes)
{
    hbnf_tape *tp = tape_of (x);
    const size_t huge = (size_t) 2 << 20;
    size_t bytes = ((input_bytes / 4 + 64) * sizeof *tp->w + huge - 1) & ~(huge - 1);
    void *m = NULL;
    if (posix_memalign (&m, huge, bytes) || !m) return;      /* aligned_alloc is C11; this is POSIX, and C++ has it too */
#if defined(MADV_HUGEPAGE) && defined(HBNF_HUGEPAGES)
    madvise (m, bytes, MADV_HUGEPAGE);
#endif
    free (tp->w);
    tp->w = (uint64_t *) m;
    tp->cap = tp->hard = bytes / sizeof *tp->w;
#if defined(MADV_POPULATE_WRITE)
    tp->cap = TAPE_WINDOW < tp->hard ? TAPE_WINDOW : tp->hard;
    tape_populate (tp->w, 0, tp->cap);
#endif
}

static inline void tape_put (hbnf_ctx *x, uint64_t w)
{
    hbnf_tape *tp = tape_of (x);
    if (__builtin_expect (tp->n + 1 > tp->cap, 0)) tape_grow (x);
    tp->w[tp->n++] = w;
}

#ifdef HBNF_TAPE_INLINE
/* A grammar with a rewrite (`a = b -> c`, the tree is as if the template c had matched) defines HBNF_TAPE_INLINE before it
   includes this file.  The text of a template is not in the input, so while the parser reads one (ibase is the
   text it is reading) a text goes into the tape itself: its word has TAPE_INLINE_START where the offset would be,
   and the bytes follow, in the words after it (after the length word, for a text of 65535 bytes or more), padded with
   zeros.  A reader takes a text with tape_text_ptr, which says where the bytes are and how many words the entry takes.
   Without the define none of this is compiled, and a text is what it always was: an offset into the input. */
#define TAPE_INLINE_START 0xFFFFFFFFFFull
static void tape_inline_text (hbnf_ctx *x, uint64_t tag, const char *s, size_t n)
{
    size_t i;
    if (n >= TAPE_LONG) {
        tape_put (x, TAPE_TAG (tag) | (uint64_t) TAPE_LONG << 40 | TAPE_INLINE_START);
        tape_put (x, n);
    } else {
        tape_put (x, TAPE_TAG (tag) | (uint64_t) n << 40 | TAPE_INLINE_START);
    }
    for (i = 0; i < n; i += 8) {
        uint64_t w = 0;
        memcpy (&w, s + i, n - i < 8 ? n - i : 8);
        tape_put (x, w);
    }
}
/* The text of the entry at t[i]: its bytes, from `text` (the input) or from the tape, its length, and the words it takes. */
static inline const char *tape_text_ptr (const uint64_t *t, size_t i, const char *text, size_t *n, size_t *words)
{
    uint64_t w = t[i];
    size_t len = (size_t) ((w >> 40) & 0xFFFF), base = 1;
    if (len == TAPE_LONG) { len = (size_t) t[i + 1];  base = 2; }
    *n = len;
    if ((w & 0xFFFFFFFFFFull) == TAPE_INLINE_START) {
        *words = base + (len + 7) / 8;
        return (const char *) &t[i + base];
    }
    *words = base;
    return text + (w & 0xFFFFFFFFFFull);
}
#endif

/* A text of n bytes that ends at `end` in the input: the parser's position, just after the token. */
static inline void tape_text_of (hbnf_ctx *x, uint64_t tag, size_t end, size_t n)
{
    uint64_t start = end - n;
#ifdef HBNF_TAPE_INLINE
    if (__builtin_expect (tape_of (x)->ibase != 0, 0)) {      /* reading a template: its text goes into the tape */
        tape_inline_text (x, tag, tape_of (x)->ibase + start, n);
        return;
    }
#endif
    if (__builtin_expect (n >= TAPE_LONG, 0)) {
        tape_put (x, TAPE_TAG (tag) | (uint64_t) TAPE_LONG << 40 | start);
        tape_put (x, n);
    } else {
        tape_put (x, TAPE_TAG (tag) | (uint64_t) n << 40 | start);
    }
}
static inline uint64_t tape_open (hbnf_ctx *x, uint64_t tag)
{
    uint64_t at = tape_len (x);
    tape_put (x, TAPE_TAG (tag));
    return at;
}
static inline void tape_close (hbnf_ctx *x, uint64_t at)
{
    tape_of (x)->w[at] |= tape_len (x);
}
/* Open a part around what is on the tape from `at` on, for a grammar that learns only after reading something that it was the first
   member of a part (the key before a ":").  The words move up one; the links among them move with them.  The cost is what is moved. */
__attribute__((unused)) static void tape_wrap (hbnf_ctx *x, uint64_t at, uint64_t tag)
{
    hbnf_tape *tp = tape_of (x);
    size_t i = (size_t) at;
    uint64_t *tape;
    tape_put (x, 0);
    tape = tp->w;
    memmove (tape + at + 1, tape + at, (tp->n - 1 - (size_t) at) * sizeof *tape);
    tape[at] = TAPE_TAG (tag);
    for (i++; i < tp->n; ) {
        uint64_t t = tape[i] >> 56;
        size_t words = 1;
        if (TAPE_IS_OPENER (t)) tape[i]++;   /* an open part holds no link yet; it is closed after this call */
        else if (TAPE_IS_TEXT (t)) {
            size_t len = (size_t) ((tape[i] >> 40) & 0xFFFF);
            if (len == TAPE_LONG) { len = (size_t) tape[i + 1];  words = 2; }
#ifdef HBNF_TAPE_INLINE
            if ((tape[i] & 0xFFFFFFFFFFull) == TAPE_INLINE_START) words += (len + 7) / 8;
#endif
        }
        i += words;
    }
}
#endif
