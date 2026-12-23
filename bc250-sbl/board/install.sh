#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Puts bc250-sbl.efi on the EFI partition and adds a UEFI boot entry that starts it, then the normal boot loader.
#   sudo bash install.sh test [--reboot]    the entry is used for the NEXT boot only (BootNext); the boot order stays
#                                            as it is, so a power cycle always returns to the normal boot
#   sudo bash install.sh persist            the entry goes first in the boot order (after a successful test)
#   sudo bash install.sh remove             removes the entry and the file, puts the boot order back
# Nothing is written to the BIOS flash chip's code or to the CMOS: only UEFI boot variables and one file on the ESP.
set -eu
LABEL="BC-250 ACPI fix"
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
ESP=/boot/efi
SRC=$(findmnt -n -o SOURCE "$ESP")                        # /dev/nvme0n1p1
DISK=/dev/$(lsblk -n -o PKNAME "$SRC"); PART=$(cat "/sys/class/block/$(basename "$SRC")/partition")
entry() { efibootmgr | sed -n "s/^Boot\([0-9A-F]\{4\}\)\*\? $LABEL.*/\1/p" | head -1; }
order() { efibootmgr | sed -n 's/^BootOrder: //p'; }
# the loader the firmware starts today = the target we chain to, e.g. \EFI\FEDORA\SHIM.EFI
current() { efibootmgr | sed -n "s/^Boot$(efibootmgr | sed -n 's/^BootCurrent: //p')\*\? .*\/\(\\\\EFI\\\\[^ ]*\.EFI\).*/\1/pI" | head -1; }

case "${1:-}" in
test|persist)
  mkdir -p "$ESP/EFI/bc250"
  install -m 0700 "$HERE/bc250-sbl.efi" "$ESP/EFI/bc250/bc250-sbl.efi"
  (cd "$HERE" && sha256sum -c bc250-sbl.efi.sha256) || exit 1
  cmp "$HERE/bc250-sbl.efi" "$ESP/EFI/bc250/bc250-sbl.efi"
  OLD=$(order); E=$(entry)
  if [ -z "$E" ]; then
    NEXT=$(current); [ -n "$NEXT" ] || { echo "cannot tell the current boot loader"; exit 1; }
    case "$NEXT" in *bc250-sbl*) echo "already booted through the fix; run 'remove' first to recreate the entry"; exit 1;; esac
    echo "chain target: $NEXT"
    efibootmgr -q -c -d "$DISK" -p "$PART" -L "$LABEL" -l '\EFI\bc250\bc250-sbl.efi' -u "$NEXT"
    E=$(entry)
    efibootmgr -q -o "$OLD"                                # creating put the entry first: take it out again
    echo "$OLD" > "$ESP/EFI/bc250/bootorder.before"
  fi
  if [ "$1" = test ]; then efibootmgr -q -n "$E"; echo "entry Boot$E is used for the next boot only"
  else efibootmgr -q -o "$E,$(order | sed "s/\b$E,\?//; s/,$//")"; echo "entry Boot$E is first in the boot order"; fi
  efibootmgr
  [ "${2:-}" = --reboot ] && { echo "restarting in 5 s"; sleep 5; systemctl reboot; }
  ;;
remove)
  E=$(entry); [ -n "$E" ] && efibootmgr -q -b "$E" -B
  rm -rf "$ESP/EFI/bc250"
  efibootmgr
  ;;
*) sed -n '3,9p' "$0"; exit 1;;
esac
