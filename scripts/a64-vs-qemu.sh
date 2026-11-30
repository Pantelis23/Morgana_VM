#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run one arm64 image under BOTH qemu-system-aarch64 and morgana-a64, and
# require the transcripts to be identical.
#
# THE COMPARISON IS THE TEST. morgana-a64 exists because QEMU cannot be seen
# inside, but that only helps if the emulator is right -- and an interpreter
# checked against assertions it ships with agrees with itself. QEMU is an
# implementation nobody here wrote, so a byte-identical transcript is evidence of
# a kind no self-check can produce.
#
# A DIFFERENCE IS A FAILURE OF morgana-a64 UNTIL PROVEN OTHERWISE. QEMU is the
# reference here, not a peer.
#
#   scripts/a64-vs-qemu.sh [fixture.kr | image]
#
# A .kr source is compiled here as a flat arm64 Image (load 0x40080000, stack
# 0x40800000); anything else is taken as an already-built Image with the arm64
# header. With no argument it runs tests/fixtures/a64_smoke.kr. A source may
# live in another tree -- ApexRift's fixtures compile from where they are,
# because KernRift resolves imports relative to the importing file.
#
# QEMU_SECS (default 60) bounds the QEMU side and EMU_STEPS (default 800000000)
# the emulator's; see below for why both are safe to cut.
set -u
SRC="${1:-}"
if [ -n "$SRC" ] && [ -e "$SRC" ]; then SRC="$(cd "$(dirname "$SRC")" && pwd)/$(basename "$SRC")"; fi
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
. "$DIR/scripts/krc.sh" || exit 1
[ -n "$SRC" ] || SRC="$DIR/tests/fixtures/a64_smoke.kr"
[ -r "$SRC" ] || { echo "FAIL: no such fixture or image: $SRC"; exit 1; }
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

command -v qemu-system-aarch64 >/dev/null 2>&1 || { echo "no qemu-system-aarch64"; exit 1; }

case "$SRC" in
    *.kr)
        "$KRC" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
            --stack-top=0x40800000 --load-addr=0x40080000 "$SRC" -o "$W/img" >/dev/null 2>&1 \
            || { echo "FAIL: $SRC did not compile"; exit 1; } ;;
    *)  cp "$SRC" "$W/img" ;;
esac

"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe src/morgana-a64.kr -o "$W/morgana-a64" >/dev/null 2>&1 \
    || { echo "FAIL: morgana-a64 did not compile"; exit 1; }

# Same reasoning as EMU_STEPS: the witnesses park, so this timeout is what ends
# the QEMU side and it is the whole cost of a comparison. Both sides being cut
# short is safe for the same reason -- the transcripts are compared, so a cut
# that lost output would be a difference and not a pass.
# GICv3 IS REQUESTED, NOT TAKEN AS IT COMES, for the reason test-arm64.sh's
# preemption block gives: `-M virt` defaults to a GICv2 whose CPU interface is
# MMIO and shares nothing with arch/arm64/a64_gic.kr, and begonia's MT6785 is a
# GICv3 -- so comparing against the default would compare a driver the handset
# never executes. morgana-a64 models the GICv3 side to match.
timeout "${QEMU_SECS:-60}" qemu-system-aarch64 -M virt,gic-version=3 -cpu cortex-a72 -m 512 -monitor none \
    -display none -serial "file:$W/qemu.txt" -kernel "$W/img" >/dev/null 2>&1

# The step budget is the emulator's version of QEMU's timeout: most witnesses
# here park in `while 1 { }` and expect the runner to kill them.
# 0x40200000, NOT the --load-addr the image was built for. QEMU's -kernel loader
# places an arm64 Image at RAM base plus the header's text_offset, which on this
# board lands at 0x40200000 -- and a witness that PRINTS an address (the vector
# table's, say) shows the difference. Matching QEMU is the point of the whole
# comparison, so the emulator matches it here rather than being told to be right
# in its own frame.
# THE STEP BUDGET IS A KNOB BECAUSE GATING THIS COSTS WALL CLOCK. Most witnesses
# park in `while 1 { }` after printing, so the budget is what stops them rather
# than anything they do -- and a budget large enough to be safe makes each
# comparison take minutes. EMU_STEPS lowers it for the gate; the default stays
# generous for a run by hand. Lowering it is only safe because the transcripts
# are compared: a budget that cut a witness off mid-output would show up as a
# difference, not as a pass.
timeout 300 "$W/morgana-a64" "$W/img" 40200000 "${EMU_STEPS:-800000000}" > "$W/emu.txt" 2> "$W/emu.err"
rc=$?

# BOTH TRANSCRIPTS MUST BE NON-EMPTY. Two empty files are identical, and a
# comparison that passes on "neither produced anything" is the exact shape of
# vacuous test this tree keeps finding.
if [ ! -s "$W/qemu.txt" ]; then echo "FAIL: qemu produced no output at all"; exit 1; fi
if [ ! -s "$W/emu.txt" ]; then
    echo "FAIL: morgana-a64 produced no output"
    sed 's/^/    /' "$W/emu.err"
    exit 1
fi

if diff -q "$W/qemu.txt" "$W/emu.txt" >/dev/null 2>&1; then
    echo "PASS: $(basename "$SRC") -- qemu and morgana-a64 agree byte for byte"
    grep -E 'steps' "$W/emu.err" | sed 's/^/    /'
    [ $rc -eq 0 ] || { echo "FAIL: morgana-a64 exited $rc despite matching output"; exit 1; }
    exit 0
fi

echo "FAIL: transcripts differ"
diff "$W/qemu.txt" "$W/emu.txt" | head -20 | sed 's/^/    /'
sed 's/^/    /' "$W/emu.err"
exit 1
