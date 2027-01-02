/* after tests/consequence/macros.hbnf with --prefix=r_ (contexts and rewrites) */
int shim_rewrite(const char *s, size_t n);
int shim_rewrite(const char *s, size_t n) {
    hbnf_ctx *x = r_parse_ctx_new();
    struct r_doc_list out;
    int r = x && r_parse_ctx_text(x, s, n, &out);
    r_parse_ctx_free(x);
    return r;
}
