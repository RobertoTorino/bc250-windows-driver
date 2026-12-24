<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# bc250-sbl — BC-250 Secure Boot Loader

The board's pre-boot program (formerly the "ACPI fix").

`bc250-sbl.efi` gives the CPU of the **AMD BC-250** its frequency steps (P-states) and idle states (C-states) on
any operating system, without flashing the BIOS. The firmware starts it in place of the boot loader. It builds
corrected ACPI tables from the CPU's own registers, installs them in memory, and then starts the normal boot
loader.

**Status: experimental.** Tested on one board with the stock BIOS P5.00 under Bazzite (kernel 7.3.5), with 6 cores
and with the 8-core unlock, and under Windows 11 (build 26320) with both.

| | Stock BIOS | With `bc250-sbl.efi` |
|---|---|---|
| Frequency scaling | none, about 3.5 GHz all the time | 8 steps, 800 MHz to 3.2 GHz, boost still works |
| Idle states | none | C1 and C2 |
| ACPI errors in the Linux kernel log | 24 | 0 |

Nothing is written to the BIOS flash chip's code. The CMOS is written only when a VRAM split is asked for. The
tables exist for one boot. On a machine that
is not a BC-250 the program changes nothing and starts the boot loader.

## Build and test

Needs gcc, GNU binutils and gnu-efi. The tests need ACPICA (`iasl`, `acpiexec`), QEMU with OVMF, and mtools.

```bash
make            # build/bc250-sbl.efi
make test       # the tables against a board's real DSDT
test/qemu.sh    # the program in an emulator
make board      # board/bc250-sbl.efi and its checksum
```

The two tests need the ACPI tables of a real board as input. They are the firmware vendor's work, so they are not
in this repository. Copy them from a stock BC-250 (BIOS P5.00, 6 cores) running Linux into `test/board/`, which git
ignores, or name another folder in `BOARD_TABLES`:

```bash
sudo cp /sys/firmware/acpi/tables/{DSDT,SSDT1,SSDT2,APIC} test/board/
```

## Install on a board running Linux

Copy the folder `board/` to the BC-250 after `make board`, then:

```bash
sudo bash install.sh test --reboot   # use the fix for the next boot only
bash verify.sh                       # after the restart: what the kernel made of the tables
sudo bash install.sh persist         # once it works: make it the first boot entry
sudo bash install.sh remove          # take everything out again
```

`test` leaves the boot order alone. If the board does not come up, switch it off and on. It should then boot the
normal way.

## Install on a board running Windows

Copy the folder `board/` to the BC-250 after `make board`, then in an administrator PowerShell in that folder:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 test -Restart   # use the fix for the next start only
powershell -ExecutionPolicy Bypass -File verify.ps1                  # after the restart: what Windows made of the tables
powershell -ExecutionPolicy Bypass -File install.ps1 persist         # once it works: make it the first boot entry
powershell -ExecutionPolicy Bypass -File install.ps1 remove          # take everything out again
```

Every command writes what it prints, its errors too, to a log in `C:\bc250\logs`.

`test` puts the program on the EFI partition under a name of its own, with a boot entry of its own. It leaves the
boot order alone. If the board does not come up, switch it off and on. The command `persist` refuses unless the
present start went through the test entry with the same file and without an error. It also turns on Windows' boot
option `highestmode`, so the desktop can use the screen's larger picture sizes. The command `remove` turns it off
again when `persist` turned it on. The command `status` shows the entries and the files. The commands `cores-on`
and `cores-off` switch the 8-core unlock below. The commands `keys`, `secure-once`, `secure-on`, `secure-off`,
`policy` and their removals belong to the Secure Boot answer further down.

`install.ps1` installed the program on a BC-250 with Windows 11. That board then ran with 8 cores and 16 threads. Its `highestmode` step is newer and has not run on a board yet. Its reading of `bcdedit`'s output
and its handling of the keys, the switches and the policy are tested by `test\install_test.ps1`, on any Windows. The steps by hand are in [docs/process.md](docs/process.md),
sections 10 and 12.

### Files of the former name

Before 23-12-2026 the program's file was named `bc250acpi.efi`. On a board that had it, `persist` points the boot
entry to `bc250-sbl.efi`. The files `bc250acpi.efi` and `bc250acpi-previous.efi` then stay in `\EFI\bc250`, and
nothing uses them.

| Command | What it changes | How to undo |
|---|---|---|
| `tidy` | Deletes the files of the former name from `\EFI\bc250`. A file that a boot entry still starts stays | Each file is kept in `C:\bc250\backup\former-<time>` first. Copy it back to `\EFI\bc250` |

`status` names such a file and says whether a boot entry starts it. `remove` deletes them too.

## The 8-core unlock

Version 0.2.0 can also unlock the two cores that the BIOS leaves off, before the operating system starts. It is off
unless the file `\EFI\bc250\cores.on` exists beside the program. Unlock only a board whose cores passed the core
test of the bc250-bazzite suite. [docs/process.md](docs/process.md), section 11, has how it works, the guard
against restart loops, what is tested, and the first run on a board under Windows 11.

Without `cores.on`, the program only reads the core presence mask and puts it in its status line. It sends nothing
and does not restart. Win Core Unlock's scan reads the mask there.

## The VRAM split

The program can also set the VRAM split, the part of the memory the GPU gets. It writes the split into the board's
CMOS before the operating system starts, the way the suite's Linux app BC-250 Memory Manager does. In an
administrator PowerShell in the folder `board/`:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 vram 4096 -Restart   # ask for 4096 MB at the next start
powershell -ExecutionPolicy Bypass -File install.ps1 status               # after it: the split and the outcome
```

