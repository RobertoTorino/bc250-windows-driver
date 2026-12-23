#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Shows whether this boot went through bc250-sbl.efi and what the kernel made of its tables. No root needed
# (the user must be able to read the kernel log with journalctl -k, as members of the group wheel can).
echo "== boot entry used";       efibootmgr | grep -E "^BootCurrent|^BootNext|^BootOrder"; efibootmgr | grep -E "^Boot$(efibootmgr | sed -n 's/^BootCurrent: //p')"
echo "== status variable";       v=/sys/firmware/efi/efivars/Bc250AcpiFix-bc250acf-1f1e-4c0d-9a51-0b0c250acf01
                                 [ -r "$v" ] && { tail -c +5 "$v"; echo; } || echo "missing: this boot did not go through bc250-sbl.efi"
echo "== ACPI tables (kernel log)"; journalctl -k -b --no-pager -o cat | grep -E "ACPI: SSDT|BC250|AMD CPU" | head -12
echo "== ACPI errors";           journalctl -k -b --no-pager -o cat | grep -c -E "ACPI (BIOS )?Error" | sed 's/^/count: /'
                                 journalctl -k -b --no-pager -o cat | grep -E "ACPI (BIOS )?Error" | sort | uniq -c | head -8
echo "== cpufreq";               d=/sys/devices/system/cpu/cpu0/cpufreq
                                 [ -d $d ] && { echo "driver: $(cat $d/scaling_driver)  governor: $(cat $d/scaling_governor)"; echo "steps: $(cat $d/scaling_available_frequencies 2>/dev/null)"; echo "min/max: $(cat $d/cpuinfo_min_freq) / $(cat $d/cpuinfo_max_freq)"; } || echo "no cpufreq driver"
                                 echo "current kHz: $(cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq 2>/dev/null | tr '\n' ' ')"
echo "== cpuidle";               d=/sys/devices/system/cpu/cpu0/cpuidle
                                 [ -d $d ] && { echo "driver: $(cat /sys/devices/system/cpu/cpuidle/current_driver)"; for s in $d/state*; do echo "  $(cat $s/name): $(cat $s/desc), latency $(cat $s/latency) us, used $(cat $s/usage) times"; done; } || echo "no cpuidle states"
echo "== processors";            echo "online: $(nproc)"
echo "== power";                 sensors 2>/dev/null | grep -E "PPT|Tctl|edge"
