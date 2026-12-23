/* SPDX-License-Identifier: GPL-3.0-or-later */
SECTIONS
{
  . = 0;
  base = .;
  .text : { LONG(0x42533235) LONG(sb_get) LONG(sb_set) LONG(sb_move) *(.text .text.* .rodata .rodata.*) }
  ASSERT(. <= 4096, "the code must fit in front of the context")
  ctx = 4096;
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
  .bad : { *(.data .data.* .bss .bss.* .got .got.*) }
  ASSERT(SIZEOF(.bad) == 0, "no data of its own")
}
