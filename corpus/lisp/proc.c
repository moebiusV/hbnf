/* proc.c -- see proc.h.  ISC licence, Copyright (c) 2026 David Walther */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "proc.h"

int proc_spawn(char *const argv[], int *fd, long *pid) {
    int p[2];
    pid_t c;
    if (pipe(p) < 0) return -1;
    fcntl(p[0], F_SETFD, FD_CLOEXEC);
    c = fork();
    if (c < 0) { close(p[0]); close(p[1]); return -1; }
    if (c == 0) {
        int z = open("/dev/null", O_RDONLY);
        if (z >= 0) { dup2(z, 0); if (z > 2) close(z); }
        dup2(p[1], 1); dup2(p[1], 2);
        if (p[1] > 2) close(p[1]);
        close(p[0]);
        execvp(argv[0], argv);
        _exit(127);
    }
    close(p[1]);
    *fd = p[0]; *pid = (long)c;
    return 0;
}
int proc_wait(long pid) {
    int st;
    while (waitpid((pid_t)pid, &st, 0) < 0) if (errno != EINTR) return -1;
    return WIFEXITED(st) ? WEXITSTATUS(st) : WIFSIGNALED(st) ? 128 + WTERMSIG(st) : -1;
}
int proc_run(char *const argv[], size_t limit, int timeout, char **out) {
    int fd;
    long pid;
    size_t n = 0, cap = 4096;
    char *buf;
    time_t end = timeout > 0 ? time(NULL) + timeout : 0;
    int killed = 0;
    if (out) *out = NULL;
    if (proc_spawn(argv, &fd, &pid) < 0) return -1;
    buf = (char *)malloc(cap + 1);
    for (;;) {
        struct pollfd p = { fd, POLLIN, 0 };
        int w = end ? (int)((end - time(NULL)) * 1000) : -1, r;
        ssize_t k;
        if (end && w <= 0) { kill((pid_t)pid, SIGKILL); killed = 1; break; }
        r = poll(&p, 1, w);
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) break;
        if (r == 0) continue;
        if (n == cap) { cap *= 2; buf = (char *)realloc(buf, cap + 1); }
        k = read(fd, buf + n, cap - n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) break;
        n += (size_t)k;
        if (n >= limit) { n = limit; kill((pid_t)pid, SIGKILL); killed = 1; break; }
    }
    close(fd);
    buf[n] = 0;
    { int st = proc_wait(pid); if (killed && st == 128 + SIGKILL) st = -1; if (out) *out = buf; else free(buf); return st; }
}
int proc_exists(const char *program) {
    const char *path = getenv("PATH"), *s;
    char f[4096];
    if (!path) return 0;
    for (s = path; ; ) {
        const char *e = strchrnul(s, ':');
        int n = snprintf(f, sizeof f, "%.*s/%s", (int)(e - s), s, program);
        if (n > 0 && (size_t)n < sizeof f && access(f, X_OK) == 0) return 1;
        if (!*e) return 0;
        s = e + 1;
    }
}
