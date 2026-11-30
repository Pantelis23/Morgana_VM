#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Place the laptop's ACPI tables for morgana-x86 --machine=g815, which loads
# the result with --g815-acpi=FILE. The tables are ASUS's firmware and are not
# in this repository: scripts/g815-fetch.sh OUTDIR fetches them, read-only,
# into OUTDIR/acpi/.
#
#   scripts/g815-tables.sh ACPIDIR OUT.bin
#
# OUT.bin: "MGACPI01", the RSDP's address (u64), the record count (u64), then
# per record its guest address (u64), its length (u64) and its bytes, padded
# to 8. scripts/g815-tables-check.py checks it. Exit: 0 written, 1 a table is
# missing or unreadable, 2 usage.
#
# MEASURED, byte for byte: FACP, APIC, HPET, DMAR, MCFG, DSDT and one SSDT.
# The DSDT and FACS addresses are the FADT's own (X_DSDT 0x615e3000,
# FIRMWARE_CTRL 0x6181c000).
#
# INVENTED, each tagged PROVISIONAL(P-NNN) and listed in docs/g815-provisional.md
# -- Windows does not hand out the RSDP, the XSDT, the FACS, or more than one
# table per signature:
#   PROVISIONAL(P-001) the RSDP: its address and its OEM fields (copied from the FADT)
#   PROVISIONAL(P-002) the XSDT: its address, its header (the FADT's) and its order
#   PROVISIONAL(P-003) where the other tables sit: packed after the DSDT
#   PROVISIONAL(P-004) 28 of the 29 SSDTs: header-only, OEM "MORGNA", visibly not the laptop's
#   PROVISIONAL(P-005) the FACS's 64 bytes (only its address is measured)
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ne 2 ] || [ ! -d "$1" ]; then
    echo "usage: scripts/g815-tables.sh ACPIDIR OUT.bin  (ACPIDIR: scripts/g815-fetch.sh's OUTDIR/acpi)" >&2
    exit 2
fi
python3 -I - "$1" "$2" <<'PY'
import struct, sys
src, out = sys.argv[1], sys.argv[2]
def tab(sig):
    try:
        return open('%s/%s.bin' % (src, sig), 'rb').read()
    except OSError as e:
        print('g815-tables: %s.bin: %s' % (sig, e.strerror), file=sys.stderr)
        sys.exit(1)
def csum(b, at):
    b = bytearray(b); b[at] = 0; b[at] = (-sum(b)) & 0xff; return bytes(b)
facp = tab('FACP')
DSDT_AT = struct.unpack_from('<Q', facp, 140)[0] or struct.unpack_from('<I', facp, 40)[0]
FACS_AT = struct.unpack_from('<Q', facp, 132)[0] or struct.unpack_from('<I', facp, 36)[0]
oem, oemtab, oemrev, crt, crtrev = facp[10:16], facp[16:24], facp[24:28], facp[28:32], facp[32:36]
dsdt = tab('DSDT')
placed = []                     # (address, name, bytes, tag)
placed.append((DSDT_AT, 'DSDT', dsdt, None))
at = (DSDT_AT + len(dsdt) + 0xfff) & ~0xfff
LO = at
def put(name, b, tag):
    global at
    placed.append((at, name, b, tag)); a = at
    at = (at + len(b) + 15) & ~15
    return a
addrs = []
for sig in ('FACP', 'APIC', 'HPET', 'DMAR', 'MCFG', 'SSDT'):
    addrs.append(put(sig, tab(sig), 'P-003'))
NSSDT = 29
for n in range(NSSDT - 1):
    h = b'SSDT' + struct.pack('<I', 36) + bytes([2, 0]) + b'MORGNA' + ('PROV%04d' % n).encode() \
        + struct.pack('<I', 1) + b'MRGN' + struct.pack('<I', 1)
    addrs.append(put('SSDT stub %d' % (n + 1), csum(h, 9), 'P-004'))
xsdt = b'XSDT' + struct.pack('<I', 36 + 8 * len(addrs)) + bytes([1, 0]) + oem + oemtab + oemrev + crt + crtrev \
    + b''.join(struct.pack('<Q', a) for a in addrs)
XSDT_AT = put('XSDT', csum(xsdt, 9), 'P-002')
rsdp = bytearray(b'RSD PTR ' + bytes([0]) + oem + bytes([2]) + struct.pack('<I', 0) + struct.pack('<I', 36)
                 + struct.pack('<Q', XSDT_AT) + bytes(4))
rsdp[8] = (-sum(rsdp[:20])) & 0xff
rsdp[32] = (-sum(rsdp)) & 0xff
RSDP_AT = put('RSDP', bytes(rsdp), 'P-001')
HI = (at + 0xfff) & ~0xfff
facs = b'FACS' + struct.pack('<I', 64) + bytes(56)
placed.append((FACS_AT, 'FACS', facs, 'P-005'))
blob = bytearray(b'MGACPI01' + struct.pack('<QQ', RSDP_AT, len(placed)))
for a, name, b, tag in sorted(placed):
    blob += struct.pack('<QQ', a, len(b)) + b + bytes((8 - len(b) % 8) % 8)
open(out, 'wb').write(blob)
PY
