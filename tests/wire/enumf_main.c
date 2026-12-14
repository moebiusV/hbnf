/* An enum-typed bit field: the nibble is read as the enum of the text rule it names; a value the enum has no word for is refused. */
#include <stdio.h>
#include <string.h>
#include "enumf.c"

static void show(const char *what, const char *text) {
    msg_t out;
    char err[512];
    size_t line = 0, col = 0;
    if (parse_text(text, &out, err, sizeof err, &line, &col))
        printf("%s: sub=%d reg=%u%s\n", what, (int)out.instr.sub, (unsigned)out.instr.reg,
               out.instr.sub == OP_CODE_LDU ? " (LDU)" : "");
    else
        printf("%s: error\n%s\n", what, err);
}

int main(void) {
    show("add", "I:\x03;");
    show("sub", "I:\x1f;");
    show("ldu", "I:\x45;");
    show("two", "I:\x23;");
    show("five", "I:\x50;");
    return 0;
}
