/* lsindex.h -- the index of the project, for the language server (lsp.c) and what is built on it (sift's index.scm, definitions.scm, imports.scm).

   WHAT IT KEEPS.  The files of the project: those under the root with the extension of one of the four languages (the root from `initialize';
   dot directories and .git, build, node_modules ... skipped; at most 2000 files of 500000 bytes), and each open buffer, whose text REPLACES the
   file's entry (ix_set) until it is closed (ix_close).  A file is read from disk and analysed when a question first needs it, and again after
   ix_touch says it changed.  Offsets are BYTE offsets into f->text (the server turns them into UTF-16 positions).  A file is read by the
   grammar scheme-index.hbnf (the reader of scheme.hbnf with rules for definitions, binders, mentions, imports and exports, each calling a hook of lsindex.c).

   WHAT IT KNOWS OF A FILE (ix_file).
     defs     every definition (outline = 1: define, defun, define-syntax, define-record-type, defstruct, defgeneric, defmethod, defvar, defclass,
              define-module ... as sift's table) and every binding (outline = 0: a parameter, a let variable, a named let).
              A definition has its name, kind (IX_*), the span of its name and of its form, the package in effect (Common Lisp in-package, or
              NULL), `scope' (the index of the definition it is written inside, -1 at the top) and, if
              it is a binding: `binding' is set (a parameter, a let variable, or a definition written inside a form, which is visible in `bound').
     refs     every mention of a name in code (not in a string, a comment, a datum comment or, unless `quoted' says so, quoted data):
              name, package (qualified, or the one in effect), op (it is the operator of its form) and `bind', the index in defs of the
              binding it refers to, or -1 (the name is not bound locally, so it is the project's).
     imports  what the file imports: (import (only (srfi 1) fold)), #:use-module clauses, (require 'feature) in Emacs Lisp: the library as
              "srfi 1" or the feature, the span of the whole library name and of its last atom (what a file rename edits).
     lib, exports, provide    the library the file declares (define-library, library, define-module) with its last atom, the names
              it exports, and the first (provide 'feature).

   THE API (all the returned arrays are the caller's to free(); every `ix_file *' is valid until the next ix_set, ix_close, ix_touch or ix_root).
     ix_root (path)                     the project root: the files under it are listed (and read as questions need them)
     ix_set (path, text, n, dialect, uri)     an open buffer (dialect as lsp.h: 0 scheme, 1 racket, 2 elisp, 3 cl); uri as the editor spelt it
     ix_close (path) / ix_touch (path)  the buffer is closed (the file on disk counts again) / the file on disk changed, appeared or went away
     ix_get (path)                      the file, analysed, or NULL
     ix_count ()                        how many files the project has (no file is read for it)
     ix_files (&n)                      every file, open ones first (in the order they were opened), then the others by path; analysed
     ix_symbol_at (f, off, &at, &name)  the symbol under the cursor: its span and its name (free it); 0 if there is none
     ix_definitions_at (f, off, &sites) where it is defined (the binding, the definition of the file, else those of the other files of the
                                        dialect): sites of (file, index in file->defs); the order is sift's
     ix_references (f, off, decl, &hits)  every mention of what it names: inside the form that binds it, or across the project; decl = 0
                                        leaves out where it is defined.  ix_highlights is the same inside the file, hit.decl telling a definition
     ix_symbols (query, prefix, &sites) the top-level definitions whose name contains query (or, prefix = 1, begins with it), any case

   THE QUERIES OF THE EDITOR (hover, completion, signature help, inlay hints; sift's analysis.scm).  A definition with a list of formals has `sig' set and its `params'
   (required, optional, key, rest) read as sift's signature-of-formals reads them, `doc' (the span of its docstring, quotes in) and the arity in req, opt, rest and anykey;
   the file has `nodes', every datum read as code, nested by span (parent), in the order of the text.
     ix_summary (f, d)                  "takes 1 to 2 arguments, and the keyword `#:k`" (free it)        ix_label (f, d, i)   the parameter as a signature writes it (free it)
     ix_docstring (f, d, comment)       the docstring without its quotes or, with comment, else the comment block directly above the form (free it; NULL if neither)
     ix_signature_at (f, off, &s)       the call the cursor is inside (as sift's call-at), the definition it names, and the parameter being written: 1, or 0
     ix_hints (f, a, b, kinds, &h)      a hint (the parameter's name, or the type a literal states) beside each argument that starts in a..b; kinds: bit 0 names, bit 1 types
     ix_complete (f, off, &items)       the names of the buffer, the other buffers and the project's files of the dialect, ranked by sift's completion-rank
   THE STANDARD LIBRARY (stdidx.h) is asked last: ix_definitions_at adds its places for a name the file does not define, ix_complete its names for what is typed. */
