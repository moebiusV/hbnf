/* stdidx.h -- the standard library index (stdidx.c): the names of what the dialect ships with, for completion, and where they are defined, for
   definition, hover, signature help and inlay hints (sift's stdlib.scm).  ISC licence, Copyright (c) 2026 David Walther

   The library is read when a question first needs it (a name the project does not define, a prefix typed), never at start-up, from two places:
   the SOURCE files under the roots (Guile's %load-path, Emacs's load-path, the Common Lisp source registries, Racket's collects and pkgs, and the
   directories of `stdlib:' in sift.yaml), indexed as the project's files are; and what the implementation says of ITSELF, written once by asking
   guile, emacs or sbcl for every documented name as a source file in the dialect.  Both are kept in $XDG_CACHE_HOME/lispfmt/stdlib, keyed on the
   implementation's binary (its path, modification time and size). */
#ifndef STDIDX_H
#define STDIDX_H
#include <stddef.h>
#include "lsindex.h"

typedef struct { const char *name; int kind; } std_name;      /* a name of the library (the table's own), its IX_ kind */

/* the setting `stdlib': NULL or "true" the library this machine has, "false" none, else the directories to read (one to a line) in place of those found */
void stdlib_configure(const char *setting, int download);   /* download: the setting `download-sources', which lets an entry that is a URL be fetched */
/* where the steps of fetching a source are told, one line each (sources.h); NULL for nowhere */
void stdlib_report(void (*report)(const char *line));
/* while held, an entry that is a URL is left out of the roots without a word (the server fetches them in a process of its own and then reads the setting again); stdlib_reload
   reads the setting again, now that the sources are in the cache */
void stdlib_hold_urls(int hold);
void stdlib_reload(void);
/* read dialect d's library now (the work of a first question, done ahead): one line about it, as sift's stdlib-summary says it ("elisp: emacs, 4210 names"), or NULL when there is none; free it */
char *stdlib_warm(int d);
/* up to 200 names of the dialect's library that contain `typed' (any case), those that begin with it first; none when nothing is typed; free the array */
size_t stdlib_names(int dialect, const char *typed, std_name **out);
/* every place the library defines `name': a definition that has formals first, then a value, then what the implementation wrote of itself; free the array */
size_t stdlib_sites(int dialect, const char *name, ix_site **out);

/* what the generated reader of the cache's header (grammar/stdlib-meta.hbnf) tells stdidx.c */
enum { ST_PROGRAM, ST_ROOT, ST_FILE, ST_NAME };
enum { NT_VERSION, NT_MTIME, NT_SIZE, NT_KIND, NT_FILE, NT_OFFSET, NT_LENGTH, NT_LINE };
void std_str(int slot, const char *text, size_t len);
void std_num(int slot, const char *text, size_t len);
#endif
