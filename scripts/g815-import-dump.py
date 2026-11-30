#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""The screens of scripts/g815-import-dump.sh (which see).

    g815-import-dump.py SRC OUT      digests in $DIGESTS: lines "ID <len> <sha256>"
    g815-import-dump.py --self-test

PCIe Device Serial Numbers (extended capability 0x0003) are blanked in every
pci-*.bin copy; every file is searched for any window whose SHA-256 is one of
the laptop's identifier digests, and one hit refuses the whole import.
Exit 0 imported / passed, 1 refused / failed, 2 usage.
"""
import hashlib, os, struct, sys, tempfile

def load_digests(text):
    pats = {}
    for l in text.split('\n'):
        if l.startswith('ID '):
            _, n, h = l.split()
            pats.setdefault(int(n), set()).add(h)
    return pats

def hit(data, pats):
    for n, hs in pats.items():
        for i in range(0, len(data) - n + 1):
            if hashlib.sha256(data[i:i + n]).hexdigest() in hs:
                return i
    return None

def blank_dsn(b):
    b, n, off, hops = bytearray(b), 0, 0x100, 0
    while len(b) >= 4096 and off and off + 12 <= len(b) and hops < 64:
        h = struct.unpack_from('<I', b, off)[0]
        if h in (0, 0xFFFFFFFF):
            break
        if h & 0xFFFF == 0x0003:
            b[off + 4:off + 12] = bytes(8)
            n += 1
        off, hops = (h >> 20) & 0xFFC, hops + 1
    return bytes(b), n

def screen(src, pats):
    """(files, blanked, refusals)"""
    files, blanked, bad = {}, 0, []
    for f in sorted(os.listdir(src)):
        d = open(os.path.join(src, f), 'rb').read()
        if f.startswith('pci-') and f.endswith('.bin'):
            d, k = blank_dsn(d)
            blanked += k
        at = hit(d, pats)
        if at is not None:
            bad.append('%s at +%#x' % (f, at))
        files[f] = d
    return files, blanked, bad

def run(src, out, pats):
    if not pats:
        print('g815-import-dump: no identifier patterns: refusing to import unscreened')
        return 1
    files, blanked, bad = screen(src, pats)
    if bad:
        print('g815-import-dump: REFUSED -- an identifier is in: ' + ', '.join(bad))
        return 1
    os.makedirs(out, exist_ok=True)
    for f, d in files.items():
        open(os.path.join(out, f), 'wb').write(d)
    print('g815-import-dump: %d files into %s; %d PCIe serial number(s) blanked; screened against %d identifier pattern(s)'
          % (len(files), out, blanked, sum(len(v) for v in pats.values())))
    return 0

def self_test():
    import shutil
    d = tempfile.mkdtemp()
    try:
        src, out = os.path.join(d, 'src'), os.path.join(d, 'out')
        os.makedirs(src)
        serial, uuid_raw = b'SN-TEST-0123', bytes(range(16))
        ids = [serial, serial.decode().encode('utf-16le'), uuid_raw]
        pats = load_digests('\n'.join('ID %d %s' % (len(x), hashlib.sha256(x).hexdigest()) for x in ids))
        # a PCIe function: an AER capability at 0x100, then DSN at 0x140 with a serial
        cfg = bytearray(4096)
        struct.pack_into('<I', cfg, 0x100, 0x0001 | (1 << 16) | (0x140 << 20))
        struct.pack_into('<I', cfg, 0x140, 0x0003 | (1 << 16))
        cfg[0x144:0x14C] = b'\x11\x22\x33\x44\x55\x66\x77\x88'
        open(os.path.join(src, 'pci-00-00-0.bin'), 'wb').write(bytes(cfg))
        open(os.path.join(src, 'acpi-SSDT-0.bin'), 'wb').write(b'SSDT' + bytes(60))
        cases = []
        r = run(src, out, pats)
        got = open(os.path.join(out, 'pci-00-00-0.bin'), 'rb').read() if r == 0 else b''
        cases.append(('a clean dump imports, its PCIe serial blanked', r == 0 and got[0x144:0x14C] == bytes(8) and got[0x100:0x104] == cfg[0x100:0x104]))
        for name, payload in (('ASCII serial', serial), ('UTF-16LE serial', ids[1]), ('raw UUID', uuid_raw)):
            open(os.path.join(src, 'acpi-SSDT-1.bin'), 'wb').write(b'SSDT' + bytes(9) + payload + bytes(7))
            shutil.rmtree(out, ignore_errors=True)
            cases.append(('a file holding the %s is refused' % name, run(src, out, pats) == 1 and not os.path.exists(out)))
        os.remove(os.path.join(src, 'acpi-SSDT-1.bin'))
        cases.append(('no patterns: refused, not imported unscreened', run(src, out, {}) == 1))
        bad = [c for c in cases if not c[1]]
        for n, ok in cases:
            print('%s %s' % ('ok  ' if ok else 'FAIL', n))
        print('%d/%d cases' % (len(cases) - len(bad), len(cases)))
        return 1 if bad else 0
    finally:
        shutil.rmtree(d, ignore_errors=True)

if __name__ == '__main__':
    if sys.argv[1:] == ['--self-test']:
        sys.exit(self_test())
    if len(sys.argv) != 3:
        print(__doc__.strip().split('\n\n')[1], file=sys.stderr)
        sys.exit(2)
    sys.exit(run(sys.argv[1], sys.argv[2], load_digests(os.environ.get('DIGESTS', ''))))
