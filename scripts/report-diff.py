#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compare a REPORT.TXT with a reference line for line, forgiving only what an
exception file declares.

    report-diff.py REFERENCE CANDIDATE EXCEPTIONS... [--may EXCEPTIONS...] [--common]
    report-diff.py --check REFERENCE EXCEPTIONS...
    report-diff.py --self-test

EXCEPTIONS holds one entry per line ('#' lines and blank lines aside):

    CLASS<TAB>REGEX<TAB>REASON

REGEX must match (re.search) exactly ONE reference line, or the file is
malformed. CLASS is

  measured  REGEX names the measured fields with named groups, (?P<x>...).
            The candidate line must match REGEX too, and with the named
            groups cut out of both lines the rest must be equal: only the
            named fields may differ. (Masking a whole line's digits would
            hide the facts beside a measurement -- `lvt.timer 20005` next to
            `cur f2fe8146` -- so it is not offered.)
  line      the whole line may differ. REASON must argue it: at least 20
            characters.

An entry is USED when its reference line differs from the candidate's. An
unused entry is a failure: a list that forgives nothing is a list that has
gone stale, and it would forgive the next real difference unseen.

--may: the exception files after it list what MAY differ (a newer kernel's
build-dependent lines): their entries are checked as any others are, but one
that forgives nothing is not a failure.

--common (newer kernels): only lines whose KEY is in both files are compared.
A line's key is (block, label, occurrence): the label is the text before the
first run of two or more spaces once the indentation is stripped (else the
first word) -- for a memory-map line, `type N at ADDR` alone, so its page
count is compared, not keyed; the block is the BDF ("at bb:dd.f") of the
latest DEVICE line (nic, xhci, serial io, smbus), so `xhci port 4` of 80:14.0
pairs with `xhci port 4` of 80:14.0. A reference line the candidate does not
print fails unless an entry names it: what may be missing is declared, as
what may differ is. Entries whose line is not compared are not unused.

Two entries naming one reference line are malformed.

