#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compare two framebuffers pixel for pixel outside a mask.

    fb-compare.py A B MASK [WIDTH HEIGHT]
    fb-compare.py --self-test MASK

A and B are each a binary PPM (P6, RGB -- QEMU's screendump) or a raw
framebuffer of WIDTH x HEIGHT pixels, 4 bytes each, B G R x (morgana-x86's
--fb under --gop); a raw one needs WIDTH and HEIGHT (default 1280 800). MASK
lists rectangles "x0 y0 x1 y1 why" (exclusive ends; '#' starts a comment)
whose pixels are not compared: they hold measured numbers.

Exit 0 when every pixel outside the mask agrees, 1 when one does not (the
first differing pixels are printed), 2 on bad input.

--self-test proves the mask hides what it must and only that: a synthetic
frame and a copy changed INSIDE each rectangle compare equal; copies changed
one pixel OUTSIDE the rectangles -- beside each one, and at the facts drawn
next to the measured numbers (the "fb WC" verdict, "up", the pointer, "net",
the window's labels and its RAM line) -- each compare different; every
measured number's place is inside a rectangle; and the mask is not empty.
"""
import sys

def load_mask(path):
    rects = []
    for line in open(path):
        line = line.split('#', 1)[0].split()
        if not line:
            continue
        x0, y0, x1, y1 = (int(v) for v in line[:4])
        if not (x0 < x1 and y0 < y1):
            raise ValueError('empty rectangle %r' % line)
        rects.append((x0, y0, x1, y1))
    return rects

def load_fb(path, w, h):
    b = open(path, 'rb').read()
    # A raw framebuffer is told by its size, not its first bytes (a picture
    # whose first pixels spell "P6" is still raw).
    if len(b) != w * h * 4 and b[:2] == b'P6':
        parts, i, n = [], 2, len(b)
        while len(parts) < 3:
            while i < n and b[i:i + 1].isspace():
                i += 1
            if i >= n:
                raise ValueError('%s: PPM header cut short' % path)
            if b[i:i + 1] == b'#':
                while i < n and b[i:i + 1] != b'\n':
                    i += 1
                continue
            j = i
            while j < n and not b[j:j + 1].isspace():
                j += 1
            if j >= n:
                raise ValueError('%s: PPM header cut short' % path)
            parts.append(int(b[i:j]))
            i = j
        pw, ph, mx = parts
        if mx != 255:
            raise ValueError('%s: maxval %d, want 255' % (path, mx))
        data = b[i + 1:]
        if len(data) < pw * ph * 3:
            raise ValueError('%s: short PPM' % path)
        return pw, ph, [tuple(data[k:k + 3]) for k in range(0, pw * ph * 3, 3)]
    if len(b) != w * h * 4:
        raise ValueError('%s: %d bytes, not a %dx%d framebuffer of 4-byte pixels' % (path, len(b), w, h))
    return w, h, [(b[k + 2], b[k + 1], b[k]) for k in range(0, w * h * 4, 4)]

def masked(rects, x, y):
    return any(x0 <= x < x1 and y0 <= y < y1 for x0, y0, x1, y1 in rects)

def compare(a, b, rects, out=True):
    aw, ah, ap = a
    bw, bh, bp = b
    if (aw, ah) != (bw, bh):
        if out:
            print('sizes differ: %dx%d against %dx%d' % (aw, ah, bw, bh))
        return False
    bad = []
    for y in range(ah):
        row = y * aw
        for x in range(aw):
            if ap[row + x] != bp[row + x] and not masked(rects, x, y):
                bad.append((x, y))
    if bad and out:
        print('%d pixels differ outside the mask; the first:' % len(bad))
        for x, y in bad[:8]:
            print('  (%d,%d) %s against %s' % (x, y, ap[y * aw + x], bp[y * aw + x]))
    return not bad

# Where ApexRift draws the measured numbers of its first desktop frame (inside
# a glyph cell of each value), and the facts printed right before them: the
# mask must hide every first and none of the second.
MEASURED = [(930, 10), (1218, 10), (1143, 113), (1143, 133)]   # frame ms, uptime, sysmon uptime, ticks
FACTS = [(900, 10), (1200, 10), (1020, 10), (1120, 10), (1139, 113), (1139, 133), (1150, 153)]  # "WC", "up", pointer, "net", the labels, RAM

def self_test(rects):
    w, h = 1280, 800
    if not rects:
        print('self-test: the mask is empty'); return False
    base = [((x * 7) & 255, (y * 3) & 255, (x ^ y) & 255) for y in range(h) for x in range(w)]
    def changed(points):
        p = list(base)
        for x, y in points:
            r, g, bb = p[y * w + x]
            p[y * w + x] = (r ^ 0xFF, g, bb)
        return (w, h, p)
    ok = True
    inside = [(x0, y0) for x0, y0, x1, y1 in rects] + [(x1 - 1, y1 - 1) for x0, y0, x1, y1 in rects]
    if not compare((w, h, base), changed(inside), rects, out=False):
        print('self-test: a change inside the mask was reported'); ok = False
    outside = []
    for x0, y0, x1, y1 in rects:
        outside += [(x0 - 1, y0), (x1, y0), (x0, y0 - 1), (x0, y1)]
    outside += FACTS
    for pt in outside:
        if masked(rects, *pt):
            print('self-test: %r is inside the mask and must not be' % (pt,)); ok = False
        elif compare((w, h, base), changed([pt]), rects, out=False):
            print('self-test: a change at %r was not reported' % (pt,)); ok = False
    for pt in MEASURED:
        if not masked(rects, *pt):
            print('self-test: the measured number at %r is not masked' % (pt,)); ok = False
    return ok

def main(argv):
    try:
        if len(argv) == 3 and argv[1] == '--self-test':
            return 0 if self_test(load_mask(argv[2])) else 1
        if len(argv) not in (4, 6):
            print(__doc__.strip(), file=sys.stderr)
            return 2
        w, h = (int(argv[4]), int(argv[5])) if len(argv) == 6 else (1280, 800)
        rects = load_mask(argv[3])
        a, b = load_fb(argv[1], w, h), load_fb(argv[2], w, h)
    except (OSError, ValueError) as e:
        print('fb-compare: %s' % e, file=sys.stderr)
        return 2
    return 0 if compare(a, b, rects) else 1

if __name__ == '__main__':
    sys.exit(main(sys.argv))
