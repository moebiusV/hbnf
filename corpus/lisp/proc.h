/* proc.h -- run a program with its standard output and error read through one pipe, for the compiler's second opinion (compiler.c) and the sources
   a project's `stdlib' names by URL (sources.c).  No shell is made: the program and its arguments are an array.  ISC licence, Copyright (c) 2026 David Walther */
#ifndef LISPFMT_PROC_H
#define LISPFMT_PROC_H
#include <stddef.h>
/* Start argv (argv[0] found on PATH; standard input is /dev/null; standard output and error are one pipe, read at *fd).  0, or -1 when it cannot be started. */
int proc_spawn(char *const argv[], int *fd, long *pid);
/* Wait for a process started: its exit status, 128 + the signal that ended it, or -1. */
int proc_wait(long pid);
/* Run argv to its end: the exit status (-1: not started).  *out is what it printed, up to limit bytes (malloc'd, NUL-ended; the process is killed when it prints more or
   runs longer than timeout seconds, 0 for no limit of time).  out may be NULL. */
int proc_run(char *const argv[], size_t limit, int timeout, char **out);
/* Whether a program is an executable file in one of the directories of PATH. */
int proc_exists(const char *program);
#endif
