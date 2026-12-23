/* SPDX-License-Identifier: GPL-3.0-or-later
 * The piece of bc250-sbl.efi that stays in memory while Windows runs. It answers questions about the Secure Boot
 * variables, which BIOS P5.00 does not have, refuses to change them, and passes every other variable to the firmware.
 *
 * Built apart as a flat block (bc250_sbhook.lds): no library, no data outside the block, general registers only. */
#include "bc250_sbhook.h"
#define EFI __attribute__((ms_abi))
#define ERR(n) (0x8000000000000000ull | (n))
typedef unsigned long long u64; typedef unsigned char u8; typedef unsigned short u16;
typedef u64 (EFI *get_fn)(const u16 *, const u8 *, unsigned *, u64 *, void *);
typedef u64 (EFI *set_fn)(const u16 *, const u8 *, unsigned, u64, const void *);
typedef u64 (EFI *convert_fn)(u64, u64 *);
extern const u8 base[] __attribute__((visibility("hidden")));
extern struct bc250_sb_ctx ctx __attribute__((visibility("hidden")));

static const struct bc250_sb_entry *find(const u16 *name, const u8 *guid)
{
    unsigned i, k;
    if (!name || !guid) return 0;
    for (i = 0; i < ctx.count; i++) {
        const struct bc250_sb_entry *e = &ctx.e[i];
        for (k = 0; k < 12 && name[k] == e->name[k] && name[k]; k++) { }
        if (k == 12 || name[k] != e->name[k]) continue;
        for (k = 0; k < 16 && guid[k] == e->guid[k]; k++) { }
        if (k == 16) return e;
    }
    return 0;
}
EFI u64 sb_get(const u16 *name, const u8 *guid, unsigned *attr, u64 *size, void *data)
{
    const struct bc250_sb_entry *e = find(name, guid); unsigned i;
    if (!e) return ((get_fn)ctx.get)(name, guid, attr, size, data);
    if (!size) return ERR(2);                                               /* invalid parameter */
    if (!e->size) return ERR(14);                                           /* not found */
    if (attr) *attr = e->attr;
    if (*size < e->size) { *size = e->size; return ERR(5); }                /* buffer too small */
    if (!data) return ERR(2);
    *size = e->size;
    for (i = 0; i < e->size; i++) ((volatile u8 *)data)[i] = base[e->off + i];
    return 0;
}
EFI u64 sb_set(const u16 *name, const u8 *guid, unsigned attr, u64 size, const void *data)
{
    if (find(name, guid)) return ERR(8);                                    /* write protected */
    return ((set_fn)ctx.set)(name, guid, attr, size, data);
}
/* The operating system gives runtime memory new addresses: follow the firmware's two functions. */
EFI void sb_move(void *event, void *context)
{
    convert_fn convert = (convert_fn)ctx.convert;
    (void)event; (void)context;
    convert(0, &ctx.get); convert(0, &ctx.set);
}
