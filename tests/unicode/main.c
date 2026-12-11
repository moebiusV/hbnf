#include <stdio.h>
#include <string.h>
int main(void) {
    OUT_T t; char err[256]; size_t l, c;
    int bad = 0, n = 0;
    for (unsigned cp = 0x4D00; cp < 0x4E00 + 3 * 700 + 100; cp++) {
        char buf[16]; int k = 0;
        if (cp < 0x800) { buf[k++] = 0xC0 | (cp >> 6); buf[k++] = 0x80 | (cp & 63); }
        else { buf[k++] = 0xE0 | (cp >> 12); buf[k++] = 0x80 | ((cp >> 6) & 63); buf[k++] = 0x80 | (cp & 63); }
        buf[k++] = '5'; buf[k++] = 0;                        /* start character, then a digit: the class, then the repeat */
        int want = cp >= 0x4E00 && cp < 0x4E00 + 3 * 700 && (cp - 0x4E00) % 3 < 2;
        int got = parse_text(buf, &t, err, sizeof err, &l, &c);
        n++; if (got != want) { bad++; if (bad < 5) printf("cp %x want %d got %d\n", cp, want, got); }
    }
    { char two[] = "\xE4\xB8\x80\xE4\xB8\x80""12\xE4\xB8\x83"; int g = parse_text(two, &t, err, sizeof err, &l, &c); n++; if (!g) { bad++; printf("sequence refused\n"); } }
    printf("%d cases, %d wrong\n", n, bad);
    return bad != 0;
}
