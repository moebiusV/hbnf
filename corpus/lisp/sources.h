/* sources.h -- the sources a project's `stdlib' names by URL (sift's sources.scm): an archive is fetched with curl into $XDG_CACHE_HOME/lispfmt/sources/HASH/archive,
   checked (no path outside the tree, nothing but files and directories), unpacked with tar into HASH/tree, and that tree is a root of the library.  ISC licence,
   Copyright (c) 2026 David Walther */
#ifndef LISPFMT_SOURCES_H
#define LISPFMT_SOURCES_H
/* Whether a setting entry is a URL of a source (http://, https:// or file://). */
int source_url(const char *entry);
/* The directory the sources are cached in (malloc'd; NULL when there is nowhere), and how many trees are unpacked in it. */
char *source_cache(void);
size_t source_count(void);
/* The tree the URL's archive is unpacked into (malloc'd), or NULL.  A tree already there is used without the network; download = 0 never reaches for one.  Every step is
   told to report, one line each, as sift says it ("sources: downloading URL"); report may be NULL. */
char *source_resolve(const char *url, int download, void (*report)(const char *line));
#endif
