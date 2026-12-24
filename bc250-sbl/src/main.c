/* SPDX-License-Identifier: GPL-3.0-or-later
 * bc250-sbl.efi - gives the AMD BC-250 working CPU P-states and C-states for any operating system, without flashing
 * the BIOS. It is a UEFI application that the firmware starts instead of the operating system's boot loader:
 *
 *  0a. only when the file \EFI\bc250\vram.mb exists beside it: deletes it, writes the VRAM split it names into the
 *      CMOS (bc250_cmos.h), leaves the outcome in \EFI\bc250\vram.txt and restarts the board once, warm. Without
 *      that file this step only reads the split,
 *  0b. only when the file \EFI\bc250\cores.on exists beside it: unlocks the 8 cores (bc250_cores.h) and restarts
 *      the board once, warm. Without that file this step only reads the core presence mask, for the status line,
 *   1. checks that this is a BC-250 (CPU vendor AMD, family 17h, model 47h); on any other machine it changes nothing,
 *   2. reads the P-state registers, the C-state I/O address and the BIOS's MADT, and builds two tables
 *      (bc250_aml.h): SSDT "BC250PM " and SSDT "BC250STB",
 *   3. installs them through the firmware's EFI_ACPI_TABLE_PROTOCOL,
 *   4. takes the BIOS's broken idle-state table ("AMD CPU", names \_PR.C000) out of the XSDT and RSDT,
 *   5. writes what it did to the volatile UEFI variable Bc250AcpiFix,
 *      and keeps a record of the last 16 starts in the non-volatile variable Bc250StartLog (bc250_startlog.h): one
 *      when a start begins, written again after each step, so that a start that crashed shows how far it came,
 *  5b. only when the file \EFI\bc250\secure.on or secure.once exists beside it: checks the signature of the next boot
 *      loader itself (bc250_verify.h) and, only when that is right, answers the Secure Boot variables that this BIOS
 *      does not have (bc250_sbhook.c). Windows then runs with Secure Boot on and test mode off,
 *   6. starts the next boot loader: the path in its load options, else Windows Boot Manager, else Fedora's shim.
 *
 * Nothing is written to the BIOS image or a disk, and the CMOS only on request. The tables live in memory for this
 * boot only. If a step
 * fails, the remaining steps are skipped and the next boot loader is started anyway. The core unlock keeps one small
 * UEFI variable, Bc250CoresGuard, from the moment it restarts the board until the cores are up: while it exists the
 * program neither sends to the SMU nor restarts, so the board cannot restart for ever. The VRAM split needs no guard:
 * its request file is deleted before the CMOS is touched, and nothing is written or restarted when that fails. */
#include <efi.h>
#include <efilib.h>
#include "bc250_aml.h"
#include "bc250_cores.h"
#include "bc250_cmos.h"
#include "bc250_startlog.h"
#include "bc250_verify.h"
#include "bc250_sbhook.h"
#include "bc250_sbhook_blob.h"      /* made by the Makefile from bc250_sbhook.c */

#define BC250ACPI_VERSION "0.3.0"
#define CORES_MARKER L"\\EFI\\bc250\\cores.on"
#define VRAM_REQUEST L"\\EFI\\bc250\\vram.mb"
#define VRAM_RESULT L"\\EFI\\bc250\\vram.txt"
#define SECURE_ON L"\\EFI\\bc250\\secure.on"          /* at every start */
#define SECURE_ONCE L"\\EFI\\bc250\\secure.once"      /* at the next start only: deleted before it is used */
#define SECURE_KEYS L"\\EFI\\bc250\\keys\\"

static EFI_GUID gAcpi20Guid = { 0x8868e871, 0xe4f1, 0x11d3, { 0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81 } };
static EFI_GUID gAcpiTableProtocolGuid = { 0xffe06bdd, 0x6107, 0x46a6, { 0x7b, 0xb2, 0x5a, 0x9c, 0x7e, 0xc5, 0x27, 0x5c } };
/* {bc250acf-1f1e-4c0d-9a51-0b0c250acf01}: the namespace of the status variable */
static EFI_GUID gBc250Guid = { 0xbc250acf, 0x1f1e, 0x4c0d, { 0x9a, 0x51, 0x0b, 0x0c, 0x25, 0x0a, 0xcf, 0x01 } };

typedef struct _BC_ACPI_TABLE_PROTOCOL BC_ACPI_TABLE_PROTOCOL;
struct _BC_ACPI_TABLE_PROTOCOL {
    EFI_STATUS (EFIAPI *InstallAcpiTable)(BC_ACPI_TABLE_PROTOCOL *This, VOID *Table, UINTN Size, UINTN *Key);
    EFI_STATUS (EFIAPI *UninstallAcpiTable)(BC_ACPI_TABLE_PROTOCOL *This, UINTN Key);
};

#pragma pack(1)
typedef struct { CHAR8 Sig[8]; UINT8 Sum; CHAR8 Oem[6]; UINT8 Rev; UINT32 Rsdt; UINT32 Len; UINT64 Xsdt; UINT8 XSum; UINT8 Rsv[3]; } RSDP;
typedef struct { CHAR8 Sig[4]; UINT32 Len; UINT8 Rev; UINT8 Sum; CHAR8 Oem[6]; CHAR8 OemTable[8]; UINT32 OemRev; UINT32 Creator; UINT32 CreatorRev; } SDT;
#pragma pack()

#ifdef BC250_EMULATOR
/* Emulator build only (test/qemu.sh): an emulated CPU has none of these registers, so the values measured on a stock
 * board (BIOS P5.00) stand in for them, and the CPU check is skipped. */
