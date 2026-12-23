/* SPDX-License-Identifier: GPL-3.0-or-later
 * Host test of the VRAM split decision (src/bc250_cmos.h) against a simulated CMOS bank 2. No board is needed and
 * none is touched. The bank is the one of the owner's board 1 (BIOS P5.00, 6144 MB), read on 10-10-2026 under
 * Bazzite; the same dump is in bc250-bazzite's apps/vram/tests/dumps.py. */
#include <stdio.h>
#include <string.h>
#include "../src/bc250_cmos.h"

static const unsigned char board_bank[256] = {
    0xFF,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x98,0x42,0xEE,0x7D,0xFF,0x30,0x3F,0x00,
    0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xF7,0xFF,0xFF,0xEF,0xDD,0xFF,0xFB,0xFF,0xDF,
    0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
    0xFF,0xEF,0xFF,0xFF,0xFE,0xFF,0xFF,0x7F,0xFF,0xFF,0xFF,0xBF,0xFF,0xFF,0xFF,0xF7,
    0x00,0x00,0x01,0x02,0x56,0x90,0xF0,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
    0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
    0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
    0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
    0xFF,0xFF,0xFF,0xFF,0xBF,0xFF,0xFF,0xFF,0xFF,0xBF,0xFF,0xFF,0xFF,0xFF,0xFF,0xF7,
    0x24,0x41,0x42,0x4C,0x10,0x04,0xD6,0x06,0x18,0x34,0x1B,0x13,0x4E,0x00,0x1A,0x00,
    0x08,0x08,0x02,0x20,0xF7,0x26,0xD2,0x00,0x18,0x01,0x00,0x18,0xFF,0xFF,0xFF,0x7F,
    0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFB,0xFF,0xFF,0xEE,0xFF,0xFF,0xFF,0xFF,0xFF,0xEF,
    0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
    0xFF,0xFF,0xFF,0xFF,0xFE,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
    0xFF,0xFF,0xFF,0xFF,0xFF,0x7F,0xEF,0xFF,0xFF,0xFF,0xFF,0xFF,0x7B,0xF7,0xFF,0xFF,
    0xFF,0x7F,0xAF,0xFF,0xFF,0xDF,0xFF,0xFF,0xFF,0xFF,0xFF,0xB7,0xFE,0xFF,0xF7,0xFF,
};

struct sim {
    unsigned char bank[256];
    int stuck;                  /* an offset that ignores writes, -1: none */
    int garbled;                /* an offset that stores something else than what is written, -1: none */
    int writes, outside;        /* what the code did */
    int first, last;            /* offsets of the first and the last write */
};

static unsigned sim_read(void *ctx, unsigned off) { return ((struct sim *)ctx)->bank[off & 0xFF]; }
static void sim_write(void *ctx, unsigned off, unsigned v)
{
    struct sim *s = ctx;
    if (!s->writes) s->first = (int)off;
    s->last = (int)off; s->writes++;
    if (off < BC250_CMOS_BLOCK_START || off >= BC250_CMOS_BLOCK_START + BC250_CMOS_BLOCK_SIZE) { s->outside++; return; }
    if ((int)off == s->stuck) return;
    s->bank[off] = (unsigned char)((int)off == s->garbled ? v ^ 0x40u : v);
}

static struct sim board(void) { struct sim s; memcpy(s.bank, board_bank, 256); s.stuck = s.garbled = -1; s.writes = s.outside = 0; s.first = s.last = -1; return s; }
static void fix_sum(struct sim *s) { bc250_cmos_put16(s->bank + 0x90, 4, bc250_cmos_checksum(s->bank + 0x90)); }

static int failures;
static void expect(const char *name, int ok, const char *what) { if (!ok) { printf("  FAIL %s: %s\n", name, what); failures++; } }

