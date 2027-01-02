/* after corpus/json/json-tape.hbnf with --prefix=t_: parse once with a context of this call's own */
int shim_tape(const char *s, size_t n);
int shim_tape(const char *s, size_t n) {
    hbnf_ctx *x = t_parse_ctx_new();
    t_json_t out;
    int r = x && t_parse_ctx_text(x, s, n, &out) && tape_len(x) > 0;
    t_parse_ctx_free(x);
    return r;
}
