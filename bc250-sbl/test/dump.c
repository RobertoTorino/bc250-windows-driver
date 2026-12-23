/* SPDX-License-Identifier: GPL-3.0-or-later
 * dump.efi - test helper for the emulator: stands in for the next boot loader. Lists the ACPI tables of the XSDT and
 * status variable and the start log that bc250-sbl.efi leaves, then powers the machine off. */
#include <efi.h>
#include <efilib.h>
#include "../src/bc250_startlog.h"
static EFI_GUID gAcpi20Guid = { 0x8868e871, 0xe4f1, 0x11d3, { 0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81 } };
static EFI_GUID gBc250Guid = { 0xbc250acf, 0x1f1e, 0x4c0d, { 0x9a, 0x51, 0x0b, 0x0c, 0x25, 0x0a, 0xcf, 0x01 } };
/* gnu-efi 3 and 4 disagree on what CompareGuid returns for equal GUIDs, so compare the bytes ourselves. */
static BOOLEAN guid_eq(const EFI_GUID *a, const EFI_GUID *b) { return CompareMem(a, b, sizeof(EFI_GUID)) == 0; }

/* No EFIAPI: the gnu-efi start code calls efi_main with the System V calling convention. */
EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *systab)
{
    UINTN i, n; UINT8 *rsdp = NULL, *x; UINT64 p; UINT32 len; CHAR8 text[200]; UINTN size = sizeof text - 1; EFI_STATUS s;
    InitializeLib(image, systab);
    Print(L"DUMP: started\n");
    for (i = 0; i < ST->NumberOfTableEntries; i++)
        if (guid_eq(&ST->ConfigurationTable[i].VendorGuid, &gAcpi20Guid)) rsdp = ST->ConfigurationTable[i].VendorTable;
    if (rsdp) {
        CopyMem(&p, rsdp + 24, 8); x = (UINT8 *)(UINTN)p; CopyMem(&len, x + 4, 4); n = (len - 36) / 8;
        for (i = 0; i < n; i++) {
            UINT8 *t; UINT32 tl; UINT8 sum = 0; UINTN k; CHAR8 sig[5] = {0}, oem[9] = {0};
            CopyMem(&p, x + 36 + i * 8, 8); t = (UINT8 *)(UINTN)p; CopyMem(&tl, t + 4, 4);
            CopyMem(sig, t, 4); CopyMem(oem, t + 16, 8);
            for (k = 0; k < tl; k++) sum = (UINT8)(sum + t[k]);
            Print(L"DUMP: table %a [%a] %d bytes checksum %a\n", sig, oem, tl, sum ? "BAD" : "ok");
        }
        for (i = 0, n = 0; i < len; i++) n = (UINT8)(n + x[i]);
        Print(L"DUMP: XSDT checksum %a\n", n ? "BAD" : "ok");
    }
    s = uefi_call_wrapper(RT->GetVariable, 5, L"Bc250AcpiFix", &gBc250Guid, NULL, &size, text);
    if (EFI_ERROR(s)) Print(L"DUMP: variable missing (%r)\n", s); else { text[size] = 0; Print(L"DUMP: variable %a\n", text); }
    {   /* the start log, oldest record first */
        static unsigned char log[BC250_LOG_SIZE]; struct bc250_log_record r; UINTN ls = sizeof log, k;
        s = uefi_call_wrapper(RT->GetVariable, 5, L"Bc250StartLog", &gBc250Guid, NULL, &ls, log);
        if (EFI_ERROR(s)) Print(L"DUMP: startlog missing (%r)\n", s);
        else for (k = 0; k < log[5]; k++) {
            bc250_log_decode(bc250_log_slot(log, (unsigned)((log[6] + BC250_LOG_RECORDS - log[5] + k) % BC250_LOG_RECORDS)), &r);
            Print(L"DUMP: startlog seq=%d step=%d verdict=0x%x mask=0x%x>0x%x smu=0x%x threads=%d flags=0x%x year=%d\n",
                  r.seq, r.step, r.verdict, r.mask_before, r.mask_after, r.smu, r.threads, r.flags, r.year);
        }
    }
    uefi_call_wrapper(RT->ResetSystem, 4, EfiResetShutdown, EFI_SUCCESS, 0, NULL);
    return EFI_SUCCESS;
}