Exit 0: equal outside the exceptions. 1: a difference not forgiven, or an
unused entry (each printed). 2: usage, an unreadable file, a malformed entry.
"""
import difflib
import re
import sys

BDF = re.compile(r' at ([0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f])\b')
LABEL = re.compile(r'^(.*?\S)\s{2,}')


class Malformed(Exception):
    pass


def read_lines(path):
    with open(path, 'rb') as f:
        data = f.read().decode('latin-1')
    return data.replace('\r\n', '\n').split('\n')[:-1] if data.endswith('\n') \
        else data.replace('\r\n', '\n').split('\n')


def load_exceptions(paths, ref):
    entries = []
    may = False
    for path in paths:
        if path == '--may':
            may = True
            continue
        for n, raw in enumerate(read_lines(path), 1):
            if not raw.strip() or raw.startswith('#'):
                continue
            parts = raw.split('\t')
            where = '%s:%d' % (path, n)
            if len(parts) != 3:
                raise Malformed('%s: not CLASS<TAB>REGEX<TAB>REASON' % where)
            cls, rx, why = parts
            if cls not in ('measured', 'line'):
                raise Malformed('%s: unknown class %r' % (where, cls))
            try:
                pat = re.compile(rx)
            except re.error as e:
                raise Malformed('%s: bad regex: %s' % (where, e))
            if cls == 'measured' and not pat.groupindex:
                raise Malformed('%s: a measured entry names no field' % where)
            if cls == 'line' and len(why.strip()) < 20:
                raise Malformed('%s: a line entry must argue itself (20+ characters)' % where)
            hits = [i for i, l in enumerate(ref) if pat.search(l)]
            if len(hits) != 1:
                raise Malformed('%s: matches %d reference lines, not one' % (where, len(hits)))
            if any(e['line'] == hits[0] for e in entries):
                raise Malformed('%s: names reference line %d, which another entry names' % (where, hits[0] + 1))
            entries.append({'cls': cls, 'pat': pat, 'line': hits[0], 'where': where, 'used': False, 'may': may})
    return entries


def cut(pat, line):
    """The line with the named groups removed, or None if it does not match."""
    m = pat.search(line)
    if not m:
        return None
    spans = sorted(m.span(g) for g in pat.groupindex if m.span(g) != (-1, -1))
    out, at = [], 0
    for a, b in spans:
        out.append(line[at:a])
        out.append('\0')
        at = b
    out.append(line[at:])
    return ''.join(out)


def forgiven(e, r, c):
    if e['cls'] == 'line':
        return True
    a, b = cut(e['pat'], r), cut(e['pat'], c)
    return a is not None and a == b


DEVICE = ('nic', 'xhci', 'serial io', 'smbus')
def keys(lines):
    out, block, seen = [], '-', {}
    for l in lines:
        s = l.strip()
        lm = LABEL.match(s)
        label = lm.group(1) if lm else (s.split()[0] if s else '')
        if s.startswith('type ') and len(s.split()) >= 4:
            label = ' '.join(s.split()[:4])
        m = BDF.search(l)
        if m and label in DEVICE:
            block = m.group(1)
        k = (block, label)
        seen[k] = seen.get(k, 0) + 1
        out.append((block, label, seen[k]))
    return out


def compare(ref, cand, entries, common=False):
    """Returns the list of complaint strings (empty: they match)."""
    by_line = {e['line']: e for e in entries}
    bad = []

    def pair(i, r, j, c):
        if r == c:
            return
        e = by_line.get(i)
        if e and forgiven(e, r, c):
            e['used'] = True
            return
        bad.append('ref:%d: %s\ngot:%d: %s' % (i + 1, r, j + 1, c))

    compared = set()
    if common:
        ck = {k: j for j, k in enumerate(keys(cand))}
        for i, k in enumerate(keys(ref)):
            if k in ck:
                compared.add(i)
                pair(i, ref[i], ck[k], cand[ck[k]])
    else:
        sm = difflib.SequenceMatcher(None, ref, cand, autojunk=False)
        for op, i1, i2, j1, j2 in sm.get_opcodes():
            if op == 'equal':
                compared.update(range(i1, i2))
                continue
            if op == 'replace' and i2 - i1 == j2 - j1:
                for d in range(i2 - i1):
                    compared.add(i1 + d)
                    pair(i1 + d, ref[i1 + d], j1 + d, cand[j1 + d])
                continue
            for i in range(i1, i2):
                bad.append('ref:%d: %s\ngot: (missing)' % (i + 1, ref[i]))
            for j in range(j1, j2):
                bad.append('ref: (absent)\ngot:%d: %s' % (j + 1, cand[j]))
    if common:
        named = {e['line'] for e in entries}
        for i, r in enumerate(ref):
            if i not in compared and i not in named:
                bad.append('ref:%d: %s\ngot: (not printed, and no entry declares it may not be)' % (i + 1, r))
    for e in entries:
        if not e['used'] and not e['may'] and e['line'] in compared:
            bad.append('unused exception: %s (reference line %d is equal: it forgives nothing)'
                       % (e['where'], e['line'] + 1))
    return bad


def run(ref_path, cand_path, exc_paths, common):
    ref, cand = read_lines(ref_path), read_lines(cand_path)
    entries = load_exceptions(exc_paths, ref)
    bad = compare(ref, cand, entries, common)
    for b in bad:
        print(b)
    return 1 if bad else 0


def self_test():
    import os
    import tempfile
    d = tempfile.mkdtemp()

    def w(name, text):
        p = os.path.join(d, name)
        with open(p, 'w') as f:
            f.write(text)
        return p

    REF = ('head, build 1\n'
           '  apic regs     ver 15 lvt.timer 20005 cur f2fe8146 div 0\n'
           '  tsc           3072909920 Hz across a 50 ms Stall\n'
           '  xhci          8086:7ec0 at 00:0d.0\n'
           '  xhci port 1   000002a0 ccs 0\n'
           '  xhci          8086:7f6e at 80:14.0\n'
           '  xhci port 1   00000603 ccs 1\n'
           '    type 4 at 0x0000000047a57000 pages 0x0000000000003341  <- stack\n'
           '  vtd unit      fc800000 gfx tes=1\n')
    EXC = ('measured\t^  apic regs .* cur (?P<cur>[0-9a-f]+) div\tthe count at the moment it was read\n'
           'measured\t^  tsc +(?P<hz>\\d+) Hz\tmeasured over a Stall\n')
    ref = w('ref', REF)
    exc = w('exc', EXC)
    cases = []

    def case(name, cand, want, excs=None, common=False):
        c = w('cand', cand)
        try:
            got = run(ref, c, excs or [exc], common)
        except Malformed:
            got = 2
        cases.append((name, got == want, got, want))

    sub = REF.replace
    both = sub('cur f2fe8146', 'cur 1234').replace('3072909920', '3072000000')
    case('identical: the excepted lines equal, so their entries forgive nothing', REF, 1)
    case('the measured fields differ', both, 0)
    case('a digit inside a measured field differs, the other entry unused', sub('cur f2fe8146', 'cur f2fe8147'), 1)
    case('a digit outside the fields on an excepted line',
         both.replace('lvt.timer 20005', 'lvt.timer 20006'), 1)
    case('a word on an excepted line', both.replace('Hz across', 'Hz before'), 1)
    case('a line with no entry', both.replace('ccs 0', 'ccs 1'), 1)
    case('a missing line', both.replace('  xhci port 1   000002a0 ccs 0\n', ''), 1)
    case('an extra line', both + 'extra\n', 1)
    case('no exceptions, identical', REF, 0, [w('none', '# nothing\n')])
    case('an entry matching two lines',
         REF, 2, [w('two', 'line\txhci port 1\tthe two ports, deliberately ambiguous here\n')])
    case('an entry matching no line', REF, 2, [w('zero', 'line\tnot there\tan entry that matches nothing at all\n')])
    case('a line entry without an argument', REF, 2, [w('short', 'line\t^head\tbecause\n')])
    case('a measured entry naming no field', REF, 2, [w('nofield', 'measured\t^head\tthe stamp\n')])
    case('--common: an extra labelled line in the candidate', both + '  netcon        up\n', 0, common=True)
    case('--common: a shared label whose value differs',
         both.replace('00000603 ccs 1', '000002a0 ccs 0'), 1, common=True)
    case('--common: repeated labels pair by block',
         both.replace('  xhci          8086:7ec0 at 00:0d.0\n  xhci port 1   000002a0 ccs 0\n', '')
             + '  xhci          8086:7ec0 at 00:0d.0\n  xhci port 1   000002a0 ccs 0\n', 0, common=True)
    case('--may: an entry that forgives nothing is not a failure', both, 0, [exc, '--may', w('may', 'measured\t^head, build (?P<n>\\d+)\tthe build stamp, a newer kernel\'s\n')])
    case('--may: its entries still forgive only their fields', both.replace('head, build 1', 'head, built 1'), 1, [exc, '--may', w('may', 'measured\t^head, build (?P<n>\\d+)\tthe build stamp, a newer kernel\'s\n')])
    case('--common: a one-line candidate fails (its unprinted lines are declared nowhere)', 'head, build 1\n', 1, common=True)
    case('--common: a memory-map line whose pages differ fails', both.replace('pages 0x0000000000003341', 'pages 0x0000000000003342'), 1, common=True)
    case('--common: a line the candidate does not print passes when an entry declares it',
         both.replace('  xhci port 1   000002a0 ccs 0\n', ''), 0,
         [exc, '--may', w('gone', 'line\t^  xhci port 1   000002a0\ta port this build does not list, declared absent\n')], common=True)
    case('two entries naming one reference line', REF, 2,
         [w('dup', 'measured\t^  tsc +(?P<hz>\\d+) Hz\tmeasured over a Stall\nmeasured\t^  tsc +(?P<a>\\d+)\tthe same line again\n')])
    case('--common: a later line naming a BDF that is not a device line does not re-block', both, 0, common=True)
    case('--common: a declared map line still pairs on its address, so pages outside its fields fail',
         both.replace('pages 0x0000000000003341', 'pages 0x0000000000003342'), 1,
         [exc, '--may', w('maymap', 'measured\t^    type 4 at 0x(?P<a>[0-9a-f]+) pages\tthe address may move\n')], common=True)
    case('--common: an excepted line the candidate lacks is not unused',
         both.replace('  tsc           3072000000 Hz across a 50 ms Stall\n', ''), 0, common=True)
    import shutil
    shutil.rmtree(d, ignore_errors=True)       # every run made its own directory
    bad = [c for c in cases if not c[1]]
    for name, ok, got, want in cases:
        print('%s %s (exit %d, want %d)' % ('ok  ' if ok else 'FAIL', name, got, want))
    print('%d/%d cases' % (len(cases) - len(bad), len(cases)))
    return 1 if bad else 0


def main(argv):
    try:
        if argv[1:] == ['--self-test']:
            return self_test()
        if len(argv) >= 4 and argv[1] == '--check':
            load_exceptions(argv[3:], read_lines(argv[2]))
            return 0
        args = [a for a in argv[1:] if a != '--common']
        if len(args) < 3:
            print(__doc__.strip().split('\n\n')[1], file=sys.stderr)
            return 2
        return run(args[0], args[1], args[2:], '--common' in argv[1:])
    except Malformed as e:
        print('report-diff: %s' % e, file=sys.stderr)
        return 2
    except OSError as e:
        print('report-diff: %s' % e, file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
