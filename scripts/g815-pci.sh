#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Generate src/morgana-g815-pci.kr -- the laptop's PCI functions and the xHCI
# registers boot 5's +diag scout read -- for morgana-x86 --machine=g815.
#
#   scripts/g815-pci.sh [OUTFILE]      (default src/morgana-g815-pci.kr)
#
# SOURCES. tests/fixtures/g815/pnp.txt (Windows' view, scripts/g815-fetch.sh):
# every function's vendor:device, subsystem, revision and class. The boot-5
# report (tests/fixtures/g815/boot5-REPORT.TXT): the firmware's BDFs for the
# functions it names, their COMMAND, power state and BARs, and every xHCI
# register the scout printed. The RTL8125 at 82:00.0 is not here: the
# --rtl8125 model serves it (src/morgana-x86.kr), placed at the laptop's BDF.
#
# INVENTED, each tagged PROVISIONAL(P-NNN) in the output and listed in
# docs/g815-provisional.md:
#   P-014 bus numbers below 0x80 other than 0 and 0x17: Windows renumbers the
#         buses behind the USB4 switch (its 06:00.0 is the firmware's 17:00.0),
#         so its 01-04 are kept as they are; bridges' bus ranges to match
#   P-015 every header field the report does not print: COMMAND (0x0006, a
#         bridge 0x0007), BARs (unassigned), a PCI power-management
#         capability at 0x40 in D0 on every function, interrupt line/pin 0
#   P-016 the xHCI registers the report does not print: the three extended
#         capabilities past the sixteen it lists ("... 3 more" / "2 more"),
#         and every capability's dword 0 beyond its id and next pointer
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$DIR/src/morgana-g815-pci.kr}"
python3 -I - "$DIR/tests/fixtures/g815/pnp.txt" "$DIR/tests/fixtures/g815/boot5-REPORT.TXT" "$OUT" <<'PY'
import re, struct, sys
pnp_path, rep_path, out = sys.argv[1:4]
rep = open(rep_path, encoding='latin-1').read().replace('\r', '').split('\n')

# --- the firmware's BDF for each Windows function -------------------------------
WIN2FW = {0x06: 0x17}                       # P-014: the rest of 01-06 kept
fns = []
for l in open(pnp_path):
    m = re.match(r'(\w\w):(\w\w)\.(\w) (\w{4}):(\w{4}) subsys (\w{8}) rev (\w\w) class (\w{6})', l)
    b, d, f = int(m.group(1), 16), int(m.group(2), 16), int(m.group(3), 16)
    b = WIN2FW.get(b, b)
    fns.append(dict(bus=b, dev=d, fn=f, ven=int(m.group(4), 16), did=int(m.group(5), 16),
                    sub=int(m.group(6), 16), rev=int(m.group(7), 16), cls=int(m.group(8), 16)))
fns.sort(key=lambda x: (x['bus'], x['dev'], x['fn']))
assert len(fns) == 38, len(fns)

# --- what the report says about each named function ------------------------------
said = {}       # (bus,dev,fn) -> dict(cmd=, bars={slot: (addr, is64)}, io={slot: port})
for l in rep:
    m = re.match(r'\s+(nic|xhci|serial io|smbus)\s+(\w{4}):(\w{4}) at (\w\w):(\w\w)\.(\w)(.*)', l)
    if not m:
        continue
    key = (int(m.group(4), 16), int(m.group(5), 16), int(m.group(6), 16))
    rest = m.group(7)
    e = said.setdefault(key, dict(bars={}, io={}))
    e['ids'] = (int(m.group(2), 16), int(m.group(3), 16))
    c = re.search(r'cmd (\w{4})', rest)
    e['cmd'] = int(c.group(1), 16)
    for bm in re.finditer(r'bar(\d) (\w+)( 64-bit| io)?', rest):
        slot, val, kind = int(bm.group(1)), int(bm.group(2), 16), (bm.group(3) or '').strip()
        if kind == 'io':
            e['io'][slot] = val
        else:
            e['bars'][slot] = (val, kind == '64-bit')
names = {(f['bus'], f['dev'], f['fn']) for f in fns}
for k, e in said.items():
    assert k in names, ('report names a function Windows does not list', k)
    f = [f for f in fns if (f['bus'], f['dev'], f['fn']) == k][0]
    assert (f['ven'], f['did']) == e['ids'], (k, f, e['ids'])

