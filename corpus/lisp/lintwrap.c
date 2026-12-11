/* lintwrap.c -- one of the four lint grammars (generated/scheme-scope.c, scheme-pat.c, scheme-shadow.c, scheme-lint.c) made a function of the program.
   The Makefile compiles this file once for each, naming the parser (LINT_PARSER), the function (LINT_FN), what clears the grammar's own state
   before a text (LINT_RESET) and where its fixed text is (LINT_FIXED); the generated parser is included here, so that those names are in reach. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern const char *rewrite_text;   /* the text, for a grammar that says where (lispfmt.c defines it) */
#include LINT_PARSER

/* 0 if the text was read: the findings went to lint_emit and, when fix is set, *fixed is the text with the fixes made (or NULL: none); else 1 with the reason in err */
int LINT_FN(const char *text, size_t n, int fix, char **fixed, char *err, size_t errlen) {
    OUT_T tree;
    size_t el, ec;
    LINT_RESET;
    rewrite_text = text;
    *fixed = NULL;
    if (!parse_text_n(text, n, &tree, err, errlen, &el, &ec)) return 1;
    if (fix) *fixed = LINT_FIXED;
    return 0;
}