The split is 512 to 10240 MB, in 16 MB steps. The command writes the file `\EFI\bc250\vram.mb`. At the next start
the program deletes that file first, so a request is used once. It then checks the memory block in the CMOS and
changes only the split. It writes the outcome to `\EFI\bc250\vram.txt` and restarts once. A block it cannot trust
is not written. When the new block does not read back, the program writes the old one again.
[docs/process.md](docs/process.md), section 14, has the details and the tests.

## Secure Boot for a BIOS without it

The board's BIOS P5.00 has no Secure Boot: the variables `SecureBoot`, `SetupMode`, `PK`, `KEK`, `db` and `dbx`
do not exist. Windows then runs without Secure Boot, and loads a kernel driver only in test mode. Our own driver
needs Windows to trust it another way: an App Control (Custom Kernel Signers) policy that names our certificate.
That policy works only with Secure Boot on. This program can give Windows that Secure Boot, from memory, so our
driver loads with test mode off.

The Secure Boot answer is in version 0.3.0 and later. The status line of a start names the version.

It does this only when **all** of these hold, and otherwise changes nothing:

- the file `\EFI\bc250\secure.on` exists beside the program (or `secure.once`, used once and then deleted);
- the firmware has no `SecureBoot` variable of its own (a firmware that has real Secure Boot is left alone);
- `\EFI\bc250\keys\pk.esl`, `kek.esl` and `db.esl` are there (`dbx.esl` may be left out), each a UEFI
  signature list;
- the next boot loader's own signature checks out against `db.esl` and `dbx.esl`.

Then the program answers `SecureBoot` as 1, `SetupMode` as 0, and `PK`, `KEK`, `db` and `dbx` from those
files, for the rest of this start and into the running Windows. It checks the signature of the very bytes it hands
to the firmware to start, so the file that runs is the file that was checked.

**What this changes.** With the answers in place, Windows sees Secure Boot on and trusts a driver that its policy
allows, with test mode off. The step is documented in [docs/process.md](docs/process.md), section 16.

**What stops working.** While the answers are in place, Windows cannot change `PK`, `KEK`, `db` or `dbx`:
writes to them are refused. Every other variable still works as before. This is **not** real Secure Boot
protection: nothing checks this program itself, so it is a way to meet Windows' requirement, not a guard against
tampering. Microsoft's own rule also holds: once the policy is active in Windows, removing it without a
replacement signed by the same key stops Windows from starting.

**How to undo.** Delete `\EFI\bc250\secure.on` (and `secure.once`). The next start answers nothing, and the
board is a no-Secure-Boot board again, which lets Windows start so its policy can be removed. The keys under
`\EFI\bc250\keys\` and the Windows policy are separate files, removed on their own. The outcome of each start
is in the variable `Bc250Secure` (`state=on once=0`); `state` is `on`, `firmware` (the firmware has
its own), `nokeys`, `unsigned`, `untrusted`, `changed`, `revoked` or another verdict of the signature check.

### Placing it with `install.ps1`

The keys, the two switches and the Windows policy are placed and removed by `board\install.ps1`, never by hand:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 keys C:\path\to\keys      # pk.esl, kek.esl, db.esl and, when there, dbx.esl
powershell -ExecutionPolicy Bypass -File install.ps1 secure-once -Restart      # the answer for the next start only
powershell -ExecutionPolicy Bypass -File install.ps1 status                    # after the restart: state=on once=1 when it worked
powershell -ExecutionPolicy Bypass -File install.ps1 policy C:\path\{ID}.cip   # the signed Windows policy
powershell -ExecutionPolicy Bypass -File install.ps1 secure-on                 # the answer at every start
```

| Command | What it changes | How to undo |
|---|---|---|
| `keys <folder>` | Copies the key files to `\EFI\bc250\keys`, as one set, after a check of each file. The files hold public keys only | `keys-remove` |
| `secure-once` | Creates `\EFI\bc250\secure.once`. The next start has the answer, and deletes the file | `secure-off` before the restart. After it, nothing is left to undo |
| `secure-on` | Creates `\EFI\bc250\secure.on`. Every start has the answer | `secure-off`, then a restart |
| `policy <file>` | Copies the signed policy to `\EFI\Microsoft\Boot\CiPolicies\Active` and notes its identifier in `\EFI\bc250\policy.txt` | `secure-off`, a restart, then `policy-remove` |

The script refuses a step whose ground is missing, and changes nothing then:

- `keys` refuses a set without `pk.esl`, `kek.esl` or `db.esl`, a file that is no signature list, and a
  `pk.esl` with more than one key. It refuses while the answer is on or asked for. `-Force` goes on.