/* uma_end: UMA_SIZE in the bank at the end. sig_end: its signature. */
static void run(const char *name, struct sim s, unsigned mb, int verdict, int written, int restart, unsigned uma_end, unsigned sig_end)
{
    struct bc250_cmos_io io = { sim_read, sim_write, &s };
    struct bc250_cmos_result r; unsigned char start[256]; int before = failures, i, same_outside = 1;
    memcpy(start, s.bank, 256);
    bc250_cmos_run(&io, mb, &r);
    for (i = 0; i < 256; i++) if ((i < 0x90 || i >= 0xAC) && s.bank[i] != start[i]) same_outside = 0;
    expect(name, r.verdict == verdict, "verdict");
    expect(name, r.written == written, "written");
    expect(name, (s.writes > 0) == written, "a write without the verdict saying so");
    expect(name, r.restart == restart, "restart");
    expect(name, !s.outside && same_outside, "a byte outside 0x90-0xAB was written");
    expect(name, !written || (s.first == 0x90 && (s.writes % 28) == 0), "the whole block, from 0x90 upwards");
    expect(name, bc250_cmos_u16(s.bank + 0x90, 0x1A) == uma_end, "UMA_SIZE at the end");
    expect(name, bc250_cmos_u32(s.bank + 0x90, 0) == sig_end, "signature at the end");
    expect(name, !written || r.verdict == BC250_CMOS_BROKEN || bc250_cmos_u16(s.bank + 0x90, 4) == bc250_cmos_checksum(s.bank + 0x90), "checksum at the end");
    expect(name, memcmp(s.bank + 0x96, start + 0x96, 0x1A - 6) == 0 || r.verdict == BC250_CMOS_BROKEN, "the timings changed");
    expect(name, r.uma_before == bc250_cmos_u16(start + 0x90, 0x1A), "uma_before");
    expect(name, r.verdict == BC250_CMOS_BROKEN || r.uma_after == uma_end, "uma_after");
    printf("  %s %-56s -> %-10s written %d restart %d, %u MB > %u MB, %d byte writes\n", failures == before ? "ok  " : "FAIL",
           name, bc250_cmos_name(r.verdict), r.written, r.restart, r.uma_before, r.uma_after, s.writes);
}

static void parse(const char *text, unsigned want)
{
    unsigned got = bc250_cmos_parse_request(text, (unsigned)strlen(text));
    if (got != want) { printf("  FAIL parse \"%s\": %u, expected %u\n", text, got, want); failures++; }
}

