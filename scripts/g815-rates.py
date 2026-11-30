#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Hold a REPORT.TXT's MEASURED fields to the laptop's own rates.

    g815-rates.py REPORT
    g815-rates.py --self-test BOOT5-REPORT      (boot 5 passes; each field tampered fails)

scripts/g815-report-exceptions.txt forgives the digits of the measured fields
(timer reads, the TSC's measured rates), so this bounds what those digits may
say -- the laptop's measurements (boot 5) within their own measurement error:

  tsc           the TSC rate within 0.1 % of 3.072 GHz (boot 5: 3072909920)
  pmtmr says    the TSC by the PM timer, within 0.1 % of the TSC line's
  hpet says     the TSC by the HPET, within 0.1 % of boot 5's ratio
                3125935138 / 3072909920 -- the HPET's 1.70 % slowness
  apic timer    counts across 1 ms within 1 % of 19200 (38.4 MHz / 2; boot 5: 19310)
  pmtmr         counts across 1 ms within 1 % of 3580 (3.579545 MHz; boot 5: 3600)

Exit 0 when every one holds (boot 5's own report does), 1 naming each that
does not, 2 when a line is missing.
"""
import re, sys

def main(path):
    rep = open(path, encoding='latin-1').read().replace('\r', '')
    def get(rx):
        m = re.search(rx, rep, re.M)
        if not m:
            print('g815-rates: no line matching %s' % rx)
            sys.exit(2)
        return [int(g) for g in m.groups()]
    tsc, pm, hp = get(r'^  tsc +(\d+) Hz across a 50 ms Stall   pmtmr says (\d+)   hpet says (\d+)$')
    a0, a1 = get(r'^  apic timer +cur (\d+) -> (\d+) across 1 ms Stall$')
    p0, p1, pd = get(r'^  pmtmr +(\d+) -> (\d+) \(\+(\d+)\) across 1 ms Stall$')
    bad = []
    def near(name, got, want, tol):
        if abs(got / want - 1) > tol:
            bad.append('%s: %s, want %s within %.1f %%' % (name, got, want, tol * 100))
    near('tsc', tsc, 3072000000, 0.001)
    near('pmtmr says / tsc', pm / tsc, 1.0, 0.001)
    near('hpet says / tsc', hp / tsc, 3125935138 / 3072909920, 0.001)
    near('apic timer counts in 1 ms', a0 - a1, 19200, 0.01)
    near('pmtmr counts in 1 ms', pd, 3580, 0.01)
    for b in bad:
        print(b)
    return 1 if bad else 0

def self_test(boot5):
    import tempfile, os
    rep = open(boot5, encoding='latin-1').read().replace('\r', '')
    cases = [('boot 5 itself', rep, 0),
             ('the TSC 1 % fast', rep.replace('tsc           3072909920 Hz', 'tsc           3103638000 Hz'), 1),
             ('the PM timer disagreeing with the TSC', rep.replace('pmtmr says 3072553698', 'pmtmr says 3042553698'), 1),
             ('the HPET at its 19.2 MHz label', rep.replace('hpet says 3125935138', 'hpet says 3072909920'), 1),
             ('the APIC timer at 1 GHz', rep.replace('cur 4076765211 -> 4076745901', 'cur 4076765211 -> 4075765211'), 1),
             ('the PM timer 3 % slow', rep.replace('(+3600)', '(+3470)'), 1)]
    bad = 0
    for name, text, want in cases:
        f = tempfile.NamedTemporaryFile('w', delete=False, suffix='.txt')
        f.write(text); f.close()
        import io, contextlib
        with contextlib.redirect_stdout(io.StringIO()):
            got = main(f.name)
        os.unlink(f.name)
        ok = got == want and (want == 0 or text != rep)
        bad += not ok
        print('%s %s (exit %d, want %d)' % ('ok  ' if ok else 'FAIL', name, got, want))
    print('%d/%d cases' % (len(cases) - bad, len(cases)))
    return 1 if bad else 0

if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--self-test':
        sys.exit(self_test(sys.argv[2]))
    if len(sys.argv) != 2:
        print(__doc__.strip().split('\n\n')[1], file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
