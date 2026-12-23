/* SPDX-License-Identifier: GPL-3.0-or-later
 * bc250_aml.h - builds the ACPI tables that give the AMD BC-250 its CPU frequency steps (P-states) and idle states
 * (C-states). Portable C, no libc: the EFI application and the host test compile the same file.
 *
 * What the stock BIOS (P5.00) gets wrong, measured on a board:
 *   - the DSDT declares the processors as \_PR.P000 .. \_PR.P00F (processor IDs 1..16),
 *   - the BIOS's own idle-state SSDT ("AMD CPU") attaches to \_PR.C000 .. C00B, which do not exist, so it is dropped,
 *   - no table publishes P-states at all,
 *   - the DSDT calls \APTS, \AWAK and \AFN7, which no table defines.
 *
 * Tables built here:
 *   SSDT "BC250PM "  under \_PR: BPCT, BPSS, BCST shared; per processor _PCT, _PSS, _PPC, _PSD, _CST, _CSD
 *   SSDT "BC250STB"  the three missing methods as empty methods (its own table: if a BIOS defines them after all,
 *                    only this table fails to load)
 *
 * Nothing is invented: the P-states are decoded from the CPU's own PStateDef registers (AMD family 17h:
 * frequency = CpuFid * 200 / CpuDfsId MHz, power = voltage(CpuVid) * current(IddValue, IddDiv)), the C2 I/O port
 * comes from the CstateAddr register, and the core of each processor comes from the APIC IDs in the BIOS's MADT. */
#ifndef BC250_AML_H_
#define BC250_AML_H_

#define BC250_MAX_PSTATES 8
#define BC250_CPUS 16          /* \_PR.P000 .. P00F */

struct bc250_pstate { unsigned mhz, mw; };

struct bc250_pm_config {
    unsigned n_pstates;                            /* 1..8, P0 first */
    struct bc250_pstate pstate[BC250_MAX_PSTATES];
    unsigned c2_port;                              /* I/O port that enters C2 when read, 0 = publish C1 only */
    unsigned char present[BC250_CPUS];             /* index = processor ID - 1: 1 = enabled in the MADT */
    unsigned char apic_id[BC250_CPUS];             /* valid when present */
};

/* Decode PStateDef (MSR C0010064..6B) and PStateCurLim (MSR C0010061). Returns the number of usable P-states,
 * counted from P0 up to PstateMaxVal; stops at the first disabled or implausible one. */
static inline unsigned bc250_decode_pstates(const unsigned long long def[BC250_MAX_PSTATES],
                                            unsigned long long curlim,
                                            struct bc250_pstate out[BC250_MAX_PSTATES])
{
    unsigned max = (unsigned)((curlim >> 4) & 7), n = 0, i;
    for (i = 0; i <= max && i < BC250_MAX_PSTATES; i++) {
        unsigned long long d = def[i];
        unsigned fid = (unsigned)(d & 0xFF), did = (unsigned)((d >> 8) & 0x3F), vid = (unsigned)((d >> 14) & 0xFF);
        unsigned idd = (unsigned)((d >> 22) & 0xFF), div = (unsigned)((d >> 30) & 3);
        unsigned mhz, mv, ma;
        if (!(d >> 63) || did < 8 || did > 0x30 || fid < 0x10) break;
        mhz = fid * 200 / did;
        if (mhz < 400 || mhz > 5000) break;
        if (n && mhz >= out[n - 1].mhz) break;                    /* _PSS must fall strictly */
        mv = vid <= 248 ? 1550 - vid * 25 / 4 : 0;                /* SVI2: 1.55 V - 6.25 mV * VID */
        ma = div == 0 ? idd * 1000 : div == 1 ? idd * 100 : div == 2 ? idd * 10 : 0;
        out[n].mhz = mhz;
        out[n].mw = (unsigned)((unsigned long long)mv * ma / 1000ull);
        if (out[n].mw == 0) out[n].mw = 1;
        n++;
    }
    return n;
}

/* ---- a small AML writer ------------------------------------------------------------------------------------------ */
struct bc250_aml { unsigned char *b; unsigned n, cap; int err; };

