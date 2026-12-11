/* sources.c -- see sources.h.  ISC licence, Copyright (c) 2026 David Walther */
#include <dirent.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "proc.h"
#include "sources.h"

static const char *const suffixes[] = { ".tar.gz", ".tgz", ".tar", ".tar.xz", ".txz", ".tar.bz2", ".tbz2" };
static const unsigned long download_limit = 104857600UL;

int source_url(const char *e) { return e && (!strncmp(e, "https://", 8) || !strncmp(e, "http://", 7) || !strncmp(e, "file://", 7)); }
static int archive_url(const char *u) {
    size_t l = strlen(u);
    for (size_t i = 0; i < sizeof suffixes / sizeof *suffixes; i++) { size_t s = strlen(suffixes[i]); if (l >= s && !strcmp(u + l - s, suffixes[i])) return 1; }
    return 0;
}
static void say(void (*report)(const char *), const char *fmt, const char *a, unsigned long n) {
    char m[PATH_MAX + 200];
    if (!report) return;
    snprintf(m, sizeof m, fmt, a, n);
    report(m);
}
static char *trimmed(char *s) {                                    /* the text with its blanks at both ends cut off, in place */
    char *e = s + strlen(s);
    while (*s == ' ' || *s == '\n' || *s == '\t') s++;
    while (e > s && (e[-1] == ' ' || e[-1] == '\n' || e[-1] == '\t' || e[-1] == '\r')) *--e = 0;
    return s;
}
/* FNV-1a of the URL in hex, as sift names the directory of a source: the name is the same on the next run */
static void url_hash(const char *u, char *out) {
    uint64_t h = 14695981039346656037ULL;
    for (; *u; u++) { h ^= (unsigned char)*u; h *= 1099511628211ULL; }
    snprintf(out, 17, "%llx", (unsigned long long)h);
}
static void make_dirs(const char *path) {
    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s", path);
    for (char *s = p + 1; *s; s++) if (*s == '/') { *s = 0; mkdir(p, 0777); *s = '/'; }
    mkdir(p, 0777);
}
static int nonempty(const char *d) {
    DIR *o = opendir(d);
    struct dirent *e;
    int r = 0;
    if (!o) return 0;
    while (!r && (e = readdir(o))) r = strcmp(e->d_name, ".") && strcmp(e->d_name, "..");
    closedir(o);
    return r;
}
static char *cache_root(void) {                                    /* $XDG_CACHE_HOME/lispfmt/sources, or under the home */
    const char *x = getenv("XDG_CACHE_HOME"), *h = getenv("HOME");
    char *d = (char *)malloc(PATH_MAX);
    if (x && *x) snprintf(d, PATH_MAX, "%s/lispfmt/sources", x);
    else if (h && *h) snprintf(d, PATH_MAX, "%s/.cache/lispfmt/sources", h);
    else { free(d); return NULL; }
    return d;
}
char *source_cache(void) { return cache_root(); }
size_t source_count(void) {
    char *root = cache_root();
    DIR *o = root ? opendir(root) : NULL;
    struct dirent *e;
    size_t n = 0;
    while (o && (e = readdir(o))) {
        char t[PATH_MAX + 300];
        if (e->d_name[0] == '.') continue;
        snprintf(t, sizeof t, "%s/%s/tree", root, e->d_name);
        n += nonempty(t);
    }
    if (o) closedir(o);
    free(root);
    return n;
}
static int safe_member(const char *n) {
    const char *s = n;
    if (!*n || *n == '/') return 0;
    for (;;) {
        const char *e = strchrnul(s, '/');
        if (e - s == 2 && s[0] == '.' && s[1] == '.') return 0;
        if (!*e) return 1;
        s = e + 1;
    }
}
/* an archive whose members all stay in the tree, and are files and directories only (a link is a way out even when its name is inside) */
static int safe_archive(const char *archive) {
    char *names = NULL, *types = NULL, *argv1[] = { "tar", "-tf", (char *)archive, NULL }, *argv2[] = { "tar", "-tvf", (char *)archive, NULL };
    int ok = proc_run(argv1, 32UL << 20, 120, &names) == 0 && proc_run(argv2, 32UL << 20, 120, &types) == 0;
    for (char *l = names; ok && *l; ) { char *e = strchrnul(l, '\n'); char t = *e; *e = 0; if (!safe_member(l)) ok = 0; *e = t; l = *e ? e + 1 : e; }
    for (char *l = types; ok && *l; ) { char *e = strchrnul(l, '\n'); if (e > l && l[0] != '-' && l[0] != 'd') ok = 0; l = *e ? e + 1 : e; }
    free(names); free(types);
    return ok;
}
static int download(const char *url, const char *target, void (*report)(const char *)) {
    char partial[2 * PATH_MAX], maxsize[32], *out = NULL, *argv[] = { "curl", "--fail", "--location", "--silent", "--show-error", "--max-time", "300", "--connect-timeout", "30",
        "--max-filesize", maxsize, "--output", partial, (char *)url, NULL };
    struct stat st;
    int r;
    if (!proc_exists("curl")) { say(report, "sources: curl is not installed; cannot download%s", "", 0); return 0; }
    snprintf(partial, sizeof partial, "%s.partial", target);
    snprintf(maxsize, sizeof maxsize, "%lu", download_limit);
    say(report, "sources: downloading %s", url, 0);
    r = proc_run(argv, 200000, 330, &out);
    if (r == 0) {
        if (stat(partial, &st) == 0 && (unsigned long)st.st_size > download_limit) { unlink(partial); say(report, "sources: download too large: %s", url, 0); free(out); return 0; }
        rename(partial, target);
        say(report, "sources: downloaded %s (%lu bytes)", url, stat(target, &st) == 0 ? (unsigned long)st.st_size : 0);
        free(out);
        return 1;
    }
    unlink(partial);
    say(report, "sources: download failed: %s", out ? trimmed(out) : "", 0);
    free(out);
    return 0;
}
static int unpack(const char *archive, const char *tree, void (*report)(const char *)) {
    char *out = NULL, *argv[] = { "tar", "-xf", (char *)archive, "-C", (char *)tree, "--no-same-owner", NULL };
    int r;
    if (!proc_exists("tar")) { say(report, "sources: tar is not installed; cannot unpack%s", "", 0); return 0; }
    if (!safe_archive(archive)) { say(report, "sources: refusing an unsafe archive: %s", archive, 0); return 0; }
    make_dirs(tree);
    say(report, "sources: unpacking %s", archive, 0);
    r = proc_run(argv, 200000, 300, &out);
    if (r != 0) say(report, "sources: unpack failed: %s", out ? trimmed(out) : "", 0);
    free(out);
    return r == 0;
}
char *source_resolve(const char *url, int download_ok, void (*report)(const char *)) {
    char *root, dir[PATH_MAX], tree[PATH_MAX + 8], archive[PATH_MAX + 16], h[20];
    if (!source_url(url)) { say(report, "sources: not a source URL: %s", url, 0); return NULL; }
    if (!(root = cache_root())) { say(report, "sources: no cache directory%s", "", 0); return NULL; }
    url_hash(url, h);
    snprintf(dir, sizeof dir, "%s/%s", root, h); snprintf(tree, sizeof tree, "%s/tree", dir); snprintf(archive, sizeof archive, "%s/archive", dir);
    free(root);
    if (nonempty(tree)) { say(report, "sources: using cached %s", url, 0); return strdup(tree); }
    if (!download_ok) return NULL;
    if (!archive_url(url)) { say(report, "sources: not an archive URL: %s", url, 0); return NULL; }
    make_dirs(dir);
    if (download(url, archive, report) && unpack(archive, tree, report)) { say(report, "sources: ready %s", url, 0); return strdup(tree); }
    return NULL;
}