static UINT64 rdmsr(UINT32 msr)
{
    static const UINT64 def[8] = { 0x8000000048140880ULL, 0x8000000046540866ULL, 0x8000000045D4085DULL, 0x8000000044D40A62ULL,
                                   0x8000000044940A5BULL, 0x8000000044140C60ULL, 0x8000000043140E59ULL, 0x8000000042141860ULL };
    if (msr >= 0xC0010064 && msr <= 0xC001006B) return def[msr - 0xC0010064];
    return msr == 0xC0010061 ? 0x70 : msr == 0xC0010073 ? 0x413 : 0;
}
#else
static UINT64 rdmsr(UINT32 msr) { UINT32 lo, hi; __asm__ volatile("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr)); return ((UINT64)hi << 32) | lo; }
#endif
static void cpuid(UINT32 leaf, UINT32 r[4]) { __asm__ volatile("cpuid" : "=a"(r[0]), "=b"(r[1]), "=c"(r[2]), "=d"(r[3]) : "a"(leaf), "c"(0)); }

static BOOLEAN is_bc250(void)
{
    UINT32 r[4], fam, model;
#ifdef BC250_EMULATOR
    return TRUE;
#endif
    cpuid(0, r);
    if (r[1] != 0x68747541 || r[3] != 0x69746e65 || r[2] != 0x444d4163) return FALSE;      /* AuthenticAMD */
    cpuid(1, r);
    fam = ((r[0] >> 8) & 0xF) + ((r[0] >> 20) & 0xFF);
    model = ((r[0] >> 4) & 0xF) | ((r[0] >> 12) & 0xF0);
    return fam == 0x17 && model == 0x47;
}

static BOOLEAN sig_is(const SDT *t, const char *s) { return t->Sig[0] == s[0] && t->Sig[1] == s[1] && t->Sig[2] == s[2] && t->Sig[3] == s[3]; }
static void fix_sum(SDT *t) { UINT8 *b = (UINT8 *)t, s = 0; UINT32 i; t->Sum = 0; for (i = 0; i < t->Len; i++) s = (UINT8)(s + b[i]); t->Sum = (UINT8)(0 - s); }

/* gnu-efi 3 and 4 disagree on what CompareGuid returns for equal GUIDs, so compare the bytes ourselves. */
static BOOLEAN guid_eq(const EFI_GUID *a, const EFI_GUID *b) { return CompareMem(a, b, sizeof(EFI_GUID)) == 0; }

static RSDP *find_rsdp(void)
{
    UINTN i;
    for (i = 0; i < ST->NumberOfTableEntries; i++)
        if (guid_eq(&ST->ConfigurationTable[i].VendorGuid, &gAcpi20Guid)) return (RSDP *)ST->ConfigurationTable[i].VendorTable;
    return NULL;
}
static UINTN xsdt_count(const SDT *x) { return (x->Len - sizeof(SDT)) / 8; }
static SDT *xsdt_entry(const SDT *x, UINTN i) { UINT64 p; CopyMem(&p, (UINT8 *)x + sizeof(SDT) + i * 8, 8); return (SDT *)(UINTN)p; }

/* Remove every pointer to `victim` from an XSDT (width 8) or RSDT (width 4). Returns the number removed. */
static UINTN drop_pointer(SDT *root, UINTN width, const SDT *victim)
{
    UINT8 *e = (UINT8 *)root + sizeof(SDT); UINTN n = (root->Len - sizeof(SDT)) / width, i, removed = 0;
    for (i = 0; i < n; ) {
        UINT64 p = 0; CopyMem(&p, e + i * width, width);
        if (p == (UINT64)(UINTN)victim) {
            CopyMem(e + i * width, e + (i + 1) * width, (n - i - 1) * width);
            ZeroMem(e + (n - 1) * width, width);
            n--; removed++;
        } else i++;
    }
    if (removed) { root->Len = (UINT32)(sizeof(SDT) + n * width); fix_sum(root); }
    return removed;
}

struct result { int bc250, already, pm, stub, dropped, pstates, cpus; unsigned c2; EFI_STATUS err;
                const char *cores; unsigned mask_before, mask_after, smu; int guard, found;
                const char *vram; unsigned uma;
                unsigned code, threads; int marker; };      /* for the start log: the core verdict as a number */
/* found: the guard was stored when this boot began. guard: it is stored now. found=1 with guard=0 and cores=already
 * is the boot after the restart of an unlock: the unlock ran in this power cycle. */

/* ---- the 8-core unlock (step 0) ---------------------------------------------------------------------------- */

static SDT *find_table(const char *sig)
{
    RSDP *rsdp = find_rsdp(); SDT *xsdt; UINTN i;
    if (!rsdp || !rsdp->Xsdt) return NULL;
    xsdt = (SDT *)(UINTN)rsdp->Xsdt;
    for (i = 0; i < xsdt_count(xsdt); i++) if (sig_is(xsdt_entry(xsdt, i), sig)) return xsdt_entry(xsdt, i);
    return NULL;
}

static BOOLEAN file_exists(EFI_HANDLE device, CHAR16 *path)
{
    EFI_FILE_HANDLE root, f = NULL; EFI_STATUS s;
    if (!device || !(root = LibOpenRoot(device))) return FALSE;
    s = uefi_call_wrapper(root->Open, 5, root, &f, path, EFI_FILE_MODE_READ, 0);
    if (!EFI_ERROR(s) && f) uefi_call_wrapper(f->Close, 1, f);
    uefi_call_wrapper(root->Close, 1, root);
    return !EFI_ERROR(s);
}

#define GUARD_NAME L"Bc250CoresGuard"
#define GUARD_ATTR (EFI_VARIABLE_NON_VOLATILE | EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS)
static BOOLEAN guard_present(void)
{
    UINT8 v[8]; UINTN n = sizeof v;
    EFI_STATUS s = uefi_call_wrapper(RT->GetVariable, 5, GUARD_NAME, &gBc250Guid, NULL, &n, v);
    return !EFI_ERROR(s) || s == EFI_BUFFER_TOO_SMALL;
}
static EFI_STATUS guard_set(void) { UINT8 v = 1; return uefi_call_wrapper(RT->SetVariable, 5, GUARD_NAME, &gBc250Guid, GUARD_ATTR, 1, &v); }
static void guard_clear(void) { uefi_call_wrapper(RT->SetVariable, 5, GUARD_NAME, &gBc250Guid, GUARD_ATTR, 0, NULL); }

/* ---- the start log (bc250_startlog.h) ------------------------------------------------------------------------ */

#define LOG_NAME L"Bc250StartLog"
static unsigned char g_log[BC250_LOG_SIZE]; static struct bc250_log_record g_rec; static BOOLEAN g_logging;
static void log_save(void) { uefi_call_wrapper(RT->SetVariable, 5, LOG_NAME, &gBc250Guid, GUARD_ATTR, (UINTN)BC250_LOG_SIZE, g_log); }

/* A new record, written at once: a start that crashes after this line is in the log. */
static void log_begin(void)
{
    UINTN n = sizeof g_log; EFI_TIME t;
    if (EFI_ERROR(uefi_call_wrapper(RT->GetVariable, 5, LOG_NAME, &gBc250Guid, NULL, &n, g_log))) n = 0;
    bc250_log_check(g_log, (unsigned long)n);
    ZeroMem(&g_rec, sizeof g_rec);
    g_rec.step = BC250_LOG_ENTERED; g_rec.verdict = BC250_LOG_CORES_OFF; g_rec.mask_before = g_rec.mask_after = g_rec.smu = 0x100;
    if (!EFI_ERROR(uefi_call_wrapper(RT->GetTime, 2, &t, NULL))) {
        g_rec.year = t.Year; g_rec.month = t.Month; g_rec.day = t.Day; g_rec.hour = t.Hour; g_rec.minute = t.Minute; g_rec.second = t.Second;
    }
    bc250_log_begin(g_log, &g_rec);
    g_logging = TRUE;
    log_save();
}

/* The same record, one step further. `more` adds the flags of a restart. */
static void log_step(unsigned step, const struct result *r, unsigned more)
{
    if (!g_logging) return;
    g_rec.step = step; g_rec.verdict = r->code; g_rec.mask_before = r->mask_before; g_rec.mask_after = r->mask_after;
    g_rec.smu = r->smu; g_rec.threads = r->threads;
    g_rec.flags = (r->found ? BC250_LOG_FOUND : 0) | (r->guard == 1 ? BC250_LOG_GUARD : 0) | (r->marker ? BC250_LOG_MARKER : 0) | more;
    bc250_log_update(g_log, &g_rec);
    log_save();
}

static void outb(UINT16 port, UINT8 v) { __asm__ volatile("outb %0, %1" : : "a"(v), "Nd"(port)); }
static void cores_sleep(void *ctx, unsigned ms) { (void)ctx; uefi_call_wrapper(BS->Stall, 1, (UINTN)ms * 1000); }

#ifdef BC250_EMULATOR
/* Emulator build only: a stand-in SMU, so that test/qemu.sh can run the unlock through real restarts of the virtual
 * machine. The mask lives in a UEFI variable and so survives the restart, as the real one survives a warm restart.
 * With the file \EFI\bc250\emu-loses-mask it lives in memory only: a board whose restart is a full reset. */
static unsigned emu_mask = 0x77, emu_rsp = 0x01, emu_arg; static int emu_volatile;
static void emu_load(EFI_HANDLE device)
{
    UINT8 v; UINTN n = 1;
    emu_volatile = file_exists(device, L"\\EFI\\bc250\\emu-loses-mask");
    if (!emu_volatile && !EFI_ERROR(uefi_call_wrapper(RT->GetVariable, 5, L"Bc250EmuMask", &gBc250Guid, NULL, &n, &v))) emu_mask = v;
}
static unsigned smn_read(void *ctx, unsigned addr) { (void)ctx; return addr == BC250_CORES_MASK_REG ? emu_mask : addr == BC250_CORES_Q3_RSP ? emu_rsp : 0; }
static void smn_write(void *ctx, unsigned addr, unsigned v)
{
    (void)ctx;
    if (addr == BC250_CORES_Q3_RSP) emu_rsp = v;
    else if (addr == BC250_CORES_Q3_ARG) emu_arg = v;
    else if (addr == BC250_CORES_Q3_CMD) {
        UINT8 m = 0xFF;
        if (v != BC250_CORES_MSG_UNLOCK || emu_arg != BC250_CORES_MASK_REG) { emu_rsp = 0xFE; return; }
        emu_mask = 0xFF; emu_rsp = 0x01;
        if (!emu_volatile) uefi_call_wrapper(RT->SetVariable, 5, L"Bc250EmuMask", &gBc250Guid, GUARD_ATTR, 1, &m);
    }
}
static BOOLEAN host_bridge_is_amd(void) { return TRUE; }
#else
/* SMN registers are reached through an index/data pair in the configuration space of the host bridge, PCI 00:00.0:
 * the address goes to offset 0xB8, the value is read or written at 0xBC. Configuration space itself is reached
 * through the I/O ports 0xCF8 (address) and 0xCFC (data). */
static void outl(UINT16 port, UINT32 v) { __asm__ volatile("outl %0, %1" : : "a"(v), "Nd"(port)); }
static UINT32 inl(UINT16 port) { UINT32 v; __asm__ volatile("inl %1, %0" : "=a"(v) : "Nd"(port)); return v; }
static UINT32 cfg_read(UINT8 off) { outl(0xCF8, 0x80000000u | off); return inl(0xCFC); }
static void cfg_write(UINT8 off, UINT32 v) { outl(0xCF8, 0x80000000u | off); outl(0xCFC, v); }
static unsigned smn_read(void *ctx, unsigned addr) { (void)ctx; cfg_write(0xB8, addr); return cfg_read(0xBC); }
static void smn_write(void *ctx, unsigned addr, unsigned v) { (void)ctx; cfg_write(0xB8, addr); cfg_write(0xBC, v); }
static BOOLEAN host_bridge_is_amd(void) { return (cfg_read(0x00) & 0xFFFF) == 0x1022; }
#endif

/* The warm restart. Linux, with which the unlock was tested, restarts this board through the ACPI reset register
 * (I/O port 0xCF9, value 0x06 on BIOS P5.00), so that comes first; the firmware's own warm reset is the fallback. */
static void warm_restart(void)
{
    UINT8 *f = (UINT8 *)find_table("FACP"); UINT32 len = 0, flags = 0; UINT64 addr = 0;
    if (f) { CopyMem(&len, f + 4, 4); if (len >= 129) { CopyMem(&flags, f + 112, 4); CopyMem(&addr, f + 120, 8); } }
    if (len >= 129 && (flags & (1u << 10)) && f[116] == 1 && f[117] == 8 && addr && addr <= 0xFFFF) {
        outb((UINT16)addr, f[128]);
        uefi_call_wrapper(BS->Stall, 1, 2000000);
    }
    uefi_call_wrapper(RT->ResetSystem, 4, EfiResetWarm, EFI_SUCCESS, 0, NULL);
}

/* Returns only when no restart is needed or possible. */
static void unlock_cores(EFI_HANDLE device, struct result *r)
{
    struct bc250_cores_io io = { smn_read, smn_write, cores_sleep, NULL };
    struct bc250_cores_result c; struct bc250_pm_config cfg; SDT *madt; unsigned threads;

    r->cores = "off"; r->mask_before = r->mask_after = r->smu = 0x100; r->guard = r->found = 0; r->code = BC250_LOG_CORES_OFF;
    if (!is_bc250()) return;
    if (!file_exists(device, CORES_MARKER)) {            /* switched off: also forget an old guard */
        if (guard_present()) { r->found = 1; guard_clear(); Print(L"bc250-sbl: cores.on is absent, the guard of an earlier unlock is removed\n"); }
        /* Read the mask only, for a test of the cores in the running system: nothing is sent and nothing restarts */
        if (host_bridge_is_amd()) {
#ifdef BC250_EMULATOR
            emu_load(device);
#endif
            r->mask_before = bc250_cores_read_mask(&io);
            Print(L"bc250-sbl: cores.on is absent, the core mask is only read: 0x%x\n", r->mask_before);
        }
        return;
    }
    r->guard = r->found = guard_present(); r->marker = 1;
    madt = find_table("APIC");
    if (!madt || !host_bridge_is_amd()) { r->cores = "noboard"; r->code = BC250_LOG_CORES_NOBOARD; Print(L"bc250-sbl: core unlock: no MADT or no AMD host bridge, nothing sent\n"); return; }
    ZeroMem(&cfg, sizeof cfg);
    threads = bc250_parse_madt((const unsigned char *)madt, madt->Len, &cfg);
#ifdef BC250_EMULATOR
    emu_load(device);
#endif
    bc250_cores_run(&io, threads, r->guard, &c);
    r->cores = bc250_cores_name(c.verdict); r->mask_before = c.mask_before; r->mask_after = c.mask_after; r->smu = c.smu_status;
    r->code = (unsigned)c.verdict; r->threads = threads;
    Print(L"bc250-sbl: core unlock: %a (mask 0x%x, %d processors, guard %d)\n", r->cores, c.mask_before, threads, r->guard);
    if (c.clear_guard) { guard_clear(); r->guard = 0; }
    if (c.set_guard) {
        if (EFI_ERROR(guard_set())) {                    /* no guard, no restart: a restart loop is worse than 6 cores */
            r->guard = -1; Print(L"bc250-sbl: the guard variable could not be stored, not restarting\n"); return;
        }
        r->guard = 1;
    }
    if (c.restart) {
        Print(L"bc250-sbl: restarting once to bring the cores up\n");
        log_step(BC250_LOG_RESTARTING, r, BC250_LOG_RESTART_CORES);
        uefi_call_wrapper(BS->Stall, 1, 1500000);
        warm_restart();
        Print(L"bc250-sbl: the restart did not happen, continuing\n");
    }
}

/* ---- the VRAM split (step 0a) ------------------------------------------------------------------------------ */

#ifdef BC250_EMULATOR
/* Emulator build only: a stand-in for CMOS bank 2, so that test/qemu.sh can set the split through real restarts of the
 * virtual machine. The memory block lives in a UEFI variable, from the owner's board (BIOS P5.00, 6144 MB) at first.
 * With the file \EFI\bc250\emu-cmos-stuck the high byte of UMA_SIZE ignores writes: a write that does not stick. */
static UINT8 emu_cmos[BC250_CMOS_BLOCK_SIZE] = { 0x24,0x41,0x42,0x4C,0x10,0x04,0xD6,0x06,0x18,0x34,0x1B,0x13,0x4E,0x00,
                                                 0x1A,0x00,0x08,0x08,0x02,0x20,0xF7,0x26,0xD2,0x00,0x18,0x01,0x00,0x18 };
static int emu_cmos_stuck;
static void emu_cmos_load(EFI_HANDLE device)
{
    UINTN n = sizeof emu_cmos;
    emu_cmos_stuck = file_exists(device, L"\\EFI\\bc250\\emu-cmos-stuck");
    uefi_call_wrapper(RT->GetVariable, 5, L"Bc250EmuCmos", &gBc250Guid, NULL, &n, emu_cmos);
}
static unsigned cmos_read(void *ctx, unsigned off)
{
    (void)ctx;
    return off >= BC250_CMOS_BLOCK_START && off < BC250_CMOS_BLOCK_START + BC250_CMOS_BLOCK_SIZE ? emu_cmos[off - BC250_CMOS_BLOCK_START] : 0xFF;
}
static void cmos_write(void *ctx, unsigned off, unsigned v)
{
    (void)ctx;
    if (off < BC250_CMOS_BLOCK_START || off >= BC250_CMOS_BLOCK_START + BC250_CMOS_BLOCK_SIZE) return;
    if (emu_cmos_stuck && off == BC250_CMOS_BLOCK_START + BC250_CMOS_UMA_OFFSET + 1) return;
    emu_cmos[off - BC250_CMOS_BLOCK_START] = (UINT8)v;
    uefi_call_wrapper(RT->SetVariable, 5, L"Bc250EmuCmos", &gBc250Guid, GUARD_ATTR, sizeof emu_cmos, emu_cmos);
}
#else
/* CMOS bank 2: the offset goes to I/O port 0x72, the byte is read or written at 0x73. */
static UINT8 inb(UINT16 port) { UINT8 v; __asm__ volatile("inb %1, %0" : "=a"(v) : "Nd"(port)); return v; }
static unsigned cmos_read(void *ctx, unsigned off) { (void)ctx; outb(0x72, (UINT8)off); return inb(0x73); }
static void cmos_write(void *ctx, unsigned off, unsigned v) { (void)ctx; outb(0x72, (UINT8)off); outb(0x73, (UINT8)v); }
#endif

/* Reads the request file and deletes it. Returns FALSE when the file is there but could not be read and deleted:
 * then the CMOS must not be touched, because the next boot would find the same request again. */
static BOOLEAN take_request(EFI_HANDLE device, char *text, UINTN *len)
{
    EFI_FILE_HANDLE root, f = NULL; EFI_STATUS s, d;
    *len = 0;
    if (!device || !(root = LibOpenRoot(device))) return FALSE;
    s = uefi_call_wrapper(root->Open, 5, root, &f, VRAM_REQUEST, EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE, 0);
    if (!EFI_ERROR(s) && f) {
        *len = 15;
        s = uefi_call_wrapper(f->Read, 3, f, len, text);
        if (EFI_ERROR(s)) *len = 0;
        d = uefi_call_wrapper(f->Delete, 1, f);      /* closes the handle as well. A failed delete is only a warning */
        if (d != EFI_SUCCESS) s = EFI_ACCESS_DENIED;
    }
    uefi_call_wrapper(root->Close, 1, root);
    return !EFI_ERROR(s);
}

/* Replaces the result file with one line of text. A failure here only loses the report: the CMOS is written already. */
static void write_result(EFI_HANDLE device, const CHAR16 *wide, UINTN n)
{
    EFI_FILE_HANDLE root, f = NULL; CHAR8 text[400]; UINTN i;
    if (!device || !(root = LibOpenRoot(device))) return;
    if (!EFI_ERROR(uefi_call_wrapper(root->Open, 5, root, &f, VRAM_RESULT, EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE, 0)) && f)
        uefi_call_wrapper(f->Delete, 1, f);
    f = NULL;
    if (!EFI_ERROR(uefi_call_wrapper(root->Open, 5, root, &f, VRAM_RESULT, EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE | EFI_FILE_MODE_CREATE, 0)) && f) {
        for (i = 0; i < n && i < sizeof text; i++) text[i] = (CHAR8)wide[i];
        uefi_call_wrapper(f->Write, 3, f, &i, text);
        uefi_call_wrapper(f->Close, 1, f);
    }
    uefi_call_wrapper(root->Close, 1, root);
}

static UINTN hex_block(CHAR16 *out, const unsigned char *b)
{
    static const CHAR16 digits[] = L"0123456789abcdef"; UINTN i;
    for (i = 0; i < BC250_CMOS_BLOCK_SIZE; i++) { out[2 * i] = digits[b[i] >> 4]; out[2 * i + 1] = digits[b[i] & 15]; }
    out[2 * i] = 0;
    return 2 * i;
}

/* Returns only when no restart is needed or possible. */
static void set_vram(EFI_HANDLE device, struct result *r)
{
    struct bc250_cmos_io io = { cmos_read, cmos_write, NULL };
    struct bc250_cmos_result c; unsigned char block[BC250_CMOS_BLOCK_SIZE]; char text[16]; UINTN len;
    CHAR16 wide[400], before[60], after[60]; UINTN n;

    r->vram = "off"; r->uma = 0;
    if (!is_bc250()) return;
#ifdef BC250_EMULATOR
    emu_cmos_load(device);
#endif
    bc250_cmos_read_block(&io, block);
    r->uma = bc250_cmos_u16(block, BC250_CMOS_UMA_OFFSET);       /* read only: the split this boot started with */
    if (!file_exists(device, VRAM_REQUEST)) return;
    if (!take_request(device, text, &len)) { r->vram = "nodelete"; Print(L"bc250-sbl: vram.mb could not be read and deleted, CMOS untouched\n"); return; }
    bc250_cmos_run(&io, bc250_cmos_parse_request(text, (unsigned)len), &c);
    r->vram = bc250_cmos_name(c.verdict); r->uma = c.uma_after;
    hex_block(before, c.before); hex_block(after, c.after);
    n = SPrint(wide, sizeof wide, L"version=%a vram=%a request=%d before=%d after=%d sig=0x%x block=%s now=%s\r\n",
               BC250ACPI_VERSION, r->vram, c.request, c.uma_before, c.uma_after, c.sig_before, before, after);
    write_result(device, wide, n);
    Print(L"bc250-sbl: VRAM split: %a (%d MB asked, %d MB > %d MB)\n", r->vram, c.request, c.uma_before, c.uma_after);
    if (c.restart) {
        Print(L"bc250-sbl: restarting once to start with the new split\n");
        log_step(BC250_LOG_RESTARTING, r, BC250_LOG_RESTART_VRAM);
        uefi_call_wrapper(BS->Stall, 1, 1500000);
        warm_restart();
        Print(L"bc250-sbl: the restart did not happen, continuing\n");
    }
}

static void apply_fix(struct result *r)
{
    static UINT8 buf[8192];
    struct bc250_pm_config cfg; unsigned long long def[BC250_MAX_PSTATES];
    BC_ACPI_TABLE_PROTOCOL *at = NULL; RSDP *rsdp; SDT *xsdt, *madt = NULL; UINTN i, key; unsigned len; EFI_STATUS s;

    r->bc250 = is_bc250();
    if (!r->bc250) { Print(L"bc250-sbl: not a BC-250, nothing changed\n"); return; }
    rsdp = find_rsdp();
    if (!rsdp || !rsdp->Xsdt) { r->err = EFI_NOT_FOUND; Print(L"bc250-sbl: no ACPI 2.0 tables\n"); return; }
    xsdt = (SDT *)(UINTN)rsdp->Xsdt;
    for (i = 0; i < xsdt_count(xsdt); i++) {
        SDT *t = xsdt_entry(xsdt, i);
        if (sig_is(t, "APIC")) madt = t;
        if (sig_is(t, "SSDT") && !CompareMem(t->OemTable, "BC250PM ", 8)) r->already = 1;
    }
    if (r->already) { Print(L"bc250-sbl: tables already installed, nothing changed\n"); return; }
    if (!madt) { r->err = EFI_NOT_FOUND; Print(L"bc250-sbl: no MADT\n"); return; }
    s = uefi_call_wrapper(BS->LocateProtocol, 3, &gAcpiTableProtocolGuid, NULL, (VOID **)&at);
    if (EFI_ERROR(s) || !at) { r->err = s; Print(L"bc250-sbl: no ACPI table protocol (%r)\n", s); return; }

    ZeroMem(&cfg, sizeof cfg);
    r->cpus = (int)bc250_parse_madt((const unsigned char *)madt, madt->Len, &cfg);
    for (i = 0; i < BC250_MAX_PSTATES; i++) def[i] = rdmsr(0xC0010064 + (UINT32)i);
    cfg.n_pstates = bc250_decode_pstates(def, rdmsr(0xC0010061), cfg.pstate);
    r->pstates = (int)cfg.n_pstates;
    i = (UINTN)(rdmsr(0xC0010073) & 0xFFFF);
    cfg.c2_port = i ? (unsigned)i + 1 : 0;
    r->c2 = cfg.c2_port;
    if (!cfg.n_pstates) { r->err = EFI_UNSUPPORTED; Print(L"bc250-sbl: the CPU defines no P-states\n"); return; }

    len = bc250_build_pm_ssdt(&cfg, buf, sizeof buf);
    if (!len) { r->err = EFI_BUFFER_TOO_SMALL; return; }
    s = uefi_call_wrapper(at->InstallAcpiTable, 4, at, buf, (UINTN)len, &key);
    if (EFI_ERROR(s)) { r->err = s; Print(L"bc250-sbl: installing BC250PM failed (%r)\n", s); return; }
    r->pm = 1;

    len = bc250_build_stub_ssdt(buf, sizeof buf);
    s = len ? uefi_call_wrapper(at->InstallAcpiTable, 4, at, buf, (UINTN)len, &key) : EFI_BUFFER_TOO_SMALL;
    if (EFI_ERROR(s)) { r->err = s; Print(L"bc250-sbl: installing BC250STB failed (%r)\n", s); } else r->stub = 1;

    /* The firmware may have moved the XSDT while installing: look everything up again, then drop the broken table. */
    rsdp = find_rsdp();
    if (!rsdp || !rsdp->Xsdt) return;
    xsdt = (SDT *)(UINTN)rsdp->Xsdt;
    for (i = 0; i < xsdt_count(xsdt); ) {
        SDT *t = xsdt_entry(xsdt, i);
        if (bc250_is_broken_cst_ssdt((const unsigned char *)t, t->Len)) {
            r->dropped += (int)drop_pointer(xsdt, 8, t);
            if (rsdp->Rsdt) drop_pointer((SDT *)(UINTN)rsdp->Rsdt, 4, t);
        } else i++;
    }
    Print(L"bc250-sbl %a: %d processors, %d P-states (%d..%d MHz), C2 port 0x%x, broken tables removed: %d\n",
          BC250ACPI_VERSION, r->cpus, r->pstates, cfg.pstate[cfg.n_pstates - 1].mhz, cfg.pstate[0].mhz, r->c2, r->dropped);
}

static void publish(const struct result *r)
{
    CHAR16 wide[256]; CHAR8 text[256]; UINTN n, i;
    n = SPrint(wide, sizeof wide, L"version=%a bc250=%d already=%d pm=%d stub=%d dropped=%d pstates=%d cpus=%d c2=0x%x err=0x%lx"
               L" cores=%a mask=0x%x>0x%x smu=0x%x guard=%d found=%d vram=%a uma=%d",
               BC250ACPI_VERSION, r->bc250, r->already, r->pm, r->stub, r->dropped, r->pstates, r->cpus, r->c2, (UINT64)r->err,
               r->cores, r->mask_before, r->mask_after, r->smu, r->guard, r->found, r->vram, r->uma);
    for (i = 0; i < n && i < sizeof text; i++) text[i] = (CHAR8)wide[i];      /* stored as plain ASCII text */
    uefi_call_wrapper(RT->SetVariable, 5, L"Bc250AcpiFix", &gBc250Guid,
                      EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS, n, text);
}

/* The picture sizes the firmware offers, for the question whether a desktop larger than 1024x768 can be had before
 * Windows starts. Read only: QueryMode asks, nothing is set. Stored as text in the variable Bc250Gop:
 *   cur=1024x768 modes=640x480,800x600,1024x768        or        none     (no graphics output protocol) */
static void publish_gop(void)
{
    EFI_GRAPHICS_OUTPUT_PROTOCOL *gop = NULL; CHAR16 wide[512]; CHAR8 text[512]; UINTN n = 0, i; UINT32 m, max;
    EFI_STATUS s = uefi_call_wrapper(BS->LocateProtocol, 3, &GraphicsOutputProtocol, NULL, (VOID **)&gop);
    if (EFI_ERROR(s) || !gop || !gop->Mode) n = SPrint(wide, sizeof wide, L"none");
    else {
        max = gop->Mode->MaxMode;
        if (gop->Mode->Info) n = SPrint(wide, sizeof wide, L"cur=%dx%d modes=", gop->Mode->Info->HorizontalResolution, gop->Mode->Info->VerticalResolution);
        else n = SPrint(wide, sizeof wide, L"cur=? modes=");
        for (m = 0; m < max && n < 480; m++) {
            EFI_GRAPHICS_OUTPUT_MODE_INFORMATION *info = NULL; UINTN size = 0;
            s = uefi_call_wrapper(gop->QueryMode, 4, gop, m, &size, &info);
            if (EFI_ERROR(s) || !info) continue;
            n += SPrint(wide + n, sizeof wide - n * sizeof(CHAR16), L"%a%dx%d", wide[n - 1] == L'=' ? "" : ",", info->HorizontalResolution, info->VerticalResolution);
            FreePool(info);
        }
        if (m < max) n += SPrint(wide + n, sizeof wide - n * sizeof(CHAR16), L",more");
    }
    for (i = 0; i < n && i < sizeof text; i++) text[i] = (CHAR8)wide[i];
    uefi_call_wrapper(RT->SetVariable, 5, L"Bc250Gop", &gBc250Guid,
                      EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS, n, text);
    Print(L"bc250-sbl: picture sizes of the firmware: %s\n", wide);
}

/* ---- Secure Boot for a BIOS without it (step 5b) ------------------------------------------------------------- */

/* Reads a whole file. The caller frees it with FreePool. NULL: not there, empty, too large or not readable. */
static UINT8 *read_file(EFI_HANDLE device, CHAR16 *path, UINTN max, UINTN *size)
{
    EFI_FILE_HANDLE root, f = NULL; EFI_FILE_INFO *info; UINT8 *b = NULL; UINTN n = 0, got; EFI_STATUS s;
    *size = 0;
    if (!device || !(root = LibOpenRoot(device))) return NULL;
    s = uefi_call_wrapper(root->Open, 5, root, &f, path, EFI_FILE_MODE_READ, 0);
    if (!EFI_ERROR(s) && f) {
        info = LibFileInfo(f);
        if (info) { if (info->FileSize && info->FileSize <= max) n = (UINTN)info->FileSize; FreePool(info); }
        if (n && (b = AllocatePool(n))) {
            got = n; s = uefi_call_wrapper(f->Read, 3, f, &got, b);
            if (EFI_ERROR(s) || got != n) { FreePool(b); b = NULL; }
        }
        uefi_call_wrapper(f->Close, 1, f);
    }
    uefi_call_wrapper(root->Close, 1, root);
    if (b) *size = n;
    return b;
}
static BOOLEAN delete_file(EFI_HANDLE device, CHAR16 *path)
{
    EFI_FILE_HANDLE root, f = NULL; EFI_STATUS s;
    if (!device || !(root = LibOpenRoot(device))) return FALSE;
    s = uefi_call_wrapper(root->Open, 5, root, &f, path, EFI_FILE_MODE_READ | EFI_FILE_MODE_WRITE, 0);
    if (!EFI_ERROR(s) && f) s = uefi_call_wrapper(f->Delete, 1, f);        /* a failed delete is only a warning */
    uefi_call_wrapper(root->Close, 1, root);
    return s == EFI_SUCCESS && !file_exists(device, path);
}

static EFI_GUID gGlobalGuid = { 0x8be4df61, 0x93ca, 0x11d2, { 0xaa, 0x0d, 0x00, 0xe0, 0x98, 0x03, 0x2b, 0x8c } };
static EFI_GUID gSecurityGuid = { 0xd719b2cb, 0x3d3a, 0x4596, { 0xa3, 0xbc, 0xda, 0xd0, 0x0e, 0x67, 0x65, 0x6f } };
struct secure { BOOLEAN wanted, once; const char *state; UINT8 *key[4]; UINTN len[4]; EFI_EVENT event; VOID *get, *set; };     /* key: PK, KEK, db, dbx */

/* What came of it, as text in the volatile variable Bc250Secure:   state=on once=1 */
static void secure_publish(struct secure *k, const char *state)
{
    CHAR16 wide[80]; CHAR8 text[80]; UINTN n, i;
    k->state = state;
    n = SPrint(wide, sizeof wide, L"state=%a once=%d", state, k->once);
    for (i = 0; i < n && i < sizeof text; i++) text[i] = (CHAR8)wide[i];
    uefi_call_wrapper(RT->SetVariable, 5, L"Bc250Secure", &gBc250Guid, EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS, n, text);
    Print(L"bc250-sbl: Secure Boot: %a\n", state);
}

/* Is it asked for, and is everything there? Without a request nothing at all happens here. */
static void secure_prepare(EFI_HANDLE device, struct secure *k)
{
    static CHAR16 *const names[4] = { SECURE_KEYS L"pk.esl", SECURE_KEYS L"kek.esl", SECURE_KEYS L"db.esl", SECURE_KEYS L"dbx.esl" };
    UINT8 v[8]; UINTN n = sizeof v, i; EFI_STATUS s; int count; BOOLEAN on;
    ZeroMem(k, sizeof *k);
    if (!is_bc250()) return;
    on = file_exists(device, SECURE_ON); k->once = file_exists(device, SECURE_ONCE);
    if (!on && !k->once) return;
    if (k->once && !delete_file(device, SECURE_ONCE)) { secure_publish(k, "nodelete"); return; }     /* else it would not be once */
    s = uefi_call_wrapper(RT->GetVariable, 5, L"SecureBoot", &gGlobalGuid, NULL, &n, v);
    if (s != EFI_NOT_FOUND) { secure_publish(k, "firmware"); return; }      /* a firmware that has its own: hands off */
    for (i = 0; i < 4; i++) {
        k->key[i] = read_file(device, names[i], 65536, &k->len[i]);
        count = k->key[i] ? bc250_esl_count(k->key[i], (UINT32)k->len[i]) : 0;
        if (i == 3 && !k->key[i] && !file_exists(device, names[i])) continue;                        /* dbx may be absent */
        if (count < 1 || (i == 0 && count != 1)) { secure_publish(k, "nokeys"); return; }
    }
    k->wanted = TRUE;
}

static void runtime_checksum(void)
{
    UINT32 crc = 0;
    RT->Hdr.CRC32 = 0;
    uefi_call_wrapper(BS->CalculateCrc32, 3, RT, (UINTN)RT->Hdr.HeaderSize, &crc);
    RT->Hdr.CRC32 = crc;
}

/* Puts the answers in place. The block is runtime memory, so it stays when the operating system takes over. */
static EFI_STATUS secure_install(struct secure *k)
{
    static const CHAR16 *const names[BC250_SB_ENTRIES] = { L"SecureBoot", L"SetupMode", L"PK", L"KEK", L"db", L"dbx" };
    static UINT8 one = 1, zero = 0;
    EFI_PHYSICAL_ADDRESS at = 0; UINT8 *m; struct bc250_sb_head *h; struct bc250_sb_ctx *c; EFI_STATUS s;
    UINTN off = BC250_SB_CTX + sizeof *c, all = off + 2 + k->len[0] + k->len[1] + k->len[2] + k->len[3], pages = (all + 4095) / 4096, i;
    s = uefi_call_wrapper(BS->AllocatePages, 4, AllocateAnyPages, EfiRuntimeServicesCode, pages, &at);
    if (EFI_ERROR(s)) return s;
    m = (UINT8 *)(UINTN)at; ZeroMem(m, pages * 4096);
    CopyMem(m, (VOID *)bc250_sbhook_blob, sizeof bc250_sbhook_blob);
    h = (struct bc250_sb_head *)m; c = (struct bc250_sb_ctx *)(m + BC250_SB_CTX);
    k->get = (VOID *)RT->GetVariable; k->set = (VOID *)RT->SetVariable;
    c->get = (UINT64)(UINTN)k->get; c->set = (UINT64)(UINTN)k->set; c->convert = (UINT64)(UINTN)RT->ConvertPointer; c->count = BC250_SB_ENTRIES;
    for (i = 0; i < BC250_SB_ENTRIES; i++) {
        struct bc250_sb_entry *e = &c->e[i]; UINTN n = i < 2 ? 1 : k->len[i - 2];
        CopyMem(e->guid, i < 4 ? &gGlobalGuid : &gSecurityGuid, 16); CopyMem(e->name, (VOID *)names[i], StrSize((CHAR16 *)names[i]));
        e->attr = i < 2 ? 0x06 : 0x27;                                      /* boot and runtime; the lists also stored and authenticated */
        e->size = (UINT32)n; e->off = (UINT32)off;
        if (n) CopyMem(m + off, i == 0 ? &one : i == 1 ? &zero : k->key[i - 2], n);
        off += n;
    }
    s = uefi_call_wrapper(BS->CreateEvent, 5, EVT_SIGNAL_VIRTUAL_ADDRESS_CHANGE, TPL_NOTIFY, (EFI_EVENT_NOTIFY)(UINTN)(m + h->move), NULL, &k->event);
    if (EFI_ERROR(s)) { uefi_call_wrapper(BS->FreePages, 2, at, pages); return s; }
    RT->GetVariable = (EFI_GET_VARIABLE)(UINTN)(m + h->get); RT->SetVariable = (EFI_SET_VARIABLE)(UINTN)(m + h->set);
    runtime_checksum();
    return EFI_SUCCESS;
}
static void secure_remove(struct secure *k)
{
    if (!k->get) return;
    RT->GetVariable = (EFI_GET_VARIABLE)k->get; RT->SetVariable = (EFI_SET_VARIABLE)k->set; runtime_checksum();
    uefi_call_wrapper(BS->CloseEvent, 1, k->event); k->get = NULL;
}

/* Checks one boot loader. TRUE: it is right and Secure Boot is answered from now on, *file is what was checked and must
 * be what is started. FALSE: it starts as always, and Windows sees a board without Secure Boot. */
static BOOLEAN secure_check(EFI_HANDLE device, CHAR16 *path, struct secure *k, UINT8 **file, UINTN *size)
{
    int v; EFI_STATUS s;
    *file = read_file(device, path, 32u << 20, size);
    if (!*file) return FALSE;
    v = bc250_verify(*file, (UINT32)*size, k->key[2], (UINT32)k->len[2], k->key[3], (UINT32)k->len[3]);
    if (v == BC250_VERIFY_OK) {
        s = secure_install(k);
        if (!EFI_ERROR(s)) return TRUE;
        secure_publish(k, "nomemory");
    } else secure_publish(k, bc250_verify_name(v));
    FreePool(*file); *file = NULL;
    return FALSE;
}

static EFI_STATUS chainload(EFI_HANDLE image)
{
    static CHAR16 *const defaults[] = { L"\\EFI\\Microsoft\\Boot\\bootmgfw.efi", L"\\EFI\\fedora\\shimx64.efi", L"\\EFI\\BOOT\\BOOTX64.EFI" };
    EFI_LOADED_IMAGE *li = NULL; CHAR16 *self = NULL, option[260]; CHAR16 *cand[4]; UINTN n = 0, i; EFI_STATUS s;
    struct secure k;

    s = uefi_call_wrapper(BS->HandleProtocol, 3, image, &LoadedImageProtocol, (VOID **)&li);
    if (EFI_ERROR(s) || !li) { Print(L"bc250-sbl: no loaded image protocol (%r)\n", s); return s; }
    secure_prepare(li->DeviceHandle, &k);
    if (li->FilePath) self = DevicePathToStr(li->FilePath);

    /* load options: a path that starts with a backslash, as "efibootmgr -u '\EFI\...'" writes it */
    option[0] = 0;
    if (li->LoadOptions && li->LoadOptionsSize >= 4 && ((CHAR16 *)li->LoadOptions)[0] == L'\\') {
        UINTN c = li->LoadOptionsSize / 2; CHAR16 *o = (CHAR16 *)li->LoadOptions;
        if (c > 259) c = 259;
        for (i = 0; i < c && o[i] && o[i] != L' '; i++) option[i] = o[i];
        option[i] = 0;
        cand[n++] = option;
    }
    for (i = 0; i < 3; i++) cand[n++] = defaults[i];

    for (i = 0; i < n; i++) {
        EFI_DEVICE_PATH *dp; EFI_HANDLE next = NULL; UINT8 *file = NULL; UINTN size = 0;
        if (self && !StriCmp(self, cand[i])) continue;                     /* never start ourselves again */
        dp = FileDevicePath(li->DeviceHandle, cand[i]);
        if (!dp) continue;
        if (k.wanted && secure_check(li->DeviceHandle, cand[i], &k, &file, &size))
            s = uefi_call_wrapper(BS->LoadImage, 6, FALSE, image, dp, file, size, &next);      /* the bytes that were checked */
        else
            s = uefi_call_wrapper(BS->LoadImage, 6, FALSE, image, dp, NULL, 0, &next);
        FreePool(dp);
        if (file) {
            FreePool(file);
            if (EFI_ERROR(s)) { secure_remove(&k); secure_publish(&k, "notloaded"); } else secure_publish(&k, "on");
        }
        if (EFI_ERROR(s)) { if (s != EFI_NOT_FOUND) Print(L"bc250-sbl: cannot load %s (%r)\n", cand[i], s); continue; }
        Print(L"bc250-sbl: starting %s\n", cand[i]);
        s = uefi_call_wrapper(BS->StartImage, 3, next, NULL, NULL);
        secure_remove(&k);
        Print(L"bc250-sbl: %s returned (%r)\n", cand[i], s);
        return s;
    }
    Print(L"bc250-sbl: no boot loader found on this partition\n");
    uefi_call_wrapper(BS->Stall, 1, 5000000);
    return EFI_NOT_FOUND;
}

/* No EFIAPI: the gnu-efi start code calls efi_main with the System V calling convention. */
EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *systab)
{
    struct result r; EFI_LOADED_IMAGE *li = NULL;
    InitializeLib(image, systab);
    ZeroMem(&r, sizeof r);
    r.code = BC250_LOG_CORES_OFF; r.mask_before = r.mask_after = r.smu = 0x100;
    if (is_bc250()) log_begin();                         /* on any other machine nothing is written */
    uefi_call_wrapper(BS->HandleProtocol, 3, image, &LoadedImageProtocol, (VOID **)&li);
    set_vram(li ? li->DeviceHandle : NULL, &r);
    unlock_cores(li ? li->DeviceHandle : NULL, &r);
    log_step(BC250_LOG_CORES, &r, 0);
    apply_fix(&r);
    publish(&r);
    publish_gop();
    log_step(BC250_LOG_HANDOVER, &r, 0);
    return chainload(image);
}
