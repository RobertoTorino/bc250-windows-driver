#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Turns a signed PE file into the EFI_SIGNATURE_LISTs that test/verify_run.sh checks against:
#   <name>-leaf.esl    the file's own signing certificate (an X509 db entry)
#   <name>-chain.esl   the next certificate up, the one that signed the leaf (an X509 db entry)
#   <name>-hash.esl    the file's Authenticode SHA-256 (a SHA256 dbx entry)
# Needs only openssl. No network. Run with -I: it imports nothing of its own.
#   python3 -I test/make_fixtures.py test/fixtures/bootmgfw.efi
import struct, subprocess, sys, uuid, hashlib, re, os
X509 = uuid.UUID('a5c059a1-94e4-4aa7-87b5-ab155c2bf072').bytes_le
SHA  = uuid.UUID('c1c41626-504c-4092-aca9-41f936934328').bytes_le
OWN  = uuid.UUID('bc250acf-1f1e-4c0d-9a51-0b0c250acf01').bytes_le
def esl(sigtype, body):
    return sigtype + struct.pack('<III', 28 + 16 + len(body), 0, 16 + len(body)) + OWN + body
def main(path):
    base = os.path.splitext(path)[0]
    f = open(path, 'rb').read()
    pe = struct.unpack_from('<I', f, 0x3c)[0] + 24
    off, ln = struct.unpack_from('<II', f, pe + 144)
    if not off or not ln:
        sys.exit(path + ': not signed')
    p7 = f[off + 8: off + struct.unpack_from('<I', f, off)[0]]
    pem = subprocess.run(['openssl', 'pkcs7', '-inform', 'DER', '-print_certs'],
                         input=p7, capture_output=True).stdout.decode()
    certs = re.findall(r'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', pem, re.S)
    der = [subprocess.run(['openssl', 'x509', '-outform', 'DER'],
                          input=c.encode(), capture_output=True).stdout for c in certs]
    open(base + '-leaf.esl', 'wb').write(esl(X509, der[0]))
    open(base + '-chain.esl', 'wb').write(esl(X509, der[1]))
    h = hashlib.sha256(f[:pe + 64] + f[pe + 68:pe + 144] + f[pe + 152:off]).digest()
    open(base + '-hash.esl', 'wb').write(esl(SHA, h))
    print(os.path.basename(base), 'leaf+chain+hash, chain subject:',
          subprocess.run(['openssl', 'x509', '-noout', '-subject'],
                         input=certs[1].encode(), capture_output=True).stdout.decode().strip())
if __name__ == '__main__':
    for a in sys.argv[1:]:
        main(a)
