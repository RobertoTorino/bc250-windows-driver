/* SPDX-License-Identifier: GPL-3.0-or-later
 * The start log of bc250-sbl.efi: the last 16 starts, kept in the non-volatile UEFI variable Bc250StartLog, so that a
 * start that crashed before Windows still leaves a record. A start writes its record when it begins and again after
 * each step, so the record of a crashed start shows the last step it reached. A start that never reached the program
 * leaves no record. The numbers show no gap then: each start counts on from the newest record. Only the times show it.
 *
 * Layout, little-endian, 8 + 16 x 24 bytes:
 *   header   0 magic "B25L"   4 layout 1   5 records in use   6 slot of the next record   7 zero
 *   record   0 start number (u32)   4 step   5 core verdict   6 mask before (u16)   8 mask after (u16)   10 SMU (u16)
 *            12 threads   13 flags   14 year (u16)   16 month   17 day   18 hour   19 minute   20 second   21..23 zero
 * The time is the firmware clock's, as the BIOS keeps it. Plain C without UEFI types, so test/startlog_test.c runs it
 * on the host. */
#ifndef BC250_STARTLOG_H_
#define BC250_STARTLOG_H_

#define BC250_LOG_RECORDS     16u
#define BC250_LOG_RECORD_SIZE 24u
#define BC250_LOG_SIZE        (8u + BC250_LOG_RECORDS * BC250_LOG_RECORD_SIZE)
#define BC250_LOG_LAYOUT      1u

enum bc250_log_step {
    BC250_LOG_ENTERED = 1,      /* the program began */
    BC250_LOG_CORES = 2,        /* the VRAM split and the core unlock are done, without a restart */
    BC250_LOG_RESTARTING = 3,   /* the program restarts the board itself, right after this write */
    BC250_LOG_HANDOVER = 4      /* the tables are done, the next boot loader starts now */
};
/* Core verdicts as bc250_cores.h numbers them, and two of this program's own. */
#define BC250_LOG_CORES_OFF     0xF0u   /* no cores.on: the mask is only read */
#define BC250_LOG_CORES_NOBOARD 0xF1u   /* no MADT or no AMD host bridge */

#define BC250_LOG_FOUND          0x01u  /* the guard was stored when this start began */
#define BC250_LOG_GUARD          0x02u  /* the guard is stored now */
#define BC250_LOG_MARKER         0x04u  /* cores.on is there */
#define BC250_LOG_RESTART_CORES  0x08u  /* the restart of step 3 is the core unlock's */
#define BC250_LOG_RESTART_VRAM   0x10u  /* the restart of step 3 is the VRAM split's */

struct bc250_log_record {
    unsigned seq, step, verdict, mask_before, mask_after, smu, threads, flags;
    unsigned year, month, day, hour, minute, second;
};

static inline unsigned bc250_log_get(const unsigned char *p, unsigned n)
{
    unsigned v = 0; while (n--) v = (v << 8) | p[n]; return v;
}
static inline void bc250_log_put(unsigned char *p, unsigned n, unsigned v)
{
    unsigned i; for (i = 0; i < n; i++) { p[i] = (unsigned char)(v & 0xFF); v >>= 8; }
}

/* A log that is not ours, not whole or of another layout starts again empty. Returns 1 when it was kept. */
static inline int bc250_log_check(unsigned char *log, unsigned long len)
{
    unsigned i;
    if (len == BC250_LOG_SIZE && log[0] == 'B' && log[1] == '2' && log[2] == '5' && log[3] == 'L' &&
        log[4] == BC250_LOG_LAYOUT && log[5] <= BC250_LOG_RECORDS && log[6] < BC250_LOG_RECORDS && log[7] == 0)
        return 1;
    for (i = 0; i < BC250_LOG_SIZE; i++) log[i] = 0;
    log[0] = 'B'; log[1] = '2'; log[2] = '5'; log[3] = 'L'; log[4] = BC250_LOG_LAYOUT;
    return 0;
}

static inline unsigned char *bc250_log_slot(unsigned char *log, unsigned slot) { return log + 8 + slot * BC250_LOG_RECORD_SIZE; }

/* The slot of the newest record, or -1 for an empty log. */
static inline int bc250_log_newest(const unsigned char *log)
{
    if (!log[5]) return -1;
    return (int)((log[6] + BC250_LOG_RECORDS - 1) % BC250_LOG_RECORDS);
}

static inline void bc250_log_encode(unsigned char *p, const struct bc250_log_record *r)
{
    unsigned i; for (i = 0; i < BC250_LOG_RECORD_SIZE; i++) p[i] = 0;
    bc250_log_put(p, 4, r->seq); p[4] = (unsigned char)r->step; p[5] = (unsigned char)r->verdict;
    bc250_log_put(p + 6, 2, r->mask_before); bc250_log_put(p + 8, 2, r->mask_after); bc250_log_put(p + 10, 2, r->smu);
    p[12] = (unsigned char)r->threads; p[13] = (unsigned char)r->flags; bc250_log_put(p + 14, 2, r->year);
    p[16] = (unsigned char)r->month; p[17] = (unsigned char)r->day; p[18] = (unsigned char)r->hour;
    p[19] = (unsigned char)r->minute; p[20] = (unsigned char)r->second;
}

static inline void bc250_log_decode(const unsigned char *p, struct bc250_log_record *r)
{
    r->seq = bc250_log_get(p, 4); r->step = p[4]; r->verdict = p[5]; r->mask_before = bc250_log_get(p + 6, 2);
    r->mask_after = bc250_log_get(p + 8, 2); r->smu = bc250_log_get(p + 10, 2); r->threads = p[12]; r->flags = p[13];
    r->year = bc250_log_get(p + 14, 2); r->month = p[16]; r->day = p[17]; r->hour = p[18]; r->minute = p[19]; r->second = p[20];
}

/* A new start: its number follows the newest record's, and it takes the next slot, over the oldest one when all 16 are
 * in use. Fills r->seq. */
static inline void bc250_log_begin(unsigned char *log, struct bc250_log_record *r)
{
    struct bc250_log_record last; int n = bc250_log_newest(log);
    r->seq = 1;
    if (n >= 0) { bc250_log_decode(bc250_log_slot(log, (unsigned)n), &last); r->seq = last.seq + 1; }
    bc250_log_encode(bc250_log_slot(log, log[6]), r);
    log[6] = (unsigned char)((log[6] + 1) % BC250_LOG_RECORDS);
    if (log[5] < BC250_LOG_RECORDS) log[5]++;
}

/* The same start, one step further: the newest record is written again. */
static inline void bc250_log_update(unsigned char *log, const struct bc250_log_record *r)
{
    int n = bc250_log_newest(log);
    if (n >= 0) bc250_log_encode(bc250_log_slot(log, (unsigned)n), r);
}

#endif
