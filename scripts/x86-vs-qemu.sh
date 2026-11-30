#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run one x86_64 image under BOTH qemu-system-x86_64 and morgana-x86, and
# require the transcripts to be identical.
#
# THE COMPARISON IS THE TEST. morgana-x86 exists because QEMU cannot be seen
# inside, but that only helps if the emulator is right -- and an interpreter
# checked against assertions it ships with agrees with itself. QEMU is an
# implementation nobody here wrote, so a byte-identical transcript is evidence
# of a kind no self-check can produce.
#
# A DIFFERENCE IS A FAILURE OF morgana-x86 UNTIL PROVEN OTHERWISE. QEMU is the
# reference here, not a peer -- and every difference found so far has been the
# emulator's: a scratch register that did not answer, a divisor latch emitted as
# a character, an NX bit written into the wrong register.
#
# THE MACHINES MUST MATCH OR THE COMPARISON MEANS NOTHING. `-m 512` because the
# emulator gives its guest 512 MiB and ApexRift's `[mem]` line reports it, and
# `-nic none` because the emulator models an empty PCI bus. Getting either wrong
# produces a diff that says nothing about the interpreter.
#
# THE CPU IS QEMU'S DEFAULT `qemu64`, LOCAL APIC INCLUDED, because morgana-x86
# has one now. ApexRift's kernel then ticks from the APIC timer and prints the
# two rates it measured on its [clock] line; QEMU's change on every run, so
# both transcripts go through scripts/x86-clock-mask.sed, which replaces those
# two numbers and nothing else. MORGANA_NO_APIC=1 compares the old machine
# instead -- `-cpu qemu64,-apic` against `--no-apic`, the PIT path -- and
# unmasked. QEMU_CPU still overrides QEMU's side alone.
#
#   scripts/x86-vs-qemu.sh <image> [< script]
#
# The image is a multiboot kernel QEMU can `-kernel` and that was built for
# load address 0x400000 -- ApexRift's apexrift.img is the one this was built
# against. It may also come from $MORGANA_X86_KERNEL. Anything on stdin is typed at the guest --
# under QEMU with a leading newline to absorb its first-byte boot race, and
# without one for the emulator, which has no such race and drops nothing.
set -u
IMG="${1:-${MORGANA_X86_KERNEL:-}}"
[ -n "$IMG" ] || { echo "usage: $0 <kernel image> [< script]   (or set MORGANA_X86_KERNEL)" >&2; exit 2; }
[ -r "$IMG" ] || { echo "$0: no image at $IMG" >&2; exit 2; }
IMG="$(cd "$(dirname "$IMG")" && pwd)/$(basename "$IMG")"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
. "$DIR/scripts/krc.sh" || exit 1

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT INT TERM

"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/src/morgana-x86.kr" -o "$W/morgana-x86" || { echo "$0: morgana-x86 does not build" >&2; exit 1; }

# The script is read ONCE and replayed to both, so the two runs are given
# exactly the same input rather than whatever the terminal felt like doing
# twice.
cat > "$W/script.txt"

QCPU="qemu64"
EMU_APIC=""
if [ "${MORGANA_NO_APIC:-0}" = 1 ]; then QCPU="qemu64,-apic"; EMU_APIC="--no-apic"; fi
MASK="$DIR/scripts/x86-clock-mask.sed"
[ "${MORGANA_NO_APIC:-0}" = 1 ] && MASK=/dev/null

# A virtio-blk disk, when asked for. QEMU's `-drive if=virtio` is the transitional
# device src/morgana-x86.kr models at 00:04.0, and each engine gets its OWN fresh copy
# of the same blank image so a write in one run cannot leak into the other's.
QEMU_DISK=""
EMU_DISK=""
if [ -n "${APEX_XVQ_DISK_MB:-}" ]; then
    qemu-img create -f raw "$W/dq.raw" "${APEX_XVQ_DISK_MB}M" >/dev/null 2>&1
    qemu-img create -f raw "$W/de.raw" "${APEX_XVQ_DISK_MB}M" >/dev/null 2>&1
    QEMU_DISK="-drive if=virtio,format=raw,file=$W/dq.raw"
    EMU_DISK="--disk $W/de.raw"
fi

{ printf '\n'; cat "$W/script.txt"; } | timeout 300 qemu-system-x86_64 -no-reboot \
    -m 512 -nic none -cpu "${QEMU_CPU:-$QCPU}" $QEMU_DISK -display none -serial stdio -kernel "$IMG" 2>/dev/null \
    | tr -d '\r' | sed -f "$MASK" > "$W/qemu.out"

timeout 600 "$W/morgana-x86" $EMU_APIC $EMU_DISK "$IMG" 0x400000 300000000 < "$W/script.txt" \
    2>"$W/emu.err" | tr -d '\r' | sed -f "$MASK" > "$W/emu.out"

echo "--- morgana-x86 said, on stderr:"
tail -1 "$W/emu.err"
if cmp -s "$W/qemu.out" "$W/emu.out"; then
    echo "IDENTICAL: $(wc -c < "$W/qemu.out") bytes"
    exit 0
fi
echo "DIFFER -- qemu on the left, morgana-x86 on the right:"
diff "$W/qemu.out" "$W/emu.out" | head -40
echo
echo "Run again with --trace for the path that led there, or --devlog for what"
echo "the model decided about each device."
exit 1
