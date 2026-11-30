#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run one multiboot image -- a stage of the reference xHCI driver
# (tests/guest/x86/xhci-ref/) -- under QEMU's qemu-xhci + usb-kbd AND under
# morgana-x86 --xhci, typing the same keys at both, and compare the
# transcripts through scripts/report-diff.py: only what
# scripts/xhci-qemu-exceptions.txt declares may differ.
#
#   scripts/xhci-vs-qemu.sh IMAGE KEYS [--qemu-only]
#
# KEYS: one key or chord per line, QMP qcodes separated by spaces (`shift h`).
# Under QEMU each line is one QMP send-key (hold-time 20 ms), sent once the
# guest says `kbd polling`, and the next only after the guest has printed the
# previous one's `key` line -- so the harness never races the guest or the
# HID queue. Under morgana-x86 the same file goes to --usb-keys=. /dev/null
# types nothing.
#
# THE KEYBOARD IS FULL SPEED (usb_version=1): MPS0 8, the laptop keyboard's
# class of device; QEMU's default is high speed (D1 §5.2 measured that).
#
# --qemu-only: run QEMU alone and leave its transcript at $XHCI_OUT (exit 0
# when QEMU reached power-off) -- for the stages the model does not have yet.
#
# Exit 0 IDENTICAL (or --qemu-only ran); 1 a difference; 2 usage.
set -u
IMG="${1:-}"; KEYS="${2:-}"; MODE="${3:-}"
[ -n "$IMG" ] && [ -r "$IMG" ] && [ -n "$KEYS" ] && [ -r "$KEYS" ] || { echo "usage: $0 IMAGE KEYS [--qemu-only]" >&2; exit 2; }
DIR="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"
QPID=""
trap '[ -n "$QPID" ] && kill "$QPID" 2>/dev/null; rm -rf "$W"' EXIT INT TERM

: > "$W/qemu.raw"
qemu-system-x86_64 -no-reboot -m 512 -nic none -cpu qemu64 -display none \
    -serial "file:$W/qemu.raw" -device qemu-xhci,id=x -device usb-kbd,bus=x.0,usb_version=1 \
    -qmp "unix:$W/qmp,server=on,wait=off" -kernel "$IMG" >"$W/qemu.err" 2>&1 &
QPID=$!

python3 -I - "$W/qmp" "$W/qemu.raw" "$KEYS" "$QPID" <<'PY'
import json, os, socket, sys, time
qmp, out, keys, pid = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
def alive():
    try: os.kill(pid, 0); return True
    except OSError: return False
def text():
    with open(out, 'rb') as f: return f.read().decode('latin-1').replace('\r', '')
lines = [l.split() for l in open(keys) if l.strip()]
t = time.time()
while not os.path.exists(qmp) and time.time() - t < 10: time.sleep(0.05)
s = socket.socket(socket.AF_UNIX); s.connect(qmp)
f = s.makefile('rw')
f.readline()
f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
if lines:
    t = time.time()
    while 'kbd polling\n' not in text():
        if not alive() or time.time() - t > 60: sys.exit("xhci-vs-qemu: the guest never said `kbd polling`")
        time.sleep(0.02)
    for i, chord in enumerate(lines):
        f.write(json.dumps({"execute": "send-key", "arguments": {
            "keys": [{"type": "qcode", "data": k} for k in chord], "hold-time": 20}}) + "\n")
        f.flush(); f.readline()
        t = time.time()
        while text().count('\nkey ') < i + 1:
            if not alive() or time.time() - t > 10: sys.exit("xhci-vs-qemu: key %d (%s) never arrived" % (i + 1, ' '.join(chord)))
            time.sleep(0.02)
t = time.time()
while alive() and time.time() - t < 120: time.sleep(0.05)
PY
PYOK=$?
if kill -0 "$QPID" 2>/dev/null; then kill "$QPID"; echo "xhci-vs-qemu: QEMU did not power off" >&2; wait "$QPID" 2>/dev/null; QPID=""; exit 1; fi
wait "$QPID" 2>/dev/null; QPID=""
tr -d '\r' < "$W/qemu.raw" > "$W/qemu.out"
[ "$PYOK" -eq 0 ] || { tail -5 "$W/qemu.out" >&2; exit 1; }

if [ "$MODE" = --qemu-only ]; then
    cp "$W/qemu.out" "${XHCI_OUT:?--qemu-only needs XHCI_OUT}"
    exit 0
fi

XE="${XE:-$DIR/build/x86/morgana-x86}"
[ -x "$XE" ] || { echo "xhci-vs-qemu: no morgana-x86 at $XE (set XE)" >&2; exit 2; }
KF=()
[ -s "$KEYS" ] && KF=(--usb-keys="$KEYS")
timeout 120 "$XE" --xhci "${KF[@]}" "$IMG" 0x400000 2000000000 </dev/null 2>"$W/emu.err" | tr -d '\r' > "$W/emu.out"
[ -n "${XHCI_OUT:-}" ] && { cp "$W/qemu.out" "$XHCI_OUT.qemu"; cp "$W/emu.out" "$XHCI_OUT.emu"; cp "$W/emu.err" "$XHCI_OUT.err"; }
if python3 -I "$DIR/scripts/report-diff.py" "$W/qemu.out" "$W/emu.out" "$DIR/scripts/xhci-qemu-exceptions.txt" >"$W/diff" 2>&1; then
    echo "IDENTICAL: $(wc -l < "$W/qemu.out") lines (outside $(grep -c '^[a-z]' "$DIR/scripts/xhci-qemu-exceptions.txt") declared exceptions)"
    exit 0
fi
echo "DIFFER -- qemu, then morgana-x86:"
head -30 "$W/diff"
echo "--- morgana-x86 said, on stderr:"; tail -2 "$W/emu.err"
exit 1
