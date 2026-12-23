/* SPDX-License-Identifier: GPL-3.0-or-later
 * The signature check on the host.   verify_test <file.efi> <db.esl> <dbx.esl or -> <expected verdict> [offset]
 * With an offset, one bit of the byte there is changed first. "fuzz" as the verdict: 3000 damaged copies, none may pass. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../src/bc250_verify.h"
static unsigned char *load(const char *p, unsigned *n)
{
    FILE *f; unsigned char *b; long l;
    if (!strcmp(p, "-")) { *n = 0; return NULL; }
    if (!(f = fopen(p, "rb"))) { perror(p); exit(2); }
    fseek(f, 0, SEEK_END); l = ftell(f); rewind(f); b = malloc((size_t)l + 1);
    if (fread(b, 1, (size_t)l, f) != (size_t)l) exit(2);
    fclose(f); *n = (unsigned)l; return b;
}
int main(int c, char **v)
{
    unsigned n, dn, xn, i; unsigned char *f, *d, *x; const char *got;
    if (c < 5) return 2;
    f = load(v[1], &n); d = load(v[2], &dn); x = load(v[3], &xn);
    if (!strcmp(v[4], "fuzz")) {
        struct bv_pe p; unsigned char *t = malloc(n); int passed = 0;
        srand(250); if (!bv_pe_parse(f, n, &p)) return 1;
        for (i = 0; i < 3000; i++) {                                        /* damage in the signature, in a copy of exactly this size */
            unsigned at = p.sig + 8 + (unsigned)rand() % 2600u, r; unsigned char was;
            if (at >= n) continue;
            was = f[at]; f[at] ^= (unsigned char)(1 + rand() % 255);
            memcpy(t, f, n); r = (unsigned)bv_pkcs7(t + p.sig + 8, bv_le(t + p.sig, 4) - 8, (const unsigned char *)"none of these is the right hash..", &(struct bv_der){ d, dn }, &(struct bv_der){ x, xn });
            if (r == BC250_VERIFY_OK) passed++;
            f[at] = was;
        }
        for (i = 0; i < 400; i++) { unsigned char *s; unsigned m = (unsigned)((unsigned long long)n * i / 400); s = malloc(m ? m : 1); memcpy(s, f, m); if (bc250_verify(s, m, d, dn, x, xn) == BC250_VERIFY_OK) passed++; free(s); }
        printf("  %s fuzz: %d damaged files passed\n", passed ? "FAIL" : "ok  ", passed); return passed != 0;
    }
    if (c > 5 && (i = (unsigned)strtoul(v[5], 0, 0)) != 0) { if (i >= n) return 2; f[i] ^= 1; }
    got = bc250_verify_name(bc250_verify(f, n, d, dn, x, xn));
    printf("  %s %s: %s\n", strcmp(got, v[4]) ? "FAIL" : "ok  ", c > 6 ? v[6] : v[1], got);
    return strcmp(got, v[4]) != 0;
}