int main(void)
{
    struct sim s; unsigned abl = BC250_CMOS_SIG_ABL, tool = BC250_CMOS_SIG_TOOL;

    puts("VRAM split decision:");
    s = board();
    expect("the owner's board", bc250_cmos_trusted(s.bank + 0x90), "its block is trusted");
    expect("the owner's board", bc250_cmos_checksum(s.bank + 0x90) == 0x0410, "checksum 0x0410, as cmos.py reads it");
    run("the owner's board, 6144 > 512 MB", board(), 512, BC250_CMOS_SET, 1, 1, 512, tool);
    {   /* the block cmos.py writes on this board for 512 MB, byte for byte (computed with it on 09-12-2026) */
        static const unsigned char linux_512[28] = { 0x41,0x50,0x43,0x42,0xFA,0x03,0xD6,0x06,0x18,0x34,0x1B,0x13,0x4E,0x00,
                                                     0x1A,0x00,0x08,0x08,0x02,0x20,0xF7,0x26,0xD2,0x00,0x18,0x01,0x00,0x02 };
        struct bc250_cmos_io io; struct bc250_cmos_result r;
        s = board(); io.read = sim_read; io.write = sim_write; io.ctx = &s;
        bc250_cmos_run(&io, 512, &r);
        expect("same block as cmos.py", memcmp(s.bank + 0x90, linux_512, 28) == 0, "the 512 MB block differs from cmos.py's");
        printf("  %s %-56s\n", memcmp(s.bank + 0x90, linux_512, 28) ? "FAIL" : "ok  ", "the 512 MB block is cmos.py's, byte for byte");
    }
    run("the owner's board, 6144 > 10240 MB", board(), 10240, BC250_CMOS_SET, 1, 1, 10240, tool);
    run("the owner's board, 6144 MB asked again", board(), 6144, BC250_CMOS_ALREADY, 0, 0, 6144, abl);
    run("500 MB: not in 16 MB steps", board(), 500, BC250_CMOS_BAD_REQUEST, 0, 0, 6144, abl);
    run("256 MB: below 512", board(), 256, BC250_CMOS_BAD_REQUEST, 0, 0, 6144, abl);
    run("10256 MB: above 10240", board(), 10256, BC250_CMOS_BAD_REQUEST, 0, 0, 6144, abl);
    run("no number in the request", board(), 0, BC250_CMOS_BAD_REQUEST, 0, 0, 6144, abl);
    s = board(); s.bank[0x94] ^= 1;
    run("checksum does not match", s, 512, BC250_CMOS_UNTRUSTED, 0, 0, 6144, abl);
    s = board(); s.bank[0x90] = 0x00; fix_sum(&s);
    run("unknown signature: may not be a memory block", s, 512, BC250_CMOS_UNTRUSTED, 0, 0, 6144, abl & 0xFFFFFF00u);
    s = board(); s.bank[0x98] = 0x30; fix_sum(&s);
    run("tCL 0x30 outside 0x08-0x21", s, 512, BC250_CMOS_UNTRUSTED, 0, 0, 6144, abl);
    s = board(); bc250_cmos_put16(s.bank + 0x90, 0x1A, 0x4000); fix_sum(&s);
    run("UMA_SIZE 16384 outside 256-16383", s, 512, BC250_CMOS_UNTRUSTED, 0, 0, 16384, abl);
    s = board(); memset(s.bank + 0x90, 0xFF, 28);
    run("block all FF: CMOS cleared or no bank 2", s, 512, BC250_CMOS_UNTRUSTED, 0, 0, 0xFFFF, 0xFFFFFFFFu);
    s = board(); bc250_cmos_put16(s.bank + 0x90, 0, 0x4457); bc250_cmos_put16(s.bank + 0x90, 2, 0x4654);
    run("firmware note: watchdog fired, values intact", s, 512, BC250_CMOS_SET, 1, 1, 512, tool);
    s = board(); s.bank[0x90] = 0x41; s.bank[0x91] = 0x50; s.bank[0x92] = 0x43; s.bank[0x93] = 0x42; bc250_cmos_put16(s.bank + 0x90, 0x1A, 512); fix_sum(&s);
    run("written by a tool before, 512 > 6144 MB", s, 6144, BC250_CMOS_SET, 1, 1, 6144, tool);
    s = board(); s.stuck = 0xAB;          /* the high byte: 512 and 6144 share the low byte 0x00 */
    run("UMA_SIZE does not stick: the old block goes back", s, 512, BC250_CMOS_NOT_SET, 1, 0, 6144, abl);
    s = board(); s.stuck = 0x90;
    run("signature byte stuck: the old block goes back", s, 512, BC250_CMOS_NOT_SET, 1, 0, 6144, abl);
    s = board(); s.garbled = 0xAB;
    run("UMA_SIZE byte garbles every write: broken, no restart", s, 512, BC250_CMOS_BROKEN, 1, 0, 0x5800, abl);

    puts("request file:");
    parse("512", 512); parse("6144\r\n", 6144); parse("10240\n", 10240); parse("1024 ", 1024);
    parse("", 0); parse("\n", 0); parse("abc", 0); parse("512MB", 0); parse("-512", 0); parse("5 12", 0);
    parse("0000512", 0); parse("99999", 99999); parse("100000", 0);

    if (failures) { printf("%d FAILED\n", failures); return 1; }
    puts("cmos test OK");
    return 0;
}
