#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# scripts/g815-tables-check.py ACPIDIR PLACED.bin -- check what
# scripts/g815-tables.sh placed: every measured table byte for byte, the DSDT
# at the FADT's X_DSDT, the RSDP's two checksums and the XSDT's. Exit 0 and one
# summary line when it holds; exit 1 naming the first thing that does not.
import struct, sys

def main(src, path):
    blob = open(path, 'rb').read()
    if blob[:8] != b'MGACPI01':
        return 'not a placed-tables file (magic)'
    rsdp, n = struct.unpack_from('<QQ', blob, 8)
    recs, o = {}, 24
    for _ in range(n):
        a, l = struct.unpack_from('<QQ', blob, o); o += 16
        recs[a] = blob[o:o + l]; o += (l + 7) & ~7
    if o != len(blob):
        return 'trailing or missing bytes after %d records' % n
    facp = open(src + '/FACP.bin', 'rb').read()
    dsdt_at = struct.unpack_from('<Q', facp, 140)[0] or struct.unpack_from('<I', facp, 40)[0]
    if recs.get(dsdt_at) != open(src + '/DSDT.bin', 'rb').read():
        return "the DSDT is not at the FADT's X_DSDT 0x%x" % dsdt_at
    for t in ('FACP', 'APIC', 'HPET', 'DMAR', 'MCFG', 'SSDT'):
        if open('%s/%s.bin' % (src, t), 'rb').read() not in recs.values():
            return t + ' is not placed byte for byte'
    r = recs.get(rsdp, b'')
    if r[:8] != b'RSD PTR ' or sum(r[:20]) & 0xff or sum(r) & 0xff:
        return 'the RSDP at 0x%x does not checksum' % rsdp
    x = recs.get(struct.unpack_from('<Q', r, 24)[0], b'')
    if x[:4] != b'XSDT' or sum(x) & 0xff:
        return 'the XSDT does not checksum'
    return '%d records, RSDP 0x%x' % (n, rsdp)

if __name__ == '__main__':
    if len(sys.argv) != 3:
        print('usage: g815-tables-check.py ACPIDIR PLACED.bin', file=sys.stderr); sys.exit(2)
    msg = main(sys.argv[1], sys.argv[2])
    print(msg)
    sys.exit(0 if 'records' in msg else 1)
