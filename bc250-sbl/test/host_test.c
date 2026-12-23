/* SPDX-License-Identifier: GPL-3.0-or-later
 * Host test: builds the tables from register values measured on a board and from a MADT file, and writes them out so
 * iasl and acpiexec can check them against the board's real DSDT (see test/run.sh).
 * usage: host_test <MADT file> <out dir> stock|unlocked [BIOS SSDT1]
 * "unlocked" simulates the 8-core unlock (16 processors, APIC IDs 0..15). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../src/bc250_aml.h"

/* MSR C0010064..6B and C0010061, C0010073 of a stock BC-250, BIOS P5.00 (survey of 2026-12-01) */
static const unsigned long long DEF[8] = {
    0x8000000048140880ULL, 0x8000000046540866ULL, 0x8000000045D4085DULL, 0x8000000044D40A62ULL,
    0x8000000044940A5BULL, 0x8000000044140C60ULL, 0x8000000043140E59ULL, 0x8000000042141860ULL };
#define CURLIM 0x70ULL
#define CSTATE_ADDR 0x413ULL

static int fail(const char *m) { fprintf(stderr, "FAIL: %s\n", m); return 1; }

int main(int argc, char **argv)
{
    static unsigned char madt[4096], buf[8192];
    struct bc250_pm_config c; unsigned char dom[BC250_CPUS];
    char path[512]; FILE *f; unsigned n, len, i; size_t ml; int unlocked;
    static const unsigned want[8] = { 3200, 2550, 2325, 1960, 1820, 1600, 1271, 800 };

    if (argc < 4) return fail("usage");
    unlocked = !strcmp(argv[3], "unlocked");
    if (!(f = fopen(argv[1], "rb"))) return fail("open MADT");
    ml = fread(madt, 1, sizeof madt, f); fclose(f);
    memset(&c, 0, sizeof c);
    n = bc250_parse_madt(madt, (unsigned)ml, &c);
    if (unlocked) { for (i = 0; i < 16; i++) { c.present[i] = 1; c.apic_id[i] = (unsigned char)i; } n = 16; }
    printf("processors enabled: %u\n", n);
    if (!unlocked && n != 12) return fail("stock MADT must have 12 processors");

    c.n_pstates = bc250_decode_pstates(DEF, CURLIM, c.pstate);
    if (c.n_pstates != 8) return fail("8 P-states expected");
    for (i = 0; i < 8; i++) {
        printf("P%u %4u MHz %5u mW\n", i, c.pstate[i].mhz, c.pstate[i].mw);
        if (c.pstate[i].mhz != want[i]) return fail("frequency");
    }
    c.c2_port = (unsigned)(CSTATE_ADDR & 0xFFFF) + 1;
    if (c.c2_port != 0x414) return fail("C2 port");

    bc250_domains(&c, dom);
    printf("domains:");
    for (i = 0; i < 16; i++) printf(" %u%s", dom[i], c.present[i] ? "" : "*");
    printf("   (* = disabled in the MADT)\n");
    for (i = 0; i < 16; i += 2) if (dom[i] != dom[i + 1]) return fail("threads of one core must share a domain");
    for (i = 0; i < 16; i += 2) { unsigned j; for (j = i + 2; j < 16; j += 2) if (dom[i] == dom[j]) return fail("two cores share a domain"); }

    len = bc250_build_pm_ssdt(&c, buf, sizeof buf);
    if (!len) return fail("PM table");
    snprintf(path, sizeof path, "%s/BC250PM.aml", argv[2]);
    f = fopen(path, "wb"); fwrite(buf, 1, len, f); fclose(f);
    printf("BC250PM.aml  %u bytes\n", len);

    len = bc250_build_stub_ssdt(buf, sizeof buf);
    if (!len) return fail("stub table");
    snprintf(path, sizeof path, "%s/BC250STB.aml", argv[2]);
    f = fopen(path, "wb"); fwrite(buf, 1, len, f); fclose(f);
    printf("BC250STB.aml %u bytes\n", len);

    /* decoder limits */
    { unsigned long long d[8]; struct bc250_pstate o[8]; memcpy(d, DEF, sizeof d);
      if (bc250_decode_pstates(d, 0x20, o) != 3) return fail("PstateMaxVal limits the count");
      d[2] &= ~(1ULL << 63); if (bc250_decode_pstates(d, CURLIM, o) != 2) return fail("a disabled P-state ends the list");
      memcpy(d, DEF, sizeof d); d[1] = d[0]; if (bc250_decode_pstates(d, CURLIM, o) != 1) return fail("frequencies must fall"); }

    /* the broken-table test: the BIOS's SSDT1 is one, ours are not */
    if (argc > 4) {
        static unsigned char t[65536]; size_t tl;
        if (!(f = fopen(argv[4], "rb"))) return fail("open SSDT1");
        tl = fread(t, 1, sizeof t, f); fclose(f);
        if (!bc250_is_broken_cst_ssdt(t, (unsigned)tl)) return fail("BIOS SSDT1 must be recognised as broken");
    }
    len = bc250_build_pm_ssdt(&c, buf, sizeof buf);
    if (bc250_is_broken_cst_ssdt(buf, len)) return fail("our table must not look broken");
    puts("host test OK");
    return 0;
}
