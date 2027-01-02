/* Two threads parse at the same time, each call with its own context; two parsers (two prefixes) in one program.  Built with
   -fsanitize=thread. */
#include <pthread.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

int shim_tape(const char *s, size_t n);
int shim_rewrite(const char *s, size_t n);

static int bad;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void *run(void *arg) {
    static const char json[] = "{\"a\": [1, 2, {\"b\": null}], \"c\": \"d\\n\"}";
    static const char yes[] = "#define TWO 2;#define ADD(a,b) a+b;ADD(1,TWO);";
    static const char no[] = "PI;";
    int i, n = 0;

    (void)arg;
    for (i = 0; i < 500; i++) {
        if (!shim_tape(json, strlen(json))) n++;
        if (!shim_rewrite(yes, strlen(yes))) n++;
        if (shim_rewrite(no, strlen(no))) n++;
    }
    pthread_mutex_lock(&lock);
    bad += n;
    pthread_mutex_unlock(&lock);
    return NULL;
}

int main(void) {
    pthread_t a, b;

    if (pthread_create(&a, NULL, run, NULL) || pthread_create(&b, NULL, run, NULL)) return 2;
    pthread_join(a, NULL);
    pthread_join(b, NULL);
    printf("%d wrong\n", bad);
    return bad != 0;
}
