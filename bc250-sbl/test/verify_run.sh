#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The signature check (src/bc250_verify.h) against real Windows boot files. Needs gcc, openssl and python3.
# The boot files are not in the repository (Microsoft's, see the README). Put at least bootmgfw.efi in test/fixtures/:
#   from a Windows BC-250:  scp Admin@<board>:C:/Windows/Boot/EFI/bootmgfw.efi      test/fixtures/
#   the newer one as well:  scp Admin@<board>:C:/Windows/Boot/EFI_EX/bootmgfw_EX.efi test/fixtures/bootmgfw_ex.efi
set -eu
cd "$(dirname "$0")/.."
F=test/fixtures
[ -f "$F/bootmgfw.efi" ] || { echo "no $F/bootmgfw.efi (Microsoft's own file, see the README)"; exit 2; }
gcc -O1 -g -Wall -Wextra -Werror -Wno-unused-function -Isrc -o "$F/vt" test/verify_test.c
fail=0
# v <file> <db.esl> <dbx.esl or -> <expected> <offset or -> <label>
# check <vt> <file> <db.esl> <dbx.esl or -> <expected> <offset or 0> <label>
check() {
  local dbx="$4"; [ "$dbx" != "-" ] && dbx="$F/$dbx"
  "$F/vt" "$F/$2" "$F/$3" "$dbx" "$5" "$6" "$7" || fail=1
}

for b in bootmgfw bootmgfw_ex; do
  [ -f "$F/$b.efi" ] || continue
  python3 -I test/make_fixtures.py "$F/$b.efi" >/dev/null
  echo "== $b.efi"
  check vt $b.efi $b-leaf.esl  -           ok        0 "$b: its own leaf certificate in db"
  check vt $b.efi $b-chain.esl -           ok        0 "$b: the certificate that signed it in db (a step up the chain)"
  check vt $b.efi $b-hash.esl  -           untrusted 0 "$b: only its SHA-256 as a db X509 entry is no certificate"
  check vt $b.efi $b-chain.esl $b-hash.esl revoked   0 "$b: its file hash in dbx"
  check vt $b.efi $b-chain.esl $b-leaf.esl revoked   0 "$b: its leaf certificate in dbx"
  check vt $b.efi $b-chain.esl -           changed   20480 "$b: one flipped byte in the body"
  check vt $b.efi $b-leaf.esl  -           fuzz      0 "$b: 3000 damaged signatures, none may pass"
done

# the two files are signed through different Microsoft chains, so each is untrusted by the other's certificates
if [ -f "$F/bootmgfw_ex.efi" ]; then
  echo "== the two chains are told apart"
  check vt bootmgfw.efi    bootmgfw_ex-chain.esl - untrusted 0 "non-EX against the EX chain"
  check vt bootmgfw_ex.efi bootmgfw-chain.esl    - untrusted 0 "EX against the non-EX chain"
fi

[ $fail = 0 ] && echo "ALL OK" || { echo "FAILURES"; exit 1; }
