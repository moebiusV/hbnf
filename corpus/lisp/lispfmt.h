/* lispfmt.h -- what a formatter (one of the four, generated from lisp-fmt.hbnf and a dialect's file) gives the program: set an option, format a text. */
#ifndef LISPFMT_H
#define LISPFMT_H
#include <stddef.h>

typedef struct {
    int (*option)(const char *name, const char *value);                    /* 0, or 1 for an option the formatter does not have */
    char *(*run)(const char *text, size_t len, char *err, size_t errlen);   /* the text formatted (free it), or NULL with the reason in err */
} fmt_api_t;
#endif