- `secure-once` and `secure-on` refuse without the installed program, with a program that has no answer, and
  without a complete set of keys.
- `secure-on` refuses until the present start has had the answer. A set of keys that does not work then costs one
  start, not every start. `-Force` skips that.
- `policy` refuses a file that is not signed, and a file that is not named after its identifier.
- `policy-remove` and `keys-remove` refuse while a switch is there, and `policy-remove` also while the present
  start has the answer. `-Force` goes on.

A key or policy file that changes or goes is kept in `C:\bc250\backup` first. `policy-remove` deletes only the
policies of its own list, and Windows' copy of them in `System32\CodeIntegrity\CiPolicies\Active`. The command
`remove` deletes the switches and the keys with the program, and leaves a placed policy to `policy-remove`.

Microsoft's rule for such a policy: Windows trusts it only after a reset of Windows, done with the policy in place
and Secure Boot on. The key that signs the policy must be kept safe, with a backup: it is the only way to replace
an active policy.

These commands have not run on a board yet. Their file handling is tested in a folder that stands in for the EFI
partition.

### Making the keys and the policy with `secure-keys.ps1`

The keys and the signed policy are made on the build computer, by `tools\secure-keys.ps1`. Nothing of it runs on
a board, and no private key ever goes to one.

```powershell
powershell -ExecutionPolicy Bypass -File tools\secure-keys.ps1 keys              # the PK and the KEK, each made once
powershell -ExecutionPolicy Bypass -File tools\secure-keys.ps1 lists             # pk.esl, kek.esl and db.esl
powershell -ExecutionPolicy Bypass -File tools\secure-keys.ps1 policy -Bundle C:\path\to\bundle   # the signed policy
powershell -ExecutionPolicy Bypass -File tools\secure-keys.ps1 backup E:\keys    # asks for a password
powershell -ExecutionPolicy Bypass -File tools\secure-keys.ps1 status            # ends with "ready for the board: yes" or what is missing
```

| Command | What it changes on the build computer | How to undo |
|---|---|---|
| `keys` | Makes the certificates `CN=BC-250 Secure Boot PK` and `CN=BC-250 Secure Boot KEK` in your user's certificate store, RSA 2048, for 15 years. Windows keeps a copy without the key among the intermediate certificates. A key that is there is never made again | Delete the two certificates in `certmgr.msc`. Do that only while no board has taken a policy |
| `lists` | Writes the three key lists to `board\keys` in the key folder | Delete the files |
| `policy` | Writes `policy\policy.xml` and the signed `board\{identifier}.cip` in the key folder | Delete the files. The identifier and the version stay in `record.json` |
| `backup <folder>` | Writes the PK, the KEK and the driver's signing key with their private halves to the folder, as three `.pfx` files under your password | Delete the files |
| `retire` | Removes the driver signing certificates of an older date from your certificate store, private keys included. The one the build signs with stays | None: a removed private key cannot be brought back. The public half is kept in the folder `retired` |

The key folder is `C:\Projects\keys\bc250-secure-boot`, beside the driver's signing key. The script refuses a key
folder or a backup folder inside a git repository. The folder `board` in it holds public files only. Copy it to the
board for `install.ps1 keys` and `install.ps1 policy`.

What is in the files:

- `pk.esl` holds the PK, `kek.esl` the KEK.
- `db.esl` holds the two Microsoft certificates that sign Windows' boot manager: Microsoft Windows Production
  PCA 2011 and Windows UEFI CA 2023. The script takes them from the boot files of the build computer's own Windows,
  and knows them by their thumbprints. Nothing is downloaded.
- The policy is Windows' template `DefaultWindows_Enforced.xml` without the rule options 0, 2, 6 and 17 and
  without its part for user mode. It names the driver's certificate as a kernel signer. The KEK signs it, and only
  the KEK can sign an update of it. Its identifier is made once. Each new policy gets the next version.
- `-Bundle` checks that the policy names the certificate that signed that bundle.

**Keep the KEK's private key safe.** With it, anyone can sign a policy that the board takes. Without it, the policy
on a board can never be replaced. The only way back is then the command `secure-off`. The command `status` says "ready for
the board" only with a recorded backup of the present keys. Keep one backup on another drive, and the password in
a password manager.

`test\secure-keys_test.ps1` runs the whole way with keys of its own and removes them at the end. It reads the
files back with the functions of `board\install.ps1`.

### The way back when Windows does not start

The file `\EFI\bc250\secure.on` is the switch. Without it the board is a board without Secure Boot at the next start.
From the Command Prompt of Windows' repair screen:

```text
mountvol S: /s
del S:\EFI\bc250\secure.on
```

The whole way is on the wiki page Board tests of the driver repository, also from a Linux USB stick.
The command `tools\board\reset-kit.ps1 way-back` prints it. It has not been tried on a board yet.

## More

[docs/process.md](docs/process.md) has what is wrong in the BIOS, how the program works, how it was tested and the
measurements before and after.

## License

GPL-3.0-or-later, see [LICENSE](../LICENSE).
