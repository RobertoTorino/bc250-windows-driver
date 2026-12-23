#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the tables on this machine and checks them against a board's real ACPI tables.
# The tables are not in the repository. Copy them from a stock BC-250 (BIOS P5.00, 6 cores) running Linux:
#   sudo cp /sys/firmware/acpi/tables/{DSDT,SSDT1,SSDT2,APIC} <dir>/
# and put them in test/board/ (ignored by git) or name the folder in BOARD_TABLES.
#   0. cores_test: the core unlock decision (src/bc250_cores.h) against a simulated SMU
#      cmos_test:  the VRAM split decision (src/bc250_cmos.h) against a simulated CMOS bank
#      startlog_test: the start log (src/bc250_startlog.h): damaged logs, steps, a crashed start, 16 slots
#   1. host_test: decoder, domains, table recognition
#   2. iasl -d:   the tables decompile without an error
#   3. acpiexec:  loaded with the board's DSDT they resolve every name, and _PSS/_PCT/_PSD/_CST/_CSD evaluate
# usage: [BOARD_TABLES=<dir>] test/run.sh      needs iasl and acpiexec (ACPICA) in PATH or in ACPICA=<dir>
set -eu
cd "$(dirname "$0")/.."
ACPICA=${ACPICA:-/usr/bin}
IASL=$(command -v iasl || echo "$ACPICA/iasl"); EXEC=$(command -v acpiexec || echo "$ACPICA/acpiexec")
# 0. the core unlock and VRAM split decisions against simulated hardware: need no board tables and no ACPICA
mkdir -p build/test
gcc -Wall -Wextra -Werror -O1 -o build/test/cores_test test/cores_test.c
build/test/cores_test | sed 's/^/  /'; [ "${PIPESTATUS[0]}" = 0 ] || exit 1
gcc -Wall -Wextra -Werror -O1 -o build/test/cmos_test test/cmos_test.c
build/test/cmos_test | sed 's/^/  /'; [ "${PIPESTATUS[0]}" = 0 ] || exit 1
gcc -Wall -Wextra -Werror -O1 -o build/test/startlog_test test/startlog_test.c
build/test/startlog_test | sed 's/^/  /'; [ "${PIPESTATUS[0]}" = 0 ] || exit 1
# the runtime variable hook (src/bc250_sbhook.c) and the signature check (src/bc250_verify.h): need no board tables
make -s build/bc250_sbhook_blob.h ${GNUEFI:+GNUEFI=$GNUEFI} >/dev/null
gcc -Wall -Wextra -Werror -O1 -o build/test/sbhook_test test/sbhook_test.c
build/test/sbhook_test | sed 's/^/  /'; [ "${PIPESTATUS[0]}" = 0 ] || exit 1
if [ -f test/fixtures/bootmgfw.efi ]; then
  test/verify_run.sh | sed 's/^/  /'; [ "${PIPESTATUS[0]}" = 0 ] || exit 1
else
  echo "  verify_run: skipped (no test/fixtures/bootmgfw.efi; Microsoft's own file, see the README)"
fi
T=${BOARD_TABLES:-test/board}
for f in DSDT SSDT1 SSDT2 APIC; do
  [ -f "$T/$f" ] || { echo "no board tables: $T/$f is missing. See the top of test/run.sh for how to get them."; exit 2; }
done
B=build/test; rm -rf "$B/stock" "$B/unlocked"; mkdir -p "$B/stock" "$B/unlocked"
gcc -Wall -Wextra -Werror -O1 -o "$B/host_test" test/host_test.c

for mode in stock unlocked; do
  echo "== $mode"
  extra=""; [ $mode = stock ] && extra=$T/SSDT1
  "$B/host_test" "$T/APIC" "$B/$mode" $mode $extra | sed 's/^/  /'
  (cd "$B/$mode" && "$IASL" -d BC250PM.aml BC250STB.aml >iasl.log 2>&1) || { cat "$B/$mode/iasl.log"; exit 1; }
  grep -q "^Error" "$B/$mode/iasl.log" && { cat "$B/$mode/iasl.log"; exit 1; }
  cp "$T/DSDT" "$B/$mode/DSDT.aml"; cp "$T/SSDT2" "$B/$mode/SSDT2.aml"
  cmds=""; for p in P000 P005 P006 P00B P00C P00F; do for m in _PSS _PCT _PPC _PSD _CST _CSD; do cmds="$cmds evaluate \\_PR.$p.$m;"; done; done
  (cd "$B/$mode" && "$EXEC" -di -b "$cmds quit" DSDT.aml SSDT2.aml BC250PM.aml BC250STB.aml >exec.log 2>&1) || true
  ok=$(grep -c "Evaluation of .* returned object" "$B/$mode/exec.log" || true)
  bad=$(grep -c -E "AE_NOT_FOUND|AE_ALREADY_EXISTS|AE_AML|Could not resolve|failed with status|Table.*load.*fail" "$B/$mode/exec.log" || true)
  echo "  acpiexec: $ok of 36 evaluations returned an object, $bad errors"
  [ "$ok" = 36 ] && [ "$bad" = 0 ] || { grep -n -E "AE_|rror|fail" "$B/$mode/exec.log" | head -20; exit 1; }
done
echo "ALL OK"
