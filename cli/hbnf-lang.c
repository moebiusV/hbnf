/* hbnf-lang.c -- the passes of the languages (languages/NAME/PASS.hbnf), by name "NAME/PASS".  A pass reads a text and yields a text. */
#include <stdio.h>
#include <string.h>

typedef int (*lg_fn)(const char *text, size_t len, char **out, char *err, size_t errlen);
int hbnf_lang_rust_items(const char *, size_t, char **, char *, size_t);
int hbnf_lang_rust_ir(const char *, size_t, char **, char *, size_t);
int hbnf_lang_rust_nodes(const char *, size_t, char **, char *, size_t);
int hbnf_lang_rust_print(const char *, size_t, char **, char *, size_t);

static const struct { const char *name; lg_fn run; } lg_passes[] = {
    { "rust/items", hbnf_lang_rust_items },
    { "rust/nodes", hbnf_lang_rust_nodes },
    { "rust/ir", hbnf_lang_rust_ir },
    { "rust/print", hbnf_lang_rust_print },
};

static lg_fn lg_find(const char *name) {
    size_t i;
    for (i = 0; i < sizeof lg_passes / sizeof lg_passes[0]; i++)
        if (strcmp(lg_passes[i].name, name) == 0) return lg_passes[i].run;
    return 0;
}

int hbnf_lang_has(const char *name) { return lg_find(name) != 0; }

int hbnf_lang_run(const char *name, const char *text, size_t len, char **out, char *err, size_t errlen) {
    lg_fn run = lg_find(name);
    if (!run) { snprintf(err, errlen, "no language pass %s", name); return 1; }
    return run(text, len, out, err, errlen);
}
