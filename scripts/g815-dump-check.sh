#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Hold tools/g815-dump/dump.kr to its "never" list (the user's conditions):
#
#   scripts/g815-dump-check.sh [SOURCE]
#
# With comments stripped, the source may contain no I/O port write (outb,
# outw, outl, an `out` instruction), no MSR write (wrmsr), no Runtime Services
# table (st_rt: SetVariable and friends), no ExitBootServices (BootServices
# + 232), and none of the COM1 printers tests/guest/x86/uefi.kr offers (wr,
# wrs, wrd, wrhex, line, lineh: writes to port 0x3F8, which the laptop does not
# have), and no raw-byte asm (whose instruction this cannot read). test.sh
# backs it at run time: under --machine=g815 --devlog every port write, MSR
# write and read behind a BAR is logged, and the dump app's run has none.
# The user's two exceptions are held the same way. 80:14.0's capability space:
# the BAR (XBAR) is read only inside xhci_cap_read, which keeps its bound
# (cap_ok) and its floor (nothing between CAPLENGTH and the end of the
# operational, runtime and doorbell registers, whatever the capabilities'
# pointers say); elsewhere XBAR is only assigned and tested. The keyboard's report
# descriptors: UsbControlTransfer (the protocol's first member, load64(io)) is
# called only from usb_getdesc, which keeps its GET_DESCRIPTOR guard (0x80 or
# 0x81, bRequest 6); and no USB I/O member is reached but UsbGetDeviceDescriptor
# (io + 48) and UsbGetInterfaceDescriptor (io + 64) -- never UsbPortReset (io + 96).
# Exit 0 clean; 1 naming each hit.
set -u
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)/tools/g815-dump/dump.kr}"
python3 -I - "$SRC" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
code = '\n'.join(l.split('//', 1)[0] for l in src.split('\n'))
bad = []
for name, rx in [('an I/O port write', r'\bout[bwl]\s*\('), ('an out instruction', r'"\s*out[sbwd]?\s'),
                 ('an MSR write', r'\bwrmsr\b'), ('a Runtime Service', r'\bst_rt\s*\('),
                 ('ExitBootServices', r'\+\s*232\s*\)'),
                 ('a raw-byte asm string (its instruction cannot be checked)', r'asm\s*\{\s*"\s*0x'),
                 ('a COM1 printer', r'(?<![\w.])(wr|wrs|wrd|wrhex|wrhex2|wrbytes|line|lineh|power_off)\s*\(')]:
    for m in re.finditer(rx, code):
        bad.append('%s: line %d: %s' % (name, code[:m.start()].count('\n') + 1, code.split('\n')[code[:m.start()].count('\n')].strip()))
# the functions, by name
funcs = {}
for m in re.finditer(r'(?m)^fn (\w+)\([^)]*\)[^{]*\{', code):
    start = m.end()
    depth = 1
    i = start
    while i < len(code) and depth:
        if code[i] == '{': depth += 1
        elif code[i] == '}': depth -= 1
        i += 1
    funcs[m.group(1)] = code[start:i]
def lines_of(body):
    return [l.strip() for l in body.split('\n') if l.strip()]
for name, body in funcs.items():
    for l in lines_of(body):
        if 'XBAR' in l and name != 'xhci_cap_read' and not re.match(r'^(XBAR = |if XBAR == 0 )', l):
            bad.append('a use of 80:14.0\'s BAR outside xhci_cap_read: fn %s: %s' % (name, l))
        if re.search(r'load64\(io\)', l) and name != 'usb_getdesc':
            bad.append('UsbControlTransfer outside usb_getdesc: fn %s: %s' % (name, l))
        for off in re.findall(r'\bio \+ (\d+)', l):
            if off not in ('48', '64'):
                bad.append('a USB I/O member other than the device and interface descriptors (io + %s): fn %s: %s' % (off, name, l))
cr = funcs.get('xhci_cap_read', '')
if not re.search(r'if cap_ok\(off\) == 0 \{ return', cr):
    bad.append('xhci_cap_read does not keep its bound (if cap_ok(off) == 0 { return ...)')
if not re.search(r'if off >= XCAPLEN && off < XFLOOR \{ return', cr):
    bad.append('xhci_cap_read does not keep its floor (if off >= XCAPLEN && off < XFLOOR { return ...): the operational, runtime and doorbell registers')
ug = funcs.get('usb_getdesc', '')
if not re.search(r'if rt != 0x80 && rt != 0x81 \{ return', ug) or 'store8(UREQ + 1, 6)' not in ug:
    bad.append('usb_getdesc does not keep its GET_DESCRIPTOR guard (rt 0x80 or 0x81, bRequest 6)')
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
PY
