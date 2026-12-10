/* hbnf_argv.h -- the arguments of a command line as one text for parse_text_n: each argument followed by NUL (`a\0b\0`), so no argument can hold
   the separator.  The grammar is grammars/optarg.hbnf.  Include it in the program that calls the generated parser. */
#ifndef HBNF_ARGV_H
#define HBNF_ARGV_H
#include <stdlib.h>
#include <string.h>

/* argv[1] .. argv[argc - 1] as one text; *len is its length (the text is followed by one more NUL, as parse_text_n wants); free() it; NULL if there is no memory */
static inline char *hbnf_argv_join(int argc, char **argv, size_t *len) {
    size_t n = 1, off = 0;
    char *text;
    for (int i = 1; i < argc; i++) n += strlen(argv[i]) + 1;
    text = (char *)malloc(n);
    if (!text) return NULL;
    for (int i = 1; i < argc; i++) { size_t k = strlen(argv[i]); memcpy(text + off, argv[i], k); off += k; text[off++] = 0; }
    text[off] = 0;
    *len = off;
    return text;
}

/* the number, from 1, of the argument that holds the byte at off of a joined text (the one after the last is one more) */
static inline size_t hbnf_argv_number(const char *text, size_t off) {
    size_t n = 1;
    for (size_t i = 0; i < off; i++) if (text[i] == 0) n++;
    return n;
}
#endif
