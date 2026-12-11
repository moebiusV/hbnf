/* lspmsg.h -- what the generated reader of the messages (grammar/lsp-json.hbnf) tells lsp.c: the codes of the values it calls the hooks with.  ISC licence, Copyright (c) 2026 David Walther */
#ifndef LSPMSG_H
#define LSPMSG_H
#include <stddef.h>
enum { M_NONE, M_OTHER, M_DOLLAR, M_INITIALIZE, M_INITIALIZED, M_SHUTDOWN, M_EXIT, M_OPEN, M_CHANGE, M_CLOSE, M_SAVE, M_FORMATTING, M_CODE_ACTION, M_DEFINITION,
       M_REFERENCES, M_HIGHLIGHT, M_SYMBOLS, M_WORKSPACE_SYMBOL, M_PREPARE_RENAME, M_RENAME, M_HOVER, M_COMPLETION, M_SIGNATURE, M_INLAY, M_WILL_RENAME,
       M_DID_RENAME, M_WATCHED, M_CONFIGURATION };
enum { S_METHOD, S_URI, S_TEXT, S_LANG, S_QUERY, S_NEWNAME, S_ROOTURI, S_ROOTPATH, S_FOLDER, S_CHTEXT, S_ONLY, S_OLD, S_NEW, S_WATCHED };
enum { N_VERSION, N_LINE, N_CHAR };
enum { F_INCLUDE, F_WATCH, F_PROGRESS };
enum { P_POS, P_RANGE, P_START, P_END };
enum { I_CHANGE, I_CHANGE_END, I_FILE, I_WATCHED, I_FOLDER };
void lsp_id(const char *text, size_t len);
void lsp_method(int m);
void lsp_str(int slot, const char *text, size_t len);
void lsp_num(int what, const char *text, size_t len);
void lsp_flag(int which, int value);
void lsp_at(int which);
void lsp_new(int what);
#endif
