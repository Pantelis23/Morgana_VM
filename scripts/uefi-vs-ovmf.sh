#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run one UEFI application (an .efi, or an ESP directory holding
# EFI/BOOT/BOOTX64.EFI) under QEMU q35 + OVMF, and -- with MORGANA=1 -- under
# morgana-x86 --uefi too, and compare the transcripts.
#
#   scripts/uefi-vs-ovmf.sh <app.efi | ESPDIR> [out-prefix]
#
# THE REFERENCE MACHINE is the one ApexRift's UEFI rows run (run.sh): q35, 4 GiB,
# no NIC, no display, OVMF from the host's ovmf package (OVMF_CODE /
# OVMF_VARS override), TCG with the default qemu64. A fresh copy of the VARS
# store per run, so no run inherits another's boot entries.
#
# THE TRANSCRIPT STARTS AT THE APP'S FIRST LINE, named by CUT (a regex; default
# `^---$`, the sentinel every witness prints first; `^\[build\]` for the
# kernel). OVMF prints its own lines before the app runs, and those are not the
# machine. Serial goes to a FILE, not a pipe: a run killed by its timeout loses
# a piped transcript's tail.
#
# Input: UEFI_IN names a file typed at the guest, after UEFI_IN_DELAY seconds
# under QEMU (default 15: OVMF's boot) and at once under morgana-x86.
#
# KEEP=<path inside the ESP> (with an out-prefix): that file, as each machine
# left it on its copy of the ESP, is saved to <out>.ovmf.file and
# <out>.morgana.file (absent from either: not saved, so a comparison fails).
set -u
SRC="${1:?usage: $0 <app.efi | ESPDIR> [out-prefix]}"
OUT="${2:-}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
VARS="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"
CUT="${CUT:-^---\$}"
# GOP=1: the machine has a display -- QEMU's -vga std against morgana-x86's
# --gop (UEFI phase 3). Without it, -vga none and no --gop, as phases 1-2.
QVGA=none; XGOP=""
if [ "${GOP:-0}" = 1 ]; then QVGA=std; XGOP="--gop"; fi
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT INT TERM
# SCREEN=1 (with GOP=1 and UNTIL=TEXT): the screen as well. QEMU is given an
# HMP monitor; once its serial holds a line beginning with TEXT, a screendump
# is taken (<out>.ovmf.ppm) and QEMU quits. morgana-x86 runs with
# --until-serial=TEXT and --fb (<out>.morgana.fb, BGRx). The line is one the
# guest prints after drawing, and QEMU is stopped (HMP `stop`) the moment it
# shows -- but NOT at the same instruction: morgana-x86 stops on the line
# itself, QEMU's guest has run on for as long as the serial poll took, so
# QEMU's picture is the frame current then (ApexRift's desktop redraws at once
# and every second). They differ only where ApexRift prints measured numbers,
# which is what the frame mask hides.
QMON=(); XSCR=()
if [ "${SCREEN:-0}" = 1 ]; then
    [ "${GOP:-0}" = 1 ] && [ -n "${UNTIL:-}" ] || { echo "uefi-vs-ovmf: SCREEN=1 needs GOP=1 and UNTIL=" >&2; exit 2; }
    QMON=(-monitor "unix:$W/mon,server=on,wait=off")
    XSCR=(--until-serial="$UNTIL" --fb "$W/e.fb")
fi
if [ -d "$SRC" ]; then
    ESP="$SRC"
else
    ESP="$W/esp"
    mkdir -p "$ESP/EFI/BOOT"
    cp "$SRC" "$ESP/EFI/BOOT/BOOTX64.EFI" || exit 2
fi
cp "$VARS" "$W/vars.fd" || exit 2
# THE ESP IS A REAL FAT32 IMAGE (64 MiB, built from the directory with
# mtools), not QEMU's fat:rw directory emulation: that one writes a file the
# guest creates back to the host with the right size and nothing but zeros
# (measured, REPORT.TXT, 2026-11-11), and a laptop's ESP is a real FAT volume
# anyway. OVMF's memory map depends on the disk it boots from, so this image's
# shape is part of the fixed ESP the q35 data is measured for
# (scripts/q35-tables.sh runs through here).
command -v mformat >/dev/null && command -v mcopy >/dev/null || { echo "uefi-vs-ovmf: needs mtools (mformat, mcopy)" >&2; exit 2; }
# Every file goes in, dotfiles included, or the run stops here: an ESP that
# did not fit, or a copy that failed, would boot OVMF without some files and
# the difference would be blamed on the emulator.
XESZ="$(du -sb "$ESP" | cut -f1)"
if [ "$XESZ" -gt $((60 * 1024 * 1024)) ]; then
    echo "uefi-vs-ovmf: the ESP holds $XESZ bytes, more than the 64 MiB image takes" >&2; exit 2
fi
dd if=/dev/zero of="$W/esp.img" bs=1M count=64 status=none || exit 2
mformat -i "$W/esp.img" -F :: || exit 2
( cd "$ESP" && for f in * .[!.]* ..?*; do
      [ -e "$f" ] || continue
      mcopy -s -i "$W/esp.img" "$f" ::/ || exit 2
  done ) || { echo "uefi-vs-ovmf: could not copy the ESP into the FAT image" >&2; exit 2; }
