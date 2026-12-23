/* SPDX-License-Identifier: GPL-3.0-or-later
 * bc250_cores.h - the 8-core unlock of the AMD BC-250, as a decision that can be tested without a board.
 * Portable C, no libc: the EFI application and the host test compile the same file.
 *
 * The logic is the one of bc250-cores-unlock.sh in the bc250-bazzite suite (GPL-3.0-or-later, same author), which
 * was tested on Linux. What is known from there:
 *   - The SoC has 8 cores. The BIOS enables 6: the core presence mask at SMN 0x5A870 reads 0x77.
 *   - SMU queue-3 message 0x98 with that address as its argument sets the mask to 0xFF.
 *   - The new mask takes effect at the next warm restart. A full power off puts 0x77 back.
 *   - A mask other than 0x77 or 0xFF means cores were very likely fused off for real defects: never unlock those.
 *   - After a mailbox timeout: do not send again in this boot.
 *
 * This file decides and talks to the SMU. It does not restart the machine and does not store anything: the caller
 * gets told what to do (struct bc250_cores_result) and does it. The guard is the caller's stored note "a boot
 * already tried and restarted": while it exists, nothing is sent and nothing restarts, so a board on which the
 * unlock stops taking effect cannot restart for ever. */
#ifndef BC250_CORES_H_
#define BC250_CORES_H_

#define BC250_CORES_MASK_REG   0x0005A870u
#define BC250_CORES_Q3_CMD     0x03B10A20u
#define BC250_CORES_Q3_RSP     0x03B10A80u
#define BC250_CORES_Q3_ARG     0x03B10A88u
#define BC250_CORES_MSG_UNLOCK 0x98u
#define BC250_CORES_STOCK      0x77u
#define BC250_CORES_ALL        0xFFu
#define BC250_CORES_THREADS    16u       /* 8 cores, 2 threads each */
#define BC250_CORES_POLLS      500u      /* times 10 ms: 5 s, as in the script */

/* How the caller reaches the SMN registers (index/data pair at offsets 0xB8/0xBC of PCI 00:00.0) and waits. */
struct bc250_cores_io {
    unsigned (*smn_read)(void *ctx, unsigned addr);
    void (*smn_write)(void *ctx, unsigned addr, unsigned value);
    void (*sleep_ms)(void *ctx, unsigned ms);
    void *ctx;
};

enum bc250_cores_verdict {
    BC250_CORES_ALREADY,      /* mask 0xFF and all 16 threads are up: nothing to do */
    BC250_CORES_APPLIED,      /* mask was 0x77, the SMU set it to 0xFF: one warm restart brings the cores up */
    BC250_CORES_RESTART,      /* mask is 0xFF but the cores are not up, and no boot tried yet: one warm restart */
    BC250_CORES_GUARD,        /* a boot already tried and restarted, and the cores are still not up: do nothing */
    BC250_CORES_REFUSED,      /* mask is neither 0x77 nor 0xFF: never unlock */
    BC250_CORES_READ_FAIL,    /* the mask could not be read twice with the same answer, or reads all ones */
    BC250_CORES_SMU_TIMEOUT,  /* the SMU did not answer the message in 5 s */
    BC250_CORES_SMU_STATUS,   /* the SMU answered with a status other than 0x01 */
    BC250_CORES_NOT_SET       /* the SMU said OK but the mask did not change to 0xFF */
};

struct bc250_cores_result {
    int verdict;
    unsigned mask_before, mask_after;   /* 0x100 = not read */
    unsigned smu_status;                /* low byte of the response, 0x100 = nothing sent or no answer */
    int sent;                           /* 1 = a message was written to the SMU mailbox */
    int set_guard;                      /* caller: store the guard. If that fails, do NOT restart */
    int clear_guard;                    /* caller: remove the guard */
    int restart;                        /* caller: warm restart, only after the guard is stored */
};

static inline const char *bc250_cores_name(int verdict)
{
    switch (verdict) {
    case BC250_CORES_ALREADY:     return "already";
    case BC250_CORES_APPLIED:     return "applied";
    case BC250_CORES_RESTART:     return "restart";
    case BC250_CORES_GUARD:       return "guard";
    case BC250_CORES_REFUSED:     return "refused";
    case BC250_CORES_READ_FAIL:   return "readfail";
    case BC250_CORES_SMU_TIMEOUT: return "timeout";
    case BC250_CORES_SMU_STATUS:  return "smuerr";
    case BC250_CORES_NOT_SET:     return "notset";
    }
    return "?";
}