static inline void aml_u8(struct bc250_aml *a, unsigned c) { if (a->n < a->cap) a->b[a->n++] = (unsigned char)c; else a->err = 1; }
static inline void aml_bytes(struct bc250_aml *a, const char *s, unsigned n) { unsigned i; for (i = 0; i < n; i++) aml_u8(a, (unsigned char)s[i]); }
static inline void aml_int(struct bc250_aml *a, unsigned v)       /* always DWordConst: fixed size, easy to check */
{ int i; aml_u8(a, 0x0C); for (i = 0; i < 4; i++) aml_u8(a, v >> (8 * i)); }

/* A PkgLength-prefixed object: open reserves 3 bytes, close moves the body down to the shortest legal encoding. */
static inline unsigned aml_open(struct bc250_aml *a, unsigned opcode)
{ unsigned at; aml_u8(a, opcode); at = a->n; aml_u8(a, 0); aml_u8(a, 0); aml_u8(a, 0); return at; }
static inline void aml_close(struct bc250_aml *a, unsigned at)
{
    unsigned body, enc, len, i;
    if (a->err) return;
    body = a->n - at - 3;
    enc = body + 1 <= 0x3F ? 1 : body + 2 <= 0xFFF ? 2 : 3;
    len = body + enc;
    if (len > 0xFFFFF) { a->err = 1; return; }
    for (i = 0; i < body; i++) a->b[at + enc + i] = a->b[at + 3 + i];
    if (enc == 1) a->b[at] = (unsigned char)len;
    else {
        a->b[at] = (unsigned char)(((enc - 1) << 6) | (len & 0xF));
        a->b[at + 1] = (unsigned char)(len >> 4);
        if (enc == 3) a->b[at + 2] = (unsigned char)(len >> 12);
    }
    a->n = at + enc + body;
}

static inline void aml_pr_path(struct bc250_aml *a, const char *seg)      /* \_PR.<seg> */
{ aml_u8(a, '\\'); aml_u8(a, 0x2E); aml_bytes(a, "_PR_", 4); aml_bytes(a, seg, 4); }

/* Buffer holding ResourceTemplate () { Register (space, width, offset, address, access) } */
static inline void aml_register(struct bc250_aml *a, unsigned space, unsigned width, unsigned offset,
                                unsigned long long address, unsigned access)
{
    unsigned p = aml_open(a, 0x11), i;
    aml_int(a, 17);
    aml_u8(a, 0x82); aml_u8(a, 0x0C); aml_u8(a, 0x00);
    aml_u8(a, space); aml_u8(a, width); aml_u8(a, offset); aml_u8(a, access);
    for (i = 0; i < 8; i++) aml_u8(a, (unsigned)(address >> (8 * i)) & 0xFF);
    aml_u8(a, 0x79); aml_u8(a, 0x00);
    aml_close(a, p);
}

static inline void aml_name(struct bc250_aml *a, const char *seg) { aml_u8(a, 0x08); aml_bytes(a, seg, 4); }

/* Method (seg, 0, NotSerialized) { Return (\_PR.target) } */
static inline void aml_method_return(struct bc250_aml *a, const char *seg, const char *target)
{
    unsigned p = aml_open(a, 0x14);
    aml_bytes(a, seg, 4); aml_u8(a, 0x00);
    aml_u8(a, 0xA4); aml_pr_path(a, target);
    aml_close(a, p);
}

static inline void aml_header(struct bc250_aml *a, const char *oem_table_id)
{
    aml_bytes(a, "SSDT", 4); aml_bytes(a, "\0\0\0\0", 4);      /* length, filled in by aml_finish */
    aml_u8(a, 2); aml_u8(a, 0);                                /* revision 2, checksum */
    aml_bytes(a, "BC250 ", 6); aml_bytes(a, oem_table_id, 8);
    aml_bytes(a, "\1\0\0\0", 4); aml_bytes(a, "BCFX", 4); aml_bytes(a, "\1\0\0\0", 4);
}
static inline unsigned aml_finish(struct bc250_aml *a)
{
    unsigned i; unsigned char sum = 0;
    if (a->err || a->n < 36) return 0;
    for (i = 0; i < 4; i++) a->b[4 + i] = (unsigned char)(a->n >> (8 * i));
    a->b[9] = 0;
    for (i = 0; i < a->n; i++) sum = (unsigned char)(sum + a->b[i]);
    a->b[9] = (unsigned char)(0u - sum);
    return a->n;
}