#ifndef LSINDEX_H
#define LSINDEX_H
#include <stddef.h>

typedef struct { size_t b, e; } ix_span;
enum { IX_FUNCTION, IX_MACRO, IX_METHOD, IX_VARIABLE, IX_CONSTANT, IX_CLASS, IX_STRUCT, IX_TYPE, IX_PACKAGE, IX_MODULE, IX_ALIAS, IX_PARAMETER };

enum { IX_REQUIRED, IX_OPTIONAL, IX_KEY, IX_REST };
typedef struct { int kind; ix_span at, name; } ix_param;
typedef struct { int req, opt, rest, anykey; ix_param *params; size_t nparams; } ix_alt;                 /* one clause of a case-lambda */
typedef struct { char *name, *package; int kind, outline, binding, scope, sig, lam, req, opt, rest, anykey; ix_span name_at, form, bound, doc; ix_param *params; size_t nparams; ix_alt *alts; size_t nalts; } ix_def;
typedef struct { ix_span at; long parent; } ix_node;
typedef struct { char *name, *package; ix_span at; int op, quoted, qual; long bind; } ix_ref;
typedef struct { char *library; ix_span at, last; } ix_import;
typedef struct ix_file {
    char *path, *uri, *text;
    size_t n, ndefs, nrefs, nimports, nexports;
    int dialect, open, analysed;
    long seq;
    ix_def *defs;
    ix_ref *refs;
    ix_import *imports;
    ix_node *nodes;
    size_t nnodes;
    char *lib, **exports;
    ix_span lib_last;
    char *provide;
    ix_span provide_at;
} ix_file;
typedef struct { const ix_file *file; size_t def; } ix_site;
typedef struct { const ix_file *file; ix_span at; int decl; } ix_hit;

void ix_root(const char *path);
void ix_set(const char *path, const char *text, size_t n, int dialect, const char *uri);
void ix_close(const char *path);
void ix_touch(const char *path);
const ix_file *ix_get(const char *path);
const ix_file *const *ix_files(size_t *n);
size_t ix_count(void);
int ix_symbol_at(const ix_file *f, size_t off, ix_span *at, char **name);
size_t ix_definitions_at(const ix_file *f, size_t off, ix_site **out);
size_t ix_references(const ix_file *f, size_t off, int decl, ix_hit **out);
size_t ix_highlights(const ix_file *f, size_t off, ix_hit **out);
size_t ix_symbols(const char *query, int prefix, ix_site **out);
typedef struct { const ix_file *file; const ix_def *def; size_t active, alt; } ix_sighelp;     /* alt: the clause of a case-lambda the call fits (0 for the rest) */
typedef struct { size_t at; char *label; int kind; } ix_hint;                     /* kind: 2 a parameter's name, 1 a type */
typedef struct { char *name, *sort; int kind; } ix_item;                          /* kind: LSP's CompletionItemKind */
char *ix_summary(const ix_file *f, const ix_def *d);
char *ix_label(const ix_file *f, const ix_def *d, size_t i);
char *ix_docstring(const ix_file *f, const ix_def *d, int comment);
int ix_signature_at(const ix_file *f, size_t off, ix_sighelp *out);
size_t ix_nalts(const ix_def *d);                         /* 1, or the number of clauses of a case-lambda */
ix_def ix_alt_view(const ix_def *d, size_t k);            /* the definition as clause k states it (a copy to read, not to free) */
size_t ix_hints(const ix_file *f, size_t from, size_t to, int kinds, ix_hint **out);
size_t ix_complete(const ix_file *f, size_t off, ix_item **out);
ix_file *ix_read(const char *path, char *text, size_t n, int dialect);   /* a file outside the project (the standard library's): its text (the file takes it), analysed; not in ix_files */
void ix_release(ix_file *f);
int ix_dialect_of_path(const char *path);     /* -1 if the extension is none of the languages' */
#endif