# INPUT through a FIFO the serial chardev reads (input-path=), written after
# UEFI_IN_DELAY seconds: QEMU's `-serial file:` takes no input, and a regular
# input file would be read at power-on, before the UART can hold it.
mkfifo "$W/in.fifo"
( if [ -n "${UEFI_IN:-}" ]; then sleep "${UEFI_IN_DELAY:-15}"; cat "$UEFI_IN"; fi
  exec sleep "${QEMU_SECS:-90}" ) > "$W/in.fifo" &
FEEDER=$!
timeout "${QEMU_SECS:-90}" qemu-system-x86_64 \
    -M q35 -m 4096 -nic none -vga "$QVGA" -display none "${QMON[@]}" \
    -chardev "file,id=s0,path=$W/q.raw,input-path=$W/in.fifo" -serial chardev:s0 \
    -drive "if=pflash,format=raw,unit=0,readonly=on,file=$CODE" \
    -drive "if=pflash,format=raw,unit=1,file=$W/vars.fd" \
    -drive "format=raw,file=$W/esp.img" </dev/null >/dev/null 2>&1 &
QPID=$!
if [ "${SCREEN:-0}" = 1 ]; then
    # wait for the line, then the screendump, then quit
    python3 -I - "$W" "$UNTIL" "${QEMU_SECS:-90}" <<'PY'
import os, socket, sys, time
w, until, secs = sys.argv[1], sys.argv[2].encode(), float(sys.argv[3])
end = time.time() + secs
def seen():
    try:
        return any(l.startswith(until) for l in open(w + '/q.raw', 'rb').read().replace(b'\r', b'').split(b'\n')[:-1])
    except OSError:
        return False
while time.time() < end and not seen():
    time.sleep(0.2)
if not seen():
    sys.exit(0)
s = socket.socket(socket.AF_UNIX)
s.connect(w + '/mon')
s.settimeout(30)
def prompt():
    # until the monitor's prompt: the command before it has finished
    got = b''
    while not got.rstrip().endswith(b'(qemu)'):
        chunk = s.recv(4096)
        if not chunk:
            raise SystemExit('the QEMU monitor closed')
        got += chunk
prompt()
s.sendall(b'stop\n')
prompt()
s.sendall(b'screendump ' + w.encode() + b'/q.ppm\n')
prompt()
s.sendall(b'quit\n')
time.sleep(0.5)
PY
fi
wait "$QPID" 2>/dev/null
kill "$FEEDER" 2>/dev/null; wait "$FEEDER" 2>/dev/null
tr -d '\r' < "$W/q.raw" | sed -n "/$CUT/,\$p" > "$W/q.out"
if [ -n "$OUT" ]; then
    cp "$W/q.out" "$OUT.ovmf"
    rm -f "$OUT.ovmf.ppm" "$OUT.morgana.fb"
    [ -f "$W/q.ppm" ] && cp "$W/q.ppm" "$OUT.ovmf.ppm"
    rm -f "$OUT.ovmf.file" "$OUT.morgana.file"
    # out of the FAT image (FAT is case-insensitive; mcopy finds it so)
    if [ -n "${KEEP:-}" ]; then mcopy -n -i "$W/esp.img" "::/$KEEP" "$OUT.ovmf.file" 2>/dev/null || rm -f "$OUT.ovmf.file"; fi
fi
if [ "${MORGANA:-0}" != 1 ]; then cat "$W/q.out"; exit 0; fi
. "$DIR/scripts/krc.sh" || exit 1
XE="${XE:-$W/morgana-x86}"
[ -x "$XE" ] || "$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/src/morgana-x86.kr" -o "$XE" || exit 1
cp -r "$ESP" "$W/eesp"
EIN=/dev/null
[ -n "${UEFI_IN:-}" ] && EIN="$UEFI_IN"
timeout "${EMU_SECS:-300}" "$XE" $XGOP "${XSCR[@]}" --uefi="$W/eesp" "${STEPS:-2000000000}" < "$EIN" 2>"$W/e.err" \
    | tr -d '\r' | sed -n "/$CUT/,\$p" > "$W/e.out"
if [ -n "$OUT" ]; then
    cp "$W/e.out" "$OUT.morgana"; cp "$W/e.err" "$OUT.err"
    [ -f "$W/e.fb" ] && cp "$W/e.fb" "$OUT.morgana.fb"
    if [ -n "${KEEP:-}" ] && [ -f "$W/eesp/$KEEP" ]; then cp "$W/eesp/$KEEP" "$OUT.morgana.file"; fi
fi
if cmp -s "$W/q.out" "$W/e.out" && [ -s "$W/q.out" ]; then
    echo "IDENTICAL: $(wc -l < "$W/q.out") lines"
    exit 0
fi
echo "DIFFER -- OVMF on the left, morgana-x86 on the right:"
diff "$W/q.out" "$W/e.out" | head -40
tail -1 "$W/e.err"
exit 1
