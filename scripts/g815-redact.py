#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# scripts/g815-redact.py IN OUT -- a +diag REPORT.TXT with the laptop's DSDT
# bytes replaced by their digests.
#
# The +diag report hex-dumps the DSDT around the touchpad's HID string (the
# rows after "acpi hid ... in DSDT"). Those bytes are ASUS's firmware, which
# this repository does not carry, so boot 5's reference report holds each row
# as its offset and the SHA-256 of its bytes (first 16 hex digits), and every
# report morgana-x86 writes is redacted the same way before it is compared: a
# byte that differs still fails, and no AML is published. Every other line is
# copied unchanged. Exit 0 written; 1 IN unreadable; 2 usage.
import hashlib, re, sys

ROW = re.compile(r'^(    \+[0-9a-f]+)((?: [0-9a-f]{2})+)$')

def redact(lines):
    out, dump = [], False
    for l in lines:
        m = ROW.match(l)
        if dump and m:
            b = bytes.fromhex(m.group(2).replace(' ', ''))
            out.append('%s sha256 %s (%d bytes of the laptop\'s DSDT, not published)'
                       % (m.group(1), hashlib.sha256(b).hexdigest()[:16], len(b)))
            continue
        dump = bool(re.match(r'^  acpi hid .* in DSDT ', l)) or (dump and bool(m))
        out.append(l)
    return out

if __name__ == '__main__':
    if len(sys.argv) != 3:
        print('usage: g815-redact.py IN OUT', file=sys.stderr); sys.exit(2)
    try:
        text = open(sys.argv[1], encoding='latin-1').read()
    except OSError as e:
        print('g815-redact: %s: %s' % (sys.argv[1], e.strerror), file=sys.stderr); sys.exit(1)
    end = '\n' if text.endswith('\n') else ''
    open(sys.argv[2], 'w', encoding='latin-1').write('\n'.join(redact(text.split('\n')[:-1] if end else text.split('\n'))) + end)
