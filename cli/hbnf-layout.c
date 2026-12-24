/* hbnf-layout.c -- the layouts of the Parser IR, run (ROADMAP 3.2).
 *
 * The IR is text (hbnf-ir(5)).  A layout is a grammar over that text, made into C by hbnf and kept in the tree (layouts/NAME/ir.c, made by
 * scripts/gen-layouts.sh); it reads the text with the rewrites the grammar holds (`=>`), and the file of the layout (hbnf-layout-NAME.c)
 * walks the tree it leaves and hands it to the caller, one call for each node and atom, so that the Ada side builds its own tree without
 * a reader of its own.  This file picks the layout by its name.
 *
 * The passes of a language (languages/NAME, hbnf_lang.ads) are run the same way, under the name NAME/PASS.
 *
 *   hbnf_layout_run (name, text, len, enter, atom, leave, err, errlen) returns 0 when it ran, else 1 with a message in err.
 */
#include <stdio.h>
#include <string.h>

typedef void (*ly_enter_fn)(const char *op, size_t n);
typedef void (*ly_atom_fn)(const char *s, size_t n, int quoted);
typedef void (*ly_leave_fn)(void);
typedef int (*ly_fn)(const char *, size_t, ly_enter_fn, ly_atom_fn, ly_leave_fn, char *, size_t);

int hbnf_layout_ast(const char *, size_t, ly_enter_fn, ly_atom_fn, ly_leave_fn, char *, size_t);
int hbnf_layout_nocompact(const char *, size_t, ly_enter_fn, ly_atom_fn, ly_leave_fn, char *, size_t);
int hbnf_layout_nooverlay(const char *, size_t, ly_enter_fn, ly_atom_fn, ly_leave_fn, char *, size_t);

int hbnf_lang_rust_ir(const char *, size_t, ly_enter_fn, ly_atom_fn, ly_leave_fn, char *, size_t);
int hbnf_lang_rust_print(const char *, size_t, ly_enter_fn, ly_atom_fn, ly_leave_fn, char *, size_t);

static const struct { const char *name; ly_fn run; } layouts[] = {
    { "ast", hbnf_layout_ast }, { "nocompact", hbnf_layout_nocompact }, { "nooverlay", hbnf_layout_nooverlay },
    /* the passes of the languages (languages/NAME/PASS.hbnf) */
    { "rust/ir", hbnf_lang_rust_ir }, { "rust/print", hbnf_lang_rust_print },
};

/* Is there a pass of this name? */
int hbnf_layout_has(const char *name) {
    size_t i;
    for (i = 0; i < sizeof layouts / sizeof *layouts; i++)
        if (strcmp(name, layouts[i].name) == 0) return 1;
    return 0;
}

int hbnf_layout_run(const char *name, const char *text, size_t len, ly_enter_fn enter, ly_atom_fn atom, ly_leave_fn leave,
                    char *err, size_t errlen) {
    size_t i;
    for (i = 0; i < sizeof layouts / sizeof *layouts; i++)
        if (strcmp(name, layouts[i].name) == 0) return layouts[i].run(text, len, enter, atom, leave, err, errlen);
    snprintf(err, errlen, "no layout named `%s`", name);
    return 1;
}
