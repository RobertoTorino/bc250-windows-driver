/* SPDX-License-Identifier: GPL-3.0-or-later
 * The layout shared by bc250-sbl.efi and the small piece it leaves in memory (bc250_sbhook.c).
 *
 * One block of runtime memory:   0  the code, position independent   4096  struct bc250_sb_ctx   then the variables' data
 * Everything is found by its offset from the start of the block. Only the addresses of the firmware's own two functions
 * change when the operating system gives runtime memory other addresses. */
#ifndef BC250_SBHOOK_H_
#define BC250_SBHOOK_H_
#define BC250_SB_CTX     4096u
#define BC250_SB_MAGIC   0x42533235u
#define BC250_SB_ENTRIES 6u
struct bc250_sb_head { unsigned magic, get, set, move; };                   /* at offset 0: where the functions are */
struct bc250_sb_entry { unsigned char guid[16]; unsigned short name[12]; unsigned attr, size, off, pad; };   /* size 0: "not found" */
struct bc250_sb_ctx { unsigned long long get, set, convert; unsigned count, pad; struct bc250_sb_entry e[BC250_SB_ENTRIES]; };
#endif