/* The domain number of a processor = its core, so the two threads of one core share a domain. Enabled processors
 * take APIC ID / 2. Processors the MADT has disabled get the cores no enabled processor uses, two at a time. */
static inline void bc250_domains(const struct bc250_pm_config *c, unsigned char dom[BC250_CPUS])
{
    unsigned char used[256] = {0};
    unsigned i, next = 0, pair = 0;
    for (i = 0; i < BC250_CPUS; i++) if (c->present[i]) { dom[i] = (unsigned char)(c->apic_id[i] >> 1); used[dom[i]] = 1; }
    for (i = 0; i < BC250_CPUS; i++) {
        if (c->present[i]) continue;
        if (pair == 0) { while (next < 255 && used[next]) next++; used[next] = 1; }
        dom[i] = (unsigned char)next;
        pair ^= 1;
    }
}

/* SSDT "BC250PM ": returns the table length, 0 on error. */
static inline unsigned bc250_build_pm_ssdt(const struct bc250_pm_config *c, unsigned char *buf, unsigned cap)
{
    static const char hx[] = "0123456789ABCDEF";
    struct bc250_aml a; unsigned sc, pk, e, i; unsigned char dom[BC250_CPUS];
    a.b = buf; a.n = 0; a.cap = cap; a.err = 0;
    if (c->n_pstates == 0 || c->n_pstates > BC250_MAX_PSTATES) return 0;
    bc250_domains(c, dom);
    aml_header(&a, "BC250PM ");

    sc = aml_open(&a, 0x10); aml_u8(&a, '\\'); aml_bytes(&a, "_PR_", 4);          /* Scope (\_PR) */

    aml_name(&a, "BPCT");                                 /* control = PStateCtl, status = PStateStat */
    pk = aml_open(&a, 0x12); aml_u8(&a, 2);
    aml_register(&a, 0x7F, 0x40, 0, 0xC0010062ull, 0);
    aml_register(&a, 0x7F, 0x40, 0, 0xC0010063ull, 0);
    aml_close(&a, pk);

    aml_name(&a, "BPSS");                                 /* { MHz, mW, latency us, bus master latency us, control, status } */
    pk = aml_open(&a, 0x12); aml_u8(&a, c->n_pstates);
    for (i = 0; i < c->n_pstates; i++) {
        e = aml_open(&a, 0x12); aml_u8(&a, 6);
        aml_int(&a, c->pstate[i].mhz); aml_int(&a, c->pstate[i].mw);
        aml_int(&a, 1); aml_int(&a, 1); aml_int(&a, i); aml_int(&a, i);
        aml_close(&a, e);
    }
    aml_close(&a, pk);

    aml_name(&a, "BCST");                                 /* { count, { register, type, latency us, power mW } ... } */
    pk = aml_open(&a, 0x12); aml_u8(&a, c->c2_port ? 3 : 2);
    aml_int(&a, c->c2_port ? 2 : 1);
    e = aml_open(&a, 0x12); aml_u8(&a, 4);                /* C1: the values of the BIOS's own table */
    aml_register(&a, 0x7F, 2, 2, 0, 0); aml_int(&a, 1); aml_int(&a, 1); aml_int(&a, 0);
    aml_close(&a, e);
    if (c->c2_port) {
        e = aml_open(&a, 0x12); aml_u8(&a, 4);            /* C2: read the I/O port, 400 us as the BIOS's own table */
        aml_register(&a, 0x01, 8, 0, c->c2_port, 1); aml_int(&a, 2); aml_int(&a, 400); aml_int(&a, 0);
        aml_close(&a, e);
    }
    aml_close(&a, pk);
    aml_close(&a, sc);

    for (i = 0; i < BC250_CPUS; i++) {
        char seg[4]; unsigned in;
        seg[0] = 'P'; seg[1] = '0'; seg[2] = '0'; seg[3] = hx[i];
        sc = aml_open(&a, 0x10); aml_pr_path(&a, seg);                            /* Scope (\_PR.P00x) */
        aml_method_return(&a, "_PCT", "BPCT");
        aml_method_return(&a, "_PSS", "BPSS");
        aml_name(&a, "_PPC"); aml_int(&a, 0);                                     /* every P-state allowed */
        aml_name(&a, "_PSD");                             /* { 5, 0, domain, HW_ALL, 2 processors } */
        pk = aml_open(&a, 0x12); aml_u8(&a, 1);
        in = aml_open(&a, 0x12); aml_u8(&a, 5);
        aml_int(&a, 5); aml_int(&a, 0); aml_int(&a, dom[i]); aml_int(&a, 0xFE); aml_int(&a, 2);
        aml_close(&a, in); aml_close(&a, pk);
        aml_method_return(&a, "_CST", "BCST");
        aml_name(&a, "_CSD");                             /* { 6, 0, domain, HW_ALL, 2 processors, index 0 } */
        pk = aml_open(&a, 0x12); aml_u8(&a, 1);
        in = aml_open(&a, 0x12); aml_u8(&a, 6);
        aml_int(&a, 6); aml_int(&a, 0); aml_int(&a, dom[i]); aml_int(&a, 0xFE); aml_int(&a, 2); aml_int(&a, 0);
        aml_close(&a, in); aml_close(&a, pk);
        aml_close(&a, sc);
    }
    return aml_finish(&a);
}

