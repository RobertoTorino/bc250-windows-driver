/* SPDX-License-Identifier: GPL-3.0-or-later
 * bc250_cmos.h - the VRAM split of the AMD BC-250 in CMOS, as a decision that can be tested without a board.
 * Portable C, no libc: the EFI application and the host test compile the same file.
 *
 * The logic is the one of vram_manager/cmos.py in the bc250-bazzite suite (GPL-3.0-or-later, same author), which
 * was tested on Linux. What is known from there:
 *   - The firmware keeps the memory settings in CMOS bank 2 (index port 0x72, data port 0x73), offsets 0x90-0xAB:
 *       0x90 signature u32, 0x94 checksum u16 (16-bit sum of the bytes 0x96-0xAB), 0x96 the memory timings,
 *       0xAA UMA_SIZE u16, the VRAM split in MB, in 16 MB steps.
 *   - The layout is the one of fanoush/bc250_memcfg (MIT), confirmed on two boards with BIOS P5.00.
 *   - A write is the whole block, from 0x90 upwards, with the Linux tool signature and a new checksum.
 *   - Only a block that can be trusted is written: a matching checksum and every value in range. A signature that
 *     is none the firmware or a tool writes is refused. UMA_SIZE changes, nothing else does.
 *   - The new split takes effect at the next boot.
 *
 * Unlike cmos.py, a write that does not read back is undone: the block read before is written again. Nobody sits at
 * a terminal before Windows starts, so the program cannot leave the block for a person to repair.
 *
 * This file decides and writes the block. It does not restart the machine and does not read the request: the caller
 * gets told what to do (struct bc250_cmos_result) and does it. */
#ifndef BC250_CMOS_H_
#define BC250_CMOS_H_

#define BC250_CMOS_BLOCK_START  0x90u
#define BC250_CMOS_BLOCK_SIZE   28u
#define BC250_CMOS_SUM_FROM     6u        /* the checksum covers the block from 0x96 on */
#define BC250_CMOS_UMA_OFFSET   0x1Au
#define BC250_CMOS_SIG_TOOL     0x42435041u
#define BC250_CMOS_SIG_ABL      0x4C424124u
#define BC250_CMOS_UMA_MIN      512u      /* the splits this program writes, as Bazzite's Memory Manager */
#define BC250_CMOS_UMA_MAX      10240u
#define BC250_CMOS_UMA_STEP     16u

/* How the caller reaches CMOS bank 2: one byte at an offset of the bank. */
struct bc250_cmos_io {
    unsigned (*read)(void *ctx, unsigned offset);
    void (*write)(void *ctx, unsigned offset, unsigned value);
    void *ctx;
};

enum bc250_cmos_verdict {
    BC250_CMOS_SET,           /* written and read back: one restart brings the new split */
    BC250_CMOS_ALREADY,       /* the block holds this split already: nothing written */
    BC250_CMOS_BAD_REQUEST,   /* the request is no number, not in 16 MB steps, or outside 512-10240 MB */
    BC250_CMOS_UNTRUSTED,     /* the block in CMOS cannot be trusted: nothing written */
    BC250_CMOS_NOT_SET,       /* the new block did not read back: the old one was written again */
    BC250_CMOS_BROKEN         /* the new block did not read back, and the old one did not either */
};

struct bc250_cmos_result {
    int verdict;
    unsigned request;                   /* MB asked for, 0 = no number */
    unsigned uma_before, uma_after;     /* MB in the block before and after, 0 = not read */
    unsigned sig_before;
    int written;                        /* 1 = the block was written */
    int restart;                        /* caller: restart once, so that the firmware reads the new split */
    unsigned char before[BC250_CMOS_BLOCK_SIZE], after[BC250_CMOS_BLOCK_SIZE];
};

static inline const char *bc250_cmos_name(int verdict)
{
    switch (verdict) {
    case BC250_CMOS_SET:         return "set";
    case BC250_CMOS_ALREADY:     return "already";
    case BC250_CMOS_BAD_REQUEST: return "badrequest";
    case BC250_CMOS_UNTRUSTED:   return "untrusted";
    case BC250_CMOS_NOT_SET:     return "notset";
    case BC250_CMOS_BROKEN:      return "broken";
    }
    return "?";
}

static inline unsigned bc250_cmos_u16(const unsigned char *b, unsigned off) { return b[off] | (unsigned)b[off + 1] << 8; }
static inline unsigned bc250_cmos_u32(const unsigned char *b, unsigned off) { return bc250_cmos_u16(b, off) | bc250_cmos_u16(b, off + 2) << 16; }
static inline void bc250_cmos_put16(unsigned char *b, unsigned off, unsigned v) { b[off] = v & 0xFFu; b[off + 1] = (v >> 8) & 0xFFu; }

static inline unsigned bc250_cmos_checksum(const unsigned char *b)
{
    unsigned i, s = 0;
    for (i = BC250_CMOS_SUM_FROM; i < BC250_CMOS_BLOCK_SIZE; i++) s += b[i];
    return s & 0xFFFFu;
}

/* The signatures the firmware or a tool writes: the firmware's own, a Linux tool's, and the firmware's error notes
 * (CMOS bad, its watchdog fired, a wrong checksum, a wrong signature). A note alone is no reason not to write. */
static inline int bc250_cmos_known_signature(unsigned sig)
{
    return sig == BC250_CMOS_SIG_TOOL || sig == BC250_CMOS_SIG_ABL || sig == 0x42534D43u || sig == 0x46544457u
        || sig == 0x454B4843u || sig == 0x45474953u;
}