/* The script's core_mask: read until two reads in a row agree, at most 5 pairs. Returns 0..0xFF, or 0x100. */
static inline unsigned bc250_cores_read_mask(const struct bc250_cores_io *io)
{
    unsigned t;
    for (t = 0; t < 5; t++) {
        unsigned a = io->smn_read(io->ctx, BC250_CORES_MASK_REG), b = io->smn_read(io->ctx, BC250_CORES_MASK_REG);
        if (a == b) return a == 0xFFFFFFFFu ? 0x100u : (a & 0xFFu);   /* all ones: nothing answered at this address */
        io->sleep_ms(io->ctx, 50);
    }
    return 0x100u;
}

static inline int bc250_cores_rsp_done(unsigned rsp)
{
    unsigned b = rsp & 0xFFu;
    return b == 0x01 || b == 0xFF || b == 0xFE || b == 0xFD || b == 0xFC;
}

/* The script's smu_send. Returns the low byte of the response, or 0x100 after 5 s without one. */
static inline unsigned bc250_cores_smu_send(const struct bc250_cores_io *io, unsigned msg, unsigned arg)
{
    unsigned t, rsp;
    for (t = 0; t < BC250_CORES_POLLS; t++) {                 /* let a message that is still running finish */
        if (bc250_cores_rsp_done(io->smn_read(io->ctx, BC250_CORES_Q3_RSP))) break;
        io->sleep_ms(io->ctx, 10);
    }
    io->smn_write(io->ctx, BC250_CORES_Q3_RSP, 0);
    io->smn_write(io->ctx, BC250_CORES_Q3_ARG, arg);
    io->smn_write(io->ctx, BC250_CORES_Q3_ARG + 4, 0);
    io->smn_write(io->ctx, BC250_CORES_Q3_CMD, msg);
    for (t = 0; t < BC250_CORES_POLLS; t++) {
        rsp = io->smn_read(io->ctx, BC250_CORES_Q3_RSP);
        if (bc250_cores_rsp_done(rsp)) return rsp & 0xFFu;
        io->sleep_ms(io->ctx, 10);
    }
    return 0x100u;
}

/* threads: processors the BIOS enabled in this boot (from the MADT). guard: 1 when the caller's guard is stored. */
static inline void bc250_cores_run(const struct bc250_cores_io *io, unsigned threads, int guard,
                                   struct bc250_cores_result *r)
{
    r->mask_before = r->mask_after = 0x100u; r->smu_status = 0x100u;
    r->sent = r->set_guard = r->clear_guard = r->restart = 0;

    r->mask_before = bc250_cores_read_mask(io);
    if (r->mask_before == 0x100u) { r->verdict = BC250_CORES_READ_FAIL; return; }
    if (r->mask_before == BC250_CORES_ALL && threads >= BC250_CORES_THREADS) {
        r->verdict = BC250_CORES_ALREADY; r->clear_guard = guard; return;
    }
    if (guard) { r->verdict = BC250_CORES_GUARD; return; }
    if (r->mask_before == BC250_CORES_ALL) { r->verdict = BC250_CORES_RESTART; r->set_guard = r->restart = 1; return; }
    if (r->mask_before != BC250_CORES_STOCK) { r->verdict = BC250_CORES_REFUSED; return; }

    r->sent = 1; r->set_guard = 1;                 /* from here on the mailbox was used: never again without the guard */
    r->smu_status = bc250_cores_smu_send(io, BC250_CORES_MSG_UNLOCK, BC250_CORES_MASK_REG);
    if (r->smu_status == 0x100u) { r->verdict = BC250_CORES_SMU_TIMEOUT; return; }
    if (r->smu_status != 0x01u) { r->verdict = BC250_CORES_SMU_STATUS; return; }
    io->sleep_ms(io->ctx, 500);
    r->mask_after = bc250_cores_read_mask(io);
    if (r->mask_after != BC250_CORES_ALL) { r->verdict = BC250_CORES_NOT_SET; return; }
    r->verdict = BC250_CORES_APPLIED; r->restart = 1;
}

#endif
