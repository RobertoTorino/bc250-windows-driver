/* SPDX-License-Identifier: GPL-3.0-or-later
 * Host test of the core unlock decision (src/bc250_cores.h) against a simulated SMU. No board is needed and none is
 * touched. Every case names what the board is like, and what the program must do and must not do. */
#include <stdio.h>
#include <string.h>
#include "../src/bc250_cores.h"

enum { SMU_OK, SMU_SILENT, SMU_REFUSES, SMU_OK_BUT_MASK_STAYS };
struct sim {
    unsigned mask, high;        /* the mask register: low byte and the bits above it */
    unsigned rsp, arg, arg_hi;  /* mailbox registers */
    int mode, flaky, allones;
    int writes, cmds, order_ok; /* what the code did */
    unsigned slept_ms, reads;
};

static unsigned sim_read(void *ctx, unsigned addr)
{
    struct sim *s = ctx; s->reads++;
    if (addr == BC250_CORES_MASK_REG) {
        if (s->allones) return 0xFFFFFFFFu;
        if (s->flaky) return s->high | (s->reads & 1 ? 0x77u : 0x37u);   /* never the same twice */
        return s->high | s->mask;
    }
    if (addr == BC250_CORES_Q3_RSP) return s->rsp;
    return 0;
}
static void sim_write(void *ctx, unsigned addr, unsigned v)
{
    struct sim *s = ctx; s->writes++;
    if (addr == BC250_CORES_Q3_RSP) { s->rsp = v; if (s->writes != 1) s->order_ok = 0; }
    else if (addr == BC250_CORES_Q3_ARG) { s->arg = v; if (s->writes != 2) s->order_ok = 0; }
    else if (addr == BC250_CORES_Q3_ARG + 4) { s->arg_hi = v; if (s->writes != 3) s->order_ok = 0; }
    else if (addr == BC250_CORES_Q3_CMD) {
        if (s->writes != 4) s->order_ok = 0;
        s->cmds++;
        if (v != BC250_CORES_MSG_UNLOCK || s->arg != BC250_CORES_MASK_REG || s->arg_hi != 0) { s->rsp = 0xFE; return; }
        if (s->mode == SMU_OK) { s->mask = 0xFF; s->rsp = 0x01; }
        else if (s->mode == SMU_REFUSES) s->rsp = 0xFE;
        else if (s->mode == SMU_OK_BUT_MASK_STAYS) s->rsp = 0x01;
        /* SMU_SILENT: rsp stays 0 */
    } else s->order_ok = 0;                                              /* a write anywhere else is a defect */
}
static void sim_sleep(void *ctx, unsigned ms) { ((struct sim *)ctx)->slept_ms += ms; }

static int failures;
static void expect(const char *name, int ok, const char *what) { if (!ok) { printf("  FAIL %s: %s\n", name, what); failures++; } }

static void run(const char *name, struct sim s, unsigned threads, int guard,
                int verdict, int sent, int set_guard, int clear_guard, int restart, unsigned mask_end)
{
    struct bc250_cores_io io = { sim_read, sim_write, sim_sleep, &s };
    struct bc250_cores_result r;
    int before = failures;
    s.order_ok = 1;
    bc250_cores_run(&io, threads, guard, &r);
    expect(name, r.verdict == verdict, "verdict");
    expect(name, r.sent == sent, "sent");
    expect(name, (s.cmds == 1) == (sent == 1) && s.cmds <= 1, "number of messages written to the SMU");
    expect(name, sent || s.writes == 0, "a write to the SMU without a message");
    expect(name, !sent || (s.writes == 4 && s.order_ok), "mailbox write order: response, argument, argument high, command");
    expect(name, r.set_guard == set_guard, "set_guard");
    expect(name, r.clear_guard == clear_guard, "clear_guard");
    expect(name, r.restart == restart, "restart");
    expect(name, !r.restart || r.set_guard, "a restart without the guard");
    expect(name, s.mask == mask_end, "mask at the end");
    printf("  %s %-58s -> %-8s sent %d guard %+d restart %d, waited %u ms\n", failures == before ? "ok  " : "FAIL", name,
           bc250_cores_name(r.verdict), r.sent, r.set_guard - r.clear_guard, r.restart, s.slept_ms);
}