/* Every value of cmos.py's FIELDS that has a range: offset in the block, size, lowest, highest. */
static const unsigned bc250_cmos_ranges[][4] = {
    { 0x06, 2, 0x01C2, 0x06D6 },    /* ClockSpeed */
    { 0x08, 1, 0x08, 0x21 },        /* tCL */
    { 0x09, 1, 0x15, 0x3A },        /* tRAS */
    { 0x0A, 1, 0x08, 0x1B },        /* tRCDRD */
    { 0x0B, 1, 0x08, 0x1B },        /* tRCDWR */
    { 0x0C, 1, 0x28, 0x5A },        /* tRCAb */
    { 0x0D, 1, 0x00, 0x0B },        /* tRCPb */
    { 0x0E, 1, 0x08, 0x1B },        /* tRPAb */
    { 0x0F, 1, 0x00, 0x0B },        /* tRPPb */
    { 0x10, 1, 0x04, 0x0C },        /* tRRDS */
    { 0x11, 1, 0x04, 0x0C },        /* tRRDL */
    { 0x12, 1, 0x00, 0x0E },        /* tRTP */
    { 0x13, 1, 0x04, 0x22 },        /* tFAW */
};

/* 1 when the block may be written back: cmos.py's Block.problems() is empty. */
static inline int bc250_cmos_trusted(const unsigned char *b)
{
    unsigned i, v, uma = bc250_cmos_u16(b, BC250_CMOS_UMA_OFFSET);
    if (!bc250_cmos_known_signature(bc250_cmos_u32(b, 0))) return 0;
    if (bc250_cmos_u16(b, 4) != bc250_cmos_checksum(b)) return 0;
    for (i = 0; i < sizeof bc250_cmos_ranges / sizeof bc250_cmos_ranges[0]; i++) {
        v = bc250_cmos_ranges[i][1] == 1 ? b[bc250_cmos_ranges[i][0]] : bc250_cmos_u16(b, bc250_cmos_ranges[i][0]);
        if (v < bc250_cmos_ranges[i][2] || v > bc250_cmos_ranges[i][3]) return 0;
    }
    return uma >= 256 && uma < 16384;
}

static inline int bc250_cmos_valid_request(unsigned mb)
{
    return mb % BC250_CMOS_UMA_STEP == 0 && mb >= BC250_CMOS_UMA_MIN && mb <= BC250_CMOS_UMA_MAX;
}

/* The request file's text: a number of MB, then nothing but spaces and line ends. Returns 0 for anything else. */
static inline unsigned bc250_cmos_parse_request(const char *text, unsigned len)
{
    unsigned i = 0, mb = 0, digits = 0;
    for (; i < len && text[i] >= '0' && text[i] <= '9'; i++) { if (++digits > 5) return 0; mb = mb * 10 + (unsigned)(text[i] - '0'); }
    if (!digits) return 0;
    for (; i < len; i++) if (text[i] != ' ' && text[i] != '\r' && text[i] != '\n') return 0;
    return mb;
}

static inline void bc250_cmos_read_block(const struct bc250_cmos_io *io, unsigned char *b)
{
    unsigned i;
    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) b[i] = (unsigned char)io->read(io->ctx, BC250_CMOS_BLOCK_START + i);
}

/* Writes the whole block from 0x90 upwards. Nothing outside 0x90-0xAB is ever written. Returns 1 when it reads back. */
static inline int bc250_cmos_write_block(const struct bc250_cmos_io *io, const unsigned char *b, unsigned char *back)
{
    unsigned i;
    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) io->write(io->ctx, BC250_CMOS_BLOCK_START + i, b[i]);
    bc250_cmos_read_block(io, back);
    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) if (back[i] != b[i]) return 0;
    return 1;
}

/* mb: the split asked for, 0 when the request was no number. */
static inline void bc250_cmos_run(const struct bc250_cmos_io *io, unsigned mb, struct bc250_cmos_result *r)
{
    unsigned char want[BC250_CMOS_BLOCK_SIZE], back[BC250_CMOS_BLOCK_SIZE]; unsigned i;

    r->request = mb; r->uma_before = r->uma_after = r->sig_before = 0; r->written = r->restart = 0;
    bc250_cmos_read_block(io, r->before);
    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) r->after[i] = r->before[i];
    r->sig_before = bc250_cmos_u32(r->before, 0);
    r->uma_before = r->uma_after = bc250_cmos_u16(r->before, BC250_CMOS_UMA_OFFSET);
    if (!bc250_cmos_valid_request(mb)) { r->verdict = BC250_CMOS_BAD_REQUEST; return; }
    if (!bc250_cmos_trusted(r->before)) { r->verdict = BC250_CMOS_UNTRUSTED; return; }
    if (r->uma_before == mb) { r->verdict = BC250_CMOS_ALREADY; return; }

    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) want[i] = r->before[i];
    bc250_cmos_put16(want, 0, BC250_CMOS_SIG_TOOL & 0xFFFFu); bc250_cmos_put16(want, 2, BC250_CMOS_SIG_TOOL >> 16);
    bc250_cmos_put16(want, BC250_CMOS_UMA_OFFSET, mb);
    bc250_cmos_put16(want, 4, bc250_cmos_checksum(want));
    r->written = 1;
    if (bc250_cmos_write_block(io, want, back)) {
        for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) r->after[i] = back[i];
        r->uma_after = mb; r->verdict = BC250_CMOS_SET; r->restart = 1; return;
    }
    r->verdict = bc250_cmos_write_block(io, r->before, back) ? BC250_CMOS_NOT_SET : BC250_CMOS_BROKEN;
    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) r->after[i] = back[i];
    r->uma_after = bc250_cmos_u16(back, BC250_CMOS_UMA_OFFSET);
}

#endif