# --- the headers -------------------------------------------------------------------
BRIDGE_BUSES = {   # P-014: (secondary, subordinate) of each bridge
    (0x00, 0x06, 0): (0x01, 0x01), (0x00, 0x06, 1): (0x02, 0x17),
    (0x02, 0x00, 0): (0x03, 0x17), (0x03, 0x00, 0): (0x04, 0x04),
    (0x03, 0x01, 0): (0x05, 0x16), (0x03, 0x02, 0): (0x17, 0x17),
    (0x03, 0x03, 0): (0x18, 0x18), (0x80, 0x1b, 0): (0x81, 0x81),
    (0x80, 0x1c, 0): (0x82, 0x82),
}
multi = {}
for f in fns:
    multi[(f['bus'], f['dev'])] = multi.get((f['bus'], f['dev']), 0) + 1
headers = []
for f in fns:
    k = (f['bus'], f['dev'], f['fn'])
    if k == (0x82, 0, 0):
        continue                                    # the RTL8125 model's
    h = bytearray(256)
    bridge = (f['cls'] >> 8) == 0x0604
    e = said.get(k)
    cmd = e['cmd'] if e else (0x0007 if bridge else 0x0006)
    struct.pack_into('<HHHH', h, 0, f['ven'], f['did'], cmd, 0x0010)
    h[8] = f['rev']
    struct.pack_into('<I', h, 8, (f['cls'] << 8) | f['rev'])
    h[0x0E] = (1 if bridge else 0) | (0x80 if multi[(f['bus'], f['dev'])] > 1 else 0)
    if bridge:
        sec, sub = BRIDGE_BUSES[k]
        h[0x18], h[0x19], h[0x1A] = f['bus'], sec, sub
    else:
        struct.pack_into('<I', h, 0x2C, f['sub'])
        if e:
            for slot, (a, is64) in e['bars'].items():
                struct.pack_into('<I', h, 0x10 + 4 * slot, (a & 0xFFFFFFF0) | (4 if is64 else 0))
                if is64:
                    struct.pack_into('<I', h, 0x14 + 4 * slot, a >> 32)
            for slot, p in e['io'].items():
                struct.pack_into('<I', h, 0x10 + 4 * slot, p | 1)
    h[0x34] = 0x40
    struct.pack_into('<II', h, 0x40, 0x00030001, 0)  # PM capability, D0
    headers.append(((f['bus'] << 8) | (f['dev'] << 3) | f['fn'], bytes(h), k in said))

# --- the xHCI registers the scout printed ------------------------------------------
xhcis = []
cur = None
for l in rep:
    s = l.strip()
    m = re.match(r'xhci\s+(\w{4}):(\w{4}) at .* bar0 (\w+) 64-bit', s)
    if m:
        cur = dict(bar=int(m.group(3), 16), regs={}, ext=[], more=0)
        xhcis.append(cur)
        continue
    if cur is None:
        continue
    m = re.match(r'xhci caps\s+caplen (\w+) hci (\w+) hcs1 (\w+) hcs2 (\w+) hcs3 (\w+)', s)
    if m:
        cl, hci, h1, h2, h3 = (int(x, 16) for x in m.groups())
        cur['caplen'] = cl
        cur['regs'].update({0x00: cl | (hci << 16), 0x04: h1, 0x08: h2, 0x0C: h3})
        continue
    m = re.match(r'xhci caps\s+hcc1 (\w+) hcc2 (\w+) dboff (\w+) rtsoff (\w+)', s)
    if m:
        c1, c2, db, rt = (int(x, 16) for x in m.groups())
        cur['regs'].update({0x10: c1, 0x1C: c2, 0x14: db, 0x18: rt})
        continue
    m = re.match(r'xhci op\s+usbcmd (\w+) usbsts (\w+) config (\w+) ports (\d+)', s)
    if m:
        op = cur['caplen']
        cur['regs'].update({op: int(m.group(1), 16), op + 4: int(m.group(2), 16), op + 0x38: int(m.group(3), 16)})
        continue
    m = re.match(r'xhci ext\s+(.*)', s)
    if m:
        for tok in m.group(1).split():
            if '@' in tok:
                i, o = tok.split('@')
                cur['ext'].append((int(o, 16), int(i, 16)))
        mm = re.search(r'\.\.\. (\d+) more', s)
        if mm:
            cur['more'] = int(mm.group(1))
        continue
    m = re.match(r'xhci proto\s+at (\w+) rev (\d\d)\.(\d\d) name (\w+) ports (\d+)-(\d+) \((\d+)\) psic (\d+) slot (\d+)', s)
    if m:
        at = int(m.group(1), 16)
        cur.setdefault('proto', {})[at] = (int(m.group(2), 16), int(m.group(3), 16), int(m.group(4), 16),
                                          int(m.group(5)), int(m.group(7)), int(m.group(8)), int(m.group(9)))
        continue
    m = re.match(r'xhci legacy\s+at (\w+) bios-owned (\d) os-owned (\d) usblegctlsts (\w+)', s)
    if m:
        cur['legacy'] = (int(m.group(1), 16), int(m.group(2)), int(m.group(3)), int(m.group(4), 16))
        continue
    m = re.match(r'xhci port (\d+)\s+(\w{8})', s)
    if m:
        p = int(m.group(1))
        cur['regs'][cur['caplen'] + 0x400 + 0x10 * (p - 1)] = int(m.group(2), 16)
        continue
    if not s.startswith('xhci'):
        cur = None
