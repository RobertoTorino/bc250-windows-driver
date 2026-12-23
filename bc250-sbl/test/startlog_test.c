/* SPDX-License-Identifier: GPL-3.0-or-later
 * Host test of the start log (src/bc250_startlog.h): a log that is empty, damaged or of another layout, a start that
 * goes through every step, a start that crashed halfway, and more than 16 starts. No board is needed. */
#include <stdio.h>
#include <string.h>
#include "../src/bc250_startlog.h"

static int failures;
#define CHECK(cond, what) do { if (cond) printf("ok    %s\n", what); else { printf("FAIL  %s\n", what); failures++; } } while (0)

static void start(unsigned char *log, struct bc250_log_record *r, unsigned minute)
{
    memset(r, 0, sizeof *r);
    r->step = BC250_LOG_ENTERED; r->verdict = BC250_LOG_CORES_OFF; r->mask_before = r->mask_after = r->smu = 0x100;
    r->year = 2026; r->month = 12; r->day = 11; r->hour = 0; r->minute = minute; r->second = 7;
    bc250_log_begin(log, r);
}

int main(void)
{
    unsigned char log[BC250_LOG_SIZE], copy[BC250_LOG_SIZE]; struct bc250_log_record r, back; unsigned i;

    memset(log, 0x5A, sizeof log);
    CHECK(bc250_log_check(log, sizeof log) == 0 && log[0] == 'B' && log[5] == 0 && log[6] == 0, "a damaged log starts again empty");
    CHECK(bc250_log_newest(log) == -1, "an empty log has no newest record");
    memcpy(copy, log, sizeof log);
    CHECK(bc250_log_check(copy, sizeof copy - 1) == 0, "a log of the wrong length starts again");
    memcpy(copy, log, sizeof log); copy[4] = 2;
    CHECK(bc250_log_check(copy, sizeof copy) == 0 && copy[4] == BC250_LOG_LAYOUT, "a log of another layout starts again");
    CHECK(bc250_log_check(log, sizeof log) == 1, "our own empty log is kept");

    start(log, &r, 0);
    CHECK(r.seq == 1 && log[5] == 1 && log[6] == 1, "the first start is number 1 in slot 0");
    bc250_log_decode(bc250_log_slot(log, 0), &back);
    CHECK(back.step == BC250_LOG_ENTERED && back.minute == 0 && back.year == 2026, "it is written as entered, with its time");

    r.step = BC250_LOG_CORES; r.verdict = 0; r.mask_before = 0xFF; r.threads = 16; r.flags = BC250_LOG_MARKER | BC250_LOG_FOUND;
    bc250_log_update(log, &r);
    r.step = BC250_LOG_HANDOVER; bc250_log_update(log, &r);
    bc250_log_decode(bc250_log_slot(log, 0), &back);
    CHECK(log[5] == 1 && back.step == BC250_LOG_HANDOVER && back.mask_before == 0xFF && back.threads == 16 &&
          back.flags == (BC250_LOG_MARKER | BC250_LOG_FOUND), "the steps of one start update its own record");

    start(log, &r, 1);
    r.step = BC250_LOG_RESTARTING; r.verdict = 2; r.mask_before = 0xFF; r.threads = 12;
    r.flags = BC250_LOG_MARKER | BC250_LOG_GUARD | BC250_LOG_RESTART_CORES; bc250_log_update(log, &r);
    start(log, &r, 7);
    bc250_log_decode(bc250_log_slot(log, 1), &back);
    CHECK(back.seq == 2 && back.step == BC250_LOG_RESTARTING && back.verdict == 2 && back.threads == 12 &&
          (back.flags & BC250_LOG_RESTART_CORES), "a start that restarted the board keeps its last step");
    bc250_log_decode(bc250_log_slot(log, 2), &back);
    CHECK(back.seq == 3 && back.step == BC250_LOG_ENTERED && back.minute == 7, "the next start follows it as number 3");

    for (i = 0; i < 20; i++) start(log, &r, i);
    CHECK(r.seq == 23 && log[5] == BC250_LOG_RECORDS, "after 23 starts the log holds 16");
    bc250_log_decode(bc250_log_slot(log, (unsigned)bc250_log_newest(log)), &back);
    CHECK(back.seq == 23, "the newest record is start 23");
    bc250_log_decode(bc250_log_slot(log, log[6]), &back);
    CHECK(back.seq == 8, "the oldest record left is start 8");
    CHECK(bc250_log_check(log, sizeof log) == 1, "a full log is kept");

    r.seq = 0xFFFFFFFFu; r.mask_before = 0x100; bc250_log_update(log, &r);
    bc250_log_decode(bc250_log_slot(log, (unsigned)bc250_log_newest(log)), &back);
    CHECK(back.seq == 0xFFFFFFFFu && back.mask_before == 0x100, "the largest values survive the round trip");

    printf(failures ? "startlog_test: %d FAILED\n" : "startlog_test: all OK\n", failures);
    return failures != 0;
}
