#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Fetch, read-only, what --machine=g815 takes from the laptop itself:
#
#   scripts/g815-fetch.sh OUTDIR
#
# Over `ssh laptop` (Windows 11; the user allowed it for g815 facts on
# 2026-11-13), one PowerShell script runs from the command line
# (-EncodedCommand) -- nothing is written on the laptop. It reads:
#
#   OUTDIR/acpi/SIG.bin   the ACPI tables the kernel reads -- FACP APIC HPET
#                         DMAR MCFG DSDT SSDT -- through GetSystemFirmwareTable,
#                         the firmware's own bytes. Windows hands out ONE table
#                         per signature, so one SSDT of the 29 (the rest are
#                         provisional; see docs/g815-provisional.md). Nothing
#                         else is fetched: MSDM holds the Windows licence key,
#                         and the kernel reads none of the others.
#   OUTDIR/pnp.txt        the PCI functions Windows sees, one line each:
#                         bb:dd.f ven:dev subsys rev class name. Windows
#                         numbers the buses behind the USB4 switch its own way
#                         (8086:5782 is 06:00.0 here, 17:00.0 in the firmware's
#                         numbering the boot reports use), so bus numbers below
#                         0x80 other than 0 are Windows', not the firmware's.
#   OUTDIR/bios.txt       the BIOS version and date.
#
# IDENTIFIERS NEVER LEAVE THE LAPTOP. The script reads the SMBIOS serial
# numbers and the system UUID in the same process and refuses (REFUSED) any
# table holding one -- as ASCII, as UTF-16LE, or as the UUID's raw bytes in
# either byte order. Exit 0 when every table came and none was refused.
set -u
OUT="${1:?usage: $0 OUTDIR}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT/acpi" || exit 2
ENC="$(iconv -f utf-8 -t utf-16le "$DIR/scripts/g815-fetch.ps1" | base64 -w0)" || exit 2
timeout 300 ssh -o BatchMode=yes laptop "powershell -NoProfile -NonInteractive -EncodedCommand $ENC" \
    2>/dev/null > "$OUT/raw.txt" || { echo "g815-fetch: ssh laptop failed" >&2; exit 1; }
python3 -I - "$OUT" <<'PY'
import base64, re, sys
out = sys.argv[1]
pnp, bad, got, nids = [], 0, set(), 0
for l in open(out + '/raw.txt', encoding='utf-8', errors='replace'):
    l = l.rstrip('\r\n')
    if l.startswith('IDS '):
        nids = int(l.split()[1])
    elif l.startswith('BIOS '):
        open(out + '/bios.txt', 'w').write(l[5:] + '\n')
    elif l.startswith('TABLE '):
        _, sig, n, b = l.split(' ', 3)
        d = base64.b64decode(b)
        if len(d) != int(n) or sum(d) & 0xff:
            print('g815-fetch: %s arrived damaged' % sig, file=sys.stderr); bad = 1; continue
        open('%s/acpi/%s.bin' % (out, sig), 'wb').write(d); got.add(sig)
    elif l.startswith(('REFUSED ', 'MISSING ')):
        print('g815-fetch: ' + l, file=sys.stderr); bad = 1
    elif l.startswith('PNP|'):
        _, loc, hw, name = l.split('|', 3)
        m = re.match(r'PCI bus (\d+), device (\d+), function (\d+)', loc)
        full = [x for x in hw.split(';') if re.search(r'VEN_\w{4}&DEV_\w{4}&SUBSYS_\w{8}&REV_', x)]
        if not m or not full:
            print('g815-fetch: unparsed PCI entry: ' + loc, file=sys.stderr); bad = 1; continue
        v = re.search(r'VEN_(\w{4})&DEV_(\w{4})&SUBSYS_(\w{8})&REV_(\w{2})', full[0]).groups()
        cc = [c.group(1) for c in (re.search(r'CC_(\w{6})', x) for x in hw.split(';')) if c]
        pnp.append('%02x:%02x.%x %s:%s subsys %s rev %s class %s  %s' % (
            int(m.group(1)), int(m.group(2)), int(m.group(3)), v[0].lower(), v[1].lower(),
            v[2].lower(), v[3].lower(), cc[0].lower() if cc else '?', name.strip()))
open(out + '/pnp.txt', 'w').write('\n'.join(sorted(pnp)) + '\n')
if nids < 1:
    print('g815-fetch: no SMBIOS serial or UUID was found to screen against: the identifier check proves nothing', file=sys.stderr); bad = 1
want = {'FACP', 'APIC', 'HPET', 'DMAR', 'MCFG', 'DSDT', 'SSDT'}
if got != want:
    print('g815-fetch: tables missing: %s' % ' '.join(sorted(want - got)), file=sys.stderr); bad = 1
sys.exit(bad)
PY
rc=$?
rm -f "$OUT/raw.txt"
exit $rc
