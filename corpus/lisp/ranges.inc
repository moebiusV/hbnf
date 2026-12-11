/* ranges.inc -- the character range some findings name (sift's lint-warning-range): where a quickfix would replace, what an editor highlights, SARIF's
   charOffset and charLength.  The rules in the table, and what each one covers, were read from sift's own output (SARIF over its source and over files
   of Emacs, Racket and Common Lisp).  Included in lispfmt.c. */

/* the end of the datum at i: a list to its closing bracket, an atom to its delimiter, a quote or quasiquote prefix with what it quotes */
static size_t rg_datum_end(const char *t, size_t n, size_t i) {
    size_t j = i;
    while (j < n && (t[j] == '\'' || t[j] == '`' || t[j] == ',' || t[j] == '@' || (t[j] == '#' && j + 1 < n && strchr("'`,", t[j + 1])))) j++;
    if (j < n && (t[j] == '(' || t[j] == '[')) {
        int d = 0;
        for (; j < n; j++) {
            if (t[j] == '"') { for (j++; j < n && t[j] != '"'; j++) if (t[j] == '\\') j++; }
            else if (t[j] == ';') { while (j < n && t[j] != '\n') j++; j--; }
            else if (t[j] == '#' && j + 1 < n && t[j + 1] == '\\') j += 2;
            else if (t[j] == '(' || t[j] == '[') d++;
            else if ((t[j] == ')' || t[j] == ']') && --d == 0) return j + 1;
        }
        return n;
    }
    if (j < n && t[j] == '"') { for (j++; j < n && t[j] != '"'; j++) if (t[j] == '\\') j++; return j < n ? j + 1 : n; }
    while (j < n && !strchr(" \t\r\n()[]\";", t[j])) j++;
    return j > i ? j : i + 1;
}
/* the head symbol of the list that opens at p: [*b, *e) */
static int rg_head(const char *t, size_t n, size_t p, size_t *b, size_t *e) {
    size_t i = p + 1;
    while (i < n && strchr(" \t\r\n", t[i])) i++;
    if (i >= n || strchr("()[]\"';", t[i])) return 0;
    *b = i;
    while (i < n && !strchr(" \t\r\n()[]\";", t[i])) i++;
    *e = i;
    return 1;
}
/* the innermost list around the place `off' whose head is one of `heads' (a blank-separated list; "" is any): its head symbol */
static int rg_enclosing_head(const char *t, size_t n, size_t off, const char *heads, size_t *b, size_t *e) {
    size_t *st = (size_t *)malloc((n < off ? n : off) * sizeof *st + sizeof *st), top = 0;
    int found = 0;
    for (size_t i = 0; i < off && i < n; i++) {
        if (t[i] == '"') { for (i++; i < n && t[i] != '"'; i++) if (t[i] == '\\') i++; }
        else if (t[i] == ';') { while (i < n && t[i] != '\n') i++; }
        else if (t[i] == '#' && i + 1 < n && t[i + 1] == '\\') i += 2;
        else if (t[i] == '(' || t[i] == '[') st[top++] = i;
        else if ((t[i] == ')' || t[i] == ']') && top) top--;
    }
    while (top && !found) {
        size_t hb, he;
        if (rg_head(t, n, st[--top], &hb, &he)) {
            if (!*heads) found = 1;
            else for (const char *w = heads; *w; ) {
                const char *sp = strchr(w, ' ');
                size_t wl = sp ? (size_t)(sp - w) : strlen(w);
                if (wl == he - hb && !memcmp(w, t + hb, wl)) { found = 1; break; }
                w += wl + (sp ? 1 : 0);
            }
            if (found) { *b = hb; *e = he; }
        }
    }
    free(st);
    return found;
}
/* the range of a finding of `rule' at the byte `off' of the text, [*b, *e); 0 if the rule names none */
static int rg_of(const char *rule, const char *t, size_t n, size_t off, size_t *b, size_t *e) {
    static const char *const datum[] = { "apply-of-list", "clause-brackets", "composition", "eta-reduction", "let-simplification", "eq-nil",
        "needless-let*", "negated-if", "quote-of-constant", "append-nothing", "redundant-progn", "if-without-else", NULL };
    if (off >= n) return 0;
    for (int i = 0; datum[i]; i++) if (strcmp(rule, datum[i]) == 0) { *b = off; *e = rg_datum_end(t, n, off); return 1; }
    if (strcmp(rule, "lexical-binding-missing") == 0) { *b = off; *e = off + 1; return 1; }
    if (strcmp(rule, "comment-semicolons") == 0) { *b = off; for (*e = off; *e < n && t[*e] != '\n'; ) (*e)++; return 1; }
    if (strcmp(rule, "tabs") == 0 || strcmp(rule, "trailing-whitespace") == 0) { *b = off; for (*e = off; *e < n && (t[*e] == ' ' || t[*e] == '\t'); ) (*e)++; return *e > *b; }
    if (strcmp(rule, "dangling-paren") == 0) {      /* back over the blanks to the last thing, unless that line ends in a comment (the paren cannot join it) */
        size_t ls, in = 0, comment = 0;
        *b = off; *e = off + 1;
        while (*b > 0 && strchr(" \t\r\n", t[*b - 1])) (*b)--;
        if (*b == off || *b == 0) return 1;
        for (ls = *b; ls > 0 && t[ls - 1] != '\n'; ) ls--;
        for (size_t i = ls; i < *b; i++) {
            if (t[i] == '"') in = !in;
            else if (in && t[i] == '\\') i++;
            else if (!in && t[i] == '#' && i + 1 < *b && t[i + 1] == '\\') i += 2;
            else if (!in && t[i] == ';') { comment = 1; break; }
        }
        if (comment) *b = off;
        return 1;
    }
    if (strcmp(rule, "eq-on-literal") == 0) return rg_enclosing_head(t, n, off, "", b, e);
    if (strcmp(rule, "let-sibling") == 0) return rg_enclosing_head(t, n, off, "let let* letrec letrec* let-values let*-values", b, e);
    if (strcmp(rule, "quasiquote-dotted-unquote") == 0) {
        size_t end = rg_datum_end(t, n, off);
        for (size_t i = off; i + 2 < end; i++) if (t[i] == '.' && t[i + 1] == ' ' && t[i + 2] == ',') { *b = i; *e = i + 3; return 1; }
        return 0;
    }
    return 0;
}