/* SSDT "BC250STB": Method (\APTS, 1) {}  Method (\AWAK, 1) {}  Method (\AFN7, 1) {} */
static inline unsigned bc250_build_stub_ssdt(unsigned char *buf, unsigned cap)
{
    static const char *const names[3] = { "APTS", "AWAK", "AFN7" };
    struct bc250_aml a; unsigned i, p;
    a.b = buf; a.n = 0; a.cap = cap; a.err = 0;
    aml_header(&a, "BC250STB");
    for (i = 0; i < 3; i++) {
        p = aml_open(&a, 0x14); aml_u8(&a, '\\'); aml_bytes(&a, names[i], 4); aml_u8(&a, 0x01);
        aml_close(&a, p);
    }
    return aml_finish(&a);
}

/* ---- reading the BIOS's tables ------------------------------------------------------------------------------------ */
/* Fill present[] and apic_id[] from a MADT ("APIC" table). Returns the number of enabled processors. */
static inline unsigned bc250_parse_madt(const unsigned char *madt, unsigned len, struct bc250_pm_config *c)
{
    unsigned off = 44, n = 0, i;
    for (i = 0; i < BC250_CPUS; i++) { c->present[i] = 0; c->apic_id[i] = 0; }
    while (off + 2 <= len) {
        unsigned type = madt[off], l = madt[off + 1];
        if (l < 2 || off + l > len) break;
        if (type == 0 && l >= 8) {                         /* Processor Local APIC: ID, APIC ID, flags */
            unsigned id = madt[off + 2], apic = madt[off + 3], flags = madt[off + 4];
            if ((flags & 1) && id >= 1 && id <= BC250_CPUS) { c->present[id - 1] = 1; c->apic_id[id - 1] = (unsigned char)apic; n++; }
        }
        off += l;
    }
    return n;
}

/* Is this the BIOS's broken idle-state table? An SSDT with OEM table ID "AMD CPU" that names \_PR.C000 and not
 * \_PR.P000. Only such a table is ever removed. */
static inline int bc250_is_broken_cst_ssdt(const unsigned char *t, unsigned len)
{
    unsigned i; int c000 = 0, p000 = 0;
    if (len < 36 || t[0] != 'S' || t[1] != 'S' || t[2] != 'D' || t[3] != 'T') return 0;
    for (i = 0; i < 7; i++) if (t[16 + i] != (unsigned char)"AMD CPU"[i]) return 0;
    for (i = 36; i + 8 <= len; i++) {
        if (t[i] != '_' || t[i + 1] != 'P' || t[i + 2] != 'R' || t[i + 3] != '_') continue;
        if (t[i + 5] == '0' && t[i + 6] == '0' && t[i + 7] == '0') { if (t[i + 4] == 'C') c000 = 1; if (t[i + 4] == 'P') p000 = 1; }
    }
    return c000 && !p000;
}

#endif