assert len(xhcis) == 3
INVENTED_IDS = [0xCF, 0xD0, 0xD2]           # P-016: the extended capabilities past 16
for x in xhcis:
    ext = list(x['ext'])
    last = ext[-1][0]
    for n in range(x['more']):
        ext.append((last + 0x40 * (n + 1), INVENTED_IDS[n]))
    for n, (o, i) in enumerate(ext):
        nxt = (ext[n + 1][0] - o) // 4 if n + 1 < len(ext) else 0
        assert nxt < 256, (hex(o), nxt)
        d0 = i | (nxt << 8)
        if i == 2:
            maj, mnr, name, lo, cnt, psic, slot = x['proto'][o]
            d0 |= (maj << 24) | (mnr << 16)
            x['regs'][o + 4] = name
            x['regs'][o + 8] = (psic << 28) | (cnt << 8) | lo
            x['regs'][o + 12] = slot
        if i == 1:
            at, bios, osown, ctl = x['legacy']
            assert at == o
            d0 |= (bios << 16) | (osown << 24)
            x['regs'][o + 4] = ctl
        x['regs'][o] = d0
    x['ninv'] = x['more']

# --- write ----------------------------------------------------------------------------
L = ['// SPDX-License-Identifier: GPL-3.0-only',
     '// src/morgana-g815-pci.kr -- GENERATED by scripts/g815-pci.sh; do not edit.',
     '//',
     "// The laptop's PCI functions (Windows' list, the firmware's BDFs from boot 5)",
     "// and the xHCI registers boot 5's +diag scout printed, for --machine=g815.",
     '// The RTL8125 at 82:00.0 is the --rtl8125 model, placed there. Bus numbers',
     '// below 0x80 but 0 and 0x17 are PROVISIONAL(P-014); every header field the',
     "// report does not print is PROVISIONAL(P-015); the xHCIs' extended",
     '// capabilities past the sixteen the report lists, PROVISIONAL(P-016).',
     '',
     'static uint64 XE_G815_NPCI = %d' % len(headers),
     'fn xe_g815_pci_init() {',
     '    xe_q35_npci = XE_G815_NPCI']
for n, (key, h, named) in enumerate(headers):
    L.append('    xe_q35_pci_bdf[%d] = 0x%x' % (n, key))
    for o in range(0, 256, 64):
        if h[o:o + 64] != bytes(64):
            L.append('    xe_hexput(xe_q35_pci + %d, "%s")' % (n * 256 + o, h[o:o + 64].hex()))
L.append('}')
L.append('')
L.append('// The xHCIs: base, then (offset, value) pairs, read-only.')
L.append('static uint64 XE_G815_NXHCI = 3')
L.append('static u64[3] xe_g815_xhci_bar')
L.append('static u64[3] xe_g815_xhci_n')
nmax = max(len(x['regs']) for x in xhcis)
L.append('static u64[%d] xe_g815_xhci_off' % (3 * nmax))
L.append('static u64[%d] xe_g815_xhci_val' % (3 * nmax))
L.append('static uint64 XE_G815_XHCI_MAX = %d' % nmax)
L.append('fn xe_g815_xhci_init() {')
for c, x in enumerate(xhcis):
    L.append('    xe_g815_xhci_bar[%d] = 0x%x' % (c, x['bar']))
    L.append('    xe_g815_xhci_n[%d] = %d' % (c, len(x['regs'])))
    for n, (o, v) in enumerate(sorted(x['regs'].items())):
        L.append('    xe_g815_xhci_off[%d] = 0x%x  xe_g815_xhci_val[%d] = 0x%x' % (c * nmax + n, o, c * nmax + n, v))
L.append('}')
open(out, 'w').write('\n'.join(L) + '\n')
PY
