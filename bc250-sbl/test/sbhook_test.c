/* SPDX-License-Identifier: GPL-3.0-or-later
 * The piece that stays in memory, called on the host as the firmware's caller would, also after a move. */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include "../build/bc250_sbhook_blob.h"
#include "../src/bc250_sbhook.h"
#define EFI __attribute__((ms_abi))
typedef unsigned long long u64; typedef unsigned char u8; typedef unsigned short u16;
typedef u64 (EFI *get_fn)(const u16 *, const u8 *, unsigned *, u64 *, void *);
typedef u64 (EFI *set_fn)(const u16 *, const u8 *, unsigned, u64, const void *);
typedef void (EFI *move_fn)(void *, void *);
static int gets, sets, bad;
static EFI u64 fw_get(const u16 *n, const u8 *g, unsigned *a, u64 *s, void *d) { (void)n; (void)g; (void)a; (void)s; (void)d; gets++; return 77; }
static EFI u64 fw_set(const u16 *n, const u8 *g, unsigned a, u64 s, const void *d) { (void)n; (void)g; (void)a; (void)s; (void)d; sets++; return 78; }
static EFI u64 convert(u64 how, u64 *p) { (void)how; *p -= 0x1000; return 0; }
static void ok(int c, const char *t) { printf("  %s sbhook: %s\n", c ? "ok  " : "FAIL", t); if (!c) bad = 1; }
static const u8 G[16] = { 1,2,3 }, H[16] = { 1,2,4 };
static void try_all(u8 *m)
{
    struct bc250_sb_head *h = (void *)m; get_fn get = (get_fn)(void *)(m + h->get); set_fn set = (set_fn)(void *)(m + h->set);
    u8 b[64]; u64 n = sizeof b; unsigned a = 0; int g0 = gets, s0 = sets;
    memset(b, 0xEE, sizeof b);
    ok(get(u"SecureBoot", G, &a, &n, b) == 0 && n == 1 && b[0] == 1 && b[1] == 0xEE && a == 6, "SecureBoot is 1, one byte");
    n = 2; ok(get(u"db", G, &a, &n, b) == (1ull << 63 | 5) && n == 5, "a small buffer: the size is given");
    n = 0; ok(get(u"db", G, NULL, &n, NULL) == (1ull << 63 | 5) && n == 5, "no buffer: the size is given");
    n = 64; ok(get(u"db", G, NULL, &n, b) == 0 && n == 5 && !memcmp(b, "lists", 5), "db comes back whole");
    ok(get(u"dbx", G, NULL, &n, b) == (1ull << 63 | 14), "an empty one is not found");
    ok(gets == g0, "the firmware was not asked");
    ok(set(u"db", G, 0, 1, b) == (1ull << 63 | 8) && sets == s0, "db cannot be written");
    n = 64; ok(get(u"db", H, NULL, &n, b) == 77 && get(u"d", G, NULL, &n, b) == 77 && get(u"dbDefault", G, NULL, &n, b) == 77 && get(u"BootOrder", G, NULL, &n, b) == 77 && gets == g0 + 4, "every other name goes to the firmware");
    ok(set(u"BootOrder", G, 0, 1, b) == 78 && sets == s0 + 1, "and so does writing it");
}
int main(void)
{
    u8 *m = mmap(NULL, 16384, 7, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0), *w; struct bc250_sb_ctx *c = (void *)(m + BC250_SB_CTX); struct bc250_sb_head *h = (void *)m; unsigned d = BC250_SB_CTX + sizeof *c;
    if (m == MAP_FAILED) return 2;
    memcpy(m, bc250_sbhook_blob, sizeof bc250_sbhook_blob);
    ok(h->magic == BC250_SB_MAGIC && sizeof bc250_sbhook_blob <= BC250_SB_CTX, "the block is whole");
    c->get = (u64)(void *)fw_get; c->set = (u64)(void *)fw_set; c->convert = (u64)(void *)convert; c->count = 3;
    memcpy(c->e[0].name, u"SecureBoot", 22); c->e[0].attr = 6; c->e[0].size = 1; c->e[0].off = d; m[d] = 1;
    memcpy(c->e[1].name, u"db", 6); c->e[1].attr = 0x27; c->e[1].size = 5; c->e[1].off = d + 1; memcpy(m + d + 1, "lists", 5);
    memcpy(c->e[2].name, u"dbx", 8);
    memcpy(c->e[0].guid, G, 16); memcpy(c->e[1].guid, G, 16); memcpy(c->e[2].guid, G, 16);
    try_all(m);
    /* a move: the firmware's functions are given 0x1000 higher here, so that the conversion must bring them right */
    c->get += 0x1000; c->set += 0x1000; ((move_fn)(void *)(m + h->move))(NULL, NULL);
    w = mmap(NULL, 16384, 7, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); memcpy(w, m, 16384); mprotect(w, 16384, PROT_READ | PROT_EXEC); munmap(m, 16384);
    puts("  after the move, read-only:"); try_all(w);
    return bad;
}