enum { SEQ_WORKS, SEQ_LOSES_MASK, SEQ_NEVER_UP };
/* Boots until the program stops asking for a restart (at most 6 boots: more would be a restart loop). */
static void sequence(const char *name, int kind, int want_boots, int want_verdict, int want_guard)
{
    struct sim b = { .mask = 0x77, .high = 0xA5000000u, .rsp = 0x01 };
    struct bc250_cores_io io = { sim_read, sim_write, sim_sleep, &b };
    struct bc250_cores_result r; int guard = 0, boots = 0, before = failures;
    for (;;) {
        unsigned threads = (kind == SEQ_WORKS && boots > 0 && b.mask == 0xFF) ? 16 : 12;
        if (kind == SEQ_LOSES_MASK) b.mask = 0x77;
        boots++;
        bc250_cores_run(&io, threads, guard, &r);
        if (r.set_guard) guard = 1;
        if (r.clear_guard) guard = 0;
        if (!r.restart || boots > 5) break;
    }
    expect(name, boots == want_boots, "number of boots");
    expect(name, r.verdict == want_verdict, "last verdict");
    expect(name, guard == want_guard, "guard at the end");
    expect(name, b.cmds == 1, "exactly one message to the SMU over all boots");
    printf("  %s %-58s -> %d boots, %d message, ends %s, guard %d\n", failures == before ? "ok  " : "FAIL", name, boots, b.cmds,
           bc250_cores_name(r.verdict), guard);
}

int main(void)
{
    struct sim stock = { .mask = 0x77, .high = 0xA5000000u, .rsp = 0x01 }, s;

    puts("core unlock decision:");
    run("stock board, cold boot", stock, 12, 0, BC250_CORES_APPLIED, 1, 1, 0, 1, 0xFF);
    s = stock; s.mask = 0xFF;
    run("after the warm restart: mask FF, 16 threads, guard set", s, 16, 1, BC250_CORES_ALREADY, 0, 0, 1, 0, 0xFF);
    run("warm restart of an unlocked board, no guard", s, 16, 0, BC250_CORES_ALREADY, 0, 0, 0, 0, 0xFF);
    run("unlock did not take: mask FF, 12 threads, guard set", s, 12, 1, BC250_CORES_GUARD, 0, 0, 0, 0, 0xFF);
    run("mask FF, 12 threads, no guard (set by an OS tool)", s, 12, 0, BC250_CORES_RESTART, 0, 1, 0, 1, 0xFF);
    run("restart lost the mask: mask 77 again, guard set", stock, 12, 1, BC250_CORES_GUARD, 0, 0, 0, 0, 0x77);
    s = stock; s.mask = 0x37;
    run("mask 37: a core fused off", s, 10, 0, BC250_CORES_REFUSED, 0, 0, 0, 0, 0x37);
    s = stock; s.mask = 0x00;
    run("mask 00", s, 12, 0, BC250_CORES_REFUSED, 0, 0, 0, 0, 0x00);
    s = stock; s.flaky = 1;
    run("mask reads never agree", s, 12, 0, BC250_CORES_READ_FAIL, 0, 0, 0, 0, 0x77);
    s = stock; s.allones = 1;
    run("mask register reads all ones", s, 12, 0, BC250_CORES_READ_FAIL, 0, 0, 0, 0, 0x77);
    s = stock; s.mode = SMU_SILENT;
    run("SMU does not answer", s, 12, 0, BC250_CORES_SMU_TIMEOUT, 1, 1, 0, 0, 0x77);
    s = stock; s.mode = SMU_REFUSES;
    run("SMU answers FE", s, 12, 0, BC250_CORES_SMU_STATUS, 1, 1, 0, 0, 0x77);
    s = stock; s.mode = SMU_OK_BUT_MASK_STAYS;
    run("SMU says OK, mask stays 77", s, 12, 0, BC250_CORES_NOT_SET, 1, 1, 0, 0, 0x77);
    s = stock; s.rsp = 0x00;
    run("mailbox response register 00 before the first message", s, 12, 0, BC250_CORES_APPLIED, 1, 1, 0, 1, 0xFF);
    s = stock; s.mask = 0xFF; s.high = 0;
    run("mask FF with 14 threads, no guard", s, 14, 0, BC250_CORES_RESTART, 0, 1, 0, 1, 0xFF);

    /* whole boot sequences, as on a board: the guard carries over from boot to boot */
    sequence("sequence: unlock works", SEQ_WORKS, 2, BC250_CORES_ALREADY, 0);
    sequence("sequence: the restart loses the mask (a full reset)", SEQ_LOSES_MASK, 2, BC250_CORES_GUARD, 1);
    sequence("sequence: mask stays FF, cores never come up", SEQ_NEVER_UP, 2, BC250_CORES_GUARD, 1);

    if (failures) { printf("%d FAILED\n", failures); return 1; }
    puts("cores test OK");
    return 0;
}
