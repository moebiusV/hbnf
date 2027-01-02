/* One context for every file in turn, and a second pass with a new one for each: each must answer as parse_text does, which reads
   with the parser's own context.  Built with -DOUT_T=<root type>, after the generated parser. */
#include <stdio.h>
#include <sanitizer/lsan_interface.h>

static char *slurp(const char *path, size_t *len) {
    static char buf[1 << 20];
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    *len = fread(buf, 1, sizeof buf - 1, f);
    buf[*len] = 0;
    fclose(f);
    return buf;
}

int main(int argc, char **argv) {
    hbnf_ctx *kept = parse_ctx_new(), *one;
    int i, round, bad = 0;

    if (!kept) return 2;
    for (round = 0; round < 2; round++)
        for (i = 1; i < argc; i++) {
            OUT_T out, ref;
            char err[1024];
            size_t len, l = 0, c = 0, el = 0, ec = 0;
            char *text = slurp(argv[i], &len);
            bool want, got;

            if (!text) return 2;
            __lsan_disable();   /* parse_text leaks the text a rewrite made (ROADMAP 3.5); the new entry points are what is tested */
            want = parse_text(text, &ref, err, sizeof err, &l, &c);
            __lsan_enable();
            one = round ? parse_ctx_new() : kept;
            got = parse_ctx_text(one, text, len, &out);
            if (got != want) { printf("%s: parse_ctx_text says %d, parse_text %d\n", argv[i], got, want); bad++; }
            if (!got && (!*parse_ctx_error(one, &el, &ec) || el != l || ec != c)) {
                printf("%s: error at %zu:%zu, parse_text at %zu:%zu\n", argv[i], el, ec, l, c);
                bad++;
            }
            if (round) parse_ctx_free(one);
        }
    parse_ctx_free(kept);
    parse_ctx_free(NULL);
    hbnf_ctx_done(&hbnf_def);   /* what parse_text read with */
    printf("%d files, %d wrong\n", argc - 1, bad);
    return bad != 0;
}
