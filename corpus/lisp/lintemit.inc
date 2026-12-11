/* lintemit.inc -- where a finding goes in the stand-alone drivers (lint.c, rewrite.c): standard error, as LINE:COL: RULE: message.
   lispfmt defines lint_emit itself and collects the findings. */
void lint_emit(size_t line, size_t col, const char *rule, const char *msg) { fprintf(stderr, "%zu:%zu: %s: %s\n", line, col, rule, msg); }
