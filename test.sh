#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# ./test.sh -- build both Morgana machines and check them against QEMU.
#
# WHAT RUNS WITH NOTHING BUT THIS REPOSITORY (plus qemu-system-x86_64,
# qemu-system-aarch64 and qemu-img on PATH, and the pinned compiler in ci/.krc):
#   * both emulators build, and so does every guest fixture in tests/fixtures;
#   * morgana-x86 against QEMU on its own witnesses -- the UART, the timer
#     (PIC + PIT + IDT delivery), ramfb over fw_cfg DMA, the local APIC, the
#     ACPI tables and PM timer -- and its discipline rows: an unknown opcode
#     stops and is named, --devlog and --trace change nothing the guest can see;
#   * morgana-x86 --x2apic against QEMU on KVM (the x2APIC witness and the #GP
#     rules), SKIPPED loudly when /dev/kvm is not usable;
#   * morgana-a64 against QEMU on six witnesses plus the atomics witness, and
#     the --machine=begonia profile rows that need no handset image.
#
# WHAT NEEDS AN OUTSIDE INPUT, and SKIPS loudly without it:
#   MORGANA_X86_KERNEL=/path/apexrift.img   an ApexRift x86_64 multiboot kernel:
#       whole-session byte identity with the local APIC (the [clock] line's two
#       measured rates masked) and without it (unmasked), the rates at 1 GHz,
#       clockstray, ring 3 by int 0x80 and SYSCALL, the e1000, the VGA text
#       screen, virtio-blk and its persistence.
#   MORGANA_X86_UEFI=/path/to/ESPDIR        an ESP holding ApexRift's plain
#       EFI/BOOT/BOOTX64.EFI alone (krc --emit=uefi from a d0 `git archive`,
#       stamped by tools/stamp-image.py): its whole session under morgana-x86
#       --uefi against QEMU q35 + OVMF, and its clock figures at 1 GHz.
#   MORGANA_X86_UEFI_DIAG=/path/to/ESPDIR   the same, stamped "+diagq" (the
#       gate's quick +diag): its firmware screen, [hold] lines, session and
#       REPORT.TXT against QEMU q35 + OVMF, measured numbers masked.
#   MORGANA_X86_UEFI_GOP=/path/to/ESPDIR    the plain ESP again, booted on a
#       machine with a display (--gop against QEMU -vga std): the serial
#       transcript to the first desktop frame, and that frame's pixels.
#   MORGANA_APEXRIFT=/path/to/ApexRift      an ApexRift checkout, for the arm64
#       guests that import its kernel: a64_pwrap/a64_timer/a64_spin/a64_sched
#       witnesses, tests/arm64_preempt.kr, and the --devlog rows.
#   MORGANA_BEGONIA_IMAGE=/path/to/Image    ApexRift's build-phone/Image, for the
#       begonia per-block rows and --until-hlog to KX SHELL.
#   MORGANA_G815_ACPI=/path/to/acpi        the laptop's ACPI tables (ASUS's, so
#       not in this repository): scripts/g815-fetch.sh OUTDIR writes them to
#       OUTDIR/acpi. Every row that boots --machine=g815.
#   MORGANA_G815_APEX=/path/to/tree        the source tree of the ApexRift kernel
#       the laptop's boot 5 ran: the g815 report, hold and memtype rows.
#   MORGANA_G815_PREWC=/path/to/tree       the tree from just before its WC
#       framebuffer mapping: the slow-screen row.
#   MORGANA_G815_NEW=/path/to/tree         a newer kernel's tree, held to boot
#       5's report on the lines both print.
#
# Every row prints "  PASS:", "  FAIL:" or "  SKIP:"; the exit status is 0 only
# with no FAIL. The counts at the end are read from the transcript itself, so a
# row cannot pass without having printed that it did.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR" || exit 1

if [ -z "${MORGANA_TEST_INNER:-}" ]; then
    mkdir -p "$DIR/build"
    LOG="$DIR/build/test.log"
    MORGANA_TEST_INNER=1 bash "$0" "$@" 2>&1 | tee "$LOG"
    rc=${PIPESTATUS[0]}
    np=$(grep -c '^  PASS: ' "$LOG"); nf=$(grep -c '^  FAIL: ' "$LOG"); ns=$(grep -c '^  SKIP: ' "$LOG")
    echo "=== $np passed, $nf failed, $ns skipped ==="
    if [ "$nf" -ne 0 ] && [ "$rc" -eq 0 ]; then rc=1; fi
    if [ "$nf" -eq 0 ] && [ "$rc" -ne 0 ]; then echo "  (no FAIL row, but the run exited $rc)"; fi
    exit "$rc"
fi

. "$DIR/scripts/krc.sh" || exit 1
KRC_E="$KRC"
fail=0
"$DIR/ci/krc-provenance.sh" "$KRC"

for q in qemu-system-x86_64 qemu-system-aarch64 qemu-img; do
    command -v "$q" >/dev/null 2>&1 || { echo "  FAIL: $q is not on PATH -- the comparisons are the tests"; fail=1; }
done

XB="$DIR/build/x86"
rm -rf "$XB"; mkdir -p "$XB"

# --- morgana-x86: an interpreter for the architecture this tree lives on ------------
#
# WHY OWN ONE AT ALL. Every x86_64 claim here is checked by booting QEMU and
# grepping a serial log, and that has a blind spot which has cost real time: the
# machine is unobservable from inside the guest, so a witness that prints
# nothing cannot be told apart from one that faulted on its first instruction.
# src/morgana-a64.kr answers that for arm64; this is the other half.
#
# THE PARITY ROW IS THE POINT AND ALSO THE WEAKEST. "The emulator agrees with
# QEMU" keeps passing perfectly for an interpreter that has quietly stopped
# executing anything, which is why the LAST row here asserts the discipline
# directly rather than the agreement.
echo "=== morgana-x86 vs qemu ==="
mkdir -p "$XB"
XE="$XB/morgana-x86"
XEOK=1
"$KRC" --asm-strict --arch=x86_64 --target=linux --emit=elfexe \
    "$DIR/src/morgana-x86.kr" -o "$XE" >/dev/null 2>&1 || XEOK=0
XEFLAGS="--asm-strict --arch=x86_64 --target=none --emit=image --stack-top=0x3F0000 --load-addr=0x400000"
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_uart_witness.kr" -o "$XB/w.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_unknown_witness.kr" -o "$XB/u.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_timer_witness.kr" -o "$XB/t.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_ramfb_witness.kr" -o "$XB/ramfb.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_lapic_witness.kr" -o "$XB/lapic.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_acpi_witness.kr" -o "$XB/acpi.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_cpuid_witness.kr" -o "$XB/cpuid.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_x2apic_witness.kr" -o "$XB/x2.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_apic_gp_witness.kr" -o "$XB/gp.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_rtl8125_witness.kr" -o "$XB/rtl.img" >/dev/null 2>&1 || XEOK=0
"$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_rtl8125_refuse_witness.kr" -o "$XB/rtlr.img" >/dev/null 2>&1 || XEOK=0
XUFLAGS="--asm-strict --arch=x86_64 --target=none --emit=uefi"
for u in hello refuse facts mem file tick gop fill; do
    "$KRC" $XUFLAGS "$DIR/tests/fixtures/x86_uefi_${u}_witness.kr" -o "$XB/u$u.efi" >/dev/null 2>&1 || XEOK=0
done
if [ "$XEOK" -eq 1 ]; then
    echo "  PASS: morgana-x86 and its witnesses build"
else
    echo "  FAIL: morgana-x86 or a witness does not build"; fail=1
fi

if [ "$XEOK" -eq 1 ]; then
    XW="$XB/w.img"
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -display none -serial stdio \
        -kernel "$XW" >"$XB/qemu.out" 2>/dev/null
    "$XE" "$XW" 0x400000 20000000 >"$XB/emu.out" 2>"$XB/emu.err"
    "$XE" --devlog "$XW" 0x400000 20000000 >"$XB/log.out" 2>"$XB/log.err"

    # BYTE FOR BYTE, against the machine it models. The witness prints only
    # COMPUTED numbers -- a signed comparison, an arithmetic shift, a division
    # loop, a 64-bit split -- so an emulator that got any of them wrong prints a
    # different character rather than a missing line.
    if cmp -s "$XB/emu.out" "$XB/qemu.out"; then
        echo "  PASS: morgana-x86's transcript is byte-identical to QEMU's"
    else
        echo "  FAIL: morgana-x86 disagrees with QEMU"; fail=1
        diff "$XB/qemu.out" "$XB/emu.out" 2>&1 | sed 's/^/        /' | head -12
    fi
    # AND IT MUST HAVE SAID SOMETHING. Two empty files compare equal, which is
    # exactly what a run that faulted immediately produces.
    if [ -s "$XB/qemu.out" ] && grep -q '^done$' "$XB/qemu.out"; then
        echo "  PASS: the witness ran to completion under QEMU"
    else
        echo "  FAIL: the QEMU reference transcript is empty or truncated"; fail=1
    fi
    # IT RAN THE REAL BOOT STUB, not just the 64-bit half: the mode change is
    # read from the L bit of the descriptor the guest's own lgdt installed.
    if grep -q 'mode is now 64' "$XB/log.err"; then
        echo "  PASS: morgana-x86 runs the 32-bit stub and takes the long-mode jump"
    else
        echo "  FAIL: morgana-x86 never left 32-bit mode"; fail=1
        sed 's/^/        /' "$XB/log.err" | head -6
    fi
    if cmp -s "$XB/emu.out" "$XB/log.out"; then
        echo "  PASS: --devlog leaves the guest transcript byte-identical"
    else
        echo "  FAIL: --devlog changed the guest transcript"; fail=1
    fi
    # AND THE LOG MUST NAME BOTH KINDS OF DECISION. "Identical stdout" is
    # satisfied perfectly by a flag that does nothing; the dropped access is the
    # reason the flag exists, because nothing inside the guest can tell a
    # device that accepted a write from one that was never there.
    xacc=$(grep -c 'THR: character emitted' "$XB/log.err" 2>/dev/null || true)
    if [ "${xacc:-0}" -gt 0 ]; then
        echo "  PASS: --devlog names the device writes it accepted ($xacc)"
    else
        echo "  FAIL: --devlog named no accepted device access"; fail=1
    fi
    if grep -q 'NOT TRANSLATED here' "$XB/log.err"; then
        echo "  PASS: --devlog admits paging is modelled as identity"
    else
        echo "  FAIL: --devlog does not say what it does with CR0.PG"; fail=1
    fi

    # INTERRUPTS, AGAINST QEMU. The timer witness prints counts the PIC, the
    # PIT, IDT delivery, the STI shadow and a waiting `hlt` each have to get
    # right; see docs/EMULATOR.md for what each wrong model prints instead.
    # It powers off through ACPI, so neither run waits for a timeout.
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -display none -serial stdio \
        -kernel "$XB/t.img" 2>/dev/null | tr -d '\r' > "$XB/tq.out"
    timeout 120 "$XE" "$XB/t.img" 0x400000 2000000000 \
        2>"$XB/te.err" | tr -d '\r' > "$XB/te.out"
    if cmp -s "$XB/tq.out" "$XB/te.out" \
       && grep -q '^nested=0$' "$XB/tq.out" && grep -q '^done$' "$XB/tq.out"; then
        echo "  PASS: timer interrupts: the witness is byte-identical to QEMU's"
    else
        echo "  FAIL: timer interrupts: morgana-x86 disagrees with QEMU"; fail=1
        diff "$XB/tq.out" "$XB/te.out" 2>&1 | sed 's/^/        /' | head -12
    fi
    # THE DISCIPLINE ROW. An unknown opcode must STOP the machine and name it --
    # never skip, never guess. Everything above keeps passing for an interpreter
    # that silently executes nothing, and only this notices.
    "$XE" --devlog "$XB/u.img" 0x400000 500000 \
        >"$XB/unk.out" 2>"$XB/unk.err"
    XURC=$?
    if [ "$XURC" -ne 0 ]; then
        echo "  PASS: an unmodelled instruction fails the run"
    else
        echo "  FAIL: an unmodelled instruction was skipped and the run passed"; fail=1
    fi
    # NAMED ON THE LINE EVERYBODY READS. It used to be named only under
    # --devlog, which meant the last line said "unknown opcode" and left the
    # reader to turn a flag on and run it again. A stop should explain itself.
    if grep -q 'unknown opcode 0x00000000000000cc first seen at' "$XB/unk.err"; then
        echo "  PASS: and it names the opcode and where, without a flag"
    else
        echo "  FAIL: the stop did not name the opcode"; fail=1
        sed 's/^/        /' "$XB/unk.err" | tail -4
    fi
    # --- the trace ring -----------------------------------------------------
    #
    # A serial log tells you the guest stopped; it cannot tell you how it got
    # there, and that gap is the reason this emulator exists at all. `--trace`
    # keeps the last 256 instructions and prints them on ANY stop, oldest first,
    # so a fault arrives with the path that led to it rather than only its
    # coordinates.
    "$XE" --trace "$XB/u.img" 0x400000 500000 \
        >"$XB/tr.out" 2>"$XB/tr.err"
    if cmp -s "$XB/unk.out" "$XB/tr.out"; then
        echo "  PASS: --trace leaves the guest transcript byte-identical"
    else
        echo "  FAIL: --trace changed the guest transcript"; fail=1
    fi
    if grep -q 'instructions, oldest first' "$XB/tr.err"; then
        echo "  PASS: a stop comes with the path that led to it"
    else
        echo "  FAIL: --trace printed no path"; fail=1
        tail -3 "$XB/tr.err" | sed 's/^/        /'
    fi
    # THE LAST TRACED ADDRESS MUST BE THE ONE THAT STOPPED IT. A ring that
    # printed the first 256 instructions instead of the last would be a
    # perfectly plausible log of somewhere else entirely.
    XTLAST=$(grep -oE '^  0x[0-9a-f]+' "$XB/tr.err" | tail -1 | tr -d ' ')
    if grep -q "unknown opcode 0x[0-9a-f]* first seen at $XTLAST" "$XB/tr.err"; then
        echo "  PASS: and the last instruction traced is the one that stopped it"
    else
        echo "  FAIL: the trace does not end where the machine did (last was $XTLAST)"; fail=1
        grep -E 'unknown 0F|^  0x' "$XB/tr.err" | tail -3 | sed 's/^/        /'
    fi
    # THE PATH IS NOT PRINTED UNLESS ASKED FOR -- and that is exactly what this
    # row checks, no more. The RECORDING is guarded separately and its guard is
    # a PERFORMANCE property: three words per instruction is the difference
    # between running a kernel in a second and not. Measured, a mutation that
    # recorded unconditionally changed no result here, because the dump is
    # guarded too. Timing it in a gate would be flaky, so the guard on recording
    # is stated in src/morgana-x86.kr and not asserted.
    if ! grep -q 'instructions, oldest first' "$XB/unk.err"; then
        echo "  PASS: and the path is not printed unless asked for"
    else
        echo "  FAIL: the trace was printed without --trace"; fail=1
    fi

    # WHAT IT PRINTED BEFORE THE STOP MUST STILL BE THERE, and what comes after
    # must not. A stop that discarded the transcript would hide how far the
    # guest got, which is the one thing this emulator exists to show.
    if grep -q '^before$' "$XB/unk.out" && ! grep -q '^after$' "$XB/unk.out"; then
        echo "  PASS: the transcript stops exactly where the machine did"
    else
        echo "  FAIL: the transcript does not match where the machine stopped"; fail=1
        sed 's/^/        /' "$XB/unk.out" | head -4
    fi

    # --- ramfb: a real framebuffer over fw_cfg, and its bring-up byte for byte -
    #
    # The block device let the guest keep state; ramfb lets it DRAW. morgana-x86 now
    # models QEMU's ramfb: the guest finds etc/ramfb in the fw_cfg directory and
    # writes a big-endian RAMFBCfg over the fw_cfg DMA channel (--fb turns the
    # device on, the way `-device ramfb` does for QEMU). The witness brings it up,
    # draws a coordinate-derived pattern INTO the framebuffer, and prints whether
    # init succeeded (ramfb=1), an FNV of the pixels, and the geometry. The
    # checksum is over the framebuffer memory, so it is the hash of a blank buffer
    # if nothing was configured -- which is why a byte-identical transcript is the
    # whole functional proof and no memory dump is needed. Both power off at the
    # end, so QEMU exits at once rather than idling on hlt.
    XR="$XB/ramfb.img"
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -device ramfb -vga none -display none \
        -serial stdio -kernel "$XR" 2>/dev/null | tr -d '\r' > "$XB/rfq.out"
    "$XE" --fb "$XB/rfe.bin" "$XR" 0x400000 60000000 2>/dev/null | tr -d '\r' > "$XB/rfe.out"
    if cmp -s "$XB/rfq.out" "$XB/rfe.out" && grep -q '^ramfb=1$' "$XB/rfe.out"; then
        echo "  PASS: the ramfb bring-up is byte-identical to QEMU (fw_cfg DMA + a drawn pattern)"
    else
        echo "  FAIL: the ramfb bring-up differs from QEMU"; fail=1
        diff "$XB/rfq.out" "$XB/rfe.out" 2>&1 | sed 's/^/        /' | head -10
    fi
    # THE ADDRESS THE GUEST SENT. The transcript above proves the device answered
    # and the pixels are right, but the guest draws to its OWN fixed address, so it
    # would pass even if the emulator parsed the config's address wrong. --devlog
    # prints what the model actually took out of the 28-byte big-endian RAMFBCfg,
    # which is where a byte-order or offset mistake would show.
    if "$XE" --devlog --fb "$XB/rfe.bin" "$XR" 0x400000 60000000 2>&1 >/dev/null \
       | grep -q 'ramfb: configured 256x128 stride 1024 at 0x0000000001000000'; then
        echo "  PASS: the emulator parsed the RAMFBCfg address and geometry from the DMA write"
    else
        echo "  FAIL: the emulator misparsed the ramfb config"; fail=1
    fi
    # NON-VACUOUS: without --fb the device is absent, the DMA write has nowhere to
    # go, ramfb_init returns 0, and the witness says so. If this printed ramfb=1
    # the rows above would be testing nothing.
    if "$XE" "$XR" 0x400000 60000000 2>/dev/null | grep -q '^ramfb=0$'; then
        echo "  PASS: without --fb there is no framebuffer (the device is load-bearing)"
    else
        echo "  FAIL: ramfb reported present without --fb"; fail=1
    fi

    # --- --net: the far end of the cable, and its three refusals ------------
    # Each its own words and its own exit status (see the usage text): a value
    # that does not parse (4), a UDP port already bound by someone else (5),
    # --net with no card to put it on (6). The live link itself needs a peer
    # kernel and is an external row.
    "$XE" --nic --net=udp:1:127.0.0.1 "$XW" >/dev/null 2>"$XB/net4.err"; XN4=$?
    "$XE" --net=gateway "$XW" >/dev/null 2>"$XB/net6.err"; XN6=$?
    python3 -I -c 'import socket,sys,time
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind(("0.0.0.0",0))
print(s.getsockname()[1]); sys.stdout.flush(); time.sleep(20)' > "$XB/net5.port" &
    XN5P=$!
    for _i in $(seq 1 300); do [ -s "$XB/net5.port" ] && break; sleep 0.1; done
    XN5=x
    if [ -s "$XB/net5.port" ]; then
        "$XE" --nic --net="udp:$(cat "$XB/net5.port"):127.0.0.1:9" "$XW" >/dev/null 2>"$XB/net5.err"; XN5=$?
    else
        echo "the port holder did not start" > "$XB/net5.err"
    fi
    kill "$XN5P" 2>/dev/null; wait "$XN5P" 2>/dev/null
    if [ "$XN4" -eq 4 ] && grep -q 'is not `gateway`, `udp:LPORT:RHOST:RPORT`' "$XB/net4.err" \
       && [ "$XN5" -eq 5 ] && grep -q 'cannot open the UDP link' "$XB/net5.err" \
       && [ "$XN6" -eq 6 ] && grep -q 'there is no card (--nic or --rtl8125)' "$XB/net6.err"; then
        echo "  PASS: --net refuses a bad value (4), a bound port (5) and a missing card (6), each in its own words"
    else
        echo "  FAIL: a --net refusal is wrong: exits $XN4/$XN5/$XN6 (want 4/5/6)"; fail=1
        cat "$XB/net4.err" "$XB/net5.err" "$XB/net6.err" 2>/dev/null | sed 's/^/        /' | head -6
    fi
    # A tap that does not exist (or is not this user's) is refused with its own
    # status, 8, and the command that makes one: attaching needs no privilege,
    # creating does, and this never tries.
    "$XE" --nic --net=tap:morgana-none0 "$XW" >/dev/null 2>"$XB/net8.err"; XN8=$?
    if [ "$XN8" -eq 8 ] && grep -q 'ip tuntap add dev NAME mode tap user' "$XB/net8.err"; then
        echo "  PASS: --net=tap: on a tap that is not there is refused (exit 8) with the command that makes one"
    else
        echo "  FAIL: a missing tap was not refused as itself (exit $XN8)"; fail=1
        sed 's/^/        /' "$XB/net8.err" | head -3
    fi

    # THE UDP LINK HEARS ONLY ITS PEER: a datagram from any other port is
    # ignored, named in --devlog. A stranger sprays frames at morgana-x86's port
    # from its own while a witness runs (the APIC one: long enough to be polled).
    XUS="$(python3 -I -c 'import socket
s=[socket.socket(socket.AF_INET,socket.SOCK_DGRAM) for _ in range(2)]
for x in s: x.bind(("127.0.0.1",0))
print(" ".join(str(x.getsockname()[1]) for x in s))')"
    read -r XUS1 XUS2 <<< "$XUS"
    python3 -I -c 'import socket,sys,time
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
f=b"\xff"*6+b"\x02\x00\x00\x00\x00\x01"+b"\x08\x06"+b"\x00"*46
t=time.time()
while time.time()-t<8:
    s.sendto(f,("127.0.0.1",int(sys.argv[1]))); time.sleep(0.01)' "$XUS1" &
    XUSP=$!
    timeout 60 "$XE" --devlog --nic --net="udp:$XUS1:127.0.0.1:$XUS2" "$XB/lapic.img" 0x400000 2000000000 \
        >/dev/null 2>"$XB/stranger.err"
    kill "$XUSP" 2>/dev/null; wait "$XUSP" 2>/dev/null
    if grep -q 'a datagram not from the UDP peer, ignored' "$XB/stranger.err"; then
        echo "  PASS: the UDP link ignores datagrams that are not from its peer"
    else
        echo "  FAIL: the UDP link took a stranger's datagrams (or never heard them)"; fail=1
    fi

    # --- the RTL8125 (--rtl8125): the laptop's NIC --------------------------
    #
    # QEMU HAS NO RTL8125, so there is no machine to compare with. The witness
    # drives the chip the way D0's driver does (probe, identify, the probe-time
    # init, the start, send and receive through the gateway, the filter, the
    # RXDV gate, RingEnd), and its transcript is compared with
    # x86_rtl8125_witness.expected, written BY HAND from the laptop's own
    # measurements, Linux's r8169 and the D0 spec's D2, not from the model's
    # output (the witness header cites each, and labels the lines where no
    # source says and the model chose). So a line the model gets wrong differs
    # from what the chip is measured or documented to do.
    timeout 60 "$XE" --rtl8125 "$XB/rtl.img" 0x400000 100000000 \
        2>"$XB/rtle.err" | tr -d '\r' > "$XB/rtle.out"
    if cmp -s "$DIR/tests/fixtures/x86_rtl8125_witness.expected" "$XB/rtle.out"; then
        echo "  PASS: the RTL8125 witness matches what the laptop and r8169 say ($(wc -l < "$XB/rtle.out") lines)"
    else
        echo "  FAIL: the RTL8125 model differs from the measured/documented chip"; fail=1
        diff "$DIR/tests/fixtures/x86_rtl8125_witness.expected" "$XB/rtle.out" 2>&1 | sed 's/^/        /' | head -12
        tail -1 "$XB/rtle.err" | sed 's/^/        /'
    fi
    # NON-VACUOUS: without --rtl8125 there is no such card, and the witness says
    # so on its first line -- so the row above is about the card.
    if timeout 60 "$XE" "$XB/rtl.img" 0x400000 100000000 2>/dev/null | grep -q '^found=0$'; then
        echo "  PASS: without --rtl8125 the witness finds no RTL8125"
    else
        echo "  FAIL: an RTL8125 was found without --rtl8125"; fail=1
    fi
    # --devlog, as for every device: the guest sees the same, the log says what
    # the card decided -- here the doorbell it could not act on.
    timeout 60 "$XE" --devlog --rtl8125 "$XB/rtl.img" 0x400000 100000000 \
        2>"$XB/rtld.err" | tr -d '\r' > "$XB/rtld.out"
    if cmp -s "$XB/rtle.out" "$XB/rtld.out" && grep -q 'doorbell with bus mastering off' "$XB/rtld.err"; then
        echo "  PASS: --devlog leaves the RTL8125 transcript alone and names the doorbell it refused"
    else
        echo "  FAIL: --devlog and the RTL8125"; fail=1
    fi
    # WHAT IT REFUSES, one access per run, each a named stop (see the witness).
    XROK=1
    for xg in "a:a CSI access (0x64/0x68)" \
              "b:an ERI access (0x74)" \
              "c:an RTL8125 register this model does not have" \
              "d:the I/O BAR" \
              "e:the MSI-X table (BAR4)" \
              "f:MSI enabled" \
              "g:MSI-X enabled" \
              "h:a PMCSR write leaving D0" \
              "i:TxPoll_8125 (0x90, 16-bit) touched at another width or offset" \
              "j:IntrStatus_8125 (0x3C, 32-bit) touched at another width or offset" \
              "k:an RTL8125 register access that is not 1, 2 or 4 bytes" \
              "l:a doorbell before any driver programmed the TX ring" \
              "m:ChipCmd (0x37, 8-bit) touched at another width or offset" \
              "n:a memory BAR moved into RAM"; do
        xl="${xg%%:*}"; xn="${xg#*:}"
        if ! printf "$xl\n" | timeout 60 "$XE" --rtl8125 "$XB/rtlr.img" 0x400000 50000000 2>&1 >"$XB/rr-$xl.out" \
             | tail -1 | grep -qF "an RTL8125 request this model refuses ($xn" \
           || ! grep -q '^ok$' "$XB/rr-$xl.out"; then
            XROK=0; echo "        refusal $xl did not stop morgana-x86 as: $xn"
        fi
    done
    if [ "$XROK" -eq 1 ] && printf 'z\n' | timeout 60 "$XE" --rtl8125 "$XB/rtlr.img" 0x400000 50000000 2>/dev/null | grep -q '^no fault$'; then
        echo "  PASS: the RTL8125 refuses its 14 unmodelled accesses, each named, and runs on without one"
    else
        echo "  FAIL: an RTL8125 refusal was not itself"; fail=1
    fi
    # NOTHING IS DMA'D THROUGH A RING NO DRIVER WROTE. The firmware left
    # receive and bus mastering on; with only the TX ring programmed, the
    # gateway's reply must be dropped at arrival, named, and the run go on.
    printf 'o\n' | timeout 60 "$XE" --devlog --rtl8125 "$XB/rtlr.img" 0x400000 50000000 \
        >"$XB/rro.out" 2>"$XB/rro.err"
    if grep -q 'dropped at arrival: no driver has programmed the RX ring' "$XB/rro.err" \
       && tr -d '\n' < "$XB/rro.out" | grep -q 'okno fault'; then
        echo "  PASS: a frame arriving before any driver programmed the RX ring is dropped, not DMA'd"
    else
        echo "  FAIL: a frame was not dropped for want of a programmed RX ring"; fail=1
    fi
    "$XE" --nic --rtl8125 "$XB/rtlr.img" >/dev/null 2>"$XB/two.err"; XTRC=$?
    if [ "$XTRC" -eq 7 ] && grep -q 'there is one wire' "$XB/two.err"; then
        echo "  PASS: --nic with --rtl8125 is refused (exit 7): one wire, one card"
    else
        echo "  FAIL: two cards were not refused (exit $XTRC)"; fail=1
    fi

    # --- booting UEFI (--uefi=ESPDIR): the firmware model ---------------------
    #
    # Each witness is a
    # UEFI application (krc --emit=uefi) run under QEMU q35 + OVMF and under
    # morgana-x86 --uefi, compared from its `---` line on
    # (scripts/uefi-vs-ovmf.sh). OVMF comes from the host's ovmf package; without
    # it these rows SKIP, counted.
    XOVMF="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
    xu_esp() {   # $1 the .efi, $2 the ESP dir to make
        rm -rf "$2"; mkdir -p "$2/EFI/BOOT"; cp "$1" "$2/EFI/BOOT/BOOTX64.EFI"
    }
    if [ -r "$XOVMF" ] && command -v mcopy >/dev/null; then
        if MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/uhello.efi" "$XB/uhello" > "$XB/uhello.cmp" 2>&1; then
            echo "  PASS: a UEFI app's first look at its tables is identical under morgana-x86 --uefi and OVMF ($(grep -o '[0-9]* lines' "$XB/uhello.cmp"))"
        else
            echo "  FAIL: a UEFI app sees different tables under morgana-x86 --uefi than under OVMF"; fail=1
            sed 's/^/        /' "$XB/uhello.cmp" | head -12
        fi
        # THE q35 MACHINE as OVMF hands it to an application: the CPU state,
        # the System Table, the configuration table, ACPI, SMBIOS, the APIC,
        # PAT, CMOS, fw_cfg and bus 0 (tests/fixtures/x86_uefi_facts_witness.kr).
        if MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/ufacts.efi" "$XB/ufacts" > "$XB/ufacts.cmp" 2>&1; then
            echo "  PASS: the q35 machine as OVMF hands it to an app is byte-identical ($(grep -o '[0-9]* lines' "$XB/ufacts.cmp"))"
        else
            echo "  FAIL: the q35 machine under morgana-x86 --uefi differs from OVMF's"; fail=1
            sed 's/^/        /' "$XB/ufacts.cmp" | head -12
        fi
        # The memory services: GetMemoryMap too small and then whole,
        # AllocatePool, the TPL, ExitBootServices stale and fresh -- the facts
        # every firmware owes, not OVMF's exact map (Task 6 pins that).
        if MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/umem.efi" "$XB/umem" > "$XB/umem.cmp" 2>&1; then
            echo "  PASS: the memory map, a pool, the TPL and ExitBootServices answer as OVMF's do ($(grep -o '[0-9]* lines' "$XB/umem.cmp"))"
        else
            echo "  FAIL: a memory service answers differently under morgana-x86 --uefi than under OVMF"; fail=1
            sed 's/^/        /' "$XB/umem.cmp" | head -12
        fi
        # A MACHINE WITH A DISPLAY (--gop; UEFI phase 3): QEMU -vga std + OVMF.
        # The GOP and its framebuffer (gop witness), and the whole q35 view with
        # the std VGA in it (the facts witness again, against the display's
        # measured data set, src/morgana-q35-gop.kr).
        if GOP=1 MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/ugop.efi" "$XB/ugop" > "$XB/ugop.cmp" 2>&1 \
           && GOP=1 MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/ufacts.efi" "$XB/ufactsg" > "$XB/ufactsg.cmp" 2>&1; then
            echo "  PASS: with a display, OVMF's GOP, its framebuffer and the q35 view are identical ($(grep -o '[0-9]* lines' "$XB/ugop.cmp") and $(grep -o '[0-9]* lines' "$XB/ufactsg.cmp"))"
        else
            echo "  FAIL: the machine with a display (--gop) differs from OVMF on -vga std"; fail=1
            sed 's/^/        /' "$XB/ugop.cmp" "$XB/ufactsg.cmp" | grep -v IDENTICAL | head -12
        fi
        # THE FIRMWARE'S TICK: OVMF's LAPIC timer running under the app, taken
        # through OVMF's IDT (or the app's own, once it loads one), masked by
        # ExitBootServices with the count left running.
        if MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/utick.efi" "$XB/utick" > "$XB/utick.cmp" 2>&1; then
            echo "  PASS: the firmware's timer tick runs and stops as OVMF's does ($(grep -o '[0-9]* lines' "$XB/utick.cmp"))"
        else
            echo "  FAIL: the firmware's timer tick differs from OVMF's"; fail=1
            sed 's/^/        /' "$XB/utick.cmp" | head -12
        fi
        # LoadedImage, SimpleFileSystem and the File protocol on the ESP, and
        # Stall. The ESP holds t.bin (1000 bytes, byte i = i & 0xFF).
        xu_esp "$XB/ufile.efi" "$XB/uesp-file"
        python3 -c "import sys; open(sys.argv[1],'wb').write(bytes(i&255 for i in range(1000)))" "$XB/uesp-file/t.bin"
        if MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/uesp-file" "$XB/ufile" > "$XB/ufile.cmp" 2>&1; then
            echo "  PASS: files on the ESP, the protocols that reach them, and Stall answer as OVMF's do ($(grep -o '[0-9]* lines' "$XB/ufile.cmp"))"
        else
            echo "  FAIL: the File protocol or Stall answers differently under morgana-x86 --uefi than under OVMF"; fail=1
            sed 's/^/        /' "$XB/ufile.cmp" | head -12
        fi
    else
        echo "  SKIP: no OVMF at $XOVMF (apt install ovmf) or no mtools (the ESP is a FAT image), so no UEFI app was compared"
    fi
    # THE ESP AFTERWARDS, on morgana-x86 alone (the comparison runs on copies):
    # the witness's created file gone, t.bin untouched, and nothing else in the
    # directory around the ESP changed -- the guest's files reach ESPDIR only.
    rm -rf "$XB/ubox"; mkdir -p "$XB/ubox"; xu_esp "$XB/ufile.efi" "$XB/ubox/esp"
    python3 -c "import sys; open(sys.argv[1],'wb').write(bytes(i&255 for i in range(1000)))" "$XB/ubox/esp/t.bin"
    echo sentinel > "$XB/ubox/beside.txt"
    (cd "$XB/ubox" && find . | sort && find . -type f | sort | xargs -d '\n' sha256sum) > "$XB/ubox.before"
    timeout 60 "$XE" --uefi="$XB/ubox/esp" > "$XB/ubox.out" 2>/dev/null
    (cd "$XB/ubox" && find . | sort && find . -type f | sort | xargs -d '\n' sha256sum) > "$XB/ubox.after"
    if grep -q '^create_write_flush_close_reopen_read=1' "$XB/ubox.out" && grep -q '^delete_status=0' "$XB/ubox.out" \
       && [ ! -e "$XB/ubox/esp/new.txt" ] && cmp -s "$XB/ubox.before" "$XB/ubox.after"; then
        echo "  PASS: the ESP after the file witness: new.txt created and deleted, t.bin untouched, nothing beside it written"
    else
        echo "  FAIL: the file witness left the host directory changed"; fail=1
        diff "$XB/ubox.before" "$XB/ubox.after" | head -5 | sed 's/^/        /'
    fi
    # WHAT THE FIRMWARE MODEL REFUSES, one call per run, each a stop naming the
    # service; and the one it answers (an unknown protocol: EFI_NOT_FOUND, as
    # OVMF answers -- measured).
    xu_esp "$XB/urefuse.efi" "$XB/uesp-refuse"
    XUROK=1
    for xg in "a:RuntimeServices.GetTime" "b:BootServices.CreateEvent" "d:ConOut.Reset"; do
        xl="${xg%%:*}"; xn="${xg#*:}"
        if ! printf "$xl\n" | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>&1 >"$XB/ur-$xl.out" \
             | tail -1 | grep -qF "a UEFI service this model refuses ($xn)" || ! grep -q '^ok$' "$XB/ur-$xl.out"; then
            XUROK=0; echo "        letter $xl did not stop as: $xn"
        fi
    done
    if [ "$XUROK" -eq 1 ] && printf 'c\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^status=800000000000000e$' \
       && printf 'z\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^no fault$' \
       && printf 'e\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | tr -d '\r' | grep -q '^conout ok$'; then
        echo "  PASS: unmodelled firmware services stop, named; an unknown protocol is EFI_NOT_FOUND, as OVMF says"
    else
        echo "  FAIL: a UEFI refusal was not itself"; fail=1
    fi
    # A NAME CANNOT LEAVE ESPDIR: a symlink in the ESP pointing outside it is
    # EFI_ACCESS_DENIED and the target is not read; a '/' in a name is a stop.
    echo secret > "$XB/u-outside.txt"
    ln -sf "$XB/u-outside.txt" "$XB/uesp-refuse/out.txt"
    if printf 'g\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^status=800000000000000f$' \
       && printf 'h\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>&1 >/dev/null | tail -1 \
          | grep -qF "a UEFI service this model refuses (File.Open of a name with a character outside printable ASCII, or a '/')"; then
        echo "  PASS: a file name cannot leave the ESP: a symlink out is EFI_ACCESS_DENIED, a '/' is a named stop"
    else
        echo "  FAIL: a file name reached outside the ESP, or was not refused as itself"; fail=1
    fi
    rm -f "$XB/uesp-refuse/out.txt"
    # The q35 parts no model stands behind: a write to the HPET (modelled
    # read-only, disabled, as OVMF leaves it), PCIe ECAM (MCFG's window) and a
    # write to a q35 function's configuration space.
    XQOK=1
    for xg in "i:the HPET: a write" "j:PCIe ECAM" "k:a configuration-space write to a q35 function"; do
        xl="${xg%%:*}"; xn="${xg#*:}"
        if ! printf "$xl\n" | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>&1 >/dev/null \
             | tail -1 | grep -qF "a q35 platform access this model refuses ($xn"; then
            XQOK=0; echo "        letter $xl did not stop as: $xn"
        fi
    done
    # A wide read at 0xCFF of a q35 function's last register reads the one
    # byte the header has, then all-ones -- never past the header.
    printf 'l\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^status=ffffff[0-9a-f][0-9a-f]$' \
        || { XQOK=0; echo "        letter l: a wide read at 0xCFF did not stop at the header's end"; }
    if [ "$XQOK" -eq 1 ]; then
        echo "  PASS: an HPET write, PCIe ECAM and q35 configuration writes stop, named"
    else
        echo "  FAIL: an unmodelled q35 access was not refused as itself"; fail=1
    fi
    # THE REVIEW'S CASES (2026-11-10), each its own answer: a read that wraps
    # past 2^64 is outside RAM (it used to reach host memory); a pool larger
    # than the machine, a Stall of millennia, an unknown protocol GUID by
    # LocateProtocol and by HandleProtocol, a closed File handle used after a
    # new one was opened, a seek past 2^63 -- each a named stop; a CREATE
    # through a symlink out of ESPDIR is EFI_ACCESS_DENIED and creates nothing;
    # the console handle answers SimpleTextOutput with ConOut itself.
    XRVOK=1
    xrv() {   # $1 letter, $2 the text the last stderr line must hold
        if ! printf "$1\n" | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>&1 >"$XB/ur-$1.out" | tail -1 | grep -qF "$2"; then
            XRVOK=0; echo "        letter $1 did not stop as: $2"
        fi
    }
    xrv m "address outside RAM"
    xrv n "a UEFI service this model refuses (BootServices.AllocatePool of more than this machine's RAM"
    xrv o "a UEFI service this model refuses (BootServices.Stall of more than"
    xrv p "a UEFI service this model refuses (BootServices.LocateProtocol of a protocol this model does not answer: GUID 5a5b5c5d5e5f60616263646566676869)"
    xrv q "a UEFI service this model refuses (BootServices.HandleProtocol of a protocol this model does not answer: GUID 916e5709686fd2118e3900a0c969723b)"
    xrv r "a UEFI service this model refuses (File: a handle this firmware never opened, or one already closed)"
    grep -q '^second_root_new=1$' "$XB/ur-r.out" || { XRVOK=0; echo "        letter r: a second OpenVolume reused the closed handle"; }
    xrv s "a UEFI service this model refuses (File.SetPosition beyond 2^63)"
    xrv v "a model-specific register this machine refuses (an MTRR write"
    xrv w "a UEFI service this model refuses (a firmware tick after ExitBootServices"
    xrv x "unknown opcode 0x0000000000000f01 first seen at 0x"
    xrv y "a model-specific register this machine refuses (rdmsr of an MSR this machine does not keep, 0x179)"
    xrv 2 "a UEFI service this model refuses (an interrupt or exception taken through the firmware's IDT, vector 0x21)"
    xrv 0 "a UEFI service this model refuses (a jump into firmware text where no service is)"
    xrv 1 "a UEFI service this model refuses (a jump into the firmware's interrupt handlers that no interrupt made)"
    # --gop's refusals (UEFI phase 3): GOP's SetMode and Blt, the std VGA's
    # register BAR, a write past the framebuffer; and --gop without --uefi.
    xgp() {
        if ! printf "$1\n" | timeout 60 "$XE" --gop --uefi="$XB/uesp-refuse" 2>&1 >/dev/null | tail -1 | grep -qF "$2"; then
            XRVOK=0; echo "        --gop letter $1 did not stop as: $2"
        fi
    }
    xgp 3 "a UEFI service this model refuses (GraphicsOutput.SetMode)"
    xgp 4 "a UEFI service this model refuses (GraphicsOutput.Blt)"
    xgp 5 "a q35 platform access this model refuses (the std VGA's register BAR"
    xgp 6 "address outside RAM"
    xgp 7 "a q35 platform access this model refuses (the legacy VGA registers"
    xgp 8 "a UEFI service this model refuses (GraphicsOutput.QueryMode on a This that is not the GOP)"
    printf '9\n' | timeout 60 "$XE" --gop --fb "$XB/u9fb.raw" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^fwcfg_files=0$' \
        || { XRVOK=0; echo "        letter 9: --fb under --uefi advertised a ramfb in fw_cfg"; }
    "$XE" --uefi="$XB/uesp-refuse" --until-serial= >/dev/null 2>"$XB/u13.err"; XU13=$?
    "$XE" --uefi="$XB/uesp-refuse" --fb "$XB/u14.fb" >/dev/null 2>"$XB/u14.err"; XU14=$?
    if [ "$XU13" -ne 13 ] || [ "$XU14" -ne 14 ] || ! grep -q '1 to 511 bytes' "$XB/u13.err" || ! grep -q 'without --gop' "$XB/u14.err"; then
        XRVOK=0; echo "        an empty --until-serial= or --fb without --gop: exits $XU13/$XU14 (want 13/14)"
    fi
    "$XE" --gop "$XB/uesp-refuse" >/dev/null 2>"$XB/u12.err"; XU12=$?
    if [ "$XU12" -ne 12 ] || ! grep -q 'without --uefi' "$XB/u12.err"; then XRVOK=0; echo "        --gop without --uefi: exit $XU12 (want 12)"; fi
    rm -f "$XB/u-outside2.txt"
    ln -sf "$XB/u-outside2.txt" "$XB/uesp-refuse/out2.txt"
    printf 't\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^status=800000000000000f$' \
        && [ ! -e "$XB/u-outside2.txt" ] || { XRVOK=0; echo "        letter t: a CREATE through a symlink out of the ESP was not refused, or created the file"; }
    rm -f "$XB/uesp-refuse/out2.txt"
    printf 'u\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>/dev/null | grep -q '^is_conout=1$' \
        || { XRVOK=0; echo "        letter u: the console handle did not answer SimpleTextOutput with ConOut"; }
    if [ "$XRVOK" -eq 1 ]; then
        echo "  PASS: wrapped addresses, huge pools, endless stalls, unknown GUIDs, closed handles, far seeks, MTRR and unkept MSRs, SVM, late ticks, stray firmware vectors and --gop's SetMode, Blt, register BAR and past-the-framebuffer writes stop, named; a CREATE out of the ESP is denied"
    else
        echo "  FAIL: one of the review's cases was not answered as itself"; fail=1
    fi
    # A Boot Service after a successful ExitBootServices is a stop of its own.
    if printf 'f\n' | timeout 60 "$XE" --uefi="$XB/uesp-refuse" 2>&1 >"$XB/ur-f.out" \
         | tail -1 | grep -qF "a Boot Service called after ExitBootServices (GetMemoryMap)" \
       && grep -q '^ebs=0$' "$XB/ur-f.out"; then
        echo "  PASS: GetMemoryMap after ExitBootServices stops and says so"
    else
        echo "  FAIL: a Boot Service after ExitBootServices was not stopped as itself"; fail=1
    fi
    # A PE whose sections are not at file offset = address (another
    # toolchain's FileAlignment) is refused, not copied flat and run wrong.
    xu_esp "$XB/uhello.efi" "$XB/uesp-align"
    python3 -I - "$XB/uesp-align/EFI/BOOT/BOOTX64.EFI" <<'PY'
import struct, sys
p = sys.argv[1]
b = bytearray(open(p, 'rb').read())
pe = struct.unpack_from('<I', b, 0x3C)[0]
sec = pe + 24 + struct.unpack_from('<H', b, pe + 20)[0]
struct.pack_into('<I', b, sec + 20, struct.unpack_from('<I', b, sec + 20)[0] + 0x200)
open(p, 'wb').write(b)
PY
    "$XE" --uefi="$XB/uesp-align" >/dev/null 2>"$XB/u10b.err"; XU10B=$?
    # --uefi is a q35 machine with nothing on its bus OVMF did not have: an
    # e1000, the RTL8125 or a virtio disk with it is exit 11.
    "$XE" --uefi="$XB/uesp-refuse" --nic >/dev/null 2>"$XB/u11a.err"; XU11A=$?
    "$XE" --uefi="$XB/uesp-refuse" --rtl8125 >/dev/null 2>&1; XU11B=$?
    "$XE" --uefi="$XB/uesp-refuse" --disk "$XB/u11.raw" >/dev/null 2>&1; XU11C=$?
    # An empty --uefi= and an ESP path too long to keep are exit 9, not a load
    # from somewhere else.
    "$XE" --uefi= >/dev/null 2>"$XB/u9c.err"; XU9C=$?
    "$XE" --uefi="/$(printf 'x%.0s' $(seq 1 450))" >/dev/null 2>"$XB/u9d.err"; XU9D=$?
    if [ "$XU10B" -eq 10 ] && grep -q 'a section whose file offset is not its address' "$XB/u10b.err" \
       && [ "$XU11A" -eq 11 ] && [ "$XU11B" -eq 11 ] && [ "$XU11C" -eq 11 ] && grep -q 'q35' "$XB/u11a.err" \
       && [ "$XU9C" -eq 9 ] && [ "$XU9D" -eq 9 ] && grep -q 'no ESP directory' "$XB/u9c.err" && grep -q 'too long' "$XB/u9d.err"; then
        echo "  PASS: --uefi refuses a misaligned PE (10), a card or disk beside it (11), and an empty or overlong ESP path (9)"
    else
        echo "  FAIL: a --uefi refusal: exits $XU10B/$XU11A/$XU11B/$XU11C/$XU9C/$XU9D (want 10/11/11/11/9/9)"; fail=1
    fi
    # --until-serial AND THE --gop FRAMEBUFFER DUMP (UEFI phase 3), on
    # morgana-x86 alone: the fill witness paints a known pattern, prints a decoy
    # `fille`, then `filled`, then `after`. The run stops at `filled` -- not at
    # the decoy, not after `after` -- and --fb holds 1280 x 800 pixels of
    # 4 bytes, each (x * 3 + y * 5) & 0xFFFFFF.
    xu_esp "$XB/ufill.efi" "$XB/uesp-fill"; rm -f "$XB/ufill.raw"
    timeout 120 "$XE" --gop --until-serial=filled --fb "$XB/ufill.raw" --uefi="$XB/uesp-fill" 400000000 \
        > "$XB/ufill.out" 2> "$XB/ufill.err"; XFILLRC=$?
    if [ "$XFILLRC" -eq 0 ] && tail -1 "$XB/ufill.err" | grep -qF "the serial line --until-serial waits for (filled)" \
       && [ "$(tr -d '\r' < "$XB/ufill.out" | tr '\n' '|')" = "fille|filled|" ] \
       && python3 -I - "$XB/ufill.raw" <<'PY'
import struct, sys
b = open(sys.argv[1], 'rb').read()
sys.exit(0 if len(b) == 1280 * 800 * 4 and all(
    struct.unpack_from('<I', b, (y * 1280 + x) * 4)[0] == ((x * 3 + y * 5) & 0xFFFFFF)
    for y in range(800) for x in range(0, 1280, 7)) else 1)
PY
    then
        echo "  PASS: --until-serial stops at its line and no other, and --fb under --gop dumps the framebuffer whole"
    else
        echo "  FAIL: --until-serial or the --gop framebuffer dump"; fail=1
        tail -1 "$XB/ufill.err" | sed 's/^/        /'
    fi
    # The three ways --uefi is refused before it starts, each its own status.
    "$XE" --uefi="$XB/uesp-none" >/dev/null 2>"$XB/u9a.err"; XU9A=$?
    "$XE" --uefi="$XB/uesp-refuse" "$XW" >/dev/null 2>"$XB/u9b.err"; XU9B=$?
    rm -rf "$XB/uesp-bad"; mkdir -p "$XB/uesp-bad/EFI/BOOT"; cp "$XW" "$XB/uesp-bad/EFI/BOOT/BOOTX64.EFI"
    "$XE" --uefi="$XB/uesp-bad" >/dev/null 2>"$XB/u10.err"; XU10=$?
    if [ "$XU9A" -eq 9 ] && grep -q 'no .*EFI/BOOT/BOOTX64.EFI' "$XB/u9a.err" \
       && [ "$XU9B" -eq 9 ] && grep -q 'one boot too many' "$XB/u9b.err" \
       && [ "$XU10" -eq 10 ] && grep -q 'not an application this loader runs: no MZ' "$XB/u10.err"; then
        echo "  PASS: --uefi refuses a missing BOOTX64.EFI (9), a second boot image (9) and a non-PE (10)"
    else
        echo "  FAIL: a --uefi refusal: exits $XU9A/$XU9B/$XU10 (want 9/9/10)"; fail=1
    fi

    # --- the local APIC, against QEMU's -------------------------------------
    #
    # ApexRift's x86_64 kernel ticks from the LAPIC timer wherever there is one,
    # and morgana-x86 has one now (an xAPIC at 0xFEE00000, QEMU's default
    # qemu64). The witness prints what the firmware left, the registers' rules,
    # the timer counting down, a periodic tick delivered through the IDT, EOI,
    # the PPR holding a vector back (TPR, an in-service tick, SVR[8]), and the
    # 8259 reaching the core through LINT0 only when LINT0 is open -- every line
    # a value, none of them a count of time. QEMU's default CPU, so no -cpu.
    timeout 60 qemu-system-x86_64 -no-reboot -m 64 -display none -serial stdio \
        -kernel "$XB/lapic.img" 2>/dev/null | tr -d '\r' > "$XB/lq.out"
    timeout 120 "$XE" "$XB/lapic.img" 0x400000 2000000000 \
        2>"$XB/le.err" | tr -d '\r' > "$XB/le.out"
    if cmp -s "$XB/lq.out" "$XB/le.out" \
       && grep -q '^ticks=5$' "$XB/lq.out" && grep -q '^done$' "$XB/lq.out"; then
        echo "  PASS: the local APIC witness is byte-identical to QEMU's ($(wc -l < "$XB/lq.out") lines)"
    else
        echo "  FAIL: the local APIC witness: morgana-x86 disagrees with QEMU"; fail=1
        diff "$XB/lq.out" "$XB/le.out" 2>&1 | sed 's/^/        /' | head -12
        tail -1 "$XB/le.err" | sed 's/^/        /'
    fi
    # --no-apic IS QEMU'S `-apic` CPU, and that machine is what every PIT-only
    # row compares against. The witness's first two lines are IA32_APIC_BASE and
    # CPUID.1:EDX[9]; past them it touches the APIC page, which on this machine
    # is a stop (nothing there), and on QEMU's is unassigned memory -- so only
    # those two lines are compared, and the stop is asserted as the stop it is.
    # QEMU never finishes this witness without an APIC (it waits for ticks that
    # cannot come), so it runs 10 s into a file and the first two lines are cut.
    rm -f "$XB/lqn.ser"
    timeout 10 qemu-system-x86_64 -no-reboot -m 64 -cpu qemu64,-apic -display none \
        -serial "file:$XB/lqn.ser" -kernel "$XB/lapic.img" >/dev/null 2>&1
    tr -d '\r' < "$XB/lqn.ser" 2>/dev/null | head -2 > "$XB/lqn.out"
    timeout 120 "$XE" --no-apic "$XB/lapic.img" 0x400000 2000000000 \
        2>"$XB/len.err" | tr -d '\r' | head -2 > "$XB/len.out"
    if cmp -s "$XB/lqn.out" "$XB/len.out" && grep -q '^cpuid_apic=0$' "$XB/len.out" \
       && grep -q 'address outside RAM' "$XB/len.err"; then
        echo "  PASS: --no-apic answers IA32_APIC_BASE and CPUID as QEMU's -apic CPU does, and has no APIC page"
    else
        echo "  FAIL: --no-apic is not QEMU's -apic CPU"; fail=1
        diff "$XB/lqn.out" "$XB/len.out" 2>&1 | sed 's/^/        /' | head -6
        tail -1 "$XB/len.err" | sed 's/^/        /'
    fi

    # --- the ACPI tables and the PM timer ------------------------------------
    #
    # What the kernel's multiboot path reads before it can calibrate anything:
    # the RSDP by the legacy scan, the FADT's PM timer and power-management
    # block, the whole MADT, and the PM timer itself -- 24 bits, and 10 ms of it
    # is 10 ms of the APIC timer. `-m 512`, because the tables sit at the top of
    # RAM under SeaBIOS and here.
    timeout 60 qemu-system-x86_64 -no-reboot -m 512 -display none -serial stdio \
        -kernel "$XB/acpi.img" 2>/dev/null | tr -d '\r' > "$XB/aq.out"
    timeout 120 "$XE" "$XB/acpi.img" 0x400000 2000000000 \
        2>"$XB/ae.err" | tr -d '\r' > "$XB/ae.out"
    if cmp -s "$XB/aq.out" "$XB/ae.out" \
       && grep -q '^pm_10ms_is_10ms_of_apic_within_5pct=1$' "$XB/aq.out" && grep -q '^done$' "$XB/aq.out"; then
        echo "  PASS: the ACPI tables and the PM timer are byte-identical to QEMU's ($(wc -l < "$XB/aq.out") lines)"
    else
        echo "  FAIL: the ACPI tables or the PM timer: morgana-x86 disagrees with QEMU"; fail=1
        diff "$XB/aq.out" "$XB/ae.out" 2>&1 | sed 's/^/        /' | head -12
        tail -1 "$XB/ae.err" | sed 's/^/        /'
    fi

    # --- the CPU's identity ----------------------------------------------------
    #
    # CPUID as QEMU's TCG qemu64 answers it, every leaf and the one above each
    # maximum, with the APIC and without it (`-cpu qemu64,-apic` / --no-apic);
    # the same CPU the UEFI facts row reads under OVMF.
    XCPOK=1
    for xv in apic noapic; do
        xqc=""; xec=""
        if [ "$xv" = noapic ]; then xqc="-cpu qemu64,-apic"; xec="--no-apic"; fi
        timeout 60 qemu-system-x86_64 -no-reboot -m 512 $xqc -display none -serial stdio \
            -kernel "$XB/cpuid.img" 2>/dev/null | tr -d '\r' > "$XB/cpq-$xv.out"
        timeout 60 "$XE" $xec "$XB/cpuid.img" 0x400000 200000000 2>/dev/null | tr -d '\r' > "$XB/cpe-$xv.out"
        if ! cmp -s "$XB/cpq-$xv.out" "$XB/cpe-$xv.out" || ! grep -q '^done$' "$XB/cpq-$xv.out"; then
            XCPOK=0; diff "$XB/cpq-$xv.out" "$XB/cpe-$xv.out" 2>&1 | sed 's/^/        /' | head -6
        fi
    done
    if [ "$XCPOK" -eq 1 ]; then
        echo "  PASS: CPUID is QEMU's qemu64, leaf for leaf, with the APIC and without it ($(grep -c '^cpuid' "$XB/cpq-apic.out") leaves)"
    else
        echo "  FAIL: CPUID differs from QEMU's qemu64"; fail=1
    fi

    # --- x2APIC, against KVM --------------------------------------------------
    #
    # The laptop hands its APIC over in x2APIC mode, and QEMU's TCG has none, so
    # the reference here is QEMU on KVM (`-accel kvm -cpu qemu64,+x2apic`), whose
    # APIC follows the SDM where TCG's does not: the LVTs keep only their defined
    # bits, clearing SVR[8] masks every LVT, EOI and SELF IPI are MSRs. The
    # witness steers around what KVM on this AMD host does its own way (see its
    # header). Serial to a file: a hung KVM run killed by `timeout` loses a
    # piped transcript. Without /dev/kvm these rows SKIP, counted.
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
        rm -f "$XB/xk.ser"
        timeout 60 qemu-system-x86_64 -accel kvm -cpu qemu64,+x2apic -no-reboot -m 64 -display none \
            -serial "file:$XB/xk.ser" -kernel "$XB/x2.img" >/dev/null 2>&1
        tr -d '\r' < "$XB/xk.ser" > "$XB/xk.out" 2>/dev/null
        timeout 120 "$XE" --x2apic "$XB/x2.img" 0x400000 2000000000 \
            2>"$XB/xe.err" | tr -d '\r' > "$XB/xe.out"
        if cmp -s "$XB/xk.out" "$XB/xe.out" \
           && grep -q '^x2_apic_base=fee00d00$' "$XB/xk.out" && grep -q '^done$' "$XB/xk.out"; then
            echo "  PASS: the x2APIC witness is byte-identical to KVM's ($(wc -l < "$XB/xk.out") lines)"
        else
            echo "  FAIL: the x2APIC witness: morgana-x86 --x2apic disagrees with KVM"; fail=1
            diff "$XB/xk.out" "$XB/xe.out" 2>&1 | sed 's/^/        /' | head -12
            tail -1 "$XB/xe.err" | sed 's/^/        /'
        fi
    else
        echo "  SKIP: /dev/kvm is not usable here, so the x2APIC witness was not compared with KVM"
    fi
    # x2APIC IS OFFERED ONLY WITH --x2apic, as QEMU's TCG offers none: without
    # the flag CPUID.1:ECX[21] is 0 and setting EXTD is a #GP, named.
    timeout 60 "$XE" "$XB/x2.img" 0x400000 2000000000 >"$XB/xn.out" 2>"$XB/xn.err"
    if grep -q '^cpuid_x2apic=0$' "$XB/xn.out" \
       && grep -q 'a #GP this machine does not deliver (IA32_APIC_BASE.EXTD on a CPU without x2APIC)' "$XB/xn.err"; then
        echo "  PASS: without --x2apic there is no x2APIC: CPUID says 0 and EXTD is refused as a #GP"
    else
        echo "  FAIL: x2APIC is reachable without --x2apic"; fail=1
        tail -1 "$XB/xn.err" | sed 's/^/        /'
    fi

    # --- the rules the SDM answers with #GP -------------------------------------
    #
    # This machine delivers no exceptions, so it STOPS on each, named; KVM
    # delivers it and the witness prints GP. One letter per rule, typed at the
    # guest (see the witness header). Every rule must stop morgana-x86 with its
    # own words; KVM must agree it is a #GP for every one but `f`, a non-zero
    # write to the x2APIC EOI register -- the SDM's rule, which KVM does not
    # enforce (measured), and which the laptop's Intel CPU is held to.
    XGPOK=1
    XGPKVM=1
    for xg in "a:an x2APIC MSR read outside x2APIC mode" \
              "b:IA32_APIC_BASE.EXTD without EN" \
              "c:IA32_APIC_BASE: x2APIC back to xAPIC" \
              "d:IA32_APIC_BASE: disabled straight to x2APIC" \
              "e:a read of the x2APIC EOI register" \
              "f:a non-zero write to the x2APIC EOI register" \
              "g:a non-zero write to the x2APIC ESR" \
              "h:a write to a read-only or reserved x2APIC MSR" \
              "i:a read of a reserved x2APIC MSR" \
              "j:an x2APIC write with bits 63:32 set" \
              "k:IA32_APIC_BASE with reserved bits 7:0 or 9 set"; do
        xl="${xg%%:*}"; xn="${xg#*:}"
        if ! printf "$xl\n" | timeout 60 "$XE" --x2apic "$XB/gp.img" 0x400000 50000000 2>&1 >"$XB/gp-$xl.out" \
             | tail -1 | grep -qF "a #GP this machine does not deliver ($xn)" \
           || ! grep -q '^ok$' "$XB/gp-$xl.out"; then
            XGPOK=0; echo "        rule $xl did not stop morgana-x86 as: $xn"
        fi
        if [ "$xl" != f ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
            xk="$( (sleep 1; printf "\n$xl\n") | timeout 20 qemu-system-x86_64 -accel kvm -cpu qemu64,+x2apic \
                  -no-reboot -m 64 -display none -serial stdio -kernel "$XB/gp.img" 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
            [ "$xk" = "ok GP " ] || { XGPKVM=0; echo "        rule $xl under KVM printed: $xk"; }
        fi
    done
    if [ "$XGPOK" -eq 1 ]; then
        echo "  PASS: every x2APIC / IA32_APIC_BASE #GP rule (11) stops morgana-x86 and names the rule"
    else
        echo "  FAIL: an x2APIC #GP rule was not refused as itself"; fail=1
    fi
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
        if [ "$XGPKVM" -eq 1 ]; then
            echo "  PASS: and KVM raises #GP on the same 10 (the EOI write it does not enforce excepted)"
        else
            echo "  FAIL: KVM does not raise #GP where morgana-x86 refuses"; fail=1
        fi
    else
        echo "  SKIP: /dev/kvm is not usable here, so the #GP rules were not confirmed against KVM"
    fi
    # THE REFUSALS THAT ARE NOT #GP: requests the model declines by design, each
    # a stop with its own words rather than a guess (the same witness, morgana-x86
    # only -- these addresses are not mapped for QEMU there).
    XRFOK=1
    for xg in "l:the xAPIC page was accessed in x2APIC mode" \
              "m:an ICR write: IPIs are not modelled (one CPU)" \
              "n:a read of an xAPIC register this model does not have" \
              "o:an xAPIC register access that is not 32 bits at a 16-byte boundary" \
              "p:the 8259 asserted through a LINT0 whose delivery mode is not ExtINT" \
              "q:the APIC page moved inside RAM, which this model does not overlay" \
              "s:the IOAPIC, which the MADT describes and this model does not"; do
        xl="${xg%%:*}"; xn="${xg#*:}"
        if ! printf "$xl\n" | timeout 60 "$XE" --x2apic "$XB/gp.img" 0x400000 50000000 2>&1 >/dev/null \
             | tail -1 | grep -qF "a local APIC request this model refuses ($xn)"; then
            XRFOK=0; echo "        refusal $xl did not stop morgana-x86 as: $xn"
        fi
    done
    if [ "$XRFOK" -eq 1 ]; then
        echo "  PASS: and the 7 APIC requests the model declines each stop it, named"
    else
        echo "  FAIL: an APIC request the model declines was not refused as itself"; fail=1
    fi
    # A DISABLED APIC'S TIMER WAKES NOTHING: a periodic timer armed, EN cleared,
    # `sti; hlt` with nothing else armed is a machine asleep for ever -- here,
    # the orderly hlt stop. Before the fix its timer still woke the hlt and the
    # run went on to "no fault" (review I-1).
    if printf 'r\n' | timeout 60 "$XE" --x2apic "$XB/gp.img" 0x400000 50000000 2>&1 >/dev/null \
         | tail -1 | grep -q 'stopped -- hlt at rip'; then
        echo "  PASS: an APIC disabled in IA32_APIC_BASE has a timer that wakes nothing"
    else
        echo "  FAIL: a disabled APIC's timer still woke the core"; fail=1
    fi
    # --no-apic HAS NO x2APIC MSRS: 0x800+ is a #GP there, not a silent zero.
    if printf 'a\n' | timeout 60 "$XE" --no-apic "$XB/gp.img" 0x400000 50000000 2>&1 >/dev/null \
         | tail -1 | grep -qF 'a #GP this machine does not deliver (an x2APIC MSR on a CPU without a local APIC (--no-apic))'; then
        echo "  PASS: without a local APIC the x2APIC MSRs are a #GP, named"
    else
        echo "  FAIL: --no-apic answered an x2APIC MSR"; fail=1
    fi
    # AND THE TWO FLAGS THAT CONTRADICT EACH OTHER ARE REFUSED, exit 3.
    "$XE" --no-apic --x2apic "$XB/gp.img" >/dev/null 2>"$XB/flags.err"; XFRC=$?
    if [ "$XFRC" -eq 3 ] && grep -q 'x2APIC is a mode of the local APIC' "$XB/flags.err"; then
        echo "  PASS: --no-apic with --x2apic is refused (exit 3) and says why"
    else
        echo "  FAIL: --no-apic --x2apic was not refused as itself (exit $XFRC)"; fail=1
    fi
    # AND A LETTER THAT BREAKS NOTHING RUNS TO THE END, so the rows above are
    # about the rule and not about the witness stopping anyway.
    if printf 'z\n' | timeout 60 "$XE" --x2apic "$XB/gp.img" 0x400000 50000000 2>/dev/null | grep -q '^no fault$'; then
        echo "  PASS: and with no rule broken the same witness runs to its end"
    else
        echo "  FAIL: the #GP witness stops without a rule broken"; fail=1
    fi
fi

# --- morgana-a64 against QEMU ------------------------------------------------
#
# THE COMPARISON IS THE TEST (see scripts/a64-vs-qemu.sh). Each witness below
# is a self-contained guest: KernRift's std for the PL011 and strings, and
# tests/guest/arm64 for the vectors and the MMU. Why each one exists, and which
# mutations of the emulator each is confirmed to kill, is in docs/EMULATOR.md
# and in the fixture's own header.
#
# THE BUDGETS ARE CUT DOWN because the witnesses park in `while 1 { }` after
# printing, so the timeouts are the whole cost of a comparison. Cutting both
# sides short is safe precisely because the transcripts are compared: output
# lost to a short budget shows up as a difference, never as a pass.
echo "=== morgana-a64 vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    for f in a64_smoke a64_vec_witness a64_mmu_el1_witness a64_mmu_l3_witness a64_ttbr1_witness a64_el0_witness; do
        out="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/scripts/a64-vs-qemu.sh" \
               "$DIR/tests/fixtures/$f.kr" 2>&1)"
        if printf '%s' "$out" | grep -q '^PASS:'; then
            echo "  PASS: $f agrees with qemu byte for byte"
        else
            echo "  FAIL: $f differs from qemu"; fail=1
            printf '%s\n' "$out" | sed 's/^/      /' | head -12
        fi
    done
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the comparison cannot run"; fail=1
fi

# --- morgana-a64: the acquire/release and exclusive instructions ----------------------
#
# A SEPARATE SECTION, NOT A TENTH ENTRY IN THE LOOP ABOVE. Those nine are this
# emulator's regression guard and are deliberately left exactly as they are.
#
# THE HOLE THIS CLOSES WAS FOUND BY AN IMAGE, NOT BY A ROW, which is the reason
# the row exists now. No arm64 fixture in this tree used an atomic, so morgana-a64
# having no load/store-exclusive family at all was invisible: under
# --machine=begonia the real handset image ran 121,577,789 instructions and
# halted on 0xc89ffe98 -- STLR X24, [X20], which KernRift emits for
# atomic_store. The same family carries LDAR, the LDAXR/STLXR retry loops behind
# atomic_add/sub/and/or/xor and atomic_cas, and the narrow STLRB/STLRH/LDARB/
# LDARH the volatile device accessors compile to.
#
# AND IT IS COMPARED AGAINST QEMU, because "morgana-a64 no longer halts" would be
# satisfied by a decoder that skipped the instruction. What matters is that
# STLXR reports 0 on success and 1 on failure, that the read-modify-writes
# return the OLD value, and that the narrow forms touch exactly their own width
# and zero-extend -- and QEMU is an implementation nobody here wrote.
echo "=== morgana-a64 atomics vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    atout="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/scripts/a64-vs-qemu.sh" \
             "$DIR/tests/fixtures/a64_atomic_witness.kr" 2>&1)"
    if printf '%s' "$atout" | grep -q '^PASS:'; then
        echo "  PASS: the acquire/release and exclusive family agrees with qemu"
    else
        echo "  FAIL: morgana-a64's atomics differ from qemu"; fail=1
        printf '%s\n' "$atout" | sed 's/^/      /' | head -14
    fi
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the atomics comparison cannot run"; fail=1
fi

# --- morgana-a64: accesses across a 64 KiB chunk boundary ----------------------
#
# Guest RAM is a table of 64 KiB chunks, allocated on first write (so the
# phone's 256 MiB program arena can hold a 1 GiB window). An unaligned access
# that crosses from one chunk into the next must touch both. Every width at
# every split is stored and read back, whole and byte by byte, and compared
# with QEMU, which knows nothing of chunks.
echo "=== morgana-a64 chunk boundaries vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    stout="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/scripts/a64-vs-qemu.sh" \
             "$DIR/tests/fixtures/a64_straddle.kr" 2>&1)"
    if printf '%s' "$stout" | grep -q '^PASS:'; then
        echo "  PASS: loads and stores across a 64 KiB boundary agree with qemu"
    else
        echo "  FAIL: morgana-a64 differs from qemu across a 64 KiB boundary"; fail=1
        printf '%s\n' "$stout" | sed 's/^/      /' | head -14
    fi
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the chunk-boundary comparison cannot run"; fail=1
fi

# --- morgana-a64: what PSTATE an exception handler runs with --------------------
#
# Taking ANY exception to EL1 sets the level to EL1 (so SP is SP_EL1) and all
# four of PSTATE.{D,A,I,F}. ApexRift found two places its a64emu -- this
# emulator's ancestor -- got that wrong, and morgana-a64 had both: an SVC or a
# synchronous fault left DAIF as it was (so a timer tick could land inside a
# service), and an IRQ that interrupted an EL0 program ran the kernel's
# handler at EL0, on the program's own stack. Each fixture takes one exception
# and prints CurrentEL, DAIF and the stack from inside the handler; QEMU is
# the reference. (Reported by ApexRift, 2026-11-23.)
echo "=== morgana-a64 exception entry vs qemu ==="
if command -v qemu-system-aarch64 >/dev/null 2>&1; then
    for f in a64_exc_svc a64_exc_fault a64_exc_irq_el0; do
        exout="$(QEMU_SECS=12 EMU_STEPS=3000000 "$DIR/scripts/a64-vs-qemu.sh" \
                 "$DIR/tests/fixtures/$f.kr" 2>&1)"
        if printf '%s' "$exout" | grep -q '^PASS:'; then
            echo "  PASS: $f -- the handler's level, masks and stack agree with qemu"
        else
            echo "  FAIL: $f -- the handler's level, masks or stack differ from qemu"; fail=1
            printf '%s\n' "$exout" | sed 's/^/      /' | head -16
        fi
    done
else
    echo "  FAIL: qemu-system-aarch64 is absent, so the exception-entry comparison cannot run"; fail=1
fi

# --- morgana-a64 --machine=begonia ---------------------------------------------------
#
# A SECOND MACHINE IN THE SAME EMULATOR, so an image can be run on the desktop
# before it is swapped onto a handset that has no console to explain itself with.
# The profile is the phone's window and the phone's clock; the stubs and the
# verdict come later.
#
# THE FIRST ROW HERE IS THE ONE PROTECTING EVERYTHING ABOVE. The nine QEMU
# comparisons are run with -m 512 and they are this emulator's only external
# evidence, so the default machine must stay exactly what it was: a 512 MiB
# window at 0x40000000, 62.5 MHz, and a device tree in x0. --machine=begonia
# moves all three, and a profile that leaked into the default would break every
# comparison in a way that reads as an emulator bug rather than as a flag.
#
# THE WINDOW IS 1 GiB BECAUSE OF THE FRAMEBUFFER, and the numbers come out of
# boards/begonia/board_begonia.kr rather than out of prose: BEGONIA_FB_BASE
# 0x7E605000 minus BEGONIA_FB_SCANOUT_OFFSET 0x269C50 is 0x7E39B3B0, and
# BEGONIA_VRAM 0x17E8000 bytes of paint end at 0x7FB833B0 -- outside the 512 MiB
# the comparisons use, inside 1 GiB.
#
# 13 MHz IS NOT COSMETIC. CNTVCT advances with instructions here, so CNTFRQ is
# the exchange rate between a timed wait in the guest and host seconds, and the
# boot path this profile exists to run is full of timed waits.
#
# dtb none IS A CLAIM ABOUT THE BOOT PROTOCOL. This handset's bootloader passes
# no tree -- boards/begonia harvests one out of the stock boot image instead --
# so the profile must hand the guest nothing and x0 must be zero. It is reported
# in the trailer because it is otherwise unobservable: the guest overwrites x0
# within a few instructions of entry.
echo "=== morgana-a64 --machine=begonia ==="
MW="$(mktemp -d)"
# GATE STRUCTURAL INVARIANT: a row added to this section with no mutant behind
# it goes unnoticed by everything else here, because nothing else counts rows.
# So the section's own PASS count is asserted against a number declared below,
# and DRIFT -- one more or one fewer PASS line than expected -- fails on its
# own, whether the change was a row added without a mutant, a row silently
# dropped, or a row that stopped being reached. Captured via `tee` through a
# duplicated fd rather than a manual counter next to each row, because a
# manual counter is exactly the kind of bookkeeping a new row's author forgets
# in the same way they might forget a mutant.
BEGONIA_ROWS="$MW.rows"
: > "$BEGONIA_ROWS"
exec 5>&1
exec 1> >(tee -a "$BEGONIA_ROWS" >&5)
# THE PROCESS SUBSTITUTION ABOVE RUNS ASYNCHRONOUSLY, AND THAT IS A RACE, NOT
# A DETAIL. Closing fd 1 back to fd 5 below only signals EOF to `tee`; it does
# not wait for `tee` to have read and flushed the section's own output before
# `grep -c` below reads $BEGONIA_ROWS. Without this $! + wait, the row count
# is read while tee may still be mid-flush, and the failure is exactly the
# kind that looks like nothing is wrong: reproduced statistically, a synthetic
# of this same shape pinned to one CPU (`taskset -c 0`) miscounted in 383 of
# 400 runs, and the real section here miscounted in 6 of 120 -- silent on an
# idle multi-core host, which is why it went unnoticed the first time. `$!`
# right after the process substitution is `tee`'s own PID; waiting on it after
# the redirect is restored forces this shell to block until every byte is on
# disk, and the same adversarial run (`taskset -c 0`, 400 iterations) shows
# 0 miscounts with this fix in place.
BEGONIA_TEE_PID=$!
# Whether the per-block rows run at all depends on whether a begonia kernel
# Image was supplied (MORGANA_BEGONIA_IMAGE), so the expected count has two
# values, not one --
# still a declared number either way, never inferred from what happened to run.
BEG_IMG="${MORGANA_BEGONIA_IMAGE:-}"
if [ -n "$BEG_IMG" ] && [ -f "$BEG_IMG" ]; then
    BEGONIA_PASS_EXPECT=20
else
    BEGONIA_PASS_EXPECT=12
fi
if "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_smoke.kr" -o "$MW/img" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_unmodelled_witness.kr" -o "$MW/unimg" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_beg_window_witness.kr" -o "$MW/bwimg" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_memhog.kr" -o "$MW/hogimg" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 \
        "$DIR/tests/fixtures/a64_readwide.kr" -o "$MW/rwimg" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/src/morgana-a64.kr" \
        -o "$MW/emu" >/dev/null 2>&1; then
    "$MW/emu" "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/virt.err"
    "$MW/emu" --machine=begonia "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/beg.err"
    if grep -q '^  machine virt  ram 0x40000000+0x20000000  cntfrq 62500000  dtb 0x48000000$' "$MW/virt.err"; then
        echo "  PASS: the default machine is still virt, 512 MiB, 62.5 MHz, with a tree"
    else
        echo "  FAIL: the default machine moved -- every qemu comparison runs against it"; fail=1
        grep '^  machine ' "$MW/virt.err" | sed 's/^/      /'
    fi
    if grep -q '^  machine begonia  ram 0x40000000+0x40000000  cntfrq 13000000  dtb none$' "$MW/beg.err"; then
        echo "  PASS: --machine=begonia is a 1 GiB window at 13 MHz with no device tree"
    else
        echo "  FAIL: the begonia profile is not the window, the clock or the tree it claims"; fail=1
        grep '^  machine ' "$MW/beg.err" | sed 's/^/      /'
    fi
    # AN UNKNOWN PROFILE IS REFUSED, NOT DEFAULTED. Falling back to virt would
    # run a phone image against QEMU's board and hand back a stopping point that
    # means nothing -- a typo would come back as a result. So it must exit 2 AND
    # it must not have run: a refusal that still emulated is a refusal in name.
    "$MW/emu" --machine=nosuch "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/bad.err"
    badrc=$?
    if [ $badrc -eq 2 ] && grep -q 'unknown --machine' "$MW/bad.err" && ! grep -q '^  machine ' "$MW/bad.err"; then
        echo "  PASS: an unknown --machine is refused and nothing is run"
    else
        echo "  FAIL: --machine=nosuch exited $badrc instead of refusing"; fail=1
        head -3 "$MW/bad.err" | sed 's/^/      /'
    fi
    # THE FLAG PASSED TWICE MUST LEAVE A PURE virt, NOT A HYBRID. Nothing above
    # exercises this: every other row here passes --machine once. It is exactly
    # where Task 4's wrapper would build a command line programmatically and get
    # it wrong -- `--machine=begonia --machine=virt` used to leave the run
    # LABELLED virt while the window, the GIC bases and (once this task widened
    # the profile) the GIC size all stayed begonia's, which is the hybrid the
    # `-m 512` comparison exists to rule out. The assertion is the SAME line as
    # "the default machine is still virt" above -- byte for byte -- because
    # that is the whole claim: selecting begonia and then virt must be
    # indistinguishable from never having selected begonia at all.
    "$MW/emu" --machine=begonia --machine=virt "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/toggle.err"
    if grep -q '^  machine virt  ram 0x40000000+0x20000000  cntfrq 62500000  dtb 0x48000000$' "$MW/toggle.err" \
       && grep -q '^  gic  gicd 0x08000000  gicr 0x080a0000  gicd-size 0x00010000$' "$MW/toggle.err"; then
        echo "  PASS: --machine=begonia --machine=virt restores a pure virt (window, GIC, clock)"
    else
        echo "  FAIL: --machine=begonia --machine=virt left a hybrid machine"; fail=1
        grep '^  machine \|^  gic ' "$MW/toggle.err" | sed 's/^/      /'
    fi
    # A MISSING FILE MUST SAY SO, NOT "IMAGE LARGER THAN 16 MiB". file_open
    # returns a negative errno (a huge u64) on failure, not 0 -- std/io.kr's
    # read_file already knew this. `if h == 0` never fired for a missing path,
    # so file_size(h) ran on a bogus handle and came back large enough to trip
    # the size guard instead: a missing-file problem wearing a size message.
    # PRE-EXISTING, NEWLY REACHABLE: `--machine begonia` (a space typo for
    # `--machine=begonia`, unrecognised as a flag) makes "--machine" itself
    # the positional image path -- a file that does not exist, reproduced
    # here exactly as it would happen by accident.
    "$MW/emu" --machine begonia "$MW/img" 0x40200000 3000000 >"$MW/typo.out" 2>"$MW/typo.err"
    typorc=$?
    if [ $typorc -eq 1 ] \
       && grep -q '^morgana-a64: cannot open --machine$' "$MW/typo.err" \
       && ! grep -q 'image larger than 16 MiB' "$MW/typo.err"; then
        echo "  PASS: a missing image (here, a --machine typo) says cannot open, not a size error"
    else
        echo "  FAIL: a missing image was misdiagnosed"; fail=1
        echo "      rc=$typorc"
        cat "$MW/typo.err" | sed 's/^/      /'
    fi
    # THE IMAGE IS READ INTO ALLOCATED MEMORY, SIZED FROM THE FILE. It used to
    # be read into one 16 MiB static array: the phone Image (13.5 MB) was
    # creeping up on it, and as an ApexRift ARX the static alone filled the
    # whole 16 MiB image_size limit (an ARX built from that source measured
    # 16,841,816 B on 2026-11-16). So the image goes into alloc(len), and the
    # only bound left is the guest window, which emu_load checks.
    #
    # THE WITNESS IS THE SMOKE IMAGE PADDED TO 20 MiB with zeros: past the old
    # limit, so a reader with the limit back says "larger than 16 MiB" and
    # stops; and the padding is never executed, so the run must match the
    # unpadded one line for line -- compared on stderr, the trailer (stop
    # reason, pc, step count), because under begonia the smoke image's UART
    # writes go to a block this profile drops and stdout is empty. All but the
    # `ram` line, which must differ: the padding is 20 MiB of guest RAM the
    # load really writes. No phone Image needed.
    head -c 20971520 /dev/zero > "$MW/pad.img"
    dd if="$MW/img" of="$MW/pad.img" conv=notrunc status=none
    "$MW/emu" --machine=begonia "$MW/pad.img" 0x40200000 3000000 >/dev/null 2>"$MW/pad.err"
    "$MW/emu" --machine=begonia "$MW/img" 0x40200000 3000000 >/dev/null 2>"$MW/unpad.err"
    PADSTATIC="$(grep -c 'static u8\[EMU_IMG_MAX\]' "$DIR/src/morgana-a64.kr")"
    if ! grep -q 'larger than 16 MiB' "$MW/pad.err" \
       && grep -q '^--- morgana-a64: ' "$MW/pad.err" \
       && [ "$(grep -v '^  ram   ' "$MW/pad.err")" = "$(grep -v '^  ram   ' "$MW/unpad.err")" ] \
       && grep -q '^  steps [1-9]' "$MW/pad.err" \
       && [ "$PADSTATIC" = 0 ]; then
        echo "  PASS: a 20 MiB image loads (the image is read into allocated memory, not a 16 MiB static) and runs exactly as unpadded"
    else
        echo "  FAIL: a 20 MiB image does not load as the unpadded one does, or the 16 MiB static image buffer is still there"; fail=1
        grep -E 'larger|^--- morgana-a64' "$MW/pad.err" | sed 's/^/      /'
        echo "      static buffer declarations: $PADSTATIC"
    fi

    # THE CAP STOPS THE RUN, BY NAME. Guest RAM is materialised in 64 KiB
    # chunks on first write, and --ram-cap=MiB bounds how much. A guest that
    # goes past it must stop with "guest memory cap reached" -- never carry on
    # with its writes dropped, which would be a run that looks fine and is not.
    # The control is the same guest with no cap: it runs to the step limit and
    # materialises all 200 MiB, so it is the cap and nothing else that stops it.
    "$MW/emu" --machine=begonia --ram-cap=16 "$MW/hogimg" 0x40200000 3000000 >/dev/null 2>"$MW/hog16.err"
    hog16rc=$?
    "$MW/emu" --machine=begonia "$MW/hogimg" 0x40200000 3000000 >/dev/null 2>"$MW/hognc.err"
    HOG16="$(sed -n 's/^  ram   \([0-9]*\) KiB materialised$/\1/p' "$MW/hog16.err")"
    HOGNC="$(sed -n 's/^  ram   \([0-9]*\) KiB materialised$/\1/p' "$MW/hognc.err")"
    if [ "$hog16rc" = 1 ] \
       && grep -q '^--- morgana-a64: guest memory cap reached ---$' "$MW/hog16.err" \
       && [ -n "$HOG16" ] && [ "$HOG16" -le 16384 ] \
       && grep -q '^--- morgana-a64: step limit ---$' "$MW/hognc.err" \
       && [ -n "$HOGNC" ] && [ "$HOGNC" -ge 204800 ]; then
        echo "  PASS: --ram-cap=16 stops a 200 MiB guest by name at $HOG16 KiB; uncapped it materialises $HOGNC KiB"
    else
        echo "  FAIL: the guest-memory cap does not stop the run by name, or memory is not materialised on write"; fail=1
        echo "      capped rc=$hog16rc ram=${HOG16:-none}  uncapped ram=${HOGNC:-none}"
        grep -E '^--- morgana-a64' "$MW/hog16.err" "$MW/hognc.err" | sed 's/^/      /'
    fi

    # A READ COSTS NOTHING: 3,200 chunks read and none written must leave the
    # run's ram at the image's and the stack's few chunks (the Review Focus's
    # "a read of a never-written chunk allocates nothing", without the Image).
    "$MW/emu" --machine=begonia "$MW/rwimg" 0x40200000 3000000 >/dev/null 2>"$MW/rw.err"
    RWRAM="$(sed -n 's/^  ram   \([0-9]*\) KiB materialised$/\1/p' "$MW/rw.err")"
    if grep -q '^--- morgana-a64: wfi with no interrupt source -- end of run ---$' "$MW/rw.err" \
       && [ -n "$RWRAM" ] && [ "$RWRAM" -le 1024 ]; then
        echo "  PASS: reading 200 MiB of never-written guest RAM materialises none of it ($RWRAM KiB in all)"
    else
        echo "  FAIL: reads of never-written guest RAM materialise it (ram ${RWRAM:-none} KiB)"; fail=1
        grep -E '^--- morgana-a64' "$MW/rw.err" | sed 's/^/      /'
    fi

    # THE HEARTBEAT: a service call every 1,048,576 steps. As an ApexRift ARX
    # a program that runs 30 s without a service call is killed, and the
    # phone's Stage-0 run is 551 M steps with none of its own -- so the
    # emulator makes one (time_ns), whatever the guest is doing. This guest
    # spins and never stops, which is exactly the run that must still beat.
    # The count is computed here from the step budget, not written in.
    "$MW/emu" --machine=begonia "$MW/hogimg" 0x40200000 40000000 >/dev/null 2>"$MW/beat.err"
    BEATS="$(sed -n 's/^  beats \([0-9]*\)$/\1/p' "$MW/beat.err")"
    BEATW=$((40000000 / 1048576))
    if grep -q '^--- morgana-a64: step limit ---$' "$MW/beat.err" && [ "${BEATS:-x}" = "$BEATW" ]; then
        echo "  PASS: a 40 M-step spinning run makes $BEATS heartbeat service calls (one per 1,048,576 steps)"
    else
        echo "  FAIL: the heartbeat did not fire once per 1,048,576 steps (beats ${BEATS:-none}, want $BEATW)"; fail=1
    fi

    # A BAD CAP IS REFUSED with its own status (6), never read as "no cap":
    # a typo there would otherwise run the phone's preflight without the bound
    # it is meant to prove.
    capbad=""
    for cv in x 0 "" 12x 2000; do
        "$MW/emu" --machine=begonia "--ram-cap=$cv" "$MW/img" 0x40200000 1000 >/dev/null 2>"$MW/capbad.err"
        cbrc=$?
        if [ "$cbrc" != 6 ] || ! grep -q '^morgana-a64: --ram-cap= takes a whole number of MiB, 1 to 1024$' "$MW/capbad.err"; then
            capbad="$capbad '$cv'(rc=$cbrc)"
        fi
    done
    if [ -z "$capbad" ]; then
        echo "  PASS: a bad --ram-cap= (x, 0, empty, 12x, 2000) exits 6 with its own message"
    else
        echo "  FAIL: a bad --ram-cap= was not refused with exit 6:$capbad"; fail=1
    fi

    # AN EXTERNAL INPUT: the begonia Image is ApexRift's build-phone/Image
    # (tools/build-begonia-boot.sh there, which needs a machine-local
    # phone-os-project checkout for the stock boot image and the touch
    # firmware). Morgana does not contain it, so these rows run only when
    # MORGANA_BEGONIA_IMAGE names one, and skip loudly otherwise. Make sure it
    # is current: a stale Image is bytes nobody can reproduce.
    if [ -n "$BEG_IMG" ] && [ -f "$BEG_IMG" ]; then
        # THE POWER WRAPPER'S WACS2 HANDSHAKE IS ANSWERED, WHICH IS WHAT LETS
        # THE RUN LEAVE THE PMIC PROBE AT ALL. boards/begonia/pwrap.kr reads the
        # wrapper's state machine out of bits 18:16 of WACS2_RDATA, so a register
        # answering zero says IDLE for ever: pwrap_read16 waits 200,000 polls for
        # WFVLDCLR, gives up, and the next read does it again. Measured before
        # this block existed: 24 PMIC transactions in 200 M instructions.
        #
        # THE WITNESS IS THE VLDCLR WRITE, not the command. boards/begonia's
        # pwrap_read16 only reaches `pwrap_wr(PWRAP_WACS2_VLDCLR, 1)` AFTER
        # pwrap_wait_fsm(PWRAP_FSM_WFVLDCLR) has returned, so that line in the
        # log is the guest saying the handshake completed -- a command accepted
        # and a data register read prove nothing on their own.
        #
        # AND THE COUNT, because one completed transaction would satisfy the log
        # while a broken FSM still cost 200,000 polls for the next. Twenty in
        # forty thousand instructions is roughly thirty instructions per PMIC
        # register, which is the whole point of modelling this block.
        "$MW/emu" --devlog --machine=begonia "$BEG_IMG" 0x40080000 40000 \
            >/dev/null 2>"$MW/pwrap.err"
        PWR="$(sed -n 's/^  pwrap  pmic-r \([0-9]*\)  pmic-w .*$/\1/p' "$MW/pwrap.err")"
        if grep -q 'WACS2_CMD: PMIC read accepted; FSM -> WFVLDCLR' "$MW/pwrap.err" \
           && grep -q 'WACS2_RDATA: FSM in bits 18:16' "$MW/pwrap.err" \
           && grep -q 'WACS2_VLDCLR: valid cleared; FSM -> IDLE' "$MW/pwrap.err" \
           && [ -n "${PWR:-}" ] && [ "$PWR" -ge 20 ]; then
            echo "  PASS: the power wrapper answers the WACS2 handshake ($PWR PMIC reads in 40k steps)"
        else
            echo "  FAIL: the WACS2 handshake is not answered -- the PMIC probe still polls"; fail=1
            grep -E '^\[dev\] pwrap|^  pwrap ' "$MW/pwrap.err" | head -6 | sed 's/^/      /'
        fi
        # BLOCK 2: THE I2C BUS ANSWERS AT ONCE, AND WHAT IT ANSWERS IS "NOBODY
        # IS THERE". With the power wrapper answered, the next thing the boot
        # got stuck in was i2c5 at 0x11016000: 2,000,012 accesses, because
        # mtk_i2c.kr polls I2C_INTR_STAT `while spins < 2000000` and a status
        # register reading zero sets neither TRANSAC_COMP nor ACKERR -- so the
        # guest cannot tell "nobody answered" from "not finished yet".
        #
        # THE ROW IS ABOUT THE POLL COUNT, because a model that completed the
        # transfer expensively would satisfy every grep here. One start against
        # one status poll is the property; the bound is four per transfer so a
        # reordering of the driver's own acknowledge does not read as a
        # regression.
        #
        # AND ABOUT THE VALUE 2, which is I2C_ACKERR. Answering TRANSAC_COMP
        # instead would also terminate cheaply and would be a LIE: mt6360's own
        # test is that DEV_INFO's top nibble is 5, so a completed transfer with
        # an empty FIFO reports a chip that answered with a bad signature rather
        # than no chip at all.
        "$MW/emu" --devlog --machine=begonia "$BEG_IMG" 0x40080000 600000 \
            >/dev/null 2>"$MW/i2c.err"
        I2CS="$(sed -n 's/^  i2c  starts \([0-9]*\)  polls .*$/\1/p' "$MW/i2c.err")"
        I2CP="$(sed -n 's/^  i2c  starts [0-9]*  polls \([0-9]*\)  other .*$/\1/p' "$MW/i2c.err")"
        if grep -q 'I2C_START: transaction runs at once and NACKs' "$MW/i2c.err" \
           && grep -q 'i2c +0x0000000c R 0x00000002' "$MW/i2c.err" \
           && [ -n "${I2CS:-}" ] && [ "$I2CS" -ge 1 ] \
           && [ -n "${I2CP:-}" ] && [ "$I2CP" -le $(( 4 * I2CS )) ]; then
            echo "  PASS: the i2c bus NACKs at once ($I2CS transfer, $I2CP status poll)"
        else
            echo "  FAIL: the i2c transfer does not NACK at once -- the bus still spins"; fail=1
            grep -E '^\[dev\] i2c|^  i2c ' "$MW/i2c.err" | head -6 | sed 's/^/      /'
        fi
        # BLOCK 4: THE WATCHDOG, WHICH COSTS NOTHING AND IS MODELLED ANYWAY.
        # Zero already terminated here -- the boot touches TOPRGU eight times in
        # a whole run and never waits on it -- so this block is not about speed.
        # It is about the log being able to say WHICH of those eight accesses
        # armed a watchdog, which pet it, and which read a reset source, instead
        # of calling all eight "block not modelled".
        #
        # AND IT IS FALSIFIABLE, which is why it gets a row rather than a
        # comment. Three of the model's decisions change what the guest does:
        # MODE's 0x22 key (board_begonia.kr: "a write without 0x22 in the top
        # byte is ignored, so a disable that forgets it silently leaves the
        # watchdog armed"), RESTART's 0x1971 pet key, and -- the interesting one
        # -- NONRST starting COLD AND UNTAGGED. begonia_boot_attempts() reads
        # that register and treats an untagged value as zero; a model that
        # STARTED tagged 3 would send the boot down the "three failed boots,
        # stop trying" path, which disables the watchdog and marks the PMIC for
        # fastboot. So `arm 1` is a statement that the profile presents a COLD
        # machine, not just that a register exists. The register is no longer
        # DROPPED on write, though (see the dedicated read-after-write probe in
        # a64_unmodelled_witness.kr below): within this one boot it now behaves
        # like ordinary memory, which is what stops the emulated machine from
        # disagreeing with itself about how many boots it has seen.
        "$MW/emu" --devlog --machine=begonia "$BEG_IMG" 0x40080000 1000000 \
            >/dev/null 2>"$MW/wdt.err"
        if grep -q 'NONRST: cold at boot; read-after-write honoured within this run' "$MW/wdt.err" \
           && grep -q 'NONRST: stored -- cold at the next boot, honoured within this one' "$MW/wdt.err" \
           && grep -q 'MODE: watchdog ARMED' "$MW/wdt.err" \
           && grep -q 'RESTART: pet' "$MW/wdt.err" \
           && grep -q '^  toprgu  arm 1  disable 0  pet 1  other 0$' "$MW/wdt.err"; then
            echo "  PASS: the watchdog is armed and pet on a cold machine, and the log says so"
        else
            echo "  FAIL: the watchdog block is not named, or the boot took the failed-boot path"; fail=1
            grep -E '^\[dev\] toprgu|^  toprgu ' "$MW/wdt.err" | head -8 | sed 's/^/      /'
        fi
        # BLOCK 5: THE TOUCH PROBE, WHICH IS FOUR ADDRESS RANGES AND ONE
        # SEQUENCE. boards/begonia/nvt.kr's nvt_probe() ungates SPI5's clock in
        # INFRACFG_AO at 0x10001000, biases GPIO 1 in the iocfg block at
        # 0x11F20000, muxes four pins through the pin controller at 0x10005000,
        # and then talks to SPI5 at 0x11019000. Naming two of the four would
        # leave the log calling the others "block not modelled" in the middle of
        # a sequence whose whole interest is its order.
        #
        # THE BUDGET IS 130 MILLION BECAUSE THAT IS WHERE THE PROBE IS. The boot
        # spends about a hundred million instructions before it, and this row
        # costs the seven seconds that takes -- which is also the first honest
        # measurement of what a pre-flight will cost a swap.
        #
        # THE POLL COUNT IS AN ASSERTION THAT THE MODEL DOES NOT INVENT A CHIP.
        # There is no NT36672A here, so SPI_STATUS0's done bit must never set
        # and spi_wait_done must give up after its 200 ms. A model that
        # completed the transfer would hand nvt_read_chip_id six zero bytes, and
        # nvt_id_plausible reads all-zero as "MISO is not muxed" -- a specific
        # wrong statement about the wiring instead of the true one, that nothing
        # answered. So a LOW poll count is the failure here, not the success.
        #
        # ONE 130 M RUN SERVES TWO ROWS. The GIC row below reads the same
        # capture: by 130 million instructions the boot has probed the
        # controller and taken hundreds of timer interrupts, so asking for it
        # separately would cost another seven seconds to learn nothing new.
        "$MW/emu" --machine=begonia "$BEG_IMG" 0x40080000 130000000 \
            >/dev/null 2>"$MW/deep.err"
        # READ AND WRITE, SEPARATELY. A single combined counter per block
        # cannot tell a dispatch that lost its READ half from one that lost
        # its WRITE half -- the other direction keeps the counter moving
        # either way. That is how three mutants (P1-P3) survived the first
        # version of this row, and the fix was to check both directions here
        # rather than to make the mutants remove both (Task 2 review Minor 6).
        TACT="$(sed -n 's/^  touch  spi-act \([0-9]*\)  spi-poll .*$/\1/p' "$MW/deep.err")"
        TPOLL="$(sed -n 's/^  touch  spi-act [0-9]*  spi-poll \([0-9]*\)  pio-r .*$/\1/p' "$MW/deep.err")"
        TPIOR="$(sed -n 's/^  touch  .*  pio-r \([0-9]*\)  pio-w .*$/\1/p' "$MW/deep.err")"
        TPIOW="$(sed -n 's/^  touch  .*  pio-w \([0-9]*\)  iocfg-r .*$/\1/p' "$MW/deep.err")"
        TIOCR="$(sed -n 's/^  touch  .*  iocfg-r \([0-9]*\)  iocfg-w .*$/\1/p' "$MW/deep.err")"
        TIOCW="$(sed -n 's/^  touch  .*  iocfg-w \([0-9]*\)  cg-r .*$/\1/p' "$MW/deep.err")"
        TCGR="$(sed -n 's/^  touch  .*  cg-r \([0-9]*\)  cg-w .*$/\1/p' "$MW/deep.err")"
        TCGW="$(sed -n 's/^  touch  .*  cg-w \([0-9]*\)$/\1/p' "$MW/deep.err")"
        if [ -n "${TACT:-}" ] && [ "$TACT" -ge 1 ] \
           && [ -n "${TPOLL:-}" ] && [ "$TPOLL" -ge 1000 ] \
           && [ -n "${TPIOR:-}" ] && [ "$TPIOR" -ge 1 ] \
           && [ -n "${TPIOW:-}" ] && [ "$TPIOW" -ge 1 ] \
           && [ -n "${TIOCR:-}" ] && [ "$TIOCR" -ge 1 ] \
           && [ -n "${TIOCW:-}" ] && [ "$TIOCW" -ge 1 ] \
           && [ -n "${TCGR:-}" ] && [ "$TCGR" -ge 1 ] \
           && [ -n "${TCGW:-}" ] && [ "$TCGW" -ge 1 ]; then
            echo "  PASS: the touch probe reaches all four blocks and times out ($TACT transfers, $TPOLL polls)"
        else
            echo "  FAIL: the touch probe did not reach its four blocks (both directions), or a transfer completed"; fail=1
            grep -E '^  touch |^  unmodelled ' "$MW/deep.err" | sed 's/^/      /'
        fi
        # BLOCK 7: THE USB CONTROLLER, THE LAST BLOCK THIS BOOT PATH TOUCHES.
        # boards/begonia/mtu3.kr's mtu3_wait_bit0 polls a status bit `while i <
        # MTU3_SETTLE_CAP`, which is 2,000,000, twice per bring-up, and the boot
        # re-runs the bring-up while it waits for a host. Measured before this
        # block: 30,275,450 reads of the ippc window in a 1,000,000,000
        # instruction run.
        #
        # THE TWO NUMBERS SAY OPPOSITE THINGS ON PURPOSE. sts-poll must be SMALL:
        # the power-up handshake has to finish, or nothing downstream of it
        # happens. host-poll must be LARGE: MAC_COMMON_INTR is "the bits a host
        # causes", nothing here causes any of them, and a model that answered
        # otherwise would invent a host and send the boot down a path no swap
        # onto an unplugged phone takes.
        #
        # 100,000 RATHER THAN 1, AND THE NUMBER IS MEASURED. The no-host wait is
        # BEG_NOHOST_SECS of emulated time and the guest polls this register
        # through all of it, so a clean run is still waiting when the budget
        # ends: 459,948 polls in 130 M instructions. A model that answers
        # CI_RESET|CI_CONN (mtu3.kr's bits 2 and 4) lets the guest leave the
        # wait, and the count collapses to 8,096 -- which is why a bound of 1
        # would not have caught it, and did not.
        #
        # AND THE THIRD NUMBER IS THE TASK'S OWN RESULT. With this block
        # modelled, every device address this boot touches is answered by name:
        # the unmodelled count over the same run is ONE, the redistributor frame
        # at 0x0c08ffe8 that begonia.kr probes by hand and prints. A bound of
        # four rather than an equality, so that a board that adds a diagnostic
        # read does not fail a row about the USB controller.
        MU="$(grep '^  mtu3  ippc ' "$MW/deep.err")"
        MSTS="$(sed -n 's/^  mtu3  ippc [0-9]*  sts-poll \([0-9]*\)  mac .*$/\1/p' "$MW/deep.err")"
        MIPPC="$(sed -n 's/^  mtu3  ippc \([0-9]*\)  sts-poll .*$/\1/p' "$MW/deep.err")"
        MHOST="$(sed -n 's/^  mtu3  .*  host-poll \([0-9]*\)  phy .*$/\1/p' "$MW/deep.err")"
        MUNM="$(sed -n 's/^  unmodelled  r \([0-9]*\)  w .*$/\1/p' "$MW/deep.err")"
        if [ -n "${MIPPC:-}" ] && [ "$MIPPC" -ge 1 ] \
           && [ -n "${MSTS:-}" ] && [ "$MSTS" -le 20 ] \
           && [ -n "${MHOST:-}" ] && [ "$MHOST" -ge 100000 ] \
           && [ -n "${MUNM:-}" ] && [ "$MUNM" -le 4 ]; then
            echo "  PASS: USB powers up in $MSTS polls, finds no host in $MHOST, and $MUNM access is left unmodelled"
        else
            echo "  FAIL: the USB power-up did not settle, or a host was invented, or a block is unmodelled"; fail=1
            echo "      ${MU:-no mtu3 line}"
            grep '^  unmodelled ' "$MW/deep.err" | sed 's/^/      /'
        fi
        # BLOCK 6: THE GIC, WHICH IS A RE-BASE AND NOT A NEW DEVICE. morgana-a64 has
        # modelled a GICv3 since the preemption work; begonia's is at different
        # addresses, and that is the whole difference the guest can see.
        # boards/begonia/begonia.kr names both and names them twice over -- once
        # as the fallback for when LK's device tree turns out not to be there
        # (which on this handset it never is), and once in a comment that cost a
        # working configuration: "0x0c040000, NOT 0x0c080000."
        #
        # THE ASSERTION IS THAT INTERRUPTS ARRIVE, not that a register answered.
        # `irqs` in the trailer is the end of a long chain: GICD's PIDR2 said
        # GICv3, GICR_TYPER's affinity word matched this core, the
        # redistributor woke, the vectors installed, the timer started and the
        # controller forwarded. Any link broken and the count is zero -- which
        # is what the profile reported before this block, and what the handset
        # reported for a month while pointing at core 2's frame.
        GICLINE="$(grep '^  gic  gicd ' "$MW/deep.err" | head -1)"
        GIRQ="$(sed -n 's/^  el .*  irqs \([0-9]*\)  svcs .*$/\1/p' "$MW/deep.err")"
        if [ "$GICLINE" = "  gic  gicd 0x0c000000  gicr 0x0c040000  gicd-size 0x00040000" ] \
           && [ -n "${GIRQ:-}" ] && [ "$GIRQ" -gt 0 ]; then
            echo "  PASS: the GICv3 is found at begonia's addresses and delivers ($GIRQ interrupts)"
        else
            echo "  FAIL: the GIC is not re-based, or nothing was delivered"; fail=1
            echo "      ${GICLINE:-no gic line}  irqs=${GIRQ:-none}"
        fi

        # --- THE ROW THE EMULATOR PLAN OWED: THE GUEST REACHES ITS SHELL ------
        #
        # Nothing in this gate asserted the headline fact the begonia profile
        # exists to establish. The deepest row above runs 130,000,000 steps;
        # `KX SHELL` lands past 550,000,000, so a regression in any of the seven
        # blocks between them would lose the result with every other row still
        # green. The plan says so in as many words -- "TASK 3 OWES THIS ROW" --
        # and it could not be written until the handoff-log reader existed.
        #
        # THE TAG IS COMPARED AS A u64, NOT GREPPED AS TEXT. store64 writes the
        # characters reversed, so "KX SHELL" appears nowhere in the guest's
        # memory as a byte string; 0x4B58205348454C4C is the value.
        #
        # IT COSTS ABOUT A MINUTE, and that is the price of the only row that
        # proves bring-up completes. 550,959,202 steps in 56 s when measured.
        # Local-only for the same reason as the block it sits in: CI has no
        # phone-os-project checkout and so no Image to run.
        #
        # AND UNDER THE PHONE'S CAP. The run is made with --ram-cap=192, the cap
        # the on-phone preflight builds in (the 256 MiB program arena, less its
        # stack and both images), so a pass here is one the handset can
        # reproduce. It materialised about 45,700 KiB when measured
        # (2026-11-16); the row prints the figure and requires it under 192 MiB.
        "$MW/emu" --machine=begonia --ram-cap=192 --until-hlog=0x4B58205348454C4C \
            "$BEG_IMG" 0x40080000 700000000 \
            >/dev/null 2>"$MW/shell.err"
        SHRC=$?
        SHRAM="$(sed -n 's/^  ram   \([0-9]*\) KiB materialised$/\1/p' "$MW/shell.err")"
        if grep -q 'handoff tag reached' "$MW/shell.err" \
           && grep -q '0x4b58205348454c4c  FOUND' "$MW/shell.err" \
           && [ "$SHRC" = 0 ] && [ -n "$SHRAM" ] && [ "$SHRAM" -le 196608 ]; then
            SHSTEPS="$(sed -n 's/^  steps \([0-9]*\)$/\1/p' "$MW/shell.err" | head -1)"
            SHTAGS="$(sed -n 's/^  hlog  \([0-9]*\) tags$/\1/p' "$MW/shell.err")"
            echo "  PASS: the begonia image boots to KX SHELL under morgana-a64 within a 192 MiB guest-memory cap ($SHSTEPS steps, $SHTAGS tags, $SHRAM KiB materialised)"
        else
            echo "  FAIL: the begonia image did not reach KX SHELL under morgana-a64 within the 192 MiB cap (exit $SHRC, ram ${SHRAM:-none} KiB)"; fail=1
            grep -E '^--- morgana-a64|^  want|^  hlog ' "$MW/shell.err" | sed 's/^/      /'
        fi

        # AND A TRUNCATED IMAGE MUST NOT REACH IT. Without this the row above
        # could pass on a reader that answered FOUND for anything -- the tag is
        # read out of guest memory, and a reader that mistook a stale page, or
        # ignored the magic, would say yes to an image that never got there.
        # Two megabytes, within 40 M steps: past the header, nowhere near
        # bring-up BY THEN. Run for 700 M steps the same file does reach KX
        # SHELL -- its first 2 MB hold everything it executes on the way -- so
        # this is a row about the reader, not a known-bad kernel; the preflight
        # section's known-bad kernel is cut to 1,500,000 bytes.
        head -c 2000000 "$BEG_IMG" > "$MW/trunc.img"
        "$MW/emu" --machine=begonia --until-hlog=0x4B58205348454C4C \
            "$MW/trunc.img" 0x40080000 40000000 >/dev/null 2>"$MW/trunc.err"
        if grep -q '0x4b58205348454c4c  NOT FOUND' "$MW/trunc.err" \
           && ! grep -q 'handoff tag reached' "$MW/trunc.err"; then
            echo "  PASS: a truncated begonia image does not reach KX SHELL"
        else
            echo "  FAIL: a truncated image was reported as reaching KX SHELL"; fail=1
            grep -E '^--- morgana-a64|^  want' "$MW/trunc.err" | sed 's/^/      /'
        fi
    else
        echo "  SKIP: no begonia kernel Image (set MORGANA_BEGONIA_IMAGE to ApexRift's build-phone/Image)"
        echo "        so the per-block rows did not run."
    fi
    # AN UNMODELLED BLOCK MUST ANSWER, NOT HALT -- AND ONLY UNDER THIS PROFILE.
    # Halting at the first address the model does not know is right for a
    # fixture built for this emulator's own machine: every address such an image
    # touches is one somebody meant to model, so an access to anything else is a
    # bug and stopping on it is the diagnosis. It is the wrong answer for a
    # phone, which touches MediaTek blocks this file will never model.
    #
    # THE WITNESS IS A FIXTURE, NOT THE REAL IMAGE, and it used to be the real
    # image. That row asserted the boot MET something unmodelled inside a step
    # budget, and it got weaker with every block this task modelled -- it went
    # red when the watchdog was named, not because the rule broke but because
    # the boot stopped meeting an unmodelled block in a million instructions. A
    # row that fails for the right reason and reads as the wrong one is worse
    # than no row. 0x13000000 is the Mali GPU: nothing models it and nothing
    # will.
    #
    # BOTH SIDES, because "answers zero" alone would be satisfied by an emulator
    # that answered zero everywhere and had lost its abort path entirely.
    #
    # THE FIXTURE'S OWN STDOUT IS NO LONGER EVIDENCE UNDER begonia, AND THAT IS
    # A SECOND THING THIS ROW NOW PROVES. This witness prints its progress
    # through std/uart_pl011.kr, which drives the SAME 0x09000000 PL011 virt
    # models -- and emu_in_uart used to answer it under EVERY profile, begonia
    # included, because nothing gated it by machine. That meant an image built
    # for the wrong board that happened to write character data to virt's UART
    # got a WORKING CONSOLE under the phone profile instead of the "block not
    # modelled" every other address gets -- looking alive when it should not.
    # Fixed by gating emu_in_uart to virt only, and the fixture's own printed
    # lines are the casualty: under begonia they now take the exact same
    # DROPPED/ZERO path as the deliberate Mali GPU touches, so "UNMODELLED
    # survived" never reaches stdout there -- which is why the unmodelled
    # COUNT, not stdout text, is this row's evidence for begonia now. Measured
    # before this fix: 1 read, 1 write (the Mali touches alone). After: 92 of
    # each, because every polled status read and printed byte joins them. The
    # bound is 50 -- comfortably above what Mali alone could ever produce and
    # comfortably below the measured 92, so a partial regression still trips it.
    "$MW/emu" --devlog --machine=begonia "$MW/unimg" 0x40200000 200000 \
        >"$MW/un.out" 2>"$MW/un.err"
    unrc=$?
    "$MW/emu" "$MW/unimg" 0x40200000 200000 >"$MW/unv.out" 2>"$MW/unv.err"
    unvrc=$?
    UNMR="$(sed -n 's/^  unmodelled  r \([0-9]*\)  w .*$/\1/p' "$MW/un.err")"
    UNMW="$(sed -n 's/^  unmodelled  r [0-9]*  w \([0-9]*\)$/\1/p' "$MW/un.err")"
    if [ $unrc -eq 0 ] \
       && grep -q 'DROPPED: block not modelled by --machine=begonia' "$MW/un.err" \
       && grep -q 'ZERO: block not modelled by --machine=begonia' "$MW/un.err" \
       && grep -q '^\[dev\] gicd +0x00010000 R 0x00000000 -> ZERO: register not modelled$' "$MW/un.err" \
       && grep -q '^\[dev\] toprgu +0x00000020 W 0xa5000005 -> NONRST: stored -- cold at the next boot, honoured within this one$' "$MW/un.err" \
       && grep -q '^\[dev\] toprgu +0x00000020 R 0xa5000005 -> NONRST: cold at boot; read-after-write honoured within this run$' "$MW/un.err" \
       && [ -n "${UNMR:-}" ] && [ "$UNMR" -ge 50 ] \
       && [ -n "${UNMW:-}" ] && [ "$UNMW" -ge 50 ] \
       && [ $unvrc -ne 0 ] \
       && grep -q 'access outside RAM and outside any device' "$MW/unv.err" \
       && grep -q '^UNMODELLED witness start$' "$MW/unv.out" \
       && ! grep -q '^UNMODELLED survived$' "$MW/unv.out"; then
        echo "  PASS: an unmodelled block answers zero under begonia ($UNMR r / $UNMW w, uart included) and aborts under virt"
    else
        fail=1
        # DISTINGUISHABLE MESSAGES, NOT ONE SHARED ONE. This row bundles
        # several independent probes (the generic unmodelled path, the GICD
        # gap, NONRST's read-after-write, the uart leak, virt's own abort)
        # behind a single PASS line to avoid a whole extra fixture build per
        # probe -- but a single shared FAIL message meant the mutation
        # campaign could not tell WHICH assertion a mutant actually broke:
        # T2, T3 and W2 all matched the same substring, so a future edit that
        # made one of them vacuous would still report "killed" via whichever
        # other condition still failed. Each cause below gets its own text.
        if [ $unrc -ne 0 ]; then
            REASON="begonia's own run did not complete cleanly (rc=$unrc) -- an unmodelled access must answer zero, not fault"
        elif ! grep -q '^\[dev\] gicd +0x00010000 R 0x00000000 -> ZERO: register not modelled$' "$MW/un.err"; then
            REASON="begonia's GICD gap (0x0c010000) fell back to the generic unmodelled path instead of its own 0x40000 span"
        elif ! grep -q '^\[dev\] toprgu +0x00000020 W 0xa5000005 -> NONRST: stored -- cold at the next boot, honoured within this one$' "$MW/un.err" \
           || ! grep -q '^\[dev\] toprgu +0x00000020 R 0xa5000005 -> NONRST: cold at boot; read-after-write honoured within this run$' "$MW/un.err"; then
            REASON="NONRST dropped the write again -- the emulated machine disagreed with itself within one run"
        elif [ -z "${UNMR:-}" ] || [ "$UNMR" -lt 50 ] || [ -z "${UNMW:-}" ] || [ "$UNMW" -lt 50 ]; then
            REASON="virt's PL011 answered under begonia again -- the unmodelled r/w counts collapsed toward the Mali-only ~2 (r=${UNMR:-none} w=${UNMW:-none})"
        elif [ $unvrc -eq 0 ] \
           || ! grep -q 'access outside RAM and outside any device' "$MW/unv.err" \
           || ! grep -q '^UNMODELLED witness start$' "$MW/unv.out" \
           || grep -q '^UNMODELLED survived$' "$MW/unv.out"; then
            REASON="virt did not abort on the unmodelled access the way it must"
        else
            REASON="the profile did not carry on past an unmodelled block"
        fi
        echo "  FAIL: $REASON"
        echo "      begonia rc=$unrc unmodelled r=${UNMR:-none} w=${UNMW:-none}  virt rc=$unvrc"
        tail -2 "$MW/un.out" | sed 's/^/      beg: /'
        tail -2 "$MW/unv.out" | sed 's/^/      virt: /'
    fi
    # THE 1 GiB WINDOW, PROVEN BY A LOAD, NOT TRUSTED FROM THE TRAILER STRING
    # OR FROM AN EXIT CODE ALONE. "ram 0x40000000+0x40000000" is a printed
    # number; EMU_RAM_SIZE actually being that big -- so the framebuffer's own
    # last byte does not fault -- is a different claim, and until this row
    # existed only a hand-run of morgana-a64 had ever checked it.
    #
    # bwrc -eq 0 BY ITSELF IS NOT EVIDENCE, and a review of this row proved it
    # two ways: a build with the begonia branch's window swapped for virt's
    # still exits rc 0 (measured), and the committed campaign's own M1 mutant
    # (the window stays 512 MiB) left this exact check green while being
    # credited to a different row. The reason is architectural, not a bug in
    # this row alone: under --machine=begonia an access outside RAM and
    # outside every modelled device is UNMODELLED, not a fault -- it answers
    # zero and the run carries on, by design, so a shrunken window at
    # 0x7FB833A8 produces a quiet zero-answer instead of the abort that would
    # make bwrc nonzero. The devlog is what actually tells the two apart: run
    # with --devlog and assert there is no "none +0x7fb833a8" line, which is
    # what the unmodelled path logs when it catches this address. Verified
    # directly: under the shrunk-window build, --devlog shows exactly
    # "[dev] none +0x7fb833a8 W ... -> DROPPED: block not modelled by
    # --machine=begonia" followed by the R line; under the real 1 GiB window
    # neither line appears, because the address is ordinary RAM and never
    # reaches the unmodelled dispatch at all.
    "$MW/emu" --devlog --machine=begonia "$MW/bwimg" 0x40200000 200000 >/dev/null 2>"$MW/bw.err"
    bwrc=$?
    "$MW/emu" "$MW/bwimg" 0x40200000 200000 >"$MW/bwv.out" 2>"$MW/bwv.err"
    bwvrc=$?
    if [ $bwrc -eq 0 ] \
       && [ $bwvrc -ne 0 ] \
       && grep -q '^BEG WINDOW witness start$' "$MW/bwv.out" \
       && grep -q 'access outside RAM and outside any device' "$MW/bwv.err" \
       && ! grep -q '^BEG WINDOW survived$' "$MW/bwv.out" \
       && ! grep -q 'none +0x7fb833a8' "$MW/bw.err"; then
        echo "  PASS: the 1 GiB window really holds the framebuffer's last byte -- 0x7FB833A8 is ordinary RAM under begonia (no unmodelled-access log line for it), and virt's 512 MiB faults on it"
    else
        echo "  FAIL: the 1 GiB window does not actually reach 0x7FB833A8 without going through the unmodelled path, or virt's 512 MiB does not fault on it"; fail=1
        echo "      begonia rc=$bwrc virt rc=$bwvrc"
        echo "      begonia unmodelled-0x7fb833a8 hits: $(grep -c 'none +0x7fb833a8' "$MW/bw.err")"
        tail -3 "$MW/bw.err" | sed 's/^/      beg: /'
        tail -3 "$MW/bwv.err" | sed 's/^/      virt: /'
    fi
else
    echo "  FAIL: could not build morgana-a64 or the smoke fixture for the machine rows"; fail=1
fi
exec 1>&5 5>&-
wait "$BEGONIA_TEE_PID" 2>/dev/null
BEGONIA_PASS_N="$(grep -c '^  PASS: ' "$BEGONIA_ROWS")"
if [ "$BEGONIA_PASS_N" -eq "$BEGONIA_PASS_EXPECT" ]; then
    echo "  PASS: the begonia section printed exactly $BEGONIA_PASS_EXPECT PASS rows"
else
    echo "  FAIL: the begonia section printed $BEGONIA_PASS_N PASS rows, expected $BEGONIA_PASS_EXPECT -- a row was added, removed, or stopped running without this count being updated"; fail=1
fi
rm -f "$BEGONIA_ROWS"
rm -rf "$MW"

# --- morgana-a64 --preflight: Stage 0 with fixed parameters, and a verdict -----
#
# THE PHONE'S OWN CHECK OF AN INCOMING KERNEL. ApexRift's begonia-swap.sh runs
# Stage 0 on the desktop (the image under the emulator must reach its KX
# SHELL handoff tag); --preflight is that run with every parameter fixed --
# staged.img in the current directory, --machine=begonia, load 0x40080000,
# 700,000,000 steps, the KX SHELL tag, 192 MiB of guest memory -- so nothing
# on a command line can buy a pass. As an ApexRift ARX it is the default
# mode. The verdict is the last stderr line, keyed by the image's 64-bit
# FNV-1a (the hash kstage load vouches with), and the exit status says the
# same: 0 pass, 1 fail, 3 no staged.img, 7 another argument.
#
# THE FNV IS COMPUTED HERE BY PYTHON, not read back from the emulator, so a
# wrong hash cannot agree with itself.
echo "=== morgana-a64 preflight ==="
BEG_IMG="${MORGANA_BEGONIA_IMAGE:-}"
PF="$(mktemp -d)"
pf_fnv() { python3 -I -c 'import sys
h=0xcbf29ce484222325
for b in open(sys.argv[1],"rb").read():
    h=((h^b)*0x100000001b3)&0xFFFFFFFFFFFFFFFF
print("%016x"%h)' "$1"; }
# One run in its own directory, holding $2 as staged.img (or nothing for "-").
pf_run() {
    local d="$PF/$1"; mkdir -p "$d"
    [ "$2" = "-" ] || cp "$2" "$d/staged.img"
    shift 2
    (cd "$d" && "$PF/emu" --preflight "$@" >/dev/null 2>"$d/err"); echo $? > "$d/rc"
}
if "$KRC_E" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/src/morgana-a64.kr" -o "$PF/emu" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 "$DIR/tests/fixtures/a64_unmod.kr" -o "$PF/unmod.img" >/dev/null 2>&1 \
   && "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header \
        --stack-top=0x40800000 --load-addr=0x40080000 "$DIR/tests/fixtures/a64_memhog.kr" -o "$PF/hog.img" >/dev/null 2>&1; then
    NOTAG="stop-reason-is-not-the-handoff-tag KX-SHELL-not-reached"

    # AN UNMODELLED WRITE IS A FAIL, Stage 0's third reason.
    pf_run unmod "$PF/unmod.img"
    want="preflight fnv1a 0x$(pf_fnv "$PF/unmod.img") fail $NOTAG wrote-to-an-unmodelled-address"
    if [ "$(cat "$PF/unmod/rc")" = 1 ] && [ "$(tail -1 "$PF/unmod/err")" = "$want" ]; then
        echo "  PASS: an image that writes an unmodelled register fails, exit 1, with Stage 0's reason"
    else
        echo "  FAIL: the unmodelled-write image's verdict (rc $(cat "$PF/unmod/rc"))"; fail=1
        echo "      want: $want"; echo "      got:  $(tail -1 "$PF/unmod/err")"
    fi

    # THE BUILT-IN CAP: a guest that wants 200 MiB fails at 192 by name.
    pf_run hog "$PF/hog.img"
    want="preflight fnv1a 0x$(pf_fnv "$PF/hog.img") fail $NOTAG guest-memory-cap"
    if [ "$(cat "$PF/hog/rc")" = 1 ] && [ "$(tail -1 "$PF/hog/err")" = "$want" ] \
       && grep -q '^  ram   196608 KiB materialised$' "$PF/hog/err"; then
        echo "  PASS: a guest that wants 200 MiB fails at the built-in 192 MiB cap, by name"
    else
        echo "  FAIL: the 200 MiB guest's verdict (rc $(cat "$PF/hog/rc"))"; fail=1
        echo "      want: $want"; echo "      got:  $(tail -1 "$PF/hog/err")"
        grep '^  ram ' "$PF/hog/err" | sed 's/^/      /'
    fi

    # NO staged.img, AN EMPTY ONE, OR ONE THAT DOES NOT READ IN FULL IS 3, WITH
    # NO VERDICT. None of them is a kernel to judge, and a verdict would be
    # recorded (a fail is bad-listed by FNV). On the phone an empty file and a
    # read error are the same answer (ApexRift's f_size/f_read return 0 on an
    # error), so both are 3. The short read is a sysfs file, which reports
    # 4096 bytes and returns fewer.
    pf_run none -
    : > "$PF/empty.img"
    pf_run empty "$PF/empty.img"
    mkdir -p "$PF/short"
    SRC_SHORT=/sys/kernel/mm/transparent_hugepage/enabled
    ln -s "$SRC_SHORT" "$PF/short/staged.img"
    (cd "$PF/short" && "$PF/emu" --preflight >/dev/null 2>"$PF/short/err"); echo $? > "$PF/short/rc"
    if [ "$(cat "$PF/none/rc")" = 3 ] && grep -q '^morgana-a64: --preflight: cannot open staged.img$' "$PF/none/err" \
       && [ "$(cat "$PF/empty/rc")" = 3 ] && grep -q '^morgana-a64: --preflight: staged.img is empty, or could not be read in full$' "$PF/empty/err" \
       && [ -r "$SRC_SHORT" ] && [ "$(stat -L -c %s "$SRC_SHORT")" -gt "$(wc -c < "$SRC_SHORT")" ] \
       && [ "$(cat "$PF/short/rc")" = 3 ] && grep -q '^morgana-a64: --preflight: staged.img is empty, or could not be read in full$' "$PF/short/err" \
       && ! grep -q '^preflight ' "$PF/none/err" "$PF/empty/err" "$PF/short/err"; then
        echo "  PASS: no staged.img, an empty one, and a short read each exit 3 with no verdict"
    else
        echo "  FAIL: no staged.img (rc $(cat "$PF/none/rc")), an empty one (rc $(cat "$PF/empty/rc")) or a short read (rc $(cat "$PF/short/rc")) did not exit 3 without a verdict"; fail=1
        tail -1 "$PF/none/err" | sed 's/^/      none:  /'; tail -1 "$PF/empty/err" | sed 's/^/      empty: /'; tail -1 "$PF/short/err" | sed 's/^/      short: /'
    fi

    # NOTHING ELSE ON THE LINE: a budget, a cap, a machine, an image -- each
    # would let a caller weaken the run, so each is refused with 7.
    pfx=""
    for extra in extra --ram-cap=1024 --machine=virt --until-hlog=0x1; do
        pf_run "x$RANDOM" "$PF/unmod.img" "$extra"
        last="$(ls -td "$PF"/x* | head -1)"
        if [ "$(cat "$last/rc")" != 7 ] || ! grep -q '^morgana-a64: --preflight takes nothing else: its run is fixed$' "$last/err" \
           || grep -q '^preflight ' "$last/err"; then
            pfx="$pfx $extra(rc=$(cat "$last/rc"))"
        fi
        rm -rf "$last"
    done
    if [ -z "$pfx" ]; then
        echo "  PASS: --preflight with anything else on the line exits 7 and runs nothing"
    else
        echo "  FAIL: --preflight accepted another argument:$pfx"; fail=1
    fi

    # THE PHONE'S OWN KERNEL PASSES, and a truncated one does not. External:
    # ApexRift's build-phone/Image, as in the begonia section.
    if [ -n "$BEG_IMG" ] && [ -f "$BEG_IMG" ]; then
        pf_run good "$BEG_IMG"
        want="preflight fnv1a 0x$(pf_fnv "$BEG_IMG") pass"
        if [ "$(cat "$PF/good/rc")" = 0 ] && [ "$(tail -1 "$PF/good/err")" = "$want" ]; then
            echo "  PASS: the begonia Image passes its preflight, exit 0, keyed by its FNV-1a"
        else
            echo "  FAIL: the begonia Image's preflight (rc $(cat "$PF/good/rc"))"; fail=1
            echo "      want: $want"; echo "      got:  $(tail -1 "$PF/good/err")"
        fi
        # 1,500,000 BYTES, NOT THE 2,000,000 THE BEGONIA SECTION CUTS TO. Cut to
        # 2,000,000 the Image still PASSES: it runs the same 551,094,353 steps
        # to KX SHELL as the whole file, because everything it executes on the
        # way there is in its first 2 MB (measured 2026-11-16) -- the rest is
        # data. So a 2 MB truncation is not a bad kernel to Stage 0, on the
        # desktop or the phone. Cut to 1,500,000 it runs its whole 700 M-step
        # budget and never reaches its shell: the realistic bad kernel.
        head -c 1500000 "$BEG_IMG" > "$PF/trunc.img"
        pf_run trunc "$PF/trunc.img"
        want="preflight fnv1a 0x$(pf_fnv "$PF/trunc.img") fail $NOTAG"
        if [ "$(cat "$PF/trunc/rc")" = 1 ] && [ "$(tail -1 "$PF/trunc/err")" = "$want" ]; then
            echo "  PASS: the begonia Image truncated to 1,500,000 bytes fails its preflight, exit 1"
        else
            echo "  FAIL: the truncated Image's preflight (rc $(cat "$PF/trunc/rc"))"; fail=1
            echo "      want: $want"; echo "      got:  $(tail -1 "$PF/trunc/err")"
        fi
    else
        echo "  SKIP: no begonia kernel Image (set MORGANA_BEGONIA_IMAGE), so the pass and truncated rows did not run"
    fi
else
    echo "  FAIL: could not build morgana-a64 or the preflight fixtures"; fail=1
fi
rm -rf "$PF"

# --- morgana-a64 as an ApexRift ARX ------------------------------------------
#
# THE BUILD THE PHONE RUNS. scripts/a64-preflight-arx.sh appends the pinned
# copy of ApexRift's arm64 shim (tools/phone/krc_shim_a64.kr) to
# src/morgana-a64.kr and builds `--arch=arm64 --target=none --emit=arx`. The
# ARX format caps image_size at 16 MiB (ApexRift docs/ARX_FORMAT.md); an ARX
# of the source with its old 16 MiB static image buffer measured 16,841,816 B
# (2026-11-16), which is why the buffer is gone. Its mode is --preflight, by
# default: get_target_os() is 4 there.
echo "=== morgana-a64 as an ApexRift ARX ==="
AX="$(mktemp -d)"
"$DIR/scripts/a64-preflight-arx.sh" "$AX/preflight.arx" >"$AX/out" 2>&1
axrc=$?
if [ "$axrc" = 0 ] && [ -f "$AX/preflight.arx" ]; then
    AXMAGIC="$(od -An -tx1 -N4 "$AX/preflight.arx" | tr -d ' \n')"
    AXARCH="$(od -An -tu2 -j8 -N2 "$AX/preflight.arx" | tr -d ' ')"
    AXSIZE="$(od -An -tu8 -j32 -N8 "$AX/preflight.arx" | tr -d ' ')"
    if [ "$AXMAGIC" = 7f415258 ] && [ "$AXARCH" = 2 ] && [ "$AXSIZE" -le 16777216 ] \
       && grep -q "^preflight.arx $AX/preflight.arx image_size $AXSIZE$" "$AX/out"; then
        echo "  PASS: the preflight builds as an arm64 ARX, image_size $AXSIZE B (the limit is 16,777,216)"
    else
        echo "  FAIL: the preflight ARX is not an arm64 ARX under 16 MiB (magic $AXMAGIC, arch $AXARCH, image_size $AXSIZE)"; fail=1
        sed 's/^/      /' "$AX/out" | tail -4
    fi
else
    echo "  FAIL: scripts/a64-preflight-arx.sh did not build the ARX (exit $axrc)"; fail=1
    sed 's/^/      /' "$AX/out" | tail -6
fi
# A SHIM THAT IS NOT THE PINNED ONE IS REFUSED (1), and no usage is 2.
sed '$ s/$/ /' "$DIR/tools/phone/krc_shim_a64.kr" > "$AX/shim.kr"
PREFLIGHT_SHIM="$AX/shim.kr" "$DIR/scripts/a64-preflight-arx.sh" "$AX/bad.arx" >"$AX/bad.out" 2>&1
axbad=$?
"$DIR/scripts/a64-preflight-arx.sh" >"$AX/use.out" 2>&1
axuse=$?
if [ "$axbad" = 1 ] && grep -q "the shim's body does not match the sha256 in its header" "$AX/bad.out" && [ ! -e "$AX/bad.arx" ] \
   && [ "$axuse" = 2 ] && grep -q '^usage: ' "$AX/use.out"; then
    echo "  PASS: a shim whose body differs from its pinned sha256 is refused (exit 1); no output path is usage (exit 2)"
else
    echo "  FAIL: the ARX build's refusals (a changed shim: exit $axbad; no arguments: exit $axuse)"; fail=1
fi
# THE PROGRAM CALLS ONLY WHAT THE SHIM SERVES. These four reach past ApexRift's
# twelve services; the shim refuses each, so a call to one is a run that fails
# on the phone and nowhere else. Comments are stripped before the search.
AXCALLS="$(sed 's|//.*$||' "$DIR/src/morgana-a64.kr" | grep -oE '\b(syscall_raw|exec_process|exec_process_argv|set_executable)\(' | sort -u | tr '\n' ' ')"
if [ -z "$AXCALLS" ]; then
    echo "  PASS: src/morgana-a64.kr calls none of syscall_raw, exec_process, exec_process_argv, set_executable"
else
    echo "  FAIL: src/morgana-a64.kr calls what ApexRift's shim refuses: $AXCALLS"; fail=1
fi
# MAIN NEVER RETURNS. The shim's _start discards main's return value and
# exits 0, the status a gate reads as a pass; so main is exit(emu_main()) and
# nothing else, and every path out of the program carries its own status.
if [ "$(sed -n '/^fn main() -> uint64 {$/,/^}$/p' "$DIR/src/morgana-a64.kr" | grep -v '^ *//' | tr -d ' \n')" = 'fnmain()->uint64{exit(emu_main())}' ]; then
    echo "  PASS: main is exit(emu_main()) alone, so no path returns into the shim's exit-0"
else
    echo "  FAIL: main can return into the shim, which exits 0 (a pass) whatever main returned"; fail=1
fi
# AND THE PINNED SHIM IS STILL APEXRIFT'S, when a checkout is given (read only).
if [ -n "${MORGANA_APEXRIFT:-}" ] && [ -f "$MORGANA_APEXRIFT/tools/krc_shim_a64.kr" ]; then
    sed -n '/^\/\/ ---- ApexRift tools\/krc_shim_a64.kr below; do not edit ----$/,$p' "$DIR/tools/phone/krc_shim_a64.kr" | tail -n +2 > "$AX/body.kr"
    if cmp -s "$AX/body.kr" "$MORGANA_APEXRIFT/tools/krc_shim_a64.kr"; then
        echo "  PASS: the pinned shim is byte-identical to MORGANA_APEXRIFT's tools/krc_shim_a64.kr"
    else
        echo "  FAIL: the pinned shim differs from MORGANA_APEXRIFT's tools/krc_shim_a64.kr -- ApexRift's changed; re-pin it"; fail=1
    fi
else
    echo "  SKIP: no ApexRift checkout (set MORGANA_APEXRIFT), so the pinned shim was not compared with ApexRift's"
fi
rm -rf "$AX"

# =============================================================================
# EXTERNAL INPUTS. Everything below runs a guest this repository does not
# contain, and SKIPS -- loudly, and counted -- when it is not supplied.
# =============================================================================

# --- morgana-x86 and the real ApexRift kernel -----------------------------------
echo "=== morgana-x86 and a real kernel (external: MORGANA_X86_KERNEL) ==="
XK="${MORGANA_X86_KERNEL:-}"
if [ -z "$XK" ]; then
    echo "  SKIP: MORGANA_X86_KERNEL is not set (an ApexRift apexrift.img); the whole-kernel rows did not run"
elif [ ! -r "$XK" ]; then
    echo "  FAIL: MORGANA_X86_KERNEL=$XK is not readable"; fail=1
elif [ "$XEOK" -ne 1 ]; then
    echo "  FAIL: morgana-x86 did not build, so the kernel rows cannot run"; fail=1
else
    # --- AND THE REAL KERNEL, WHOLE ---------------------------------------
    #
    # THE ROW THIS EMULATOR WAS BUILT FOR. Not a fixture: apexrift.img itself,
    # booted from its first instruction through the 32-bit stub, the long-mode
    # switch, the memory map, the filesystem format, the device probes and the
    # banner, then DRIVEN THROUGH A SHELL SESSION and powered off -- and the
    # whole transcript compared byte for byte against QEMU running the same
    # image.
    #
    # THE MACHINES MUST MATCH OR THE COMPARISON IS MEANINGLESS: `-m 512` because
    # the emulator gives its guest 512 MiB and the `[mem]` line reports it, and
    # `-nic none` because this emulator models an empty PCI bus. A difference in
    # either would show up as a diff that says nothing about the interpreter.
    #
    # THE LEADING NEWLINE IS FOR QEMU ONLY. Every other session in this file
    # starts with one to absorb a first-byte boot race; the emulator has no such
    # race and drops nothing, so giving it the same newline produces one extra
    # prompt. That difference is the emulator being MORE deterministic, not less
    # correct, and it is handled by giving each the input it actually needs.
    # BOTH ARE CUT AT THE SOFT-OFF LINE. QEMU sometimes lets the guest print a
    # few bytes after the ACPI write before it exits -- measured on the e1000
    # row, and this row flaked once under load with its diff unrecorded, so the
    # same race is the likeliest cause, not a proven one -- and the emulator
    # stops at the write itself.
    # QEMU'S DEFAULT CPU, LOCAL APIC INCLUDED, because morgana-x86 has one
    # (2026-11-10). A kernel with ApexRift's LAPIC clock (timer spec 2026-11-01)
    # detects it, masks the firmware's timer, calibrates against the PM timer
    # and ticks from it, and prints the two rates it measured on its [clock]
    # line. QEMU's rates come from the host's clock and change on every run, so
    # BOTH transcripts go through scripts/x86-clock-mask.sed, which replaces
    # those two numbers and nothing else (XKM below). Everything else on the
    # line -- the mode, the divide, the rank, the 8259 -- must still agree, and
    # morgana-x86's own two numbers are checked by the next row. A kernel
    # without the LAPIC clock (ApexRift main before it) prints no such line and
    # the mask changes nothing. The PIT path is compared UNMASKED further down,
    # with QEMU's `-cpu qemu64,-apic` and --no-apic.
    XKM="$DIR/scripts/x86-clock-mask.sed"
    XKSCRIPT='uname\nversion\nmem\nhelp\npoweroff\n'
    printf "\n$XKSCRIPT" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 -nic none \
        -display none -serial stdio -kernel "$XK" 2>/dev/null \
        | tr -d '\r' | sed '/ACPI soft-off\./q' > "$XB/kq.raw"
    printf "$XKSCRIPT" | timeout 300 "$XE" "$XK" 0x400000 300000000 \
        2>"$XB/ke.err" | tr -d '\r' | sed '/ACPI soft-off\./q' > "$XB/ke.raw"
    sed -f "$XKM" "$XB/kq.raw" > "$XB/kq.out"
    sed -f "$XKM" "$XB/ke.raw" > "$XB/ke.out"
    if cmp -s "$XB/kq.out" "$XB/ke.out"; then
                echo "  PASS: the real kernel's whole session is byte-identical ($(wc -c < "$XB/kq.out") bytes; the [clock] line's two measured rates masked)"
    else
        echo "  FAIL: the real kernel diverges between QEMU and morgana-x86"; fail=1
        diff "$XB/kq.out" "$XB/ke.out" 2>&1 | sed 's/^/        /' | head -14
    fi
    # AND IT MUST BE A REAL SESSION. Two identical failures compare equal, and
    # an image that faulted on its first instruction produces one.
    if grep -q "Type 'help' for commands" "$XB/ke.out" \
       && grep -q 'ACPI soft-off' "$XB/ke.out"; then
        echo "  PASS: it booted to a prompt and powered off on command"
    else
        echo "  FAIL: the emulated kernel did not complete a session"; fail=1
        sed 's/^/        /' "$XB/ke.out" | tail -6
    fi
    # MORGANA-X86'S OWN TWO NUMBERS, which the mask hid. Its clocks are exact:
    # the TSC counts 20 per instruction and the APIC timer 20 per instruction at
    # divide 1, both 1 GHz on a 50-million-instruction second, and the PM timer
    # runs on the same count. So the kernel's measurement of each must land on
    # 1 GHz: the TSC within 0.01 % (one PM tick of a 50 ms window is 0.0006 %),
    # the APIC timer within 0.1 % and NOT above 1 GHz -- its calibration window
    # opens after the TSC read and closes before the next, so it can only read
    # low, and above 1 GHz the kernel would pick divide 16. QEMU's are checked
    # by nothing but the shape the mask leaves, which is all a host clock gives.
    XKCL="$(grep -a '^\[clock\] ' "$XB/ke.raw" | head -1)"
    if printf '%s' "$XKCL" | grep -q '^\[clock\] lapic '; then
        XKLA="$(printf '%s' "$XKCL" | sed -n 's/.*, lapic \([0-9]*\) (div.*/\1/p')"
        XKTS="$(printf '%s' "$XKCL" | sed -n 's/.*), tsc \([0-9]*\) (.*/\1/p')"
        if [ -n "$XKLA" ] && [ -n "$XKTS" ] \
           && [ "$XKTS" -ge 999900000 ] && [ "$XKTS" -le 1000100000 ] \
           && [ "$XKLA" -ge 999000000 ] && [ "$XKLA" -le 1000000000 ]; then
            echo "  PASS: the kernel measured morgana-x86's clocks at 1 GHz (tsc $XKTS, lapic $XKLA)"
        else
            echo "  FAIL: the kernel measured morgana-x86's clocks off 1 GHz: $XKCL"; fail=1
        fi
    elif printf '%s' "$XKCL" | grep -q '^\[clock\] '; then
        echo "  FAIL: this kernel has a LAPIC clock and did not take it under morgana-x86: $XKCL"; fail=1
    else
        echo "  SKIP: this kernel has no LAPIC clock (no [clock] line), so there are no measured rates to check"
    fi

    # THE PIT PATH, UNMASKED: QEMU's `-cpu qemu64,-apic` against --no-apic, the
    # machine every comparison here used before the APIC existed. A kernel with
    # the LAPIC clock prints `[clock] pit 100 Hz (no local APIC)` on both.
    printf "\n$XKSCRIPT" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 -nic none -cpu qemu64,-apic \
        -display none -serial stdio -kernel "$XK" 2>/dev/null \
        | tr -d '\r' | sed '/ACPI soft-off\./q' > "$XB/kqp.out"
    printf "$XKSCRIPT" | timeout 300 "$XE" --no-apic "$XK" 0x400000 300000000 \
        2>"$XB/kep.err" | tr -d '\r' | sed '/ACPI soft-off\./q' > "$XB/kep.out"
    if cmp -s "$XB/kqp.out" "$XB/kep.out" && grep -q 'ACPI soft-off' "$XB/kep.out"; then
        echo "  PASS: and without a local APIC (the PIT path) it is byte-identical unmasked ($(wc -c < "$XB/kqp.out") bytes)"
    else
        echo "  FAIL: the PIT-path session (--no-apic) diverges from QEMU's -apic"; fail=1
        diff "$XB/kqp.out" "$XB/kep.out" 2>&1 | sed 's/^/        /' | head -14
    fi
    # A POWER-OFF IS NOT A CRASH. The emulator distinguishes them, and a run
    # that ended by fault would otherwise be indistinguishable from one that
    # ended because the guest asked.
    # --- both doors into the kernel, at a real privilege level ---------------
    #
    # UNTIL 2026-09-25 THIS MACHINE HAD ONE RING. `iretq` discarded CS and SS,
    # so a guest dropping to ring 3 came back to ring 0 and the difference was
    # invisible -- and `ring3test` stopped on an unmodelled 0xCD the moment the
    # program made its first call. Both doors now run here.
    #
    # THE LINE THAT PROVES THE CPL IS REAL IS `user : 2`, NOT `exit: 42`.
    # sys_dispatch counts a call as user by `cs & 3`, so an emulator pushing a
    # kernel CS would report a ring-3 program's syscalls as the kernel's own --
    # every other row green and the machine wrong about the one thing the test
    # asks. The exit code passes either way, which is why byte-identity against
    # QEMU is the assertion rather than a grep for success.
    #
    # THE LEADING NEWLINE GOES TO QEMU ONLY, exactly as the session rows above
    # do it: fed to both, the emulator echoes it as an empty command and prints
    # one extra prompt. That is a property of how each consumes input at boot,
    # not of the CPU, and matching the existing convention keeps it out of the
    # comparison.
    for xrcmd in ring3test ring3fast; do
        printf "\n$xrcmd\npoweroff\n" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 \
            -nic none -display none -serial stdio -kernel "$XK" 2>/dev/null \
            | tr -d '\r' | sed -n "/> $xrcmd/,/ACPI soft-off\./p" > "$XB/r-$xrcmd.q"
        printf "$xrcmd\npoweroff\n" | timeout 300 "$XE" "$XK" 0x400000 400000000 2>/dev/null \
            | tr -d '\r' | sed -n "/> $xrcmd/,/ACPI soft-off\./p" > "$XB/r-$xrcmd.e"
        if [ ! -s "$XB/r-$xrcmd.q" ]; then
            echo "  FAIL: $xrcmd produced nothing under QEMU"; fail=1
        elif cmp -s "$XB/r-$xrcmd.q" "$XB/r-$xrcmd.e"; then
            echo "  PASS: $xrcmd is byte-identical to QEMU under morgana-x86"
        else
            echo "  FAIL: $xrcmd diverges between QEMU and morgana-x86"; fail=1
            diff "$XB/r-$xrcmd.q" "$XB/r-$xrcmd.e" 2>&1 \
                | sed 's/^/        /' | head -10
        fi
    done
    # THE KERNEL'S STRAY PATH. `clockstray` raises vector 0xF0 twice by `int`
    # (no ISR bit, so no EOI), then once from a LAPIC one-shot (ISR set, EOI
    # sent), then re-arms the tick and counts a second of it. Its stubs are
    # `mov byte [rip+rel32], imm8`, and the first run of this row under the
    # LAPIC found morgana-x86 storing that byte one address low: "last 0x00",
    # no EOI, and the tick dead after it ("0 ticks in 1 s"). A kernel without
    # the LAPIC clock refuses the command on both machines.
    printf "\nclockstray\npoweroff\n" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 -nic none \
        -display none -serial stdio -kernel "$XK" 2>/dev/null \
        | tr -d '\r' | sed -n '/> clockstray/,/> poweroff/p' > "$XB/cs.q"
    printf "clockstray\npoweroff\n" | timeout 300 "$XE" "$XK" 0x400000 400000000 2>/dev/null \
        | tr -d '\r' | sed -n '/> clockstray/,/> poweroff/p' > "$XB/cs.e"
    if [ -s "$XB/cs.q" ] && cmp -s "$XB/cs.q" "$XB/cs.e"; then
        echo "  PASS: clockstray is byte-identical to QEMU ($(grep -c . "$XB/cs.e") lines)"
    else
        echo "  FAIL: clockstray diverges between QEMU and morgana-x86"; fail=1
        diff "$XB/cs.q" "$XB/cs.e" 2>&1 | sed 's/^/        /' | head -8
    fi
    if printf '%s' "$XKCL" | grep -q '^\[clock\] lapic '; then
        if grep -q 'apic stray 1 last 0xf0, then 100 ticks in 1 s' "$XB/cs.e"; then
            echo "  PASS: and the APIC-delivered stray is EOId and the tick survives it"
        else
            echo "  FAIL: the APIC-delivered stray under morgana-x86:"; fail=1
            sed 's/^/        /' "$XB/cs.e" | head -4
        fi
    fi
    # AND THE RING IS REPORTED, not merely survived. This is the row a
    # one-privilege-level emulator fails while every byte-identity row above it
    # could still pass on a kernel that never checked.
    if grep -q 'ring3fast user : 2' "$XB/r-ring3fast.e"; then
        echo "  PASS: and the emulated CPU reports the calls as ring 3"
    else
        echo "  FAIL: morgana-x86 did not report ring-3 syscalls as user calls"; fail=1
        sed 's/^/        /' "$XB/r-ring3fast.e" | head -6
    fi
    # AND THE RING IS ENFORCED ON I/O, which is the half a CPL without checks
    # does not have. `ring3fault gp` runs `out dx, al` from ring 3.
    #
    # THIS ROW CANNOT BE A PARITY ROW, and that is the honest shape of it: QEMU
    # raises #GP and ApexRift kills the program; this machine has no exception
    # delivery, so it HALTS and names the reason. Asserting on the stop is the
    # only thing that can be asserted, and it is worth asserting because the
    # alternative outcome is silent -- before the check existed the run stopped
    # on "unmodelled port", which was LUCK: that port happens not to be
    # modelled, and an `out` to the UART would have SUCCEEDED from ring 3. A
    # capability answered wrongly is worse than a stop.
    printf 'ring3fault gp\npoweroff\n' | timeout 300 "$XE" "$XK" 0x400000 400000000 \
        >/dev/null 2>"$XB/gp.err"
    if grep -q 'a privileged instruction at CPL 3' "$XB/gp.err"; then
        echo "  PASS: and a ring-3 port write is refused as privileged, not as an unknown port"
    else
        echo "  FAIL: morgana-x86 did not refuse a ring-3 port write on privilege"; fail=1
        tail -3 "$XB/gp.err" | sed 's/^/        /'
    fi
    if grep -q 'the guest powered the machine off' "$XB/ke.err"; then
        echo "  PASS: and the stop is reported as a power-off, not a fault"
    else
        echo "  FAIL: the emulator did not report an orderly shutdown"; fail=1
        tail -2 "$XB/ke.err" | sed 's/^/        /'
    fi

    # AND THE REAL KERNEL'S CLOCK MOVES, identically on every run. Under the
    # model before interrupts `uptime` was 0.00 forever; a host-clock model
    # would move and differ run to run. Both are wrong answers.
    XKUP='uptime\nhelp\nhelp\nhelp\nhelp\nhelp\nhelp\nuptime\npoweroff\n'
    XU1="$(printf "$XKUP" | timeout 120 "$XE" "$XK" 0x400000 200000000 2>/dev/null | tr -d '\r' | grep -a '^uptime:' | tail -1)"
    XU2="$(printf "$XKUP" | timeout 120 "$XE" "$XK" 0x400000 200000000 2>/dev/null | tr -d '\r' | grep -a '^uptime:' | tail -1)"
    if [ -n "$XU1" ] && [ "$XU1" = "$XU2" ] && ! printf '%s' "$XU1" | grep -q 'uptime: 0.00 '; then
        echo "  PASS: the emulated kernel ticks, deterministically ($XU1)"
    else
        echo "  FAIL: the emulated kernel's clock: '$XU1' then '$XU2'"; fail=1
    fi

    # THE NETWORK PATH, through our own card. `--nic` puts an e1000 where QEMU's
    # default -nic puts one, with a gateway that answers ARP and ICMP echo for
    # 10.0.2.2 and nothing else; the session runs `arp` and `ping` through the
    # guest's driver, ARP cache, IP and ICMP. Compared with QEMU's, except the
    # round-trip time: QEMU's first ping reports 10 ms or 0 ms depending on its
    # own scheduling, and this machine's clock says 0 every time. And both end at
    # the soft-off line: QEMU sometimes lets the guest print a few more bytes
    # after the ACPI write before it exits, and the emulator stops at the write.
    XNSCRIPT='arp 10.0.2.2\nping 10.0.2.2 3\nuname\npoweroff\n'
    printf "\n$XNSCRIPT" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 \
        -display none -serial stdio -kernel "$XK" 2>/dev/null \
        | tr -d '\r' | sed 's/time=[0-9]* ms/time=N ms/; /ACPI soft-off\./q' | sed -f "$XKM" > "$XB/nq.out"
    printf "$XNSCRIPT" | timeout 300 "$XE" --nic "$XK" 0x400000 400000000 2>/dev/null \
        | tr -d '\r' | sed 's/time=[0-9]* ms/time=N ms/; /ACPI soft-off\./q' | sed -f "$XKM" > "$XB/ne.out"
    if cmp -s "$XB/nq.out" "$XB/ne.out" \
       && grep -q '3 sent, 3 received, 0% loss' "$XB/ne.out" \
       && grep -qF 'arp: 10.0.2.2 is at 52:55:0a:00:02:02 (64 bytes)' "$XB/ne.out"; then
        echo "  PASS: arp and ping through the emulated e1000 match QEMU's session"
    else
        echo "  FAIL: the emulated e1000 session differs from QEMU's"; fail=1
        diff "$XB/nq.out" "$XB/ne.out" 2>&1 | sed 's/^/        /' | head -12
    fi

    # A REAL PEER, OVER A UDP LINK. `--net=udp:LPORT:RHOST:RPORT` carries the
    # card's frames as QEMU's `-netdev dgram` does -- one raw Ethernet frame per
    # datagram -- so the far end can be another ApexRift: a QEMU running this
    # kernel as 10.0.2.16 on an e1000, which answers ARP and ping from its idle
    # shell. The pinger runs twice, once as a QEMU on a dgram link to its own
    # peer (the reference) and once as morgana-x86 on a UDP link to a second
    # peer, and the two pinger transcripts must agree (ping times masked, as in
    # the gateway row). Ports come from the OS, so parallel gates do not collide.
    # NOT DETERMINISTIC LIKE EVERY OTHER ROW: the peer is a real machine on real
    # time. The comparison is what both pingers printed, not when.
    XUP="$(python3 -I -c 'import socket
s=[socket.socket(socket.AF_INET,socket.SOCK_DGRAM) for _ in range(4)]
for x in s: x.bind(("127.0.0.1",0))
print(" ".join(str(x.getsockname()[1]) for x in s))')"
    read -r XU1 XU2 XU3 XU4 <<< "$XUP"
    # THE PEER is a QEMU in its own process group (setsid), so the group is
    # what gets killed -- `$!` of a pipeline is only its last stage -- and an
    # EXIT trap kills any left. Its serial goes RAW to a file (a `tr` into a
    # file buffers, and the readiness grep never saw the line); `ipaddr` is
    # typed through a FIFO once its shell has printed its banner, not after a
    # guessed sleep; and it lives 600 s, longer than any morgana-x86 session.
    XU_PGS=""
    trap 'for g in $XU_PGS; do kill -- "-$g" 2>/dev/null; done' EXIT
    xu_peer() {   # $1 local port, $2 remote port, $3 its transcript
        rm -f "$3" "$3.fifo"; mkfifo "$3.fifo"
        setsid sh -c 'exec 3<>"$1"; exec timeout 600 qemu-system-x86_64 -no-reboot -m 512 -display none -serial stdio \
            -netdev "dgram,id=n0,local.type=inet,local.host=127.0.0.1,local.port=$2,remote.type=inet,remote.host=127.0.0.1,remote.port=$3" \
            -device e1000,netdev=n0,mac=52:54:00:12:34:57 -kernel "$4" <&3 >"$5" 2>/dev/null' \
            sh "$3.fifo" "$1" "$2" "$XK" "$3" &
        XU_PEER=$!
        XU_PGS="$XU_PGS $XU_PEER"
        for _i in $(seq 1 600); do grep -aq "Type 'help'" "$3" 2>/dev/null && break; sleep 0.2; done
        printf '\nipaddr 10.0.2.16\n' > "$3.fifo"
        for _i in $(seq 1 300); do grep -aq 'address : 10.0.2.16' "$3" 2>/dev/null && break; sleep 0.2; done
    }
    xu_kill() { kill -- "-$1" 2>/dev/null; wait "$1" 2>/dev/null; }
    XUSCRIPT='arp 10.0.2.16\nping 10.0.2.16 3\nuname\npoweroff\n'
    xu_peer "$XU1" "$XU2" "$XB/up1.out"; XUP1=$XU_PEER
    printf "\n$XUSCRIPT" | timeout 60 qemu-system-x86_64 -no-reboot -m 512 -display none -serial stdio \
        -netdev "dgram,id=n0,local.type=inet,local.host=127.0.0.1,local.port=$XU2,remote.type=inet,remote.host=127.0.0.1,remote.port=$XU1" \
        -device e1000,netdev=n0 -kernel "$XK" 2>/dev/null \
        | tr -d '\r' | sed -n '/> arp/,/ACPI soft-off\./p' | sed 's/time=[0-9]* ms/time=N ms/' | sed -f "$XKM" > "$XB/uq.out"
    xu_kill "$XUP1"
    xu_peer "$XU3" "$XU4" "$XB/up2.out"; XUP2=$XU_PEER
    printf "$XUSCRIPT" | timeout 300 "$XE" --nic --net="udp:$XU4:127.0.0.1:$XU3" "$XK" 0x400000 600000000 2>"$XB/ue.err" \
        | tr -d '\r' | sed -n '/> arp/,/ACPI soft-off\./p' | sed 's/time=[0-9]* ms/time=N ms/' | sed -f "$XKM" > "$XB/ue.out"
    xu_kill "$XUP2"
    if [ -s "$XB/uq.out" ] && cmp -s "$XB/uq.out" "$XB/ue.out" \
       && grep -q '3 sent, 3 received, 0% loss' "$XB/ue.out" \
       && grep -qF 'arp: 10.0.2.16 is at 52:54:00:12:34:57' "$XB/ue.out"; then
        echo "  PASS: over a UDP link to a real ApexRift peer, arp and ping match QEMU's own dgram link"
    else
        echo "  FAIL: the UDP link session differs from QEMU's dgram link"; fail=1
        diff "$XB/uq.out" "$XB/ue.out" 2>&1 | sed 's/^/        /' | head -12
        tail -1 "$XB/ue.err" | sed 's/^/        /'
    fi

    # THE HOST ITSELF, THROUGH A TAP. MORGANA_TAP names a tap this user owns
    # whose host side is 10.0.2.2/24 -- the gateway address the kernel already
    # uses -- made once, as root:
    #   ip tuntap add dev mtap0 mode tap user $USER
    #   ip addr add 10.0.2.2/24 dev mtap0 && ip link set mtap0 up
    # The host's own stack answers ARP and ping. QEMU attaches to the same tap
    # (no root: the tap is this user's) and runs the same session first; the
    # two transcripts must agree, ping times masked, and the ARP reply must
    # carry the tap's MAC, so the answer cannot have come from the gateway.
    # This row found the padding rule (see xe_wire_in): the host's 42-byte ARP
    # reply read `(42 bytes)` here and `(60 bytes)` under QEMU.
    if [ -n "${MORGANA_TAP:-}" ]; then
        XTMAC="$(cat "/sys/class/net/$MORGANA_TAP/address" 2>/dev/null)"
        XTSCRIPT='arp 10.0.2.2\nping 10.0.2.2 3\nuname\npoweroff\n'
        printf "\n$XTSCRIPT" | timeout 120 qemu-system-x86_64 -no-reboot -m 512 -display none -serial stdio \
            -netdev "tap,id=n0,ifname=$MORGANA_TAP,script=no,downscript=no" -device e1000,netdev=n0 -kernel "$XK" 2>/dev/null \
            | tr -d '\r' | sed -n '/> arp/,/ACPI soft-off\./p' | sed 's/time=[0-9]* ms/time=N ms/' | sed -f "$XKM" > "$XB/tapq.out"
        printf "$XTSCRIPT" | timeout 300 "$XE" --nic --net="tap:$MORGANA_TAP" "$XK" 0x400000 600000000 \
            2>"$XB/tap.err" | tr -d '\r' | sed -n '/> arp/,/ACPI soft-off\./p' | sed 's/time=[0-9]* ms/time=N ms/' | sed -f "$XKM" > "$XB/tap.out"
        if [ -n "$XTMAC" ] && [ -s "$XB/tapq.out" ] && cmp -s "$XB/tapq.out" "$XB/tap.out" \
           && grep -qF "arp: 10.0.2.2 is at $XTMAC" "$XB/tap.out" \
           && grep -q '3 sent, 3 received, 0% loss' "$XB/tap.out"; then
            echo "  PASS: through the tap $MORGANA_TAP the host answers ARP (as $XTMAC) and ping, as it does QEMU on the same tap"
        else
            echo "  FAIL: the session through the tap $MORGANA_TAP"; fail=1
            diff "$XB/tapq.out" "$XB/tap.out" 2>&1 | sed 's/^/        /' | head -8
            tail -1 "$XB/tap.err" | sed 's/^/        /'
        fi
    else
        echo "  SKIP: MORGANA_TAP is not set (a tap you own, host side 10.0.2.2/24), so the host-tap row did not run"
    fi

    # THE SECOND CONSOLE. putc writes every character to the VGA text buffer as
    # well as the UART, so a session leaves a screen at 0xB8000 that no serial
    # transcript checks. QEMU's copy is taken with the monitor's pmemsave once
    # the session has visibly finished; the emulator's with --vga when it stops.
    # All 4000 bytes, attributes included. And the screen must hold the session,
    # or two blank buffers would compare equal.
    # ON THE PIT PATH (`-cpu qemu64,-apic`, --no-apic): the screen carries the
    # [clock] line too, and a raw memory dump has no line to mask.
    XVM="$(mktemp -u "${TMPDIR:-/tmp}"/morgana_vgamon_XXXX)"
    rm -f "$XB/qvga.bin" "$XB/evga.bin"
    ( sleep 3; printf '\nuname\nversion\n'; sleep 40 ) | timeout 60 qemu-system-x86_64 -no-reboot -m 512 -nic none -cpu qemu64,-apic \
        -display none -serial stdio -monitor "unix:$XVM,server,nowait" -kernel "$XK" \
        > "$XB/qvga.txt" 2>/dev/null &
    XVQ=$!
    for _i in $(seq 1 200); do grep -aq 'firmware multiboot' "$XB/qvga.txt" 2>/dev/null && break; sleep 0.2; done
    sleep 1
    python3 - "$XVM" "$XB/qvga.bin" <<'VGAEOF' >/dev/null 2>&1 || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1]); time.sleep(0.5); s.recv(4096)
s.sendall(('pmemsave 0xb8000 4000 "%s"\n' % sys.argv[2]).encode())
for _ in range(40):
    time.sleep(0.1)
    try:
        import os
        if os.path.getsize(sys.argv[2]) == 4000: break
    except OSError:
        pass
s.sendall(b"quit\n"); time.sleep(0.3)
VGAEOF
    kill "$XVQ" 2>/dev/null; wait "$XVQ" 2>/dev/null
    rm -f "$XVM"
    printf '\nuname\nversion\n' | timeout 120 "$XE" --no-apic --screen --vga "$XB/evga.bin" "$XK" 0x400000 30000000 \
        >/dev/null 2>"$XB/evga.err"
    if cmp -s "$XB/qvga.bin" "$XB/evga.bin" \
       && grep -q '^firmware multiboot' "$XB/evga.err"; then
        echo "  PASS: the VGA text screen is byte-identical to QEMU's (4000 bytes)"
    else
        echo "  FAIL: the VGA text screen differs from QEMU's"; fail=1
        cmp -l "$XB/qvga.bin" "$XB/evga.bin" 2>&1 | head -4 | sed 's/^/        /'
    fi

    # --- virtio-blk: a real disk, and the same filesystem session under both ----
    #
    # morgana-x86 modelled an EMPTY PCI bus, so every storage test in this tree ran
    # only under QEMU. src/morgana-x86.kr now presents the transitional
    # virtio-blk-pci at 00:04.0 that QEMU's `-drive if=virtio` gives, backed by
    # --disk, so the filesystem the guest builds on it is comparable byte for
    # byte. A blank volume is auto-formatted at boot; `write` creates and fills a
    # file (block WRITES down the virtqueue), `cat` reads it back (block READS),
    # `ls` walks the directory, and `mem` reports the device's own capacity
    # (volume=16MiB, not the ramdisk default). Each engine gets its OWN fresh
    # copy of the same blank image, so identical sessions leave identical bytes.
    XDQ="$(mktemp -u "${TMPDIR:-/tmp}"/morgana_xdq_XXXX.raw)"
    XDE="$(mktemp -u "${TMPDIR:-/tmp}"/morgana_xde_XXXX.raw)"
    qemu-img create -f raw "$XDQ" 16M >/dev/null 2>&1
    qemu-img create -f raw "$XDE" 16M >/dev/null 2>&1
    XDSCRIPT='write /hello virtioblkworks\ncat /hello\nls /\nmem\npoweroff\n'
    printf "\n$XDSCRIPT" | timeout 200 qemu-system-x86_64 -no-reboot -m 512 -nic none \
        -drive "if=virtio,format=raw,file=$XDQ" -display none -serial stdio -kernel "$XK" 2>/dev/null \
        | tr -d '\r' | sed -f "$XKM" > "$XB/dq.out"
    printf "$XDSCRIPT" | timeout 300 "$XE" --disk "$XDE" "$XK" 0x400000 300000000 2>/dev/null \
        | tr -d '\r' | sed -f "$XKM" > "$XB/de.out"
    if cmp -s "$XB/dq.out" "$XB/de.out" \
       && grep -q '^virtioblkworks$' "$XB/de.out" \
       && grep -q 'volume=16MiB' "$XB/de.out"; then
        echo "  PASS: a virtio-blk filesystem session is byte-identical to QEMU ($(wc -c < "$XB/dq.out") bytes)"
    else
        echo "  FAIL: the virtio-blk session differs from QEMU"; fail=1
        diff "$XB/dq.out" "$XB/de.out" 2>&1 | sed 's/^/        /' | head -12
    fi

    # PERSISTENCE, AS ITS OWN ROW. The row above would pass even if the disk were
    # a write-back cache discarded at exit: the file it wrote and the file it read
    # belong to one run. This writes in ONE emulator run and reads in a SECOND
    # against the same --disk file, so a model that only held the data in RAM
    # comes back EMPTY on the reboot -- the "flush that does not flush" the
    # driver's flush path exists to catch. It is also what makes the WRITE path
    # non-vacuous: a fresh kernel that shares nothing but the file cannot read
    # back a write that never landed.
    XDP="$(mktemp -u "${TMPDIR:-/tmp}"/morgana_xdp_XXXX.raw)"
    qemu-img create -f raw "$XDP" 16M >/dev/null 2>&1
    printf 'write /keep survivesreboot\npoweroff\n' | timeout 200 "$XE" --disk "$XDP" "$XK" 0x400000 300000000 >/dev/null 2>&1
    XDPR="$(printf 'cat /keep\npoweroff\n' | timeout 200 "$XE" --disk "$XDP" "$XK" 0x400000 300000000 2>/dev/null | tr -d '\r' | grep -a '^survivesreboot$')"
    if [ -n "$XDPR" ]; then
        echo "  PASS: a file written to the disk survives a reboot (flush persists to the file)"
    else
        echo "  FAIL: the disk did not persist across a reboot"; fail=1
    fi
    rm -f "$XDQ" "$XDE" "$XDP"

fi

echo "=== morgana-x86 --uefi and ApexRift's BOOTX64.EFI (external: MORGANA_X86_UEFI) ==="
# THE MASK FIRST, because the row below trusts it and needs no input: a
# [clock] line with all three measured numbers masks to exactly the expected
# text, and a line without them -- the same numbers on `clock`'s tsc line --
# is left alone.
XKM="$DIR/scripts/x86-clock-mask.sed"
XMIN='[clock] lapic xapic periodic 100 Hz, lapic 999954600 (div 1, hv: bus rate), tsc 4699990585 (pmtmr; hv: stall 4704592840, not compared), arat 0 invtsc 0, 8259 on (ps2)'
XMWANT='[clock] lapic xapic periodic 100 Hz, lapic N (div 1, hv: bus rate), tsc N (pmtmr; hv: stall N, not compared), arat 0 invtsc 0, 8259 on (ps2)'
XMKEEP='  tsc         4699951105 Hz rank 2 (cpuid15 0 pmtmr 4699951105 stall 4704202740 cpuid16 0)'
if [ "$(printf '%s\n' "$XMIN" | sed -f "$XKM")" = "$XMWANT" ] \
   && [ "$(printf '%s\n' "$XMKEEP" | sed -f "$XKM")" = "$XMKEEP" ]; then
    echo "  PASS: the clock mask hides lapic, tsc and stall on the [clock] line, and nothing else"
else
    echo "  FAIL: the clock mask masks something other than the three measured numbers"; fail=1
fi
XUE="${MORGANA_X86_UEFI:-}"
XOVMF="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
if [ -z "$XUE" ]; then
    echo "  SKIP: MORGANA_X86_UEFI is not set (an ESP directory holding ApexRift's plain EFI/BOOT/BOOTX64.EFI alone); the UEFI kernel rows did not run"
elif [ ! -r "$XUE/EFI/BOOT/BOOTX64.EFI" ]; then
    echo "  FAIL: MORGANA_X86_UEFI=$XUE holds no readable EFI/BOOT/BOOTX64.EFI"; fail=1
elif [ "$XEOK" -ne 1 ]; then
    echo "  FAIL: morgana-x86 did not build, so the UEFI kernel rows cannot run"; fail=1
elif [ ! -r "$XOVMF" ] || ! command -v mcopy >/dev/null; then
    echo "  SKIP: no OVMF at $XOVMF (apt install ovmf) or no mtools; the UEFI kernel rows did not run"
elif [ "$(python3 -I -c "import struct,sys; b=open(sys.argv[1],'rb').read(); pe=struct.unpack_from('<I',b,0x3c)[0]; print('%x' % ((struct.unpack_from('<I',b,pe+80)[0]+4095)//4096))" "$XUE/EFI/BOOT/BOOTX64.EFI")" != "$(sed -n 's/^static uint64 XE_Q35_IMG_PAGES = 0x\([0-9a-f]*\).*/\1/p' "$DIR/src/morgana-q35.kr")" ]; then
    # The memory map is OVMF's for ONE kernel size (the fixed-ESP rule): another
    # size cannot be compared, only re-measured.
    echo "  SKIP: MORGANA_X86_UEFI's BOOTX64.EFI is not the size the q35 map was measured for (scripts/q35-tables.sh --esp); the UEFI kernel rows did not run"
else
    # THE KERNEL, BOOTED AS THE LAPTOP BOOTS IT: OVMF on QEMU q35 against
    # morgana-x86 --uefi, the same ESP, the same session typed at both, cut
    # from [build] to the soft-off line and masked as above. The memory map,
    # the image's address and the platform are OVMF's for THIS ESP (the
    # design's fixed-ESP rule; src/morgana-q35.kr, scripts/q35-tables.sh), so
    # [mem] and every address `mem` prints must agree too.
    printf 'uname\nmem\npoweroff\n' > "$XB/ukin.txt"
    CUT='^\[build\]' UEFI_IN="$XB/ukin.txt" UEFI_IN_DELAY=25 QEMU_SECS=150 MORGANA=1 XE="$XE" \
        "$DIR/scripts/uefi-vs-ovmf.sh" "$XUE" "$XB/ukrow" > "$XB/ukrow.cmp" 2>&1
    for xs in ovmf morgana; do
        sed '/ACPI soft-off\./q' "$XB/ukrow.$xs" | sed -f "$XKM" > "$XB/ukrow.$xs.m"
    done
    if cmp -s "$XB/ukrow.ovmf.m" "$XB/ukrow.morgana.m" && grep -q "Type 'help' for commands" "$XB/ukrow.morgana.m" \
       && grep -q 'ACPI soft-off' "$XB/ukrow.morgana.m"; then
        echo "  PASS: ApexRift's BOOTX64.EFI boots under morgana-x86 --uefi identically to OVMF ($(wc -l < "$XB/ukrow.ovmf.m") lines; the [clock] line's three measured numbers masked)"
    else
        echo "  FAIL: the UEFI kernel's session differs between OVMF and morgana-x86 --uefi"; fail=1
        diff "$XB/ukrow.ovmf.m" "$XB/ukrow.morgana.m" 2>&1 | sed 's/^/        /' | head -14
    fi
    # MORGANA-X86'S OWN CLOCK FIGURES, which the mask hid, from `clock`
    # (morgana-x86 alone: nearly every number it prints is a measurement).
    # Rank 2 -- the TSC taken against the PM timer -- and both the tsc and
    # the stall figures within 0.01 % of 1 GHz: Stall(us) advances exactly
    # 50 instructions per microsecond, the TSC counts 20 per instruction.
    rm -rf "$XB/ukesp"; cp -rL "$XUE" "$XB/ukesp"
    printf 'clock\npoweroff\n' | timeout 300 "$XE" --uefi="$XB/ukesp" 4000000000 2>/dev/null | tr -d '\r' > "$XB/ukclock.out"
    XUTS="$(sed -n 's/^  tsc  *\([0-9]*\) Hz rank \([0-9]*\) (cpuid15 0 pmtmr [0-9]* stall \([0-9]*\) .*/\1 \2 \3/p' "$XB/ukclock.out")"
    XUT1="${XUTS%% *}"; XUR="$(echo "$XUTS" | cut -d' ' -f2)"; XUST="${XUTS##* }"
    if [ -n "$XUTS" ] && [ "$XUR" = 2 ] && [ "$XUT1" -ge 999900000 ] && [ "$XUT1" -le 1000100000 ] \
       && [ "$XUST" -ge 999900000 ] && [ "$XUST" -le 1000100000 ]; then
        echo "  PASS: the UEFI kernel ranks the TSC by the PM timer and measures it and Stall at 1 GHz (tsc $XUT1, stall $XUST)"
    else
        echo "  FAIL: the UEFI kernel's clock figures under morgana-x86 are off: $(grep -a '^  tsc ' "$XB/ukclock.out")"; fail=1
    fi
    rm -rf "$XB/ukesp"
fi

echo "=== morgana-x86 --uefi --gop and ApexRift's desktop (external: MORGANA_X86_UEFI_GOP) ==="
# THE FRAME MASK FIRST, needing no input: scripts/fb-compare.py --self-test
# proves its rectangles hide the four measured values of the first desktop
# frame and nothing beside them (the pointer text, "net", the labels, RAM).
XFC="$DIR/scripts/fb-compare.py"; XFM="$DIR/scripts/x86-desk-mask.txt"
if timeout 60 python3 -I "$XFC" --self-test "$XFM"; then
    echo "  PASS: the desktop frame's mask hides the measured values and nothing beside them"
else
    echo "  FAIL: the desktop frame's mask hides more, or less, than the measured values"; fail=1
fi
XUG="${MORGANA_X86_UEFI_GOP:-}"
XUGPG="$(sed -n 's/^static uint64 XE_Q35G_IMG_PAGES = 0x\([0-9a-f]*\).*/\1/p' "$DIR/src/morgana-q35-gop.kr")"
if [ -z "$XUG" ]; then
    echo "  SKIP: MORGANA_X86_UEFI_GOP is not set (an ESP holding ApexRift's plain EFI/BOOT/BOOTX64.EFI alone); the desktop rows did not run"
elif [ ! -r "$XUG/EFI/BOOT/BOOTX64.EFI" ]; then
    echo "  FAIL: MORGANA_X86_UEFI_GOP=$XUG holds no readable EFI/BOOT/BOOTX64.EFI"; fail=1
elif [ "$XEOK" -ne 1 ]; then
    echo "  FAIL: morgana-x86 did not build, so the desktop rows cannot run"; fail=1
elif [ ! -r "$XOVMF" ] || ! command -v mcopy >/dev/null; then
    echo "  SKIP: no OVMF or no mtools; the desktop rows did not run"
elif [ "$(python3 -I -c "import struct,sys; b=open(sys.argv[1],'rb').read(); pe=struct.unpack_from('<I',b,0x3c)[0]; print('%x' % ((struct.unpack_from('<I',b,pe+80)[0]+4095)//4096))" "$XUG/EFI/BOOT/BOOTX64.EFI")" != "$XUGPG" ]; then
    echo "  SKIP: MORGANA_X86_UEFI_GOP's BOOTX64.EFI is not the size the display's q35 map was measured for ($XUGPG pages; scripts/q35-tables.sh --vga std --esp); the desktop rows did not run"
else
    # THE KERNEL ON A MACHINE WITH A DISPLAY: OVMF on QEMU q35 -vga std against
    # morgana-x86 --uefi --gop, both stopped at the serial line the kernel
    # prints after its first desktop frame is drawn. The serial transcript to
    # that line (its frame time masked), then the picture: QEMU's screendump
    # (QEMU stopped as soon as the line shows; its guest has drawn on a little
    # -- the desktop redraws at once -- so it is the frame current then)
    # against morgana-x86's first frame, through the mask.
    CUT='^\[build\]' SCREEN=1 GOP=1 UNTIL='[desk] first frame' QEMU_SECS=150 MORGANA=1 XE="$XE" \
        "$DIR/scripts/uefi-vs-ovmf.sh" "$XUG" "$XB/ugrow" > "$XB/ugrow.cmp" 2>&1
    for xs in ovmf morgana; do
        sed '/^\[desk\] first frame/q' "$XB/ugrow.$xs" | sed -f "$XKM" \
            | sed 's/^\[desk\] first frame [1-9][0-9]* us/[desk] first frame N us/' > "$XB/ugrow.$xs.m"
    done
    if cmp -s "$XB/ugrow.ovmf.m" "$XB/ugrow.morgana.m" && grep -q '^\[desk\] first frame N us' "$XB/ugrow.morgana.m"; then
        echo "  PASS: with a display, the kernel's serial transcript is identical to OVMF's to its first desktop frame ($(wc -l < "$XB/ugrow.ovmf.m") lines)"
    else
        echo "  FAIL: with a display, the kernel's serial transcript differs from OVMF's"; fail=1
        diff "$XB/ugrow.ovmf.m" "$XB/ugrow.morgana.m" 2>&1 | sed 's/^/        /' | head -10
    fi
    if [ -s "$XB/ugrow.ovmf.ppm" ] && [ -s "$XB/ugrow.morgana.fb" ] \
       && tail -1 "$XB/ugrow.err" | grep -qF 'the serial line --until-serial waits for' \
       && timeout 120 python3 -I "$XFC" "$XB/ugrow.ovmf.ppm" "$XB/ugrow.morgana.fb" "$XFM" > "$XB/ugrow.fbcmp" 2>&1; then
        echo "  PASS: the kernel's desktop is pixel-identical to OVMF's (1280x800; morgana-x86's first frame against QEMU's current one, four measured values masked)"
    else
        echo "  FAIL: the first desktop frame differs from OVMF's, or a picture is missing"; fail=1
        sed 's/^/        /' "$XB/ugrow.fbcmp" 2>/dev/null | head -8
    fi
fi

echo "=== morgana-x86 --uefi and ApexRift's +diag BOOTX64.EFI (external: MORGANA_X86_UEFI_DIAG) ==="
# THE DIAG MASK FIRST, needing no input: each measured field masks to N, and
# the facts beside them -- the init count, the divide, the 100 Hz -- do not;
# nor does a zero, which would be a stopped counter, not a measurement.
XDM="$DIR/scripts/x86-diag-mask.sed"
XDMZERO='  pmtmr         0 -> 0 (+0) across 1 ms Stall'
XDMIN="$(printf '%s\n' \
  '  apic regs     id 0 ver 50014 svr 10f lvt.timer 20020 lint0 700 lint1 400 lvt.err 10000 init 989680 cur e620e div b lvt.thm 10000' \
  '  pmtmr         4697250 -> 4701406 (+4156) across 1 ms Stall' \
  '[hold] clock lapic xapic periodic 100 Hz, 8259 on (ps2), first 1 rate 99' \
  '[hold] handover timer: init 989680 cur 2cd41b div b isr1 0 irr1 0')"
XDMWANT="$(printf '%s\n' \
  '  apic regs     id 0 ver 50014 svr 10f lvt.timer 20020 lint0 700 lint1 400 lvt.err 10000 init 989680 cur N div b lvt.thm 10000' \
  '  pmtmr         N -> N (+N) across 1 ms Stall' \
  '[hold] clock lapic xapic periodic 100 Hz, 8259 on (ps2), first 1 rate N' \
  '[hold] handover timer: init 989680 cur N div b isr1 0 irr1 0')"
if [ "$(printf '%s\n' "$XDMIN" | sed -f "$XDM")" = "$XDMWANT" ] \
   && [ "$(printf '%s\n' "$XDMZERO" | sed -f "$XDM")" = "$XDMZERO" ]; then
    echo "  PASS: the diag mask hides the measured counts and rates, and not the facts beside them"
else
    echo "  FAIL: the diag mask hides something other than the measured numbers"; fail=1
fi
XUD="${MORGANA_X86_UEFI_DIAG:-}"
XUDPG="$(sed -n 's/^static uint64 XE_Q35_IMG_PAGES = 0x\([0-9a-f]*\).*/\1/p' "$DIR/src/morgana-q35.kr")"
if [ -z "$XUD" ]; then
    echo "  SKIP: MORGANA_X86_UEFI_DIAG is not set (an ESP holding ApexRift's +diagq-stamped EFI/BOOT/BOOTX64.EFI alone); the +diag rows did not run"
elif [ ! -r "$XUD/EFI/BOOT/BOOTX64.EFI" ]; then
    echo "  FAIL: MORGANA_X86_UEFI_DIAG=$XUD holds no readable EFI/BOOT/BOOTX64.EFI"; fail=1
elif [ "$XEOK" -ne 1 ]; then
    echo "  FAIL: morgana-x86 did not build, so the +diag rows cannot run"; fail=1
elif [ ! -r "$XOVMF" ] || ! command -v mcopy >/dev/null; then
    echo "  SKIP: no OVMF or no mtools; the +diag rows did not run"
elif [ "$(python3 -I -c "import struct,sys; b=open(sys.argv[1],'rb').read(); pe=struct.unpack_from('<I',b,0x3c)[0]; print('%x' % ((struct.unpack_from('<I',b,pe+80)[0]+4095)//4096))" "$XUD/EFI/BOOT/BOOTX64.EFI")" != "$XUDPG" ]; then
    echo "  SKIP: MORGANA_X86_UEFI_DIAG's BOOTX64.EFI is not the size the q35 map was measured for ($XUDPG pages; scripts/q35-tables.sh --esp); the +diag rows did not run"
else
    # THE +DIAG BOOT: the firmware screen (ConOut, mirrored on serial), the
    # [hold] lines and the shell to the soft-off, and the report the kernel
    # wrote to the ESP -- each from both machines, masked, compared.
    rm -rf "$XB/udesp"; mkdir -p "$XB/udesp"; cp -rL "$XUD"/. "$XB/udesp/"; rm -f "$XB/udesp/EFI/BOOT/REPORT.TXT"
    printf 'uname\npoweroff\n' > "$XB/udin.txt"
    CUT='^ApexRift boot diagnostics' KEEP=EFI/BOOT/REPORT.TXT UEFI_IN="$XB/udin.txt" UEFI_IN_DELAY=40 QEMU_SECS=150 \
        MORGANA=1 XE="$XE" "$DIR/scripts/uefi-vs-ovmf.sh" "$XB/udesp" "$XB/udrow" > "$XB/udrow.cmp" 2>&1
    for xs in ovmf morgana; do
        sed '/ACPI soft-off\./q' "$XB/udrow.$xs" | sed -f "$XDM" | sed -f "$XKM" > "$XB/udrow.$xs.m"
        if [ -f "$XB/udrow.$xs.file" ]; then tr -d '\r' < "$XB/udrow.$xs.file" | sed -f "$XDM" > "$XB/udrow.$xs.rm"; else : > "$XB/udrow.$xs.rm"; fi
    done
    if cmp -s "$XB/udrow.ovmf.m" "$XB/udrow.morgana.m" && grep -q 'ACPI soft-off' "$XB/udrow.morgana.m"; then
        echo "  PASS: the +diag boot's firmware screen, [hold] lines and session are identical to OVMF's ($(wc -l < "$XB/udrow.ovmf.m") lines, measured numbers masked)"
    else
        echo "  FAIL: the +diag boot differs between OVMF and morgana-x86 --uefi"; fail=1
        diff "$XB/udrow.ovmf.m" "$XB/udrow.morgana.m" 2>&1 | sed 's/^/        /' | head -14
    fi
    if [ -s "$XB/udrow.ovmf.rm" ] && cmp -s "$XB/udrow.ovmf.rm" "$XB/udrow.morgana.rm"; then
        echo "  PASS: REPORT.TXT on the ESP is identical to the one OVMF's run wrote ($(wc -l < "$XB/udrow.ovmf.rm") lines, measured numbers masked)"
    else
        echo "  FAIL: REPORT.TXT differs from OVMF's, or one machine wrote none"; fail=1
        diff "$XB/udrow.ovmf.rm" "$XB/udrow.morgana.rm" 2>&1 | sed 's/^/        /' | head -8
    fi
    # A SECOND +DIAG BOOT ON THE SAME ESP: the old report is replaced, and the
    # new one is the first one again.
    # Between the two, the file is made LONGER and stale, so a second boot
    # that wrote nothing -- or wrote without truncating -- cannot pass.
    printf 'poweroff\n' | timeout 300 "$XE" --uefi="$XB/udesp" 4000000000 >/dev/null 2>&1
    cp "$XB/udesp/EFI/BOOT/REPORT.TXT" "$XB/udrep1.txt" 2>/dev/null
    { cat "$XB/udrep1.txt"; echo "STALE TAIL FROM AN EARLIER BOOT"; } > "$XB/udesp/EFI/BOOT/REPORT.TXT"
    printf 'poweroff\n' | timeout 300 "$XE" --uefi="$XB/udesp" 4000000000 2>&1 >/dev/null | tail -1 > "$XB/udrep2.err"
    if [ -s "$XB/udrep1.txt" ] && cmp -s "$XB/udrep1.txt" "$XB/udesp/EFI/BOOT/REPORT.TXT" \
       && grep -q 'the guest powered the machine off' "$XB/udrep2.err"; then
        echo "  PASS: a second +diag boot on the same ESP replaces a longer stale REPORT.TXT with the same bytes"
    else
        echo "  FAIL: a second +diag boot left REPORT.TXT different"; fail=1
    fi
    rm -rf "$XB/udesp"
fi

# --- morgana-a64 and ApexRift's kernel-side arm64 guests -----------------------
#
# These witnesses import ApexRift's kernel (the PMIC wrapper, the heap, the
# filesystem, the GIC driver, the spinlock, the run queue), so they stay in
# ApexRift and are compiled FROM THERE: KernRift resolves imports relative to
# the importing file, and the output goes to a temporary directory -- nothing is
# written into the ApexRift tree.
#
# arm64_preempt IS NOT A WITNESS, IT IS A WHOLE TEST, and it is the one this
# emulator was built toward: it finds the GIC through the device tree, takes
# timer interrupts, drops to EL0 and kills a spinning program. It needs a bigger
# budget than the witnesses, which print and park.
echo "=== morgana-x86 --machine=g815: the laptop profile ==="
# THE REPORT DIFF FIRST, needing no input. scripts/report-diff.py compares a
# REPORT.TXT with the laptop's own (tests/fixtures/g815/boot5-REPORT.TXT) line
# for line, and forgives only what scripts/g815-report-exceptions.txt declares
# -- each entry naming the measured fields of ONE reference line. Its
# self-test proves a difference outside a named field, an entry that forgives
# nothing, and an ambiguous entry all fail.
XRD="$DIR/scripts/report-diff.py"; XGE="$DIR/scripts/g815-report-exceptions.txt"
# boot 5's report, with the laptop's DSDT bytes (the +diag touchpad dump)
# held as digests: scripts/g815-redact.py, which every report is put through
# before it is compared with this one.
XGR="$DIR/tests/fixtures/g815/boot5-REPORT.TXT"
if timeout 60 python3 -I "$XRD" --self-test >"$XB/rdself.out" 2>&1; then
    echo "  PASS: report-diff self-test ($(tail -1 "$XB/rdself.out"))"
else
    echo "  FAIL: report-diff self-test"; tail -5 "$XB/rdself.out" | sed 's/^/      /'; fail=1
fi
# THE EXCEPTION LIST IS COUNTED ("declared, counted, argued"): an
# entry added without changing this number fails here, so the list cannot
# grow in passing. Each entry must also be well-formed against the reference.
XGN=6
if [ "$(grep -cv '^\(#\|$\)' "$XGE" 2>/dev/null)" = "$XGN" ] \
   && timeout 60 python3 -I "$XRD" --check "$XGR" "$XGE" >/dev/null 2>&1; then
    echo "  PASS: the g815 exception list holds the declared $XGN entries, each naming one reference line"
else
    echo "  FAIL: the g815 exception list is not the declared $XGN well-formed entries"; fail=1
fi

# THE LAPTOP'S ACPI TABLES ARE NOT IN THIS REPOSITORY. They are ASUS's
# firmware, which this tree's licence cannot cover, so they are fetched from
# the laptop (scripts/g815-fetch.sh, read-only over ssh) into a directory named
# by MORGANA_G815_ACPI, and scripts/g815-tables.sh places them -- with the
# invented RSDP, XSDT, FACS and SSDT stubs (P-001..P-005) -- into the file
# --machine=g815 loads with --g815-acpi=. Without them every row that boots
# the laptop SKIPs; the refusals, which need none, still run.
xg815_acpi() {
    XGACPI=""
    if [ -n "${MORGANA_G815_ACPI:-}" ] && "$DIR/scripts/g815-tables.sh" "$MORGANA_G815_ACPI" "$XB/g815-acpi.bin" >"$XB/g815-acpi.out" 2>&1; then
        XGACPI="--g815-acpi=$XB/g815-acpi.bin"
    fi
}
xg815_acpi
if [ -z "${MORGANA_G815_ACPI:-}" ]; then
    echo "  SKIP: MORGANA_G815_ACPI is not set (the laptop's ACPI tables, scripts/g815-fetch.sh); the rows that boot the laptop did not run"
elif [ -z "$XGACPI" ]; then
    echo "  FAIL: scripts/g815-tables.sh could not place MORGANA_G815_ACPI=$MORGANA_G815_ACPI"; fail=1
    tail -3 "$XB/g815-acpi.out" | sed 's/^/      /'
elif timeout 60 python3 -I "$DIR/scripts/g815-tables-check.py" "$MORGANA_G815_ACPI" "$XB/g815-acpi.bin" >"$XB/g815-acpi.chk" 2>&1; then
    echo "  PASS: scripts/g815-tables.sh places the laptop's tables byte for byte, the DSDT at the FADT's address, the RSDP and XSDT checksummed ($(tail -1 "$XB/g815-acpi.chk"))"
else
    echo "  FAIL: the placed tables (--g815-acpi=) are not the laptop's: $(tail -1 "$XB/g815-acpi.chk")"; fail=1
fi
if "$DIR/scripts/g815-pci.sh" "$XB/g815-pci.kr" >/dev/null 2>&1 && cmp -s "$XB/g815-pci.kr" "$DIR/src/morgana-g815-pci.kr"; then
    echo "  PASS: src/morgana-g815-pci.kr is what scripts/g815-pci.sh makes of the laptop's PCI list and boot 5's report"
else
    echo "  FAIL: src/morgana-g815-pci.kr differs from scripts/g815-pci.sh's output"; fail=1
fi
# EVERY INVENTED VALUE IS DECLARED: each PROVISIONAL(P-NNN) tag in the g815
# sources has its line in docs/g815-provisional.md, and each line there is
# still used -- a value made up and left unlisted, or a list entry whose value
# was replaced by a measurement but never struck, both fail.
XGT="$(cat "$DIR"/src/morgana-g815*.kr "$DIR"/src/morgana-x86.kr "$DIR"/src/morgana-xhci.kr "$DIR"/src/morgana-usb.kr "$DIR"/scripts/g815-tables.sh 2>/dev/null | grep -o 'PROVISIONAL(P-[0-9]\{3\})' | sed 's/.*(\(P-[0-9]*\))/\1/' | sort -u)"
XGL="$(sed -n 's/^| \(P-[0-9]\{3\}\) |.*/\1/p' "$DIR/docs/g815-provisional.md" 2>/dev/null | sort)"
if [ -n "$XGT" ] && [ "$XGT" = "$XGL" ] && [ "$(echo "$XGL" | uniq -d)" = "" ]; then
    echo "  PASS: every PROVISIONAL value in the g815 sources is in docs/g815-provisional.md, and only those ($(echo "$XGL" | wc -l))"
else
    echo "  FAIL: the PROVISIONAL tags and docs/g815-provisional.md disagree: tags [$(echo $XGT)] ledger [$(echo $XGL)]"; fail=1
fi

# THE TABLES ARE A REQUIREMENT, NOT A DEFAULT: --machine=g815 without
# --g815-acpi= exits 26 and says where they come from; a file that cannot be
# read, is not a placed-tables file, or places a table outside the laptop's
# low RAM exits 27; --g815-acpi= on any other machine 28. 26 is checked last,
# so every other g815 refusal keeps its own status.
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-noacpi/EFI/BOOT"
    "$XE" --machine=g815 --uefi="$XB/g815-noacpi" >/dev/null 2>"$XB/g26.err"; XG26=$?
    printf 'MGACPI01junk' > "$XB/g815-bad.bin"
    "$XE" --machine=g815 --g815-acpi="$XB/g815-bad.bin" --uefi="$XB/g815-noacpi" >/dev/null 2>"$XB/g27.err"; XG27=$?
    "$XE" --machine=g815 --g815-acpi="$XB/no-such.bin" --uefi="$XB/g815-noacpi" >/dev/null 2>"$XB/g27b.err"; XG27B=$?
    python3 -I -c 'import struct,sys; open(sys.argv[1],"wb").write(b"MGACPI01"+struct.pack("<QQQQ",0x1000,1,0xFFFFF000,8)+bytes(8))' "$XB/g815-far.bin"
    "$XE" --machine=g815 --g815-acpi="$XB/g815-far.bin" --uefi="$XB/g815-noacpi" >/dev/null 2>"$XB/g27c.err"; XG27C=$?
    "$XE" --g815-acpi="$XB/g815-bad.bin" --uefi="$XB/g815-noacpi" >/dev/null 2>"$XB/g28.err"; XG28=$?
    if [ "$XG26" = 26 ] && grep -q "^morgana-x86: --machine=g815 needs the laptop's ACPI tables: --g815-acpi=FILE (scripts/g815-fetch.sh, then scripts/g815-tables.sh)$" "$XB/g26.err" \
       && [ "$XG27" = 27 ] && grep -q "is not a placed-tables file" "$XB/g27.err" \
       && [ "$XG27B" = 27 ] && grep -q "cannot read" "$XB/g27b.err" \
       && [ "$XG27C" = 27 ] && grep -q "outside the laptop's low RAM" "$XB/g27c.err" \
       && [ "$XG28" = 28 ] && grep -q "^morgana-x86: --g815-acpi= without --machine=g815: only the laptop has these tables$" "$XB/g28.err"; then
        echo "  PASS: --machine=g815 without --g815-acpi= exits 26; an unreadable, malformed or out-of-RAM tables file 27; --g815-acpi= without the laptop 28"
    else
        echo "  FAIL: the --g815-acpi= refusals exit $XG26 / $XG27 / $XG27B / $XG27C / $XG28 (want 26 / 27 / 27 / 27 / 28)"; fail=1
        tail -1 "$XB/g26.err" "$XB/g27.err" 2>/dev/null | sed 's/^/      /'
    fi
fi

# --machine= REFUSALS, each its own status: 15 an unknown machine; 16 g815
# without --uefi (it is a UEFI machine); 17 g815 with --nic, --rtl8125 or
# --disk (it has its own cards, at the laptop's addresses).
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-empty"
    "$XE" --machine=nosuch --uefi="$XB/g815-empty" >/dev/null 2>"$XB/g15.err"; XG15=$?
    "$XE" --machine=g815 $XGACPI "$XB/g815-empty" >/dev/null 2>"$XB/g16.err"; XG16=$?
    "$XE" --fb-sweeps --uefi="$XB/g815-empty" >/dev/null 2>"$XB/g18.err"; XG18=$?
    "$XE" --machine=g815 $XGACPI --no-apic --uefi="$XB/g815-empty" >/dev/null 2>"$XB/g19.err"; XG19=$?
    "$XE" --machine=g815 $XGACPI --gop "$XB/g815-empty" >/dev/null 2>"$XB/g16b.err"; XG16B=$?
    "$XE" --machine=q35 >/dev/null 2>"$XB/gq35.err"; XGQ=$?
    XG17=""
    for c in --nic --rtl8125 "--disk $XB/g815-empty/none"; do
        $XE --machine=g815 $XGACPI --uefi="$XB/g815-empty" $c >/dev/null 2>"$XB/g17.err"; XG17="$XG17$? "
    done
    if [ "$XG15" = 15 ] && grep -q "no machine called nosuch" "$XB/g15.err" \
       && [ "$XG16" = 16 ] && grep -q "needs --uefi" "$XB/g16.err" \
       && [ "$XG17" = "17 17 17 " ] && grep -q "has its own" "$XB/g17.err" \
       && [ "$XG18" = 18 ] && grep -q "no display without --gop or --machine=g815" "$XB/g18.err" \
       && [ "$XG19" = 19 ] && grep -q "enabled and locked in x2APIC mode" "$XB/g19.err" \
       && [ "$XG16B" = 16 ] && [ "$XGQ" = 2 ] && grep -q "^usage:" "$XB/gq35.err"; then
        echo "  PASS: --machine= refuses an unknown machine (15), g815 without --uefi even with --gop (16), with --nic, --rtl8125 or --disk (17), with --no-apic (19); --fb-sweeps without a display (18); --machine=q35 is the default"
    else
        echo "  FAIL: --machine= / --fb-sweeps refusals exit $XG15 / $XG16 / $XG17/ $XG18 / $XG19 / $XG16B / q35 $XGQ (want 15 / 16 / 17 17 17 / 18 / 19 / 16 / q35 2, usage)"; fail=1
    fi
else
    echo "  FAIL: morgana-x86 did not build, so the --machine= refusals cannot run"; fail=1
fi
# THE MEASURED FIELDS' BOUNDS (scripts/g815-rates.py --self-test): boot 5's
# report passes, and each rate tampered -- the TSC, the PM timer's and the
# HPET's view of it, the APIC and PM timer counts -- fails.
if timeout 60 python3 -I "$DIR/scripts/g815-rates.py" --self-test "$XGR" >"$XB/g815-rates.out" 2>&1; then
    echo "  PASS: g815-rates self-test ($(tail -1 "$XB/g815-rates.out"))"
else
    echo "  FAIL: g815-rates self-test"; grep FAIL "$XB/g815-rates.out" | head -3 | sed 's/^/      /'; fail=1
fi
# EVERYTHING FROM HERE TO THE END OF THE SECTION BOOTS THE LAPTOP, and so
# needs its ACPI tables; without them it was announced as one SKIP above.
if [ -n "$XGACPI" ]; then
# THE LAPTOP'S CPU AS A UEFI APPLICATION SEES IT: the control registers at
# entry, the MSRs the +diag report reads, the MTRRs and every CPUID leaf,
# against tests/fixtures/g815/cpu-expect.txt -- the report's values where it
# prints them, the profile's choices (docs/g815-provisional.md) elsewhere.
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-cpu/EFI/BOOT"
    if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_g815cpu_witness.kr" \
         -o "$XB/g815-cpu/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 \
       && timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-cpu" </dev/null 2>"$XB/g815-cpu.err" | tr -d '\r' | sed -n '/^---$/,$p' > "$XB/g815-cpu.out" \
       && cmp -s "$XB/g815-cpu.out" "$DIR/tests/fixtures/g815/cpu-expect.txt"; then
        echo "  PASS: g815's CPU, MSRs, MTRRs and CPUID are the laptop's ($(wc -l < "$XB/g815-cpu.out") lines)"
    else
        echo "  FAIL: g815's CPU differs from tests/fixtures/g815/cpu-expect.txt"
        diff "$DIR/tests/fixtures/g815/cpu-expect.txt" "$XB/g815-cpu.out" | head -6 | sed 's/^/      /'; tail -1 "$XB/g815-cpu.err" | sed 's/^/      /'; fail=1
    fi
fi
# THE LAPTOP'S CLOCKS: the APIC as its firmware left it (x2APIC, LVT timer
# 0x20005 on the illegal vector 5, ESR 0x40), each clock's rate across a
# firmware Stall -- the TSC 3.072 GHz, the APIC timer 19.2 MHz, the PM timer
# at 0x1808, the HPET 1.7 % slow -- and a PIT that counts but never raises
# IRQ0, against tests/fixtures/g815/timer-expect.txt.
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-timer/EFI/BOOT"
    if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_g815timer_witness.kr" \
         -o "$XB/g815-timer/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 \
       && timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-timer" </dev/null 2>"$XB/g815-timer.err" | tr -d '\r' | sed -n '/^---$/,$p' > "$XB/g815-timer.out" \
       && cmp -s "$XB/g815-timer.out" "$DIR/tests/fixtures/g815/timer-expect.txt"; then
        echo "  PASS: g815's APIC, ESR, TSC, APIC timer, PM timer, HPET and PIT are the laptop's"
    else
        echo "  FAIL: g815's clocks differ from tests/fixtures/g815/timer-expect.txt"
        diff "$DIR/tests/fixtures/g815/timer-expect.txt" "$XB/g815-timer.out" | head -8 | sed 's/^/      /'; tail -1 "$XB/g815-timer.err" | sed 's/^/      /'; fail=1
    fi
fi
# g815'S REFUSALS (tests/fixtures/x86_uefi_g815refuse_witness.kr): leaving
# the locked x2APIC is a #GP; an HPET comparator, a write to the read-only
# XAPIC_DISABLE_STATUS, TSC-deadline mode and a write to the 8042 the laptop
# lacks are named stops; a read where the 8042 would be floats to 0xff.
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-gref/EFI/BOOT"
    XGROK=1
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_g815refuse_witness.kr" \
        -o "$XB/g815-gref/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || XGROK=0
    xgr() {
        if ! printf "$1\n" | timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-gref" 2>&1 >/dev/null | tail -1 | grep -qF "$2"; then
            XGROK=0; echo "        g815 letter $1 did not stop as: $2"
        fi
    }
    xgr a "a #GP this machine does not deliver (IA32_APIC_BASE: the x2APIC is locked (XAPIC_DISABLE) and stays enabled)"
    xgr b "a laptop (--machine=g815) access this model refuses (the HPET: a register other than the capabilities, configuration and main counter)"
    xgr c "(wrmsr (read-only on the laptop) of an MSR this machine does not keep, 0xbd)"
    xgr d "(the timer's TSC-deadline mode (offered in CPUID on g815, not modelled))"
    xgr e "(a write to the 8042's ports: the laptop has no 8042 (FADT boot_arch 0))"
    printf 'f\n' | timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-gref" 2>/dev/null | tr -d '\r' | grep -q '^status=ff$' \
        || { XGROK=0; echo "        g815 letter f: a read of 0x60 did not float to 0xff"; }
    xgr g "(the xHCI's state after ExitBootServices is unmeasured: choose --xhci-ebs=halted or --xhci-ebs=running (D1 §5.1))"
    xgr h "(the Wi-Fi's registers (8086:272b at 81:00.0: its header only is modelled))"
    xgr i "(a VT-d register other than VER, CAP, GSTS and PMEN)"
    xgr j "(an ECAM write (the laptop's configuration spaces are modelled read-only))"
    xgr k "(a configuration-space write to one of the laptop's functions (their headers are modelled read-only))"
    xgr l "(a VT-d write other than the non-graphics unit's GCMD.TE)"
    xgr p "(a framebuffer store whose page tables lie outside RAM)"
    xgr q "(an MMIO write to a firmware-owned xHCI (X2a writes only PCI COMMAND; D1 A7))"
    xgr r "(UsbIo.UsbControlTransfer with a request other than GET_DESCRIPTOR, device to host)"
    for xl in m:7f6e8086 n:0 o:2; do
        printf "${xl%%:*}\n" | timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-gref" 2>/dev/null | tr -d '\r' | grep -q "^status=${xl#*:}\$" \
            || { XGROK=0; echo "        g815 letter ${xl%%:*}: did not answer status=${xl#*:}"; }
    done
    if [ "$XGROK" -eq 1 ]; then
        echo "  PASS: g815 keeps its x2APIC locked, refuses the HPET's comparators, XAPIC_DISABLE_STATUS writes, TSC-deadline mode, the absent 8042, an xHCI touched after ExitBootServices with no --xhci-ebs=, an MMIO write to a firmware-owned xHCI, the Wi-Fi's and unlisted VT-d registers and configuration writes but COMMAND, named; ECAM, GCMD.TE and COMMAND answer"
    else
        echo "  FAIL: one of g815's refusals was not answered as itself"; fail=1
    fi
fi
# WHAT A FRAMEBUFFER STORE COSTS (the declared model, src/morgana-g815.kr):
# the same byte loop into RAM, into the framebuffer through the firmware's
# mapping (WB under MTRR UC: UC) and after the PDE's PAT bit (WC over MTRR UC:
# WC) -- 307 cycles a store, 307 a 64-byte line, 64:1 -- and a rep movsb
# taking a cycle a byte (tests/fixtures/g815/memtype-expect.txt).
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-mt/EFI/BOOT"
    if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_g815memtype_witness.kr" \
         -o "$XB/g815-mt/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 \
       && timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-mt" </dev/null 2>"$XB/g815-mt.err" | tr -d '\r' | sed -n '/^---$/,$p' > "$XB/g815-mt.out" \
       && cmp -s "$XB/g815-mt.out" "$DIR/tests/fixtures/g815/memtype-expect.txt"; then
        echo "  PASS: g815 charges a framebuffer store by its effective memory type: UC a transaction a store, WC one a line (64:1), RAM nothing; rep strings a cycle a repetition"
    else
        echo "  FAIL: g815's framebuffer cost differs from tests/fixtures/g815/memtype-expect.txt"
        diff "$DIR/tests/fixtures/g815/memtype-expect.txt" "$XB/g815-mt.out" | head -6 | sed 's/^/      /'; tail -1 "$XB/g815-mt.err" | sed 's/^/      /'; fail=1
    fi
fi
# AND ONLY THE MSRs THE REPORTS SHOW: any other is a named stop under g815
# as under q35 (the refuse witness's letter y reads MCG_CAP, 0x179).
if [ "$XEOK" -eq 1 ]; then
    mkdir -p "$XB/g815-refuse/EFI/BOOT"
    if "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_refuse_witness.kr" \
         -o "$XB/g815-refuse/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 \
       && printf 'y\n' | timeout 60 "$XE" --machine=g815 $XGACPI --uefi="$XB/g815-refuse" 2>&1 >/dev/null | tail -1 \
          | grep -qF "a model-specific register this machine refuses (rdmsr of an MSR this machine does not keep, 0x179)"; then
        echo "  PASS: g815 refuses an MSR the laptop's reports do not show, named"
    else
        echo "  FAIL: g815 answered an MSR the laptop's reports do not show"; fail=1
    fi
fi
# THE KERNEL THE REFERENCE CAME FROM: the ApexRift kernel boot 5 ran (its
# D0 work of 2026-11-09), given as a source tree by MORGANA_G815_APEX (read
# only; scripts/apexrift-build.sh copies it), built with the KernRift the
# laptop's stick was built with (d8f2a56: docs/g815-provisional.md). Its build
# label is "laptop5" -- the report's first line, which the laptop printed with
# the label of the commit it was built from, is held to the same word
# (tests/fixtures/g815/boot5-REPORT.TXT; the one line of it not as captured).
XGA="${MORGANA_G815_APEX:-}"
XGK=d8f2a56291201076a27c1c13cf79042f367d2c89
XGESP="$XB/g815-boot5"
XGBUILT=0
if [ -z "$XGA" ]; then
    echo "  SKIP: MORGANA_G815_APEX is not set (the source tree of the kernel boot 5 ran); the g815 boot rows did not run"
elif [ "$XEOK" -ne 1 ]; then
    echo "  FAIL: morgana-x86 did not build, so the g815 boot rows cannot run"; fail=1
else
    rm -rf "$XGESP"
    if KRC_REF=$XGK "$DIR/scripts/apexrift-build.sh" "$XGA" 261109-0226-laptop5+diag "$XGESP" >"$XB/g815-build.log" 2>&1 \
       && [ "$(stat -c %s "$XGESP/EFI/BOOT/krc.arx" "$XGESP/EFI/BOOT/kr.arx" "$XGESP/EFI/BOOT/kernel.img" | tr '\n' ' ')" = "1335264 16520 2150920 " ]; then
        XGBUILT=1
        echo "  PASS: the boot-5 kernel's +diag build has the laptop stick's /bin sizes (krc 1335264, kr 16520, kernel.img 2150920)"
    else
        echo "  FAIL: the boot-5 kernel's +diag build does not have the laptop stick's /bin sizes"; tail -3 "$XB/g815-build.log" | sed 's/^/      /'; fail=1
    fi
fi
# THE REPORT, AND THE HOLD AFTER THE HANDOVER: the boot-5 kernel's +diag under g815 to
# the hold's "REPORT.TXT saved" line -- after ExitBootServices, before the
# hold's 15 s wait. Its REPORT.TXT against boot 5's, line for line outside the
# declared exceptions (THE MEASURE OF DONE, the first), and the
# measured fields those exceptions forgive held to the laptop's own rates
# (scripts/g815-rates.py: the TSC, the PM timer and HPET against it, the APIC
# timer). Its hold lines against boot 4's
# hold photo (tests/fixtures/g815/boot4-hold.txt, transcribed; boot 4 ran the
# pre-WC kernel, whose hold code is the boot-5 kernel's): whitespace collapsed, the measured
# fields and the report's length (another build's) forgiven.
if [ "$XGBUILT" -eq 1 ]; then
    rm -f "$XGESP/EFI/BOOT/REPORT.TXT"
    timeout 900 "$XE" --machine=g815 $XGACPI --until-serial="[hold] REPORT.TXT saved" --uefi="$XGESP" 200000000000 </dev/null \
        >"$XB/g815-boot.out" 2>"$XB/g815-boot.err"
    if [ -s "$XGESP/EFI/BOOT/REPORT.TXT" ] && grep -q 'until-serial' "$XB/g815-boot.err" \
       && python3 -I "$DIR/scripts/g815-redact.py" "$XGESP/EFI/BOOT/REPORT.TXT" "$XB/g815-boot.red" && python3 -I "$XRD" "$XGR" "$XB/g815-boot.red" "$XGE" >"$XB/g815-rdiff.out" 2>&1 \
       && python3 -I "$DIR/scripts/g815-rates.py" "$XGESP/EFI/BOOT/REPORT.TXT" >>"$XB/g815-rdiff.out" 2>&1; then
        echo "  PASS: the boot-5 kernel's +diag under g815 writes boot 5's REPORT.TXT line for line, outside the declared exceptions, its measured rates the laptop's"
    else
        echo "  FAIL: the boot-5 kernel's +diag under g815: $(tail -1 "$XB/g815-boot.err")"; head -8 "$XB/g815-rdiff.out" | sed 's/^/      /'; fail=1
    fi
    if python3 -I - "$XB/g815-boot.out" "$DIR/tests/fixtures/g815/boot4-hold.txt" >"$XB/g815-hold.out" 2>&1 <<'PY'
import re, sys
out = open(sys.argv[1], encoding='latin-1').read().replace('\r', '').split('\n')
got = [re.sub(r'\s+', ' ', l[7:]).strip() for l in out if l.startswith('[hold] ')]
want = [re.sub(r'\s+', ' ', l).strip() for l in open(sys.argv[2]) if l.strip()]
MEASURED = [r'^clock lapic (?P<a>\d+) div 1 count (?P<b>\d+) gates ok$',
            r'^handover timer: init ffffffff cur (?P<a>\w+) div 0 isr1 0 irr1 0$',
            r'^tsc raw pm (?P<a>\d+) -> (?P<b>\d+) in (?P<c>\d+) cycles$',
            r'^tsc raw hpet (?P<a>\d+) -> (?P<b>\d+) in (?P<c>\d+) cycles$',
            r'^REPORT.TXT saved on the stick, (?P<a>\d+) bytes$']
def cut(rx, l):
    m = re.match(rx, l)
    return None if not m else re.sub(rx, '#', l)
bad = 0
if len(got) != len(want):
    print('hold lines: %d, the photo: %d' % (len(got), len(want))); bad = 1
for g, w in zip(got, want):
    if g == w:
        continue
    if any(cut(rx, g) is not None and cut(rx, w) is not None for rx in MEASURED):
        continue
    print('photo: ' + w); print('got:   ' + g); bad = 1
sys.exit(bad)
PY
    then
        echo "  PASS: the boot-5 kernel's hold under g815 says what boot 4's hold photo says (VT-d off, one NIC's bus mastering off, the APIC timer left running), measured numbers aside"
    else
        echo "  FAIL: the boot-5 kernel's hold under g815 differs from boot 4's hold photo"; head -6 "$XB/g815-hold.out" | sed 's/^/      /'; fail=1
    fi
fi

# THE SLOW SCREEN, BEHAVIOUR NOT PROBES (the second measure): the
# framebuffer's memory type costs time (the declared model), so
#   the KNOWN-BAD -- the boot-5 kernel with only its framebuffer PDE's PAT bit
#     reverted (tests/fixtures/g815/known-bad-fb-uc.patch; boot 4's condition,
#     UC) -- maps it 0x83 where the boot-5 kernel maps it 0x1083 ([fbwc]'s
#     pde), and its own `[desk] first frame N us` is at least XG_K x its;
#   its +diag REPORT.TXT still passes boot 5's diff (its own build's lines --
#     the patch's 24 bytes move kernel code and kernel.img -- forgiven as a
#     newer kernel's are): the report's "kernel: WC"
#     is a plan (fb_wc_verdict), not the PDE -- the finding recorded for ApexRift;
#   the PRE-WC kernel (MORGANA_G815_PREWC: the source tree from just before
#     the WC mapping), which has no frame timer: its first full framebuffer
#     sweep after the [pci] line (--fb-sweeps) takes at least XG_K x the
#     boot-5 kernel's, measured the same way.
# Plain builds (no +diag hold), as the laptop's own sticks are not.
XG_K=4
XGP="${MORGANA_G815_PREWC:-}"
if [ "$XGBUILT" -eq 1 ] && [ -z "$XGP" ]; then
    echo "  SKIP: MORGANA_G815_PREWC is not set (the source tree from just before the WC mapping); the slow-screen row did not run"
fi
if [ "$XGBUILT" -eq 1 ] && [ -n "$XGP" ]; then
    XGOK=1
    for b in "good:$XGA:laptop5:" "bad:$XGA:laptop5:known-bad-fb-uc.patch" "old:$XGP:prewc:"; do
        tag="${b%%:*}"; rest="${b#*:}"; tree="${rest%%:*}"; rest="${rest#*:}"; lb="${rest%%:*}"; pt="${rest#*:}"
        rm -rf "$XB/g815-$tag"
        KRC_REF=$XGK "$DIR/scripts/apexrift-build.sh" "$tree" "261109-0226-$lb" "$XB/g815-$tag" ${pt:+"$DIR/tests/fixtures/g815/$pt"} >"$XB/g815-$tag.build" 2>&1 || { XGOK=0; echo "        $tag ($cm) did not build"; }
        XU=(--until-serial="[desk] first frame")
        [ "$tag" = old ] && XU=()
        timeout 1500 "$XE" --fb-sweeps --machine=g815 $XGACPI "${XU[@]}" --uefi="$XB/g815-$tag" 15000000000 </dev/null >"$XB/g815-$tag.out" 2>"$XB/g815-$tag.err"
    done
    XGSW="$(python3 -I - "$XB" "$XG_K" <<'PY'
import re, sys
xb, k = sys.argv[1], int(sys.argv[2])
def run(tag):
    out = open('%s/g815-%s.out' % (xb, tag), 'rb').read().decode('latin-1')
    err = open('%s/g815-%s.err' % (xb, tag), encoding='latin-1').read()
    m = re.search(r'\[pci\][^\n]*\n', out)
    pci = m.end() if m else None
    sw = [(int(a), int(b), int(c)) for a, b, c in re.findall(r'fb sweep \d+: (\d+) us to (\d+) us, after (\d+) serial', err)]
    first = [b - a for a, b, c in sw if pci is not None and c >= pci]
    pde = re.search(r'\[fbwc\][^\n]*pde 0x([0-9a-f]+)', out)
    desk = re.search(r'\[desk\] first frame (\d+) us', out)
    return (first[0] if first else None, pde.group(1) if pde else None, int(desk.group(1)) if desk else None)
g, b, o = run('good'), run('bad'), run('old')
ok = (g[1] == 'e400001083' and b[1] == 'e400000083' and g[2] and b[2] and b[2] >= k * g[2]
      and g[0] and o[0] and o[0] >= k * g[0])
print('%s good pde %s frame %s us sweep %s us; known-bad pde %s frame %s us; pre-WC sweep %s us'
      % ('ok' if ok else 'bad', g[1], g[2], g[0], b[1], b[2], o[0]))
PY
)"
    if [ "$XGOK" -eq 1 ] && [ "${XGSW%% *}" = ok ]; then
        echo "  PASS: the framebuffer's memory type costs time: ${XGSW#ok } (k = $XG_K)"
    else
        echo "  FAIL: the slow screen is not slower by k = $XG_K: ${XGSW#* }"; fail=1
    fi
    rm -rf "$XB/g815-baddiag"
    if KRC_REF=$XGK "$DIR/scripts/apexrift-build.sh" "$XGA" 261109-0226-laptop5+diag "$XB/g815-baddiag" "$DIR/tests/fixtures/g815/known-bad-fb-uc.patch" >"$XB/g815-baddiag.build" 2>&1 \
       && timeout 900 "$XE" --machine=g815 $XGACPI --until-serial="[hold] REPORT.TXT saved" --uefi="$XB/g815-baddiag" 200000000000 </dev/null >/dev/null 2>&1; \
       python3 -I "$DIR/scripts/g815-redact.py" "$XB/g815-baddiag/EFI/BOOT/REPORT.TXT" "$XB/g815-baddiag.red" && python3 -I "$XRD" "$XGR" "$XB/g815-baddiag.red" "$XGE" --may "$DIR/scripts/g815-report-build-lines.txt" >"$XB/g815-baddiag.diff" 2>&1; then
        echo "  PASS: the known-bad's REPORT.TXT still matches boot 5's (its memtype line says WC: the report reads a plan, not the PDE -- recorded for ApexRift)"
    else
        echo "  FAIL: the known-bad's REPORT.TXT differs from boot 5's"; head -6 "$XB/g815-baddiag.diff" | sed 's/^/      /'; fail=1
    fi
fi

# THE DUMP'S IMPORT (scripts/g815-import-dump.sh --self-test, no laptop): a
# PCIe Device Serial Number is blanked in the PCI copies, and a file holding
# an identifier -- found by its digest only, in each encoding -- is refused.
if timeout 120 "$DIR/scripts/g815-import-dump.sh" --self-test >"$XB/g815-import.out" 2>&1; then
    echo "  PASS: the dump's import blanks PCIe serial numbers and refuses a file holding an identifier ($(tail -1 "$XB/g815-import.out"))"
else
    echo "  FAIL: the dump's import self-test"; tail -4 "$XB/g815-import.out" | sed 's/^/      /'; fail=1
fi
# THE LAPTOP DUMP APP (tools/g815-dump/dump.kr, for the next laptop session;
# Fable reviews it first). Its source holds no port write, MSR write, Runtime
# Service or ExitBootServices (scripts/g815-dump-check.sh); under g815 with
# --devlog it reads nothing behind a BAR, returns to the firmware, and writes
# what g815 serves: the laptop's ACPI tables byte for byte, 38 PCI functions,
# CPUID and the MTRRs as tests/fixtures/g815/cpu-expect.txt has them, the GOP.
if [ "$XEOK" -eq 1 ]; then
    XGD="$XB/g815-dump"
    rm -rf "$XGD"; mkdir -p "$XGD/EFI/BOOT" "$XGD/G815DUMP"
    xgd_ok() {
        "$DIR/scripts/g815-dump-check.sh" >"$XB/g815-dump.check" 2>&1 || return 1
        "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tools/g815-dump/dump.kr" -o "$XGD/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || return 1
        # it returns to the firmware -- here, a named stop with its status
        timeout 300 "$XE" --devlog --machine=g815 $XGACPI --uefi="$XGD" 20000000000 </dev/null >"$XB/g815-dump.out" 2>"$XB/g815-dump.err"
        grep -q "the application returned to firmware, status 0x0000000000000000" "$XB/g815-dump.err" || return 1
        ! grep -q "g815: a port write\|g815: an MSR write" "$XB/g815-dump.err" || return 1
        # behind a BAR, only 80:14.0's capability space: its capability
        # registers (below CAPLENGTH, 0x80) and its extended capabilities
        # (0x8000 on) -- the user's one exception; nothing else, ever
        python3 -I - "$XB/g815-dump.err" <<'PY' || return 1
import re, sys
n = 0
for l in open(sys.argv[1]):
    m = re.search(r'behind a BAR port 0x([0-9a-f]+)', l)
    if m:
        a = int(m.group(1), 16) - 0x8000200000
        if not (0 <= a < 0x80 or 0x8000 <= a < 0x10000): sys.exit('a read behind a BAR outside 80:14.0\'s capability space: ' + l.strip())
        n += 1
sys.exit(0 if n else 'no read of 80:14.0\'s capability space at all')
PY
        # what it read is the model's: every register boot 5's expectation
        # names, at its offset (tests/fixtures/g815/xhci-regs-expect.txt)
        python3 -I - "$XGD/G815DUMP/XHCI8014.BIN" "$DIR/tests/fixtures/g815/xhci-regs-expect.txt" <<'PY' || return 1
import re, struct, sys
b = open(sys.argv[1], 'rb').read()
got = dict(struct.unpack('<II', b[i:i + 8]) for i in range(0, len(b), 8))
off = {'cap0': 0, 'hcsparams1': 4, 'hcsparams2': 8, 'hcsparams3': 0xc, 'hccparams1': 0x10, 'dboff': 0x14,
       'rtsoff': 0x18, 'hccparams2': 0x1c, 'legsup': 0x846c, 'legctlsts': 0x8470}
base = {'2': 0x8000, '3': 0x8020}
want = {}
for l in open(sys.argv[2]):
    m = re.match(r'reg pre\.(\S+) ([0-9a-f]{8})$', l)
    if not m: continue
    k, v = m.group(1), int(m.group(2), 16)
    x = re.match(r'xecp\.\w\w@([0-9a-f]+)$', k)
    p = re.match(r'proto\.(?:(name|ports|slot)\.)?([23])$', k)
    s = re.match(r'psi\.([23])\.(\d+)$', k)
    if k in off: want[off[k]] = v
    elif x: want[int(x.group(1), 16)] = v
    elif p: want[base[p.group(2)] + {None: 0, 'name': 4, 'ports': 8, 'slot': 12}[p.group(1)]] = v
    elif s: want[base[s.group(1)] + 16 + 4 * int(s.group(2))] = v
bad = [o for o in want if got.get(o) != want[o]]
sys.exit('XHCI8014.BIN differs at ' + ' '.join(hex(o) for o in bad) if bad else 0)
PY
        # the keyboard's report descriptors: P-034's invented bytes, at the
        # lengths its HID descriptors give (419, 327)
        [ "$(stat -c %s "$XGD/G815DUMP/HIDRD0.BIN" 2>/dev/null)" = 419 ] && [ "$(stat -c %s "$XGD/G815DUMP/HIDRD1.BIN" 2>/dev/null)" = 327 ] || return 1
        [ "$(head -c 63 "$XGD/G815DUMP/HIDRD0.BIN" | od -An -tx1 | tr -d ' \n')" = "05010906a10175019508050719e029e715002501810295017508810195057501050819012905910295017503910195067508150025ff0507190029ff8100c0" ] || return 1
        [ "$(grep -c 'report length .* read$' "$XGD/G815DUMP/usb.txt")" = 2 ] || return 1
        grep -q "G815DUMP: done" "$XB/g815-dump.out" || return 1
        [ "$(ls "$XGD"/G815DUMP/pci-*.bin | wc -l)" = 38 ] || return 1
        [ "$(ls "$XGD"/G815DUMP/acpi-SSDT-*.bin | wc -l)" = 29 ] || return 1
        cmp -s "$XGD/G815DUMP/acpi-SSDT-0.bin" "$MORGANA_G815_ACPI/SSDT.bin" || return 1
        local t
        for t in FACP APIC HPET DMAR MCFG DSDT; do cmp -s "$XGD/G815DUMP/acpi-$t-0.bin" "$MORGANA_G815_ACPI/$t.bin" || return 1; done
        diff <(grep '^cpuid [0-9a-f]*\.[0-3]=' "$XGD/G815DUMP/cpuid.txt" | grep -v '^cpuid \(f\|10\|12\|14\|17\|18\|1a\|1b\|1d\|1f\|20\|23\)\.[1-7]=') \
             <(grep '^cpuid' "$DIR/tests/fixtures/g815/cpu-expect.txt" | grep -v '^cpuid \(24\|40000000\|40000001\|80000009\)\.') >/dev/null || return 1
        diff <(sed -n 's/^msr \(2ff\|fe\|20[0-9a-f]\|21[0-3]\|25[089]\|26[89a-f]\)=/mtrr \1=/p' "$XGD/G815DUMP/msr.txt" | sort) \
             <(grep '^mtrr \(2ff\|fe\|20[0-9a-f]\|21[0-3]\)=' "$DIR/tests/fixtures/g815/cpu-expect.txt" | sort) >/dev/null || return 1
        # and none of the fixed-range MTRRs, x2APIC TPR or LDR: the boot-5 kernel reads none of them
        ! grep -q '^msr \(25[089]\|26[89a-f]\|808\|80d\)=' "$XGD/G815DUMP/msr.txt" "$XGD/G815DUMP/apic.txt" || return 1
        grep -q '^mode 0 2560x1600 format 1 ppsl 4096' "$XGD/G815DUMP/gop.txt" || return 1
    }
    if xgd_ok; then
        echo "  PASS: the laptop dump app writes no port, MSR or variable, reads behind no BAR but 80:14.0's capability space, sends no USB request but GET_DESCRIPTOR, and records what g815 serves (38 functions, the ACPI tables, CPUID, MTRRs, GOP, 80:14.0's capabilities, the keyboard's report descriptors)"
    else
        echo "  FAIL: the laptop dump app broke a condition or recorded something g815 does not serve"; head -4 "$XB/g815-dump.check" | sed 's/^/      /'; tail -1 "$XB/g815-dump.err" | sed 's/^/      /'; fail=1
    fi
fi

# A NEWER KERNEL (MORGANA_G815_NEW: the source tree of one, built with its
# own pin): its +diag REPORT.TXT against boot 5's on the lines
# both print (--common), outside the declared exceptions and the declared
# build-dependent lines (scripts/g815-report-build-lines.txt, after --may) --
# until the next laptop boot gives a reference of its own.
XGN_C="${MORGANA_G815_NEW:-}"
if [ -z "$XGN_C" ] || [ "$XGBUILT" -ne 1 ]; then
    echo "  SKIP: MORGANA_G815_NEW is not set (the source tree of a newer kernel to hold to boot 5's report), or the boot-5 kernel did not build"
else
    XGNE="$XB/g815-new"
    rm -rf "$XGNE"
    if "$DIR/scripts/apexrift-build.sh" "$XGN_C" "261113-0000-newer+diag" "$XGNE" >"$XB/g815-new-build.log" 2>&1 \
       && timeout 900 "$XE" --machine=g815 $XGACPI --until-serial="[hold] REPORT.TXT saved" --uefi="$XGNE" 200000000000 </dev/null >"$XB/g815-new.out" 2>"$XB/g815-new.err" \
       && python3 -I "$DIR/scripts/g815-redact.py" "$XGNE/EFI/BOOT/REPORT.TXT" "$XB/g815-new.red" && python3 -I "$XRD" --common "$XGR" "$XB/g815-new.red" "$XGE" --may "$DIR/scripts/g815-report-build-lines.txt" >"$XB/g815-new.diff" 2>&1 \
       && python3 -I "$DIR/scripts/g815-rates.py" "$XGNE/EFI/BOOT/REPORT.TXT" >>"$XB/g815-new.diff" 2>&1; then
        echo "  PASS: the newer kernel (MORGANA_G815_NEW) +diag under g815 prints boot 5's report on every line both print, outside the declared lists"
    else
        echo "  FAIL: the newer kernel (MORGANA_G815_NEW) +diag under g815 differs from boot 5's report: $(tail -1 "$XB/g815-new.err")"; head -8 "$XB/g815-new.diff" | sed 's/^/      /'; fail=1
    fi
fi
fi  # [ -n "$XGACPI" ]

echo "=== morgana-x86 xHCI (--xhci, and the laptop's under --machine=g815) ==="
# THE REFERENCE DRIVER (tests/guest/x86/xhci-ref/) is a test instrument, not a
# second D1: one core on six shim functions, built for multiboot (here, against
# QEMU's qemu-xhci + usb-kbd) and for UEFI (the laptop's 80:14.0 under g815).
# Each stage is proven under QEMU before the model is held to it; one image per
# stage (xref1/2/3), so an earlier stage's comparison stays a fact once made.
if [ "$XEOK" -eq 1 ]; then
    XR="$XB/xhci"; mkdir -p "$XR"
    XROK=1
    for s in 1 2 3; do
        "$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_xhci_ref_s$s.kr" -o "$XR/xref$s.img" >"$XR/build$s.log" 2>&1 || XROK=0
    done
    if [ "$XROK" -eq 1 ]; then
        echo "  PASS: the reference driver's stage images build"
    else
        echo "  FAIL: the reference driver does not build"; sed 's/^/      /' "$XR/build1.log" | head -6; fail=1
    fi
    # STAGE 1 UNDER QEMU: found, no legacy capability on qemu-xhci, a No Op
    # completed with Success (xHCI 1.2 §6.4.5, cc 1) at the ring's first TRB.
    if [ "$XROK" -eq 1 ] && XHCI_OUT="$XR/q1.out" "$DIR/scripts/xhci-vs-qemu.sh" "$XR/xref1.img" /dev/null --qemu-only >"$XR/q1.log" 2>&1 \
       && grep -qx 'reg pci.id 000d1b36' "$XR/q1.out" && grep -qx 'reg pre.legsup absent' "$XR/q1.out" \
       && grep -qx 'evt cmd 0 0 01 0' "$XR/q1.out" && grep -qx 'stage controller ok' "$XR/q1.out" && ! grep -q '^E ' "$XR/q1.out"; then
        echo "  PASS: the reference driver brings up qemu-xhci: handoff (none), halt, reset, scratchpad, rings, a No Op"
    else
        echo "  FAIL: the reference driver's controller stage under QEMU"; fail=1
        tail -5 "$XR/q1.out" "$XR/q1.log" 2>/dev/null | sed 's/^/      /'
    fi
    # STAGE 2 UNDER QEMU: the full-speed keyboard on port 5 (the first USB2
    # port), its descriptors read the way real drivers do -- the configuration
    # with wLength 255, so a Short Packet (§6.4.5 cc 13) is met -- and a boot
    # keyboard interface 03/01/01 (HID 1.11 App. B) found in it.
    if [ "$XROK" -eq 1 ] && XHCI_OUT="$XR/q2.out" "$DIR/scripts/xhci-vs-qemu.sh" "$XR/xref2.img" /dev/null --qemu-only >"$XR/q2.log" 2>&1 \
       && grep -qx 'reg speed.5 fs' "$XR/q2.out" && grep -q '^desc config .*0904000001030101' "$XR/q2.out" \
       && grep -q '^evt xfer [0-9]* 1 0d ' "$XR/q2.out" && grep -qx 'stage device ok' "$XR/q2.out" && ! grep -q '^E ' "$XR/q2.out"; then
        echo "  PASS: the reference driver enumerates qemu-xhci's usb-kbd: port reset, slot, address, descriptors (a short one), a boot keyboard"
    else
        echo "  FAIL: the reference driver's device stage under QEMU"; fail=1
        tail -5 "$XR/q2.out" "$XR/q2.log" 2>/dev/null | sed 's/^/      /'
    fi
    # STAGE 3 UNDER QEMU, TYPED AT: tests/fixtures/xhci/keys-hello.txt through
    # QMP send-key. The decoded keys are the file's lines (a chord `shift h`
    # reads back `shift-h`); the boot reports number 2 per key of each chord
    # (presses, then releases in reverse), less the last release, which comes
    # after the driver stops at `ret` -- computed from the file, not written in.
    # The teardown's Stop Endpoint and Reset Device complete with Success.
    XRK="$DIR/tests/fixtures/xhci/keys-hello.txt"
    XRWANT="$(awk '{n += NF} END {print 2 * n - 1}' "$XRK")"
    if [ "$XROK" -eq 1 ] && XHCI_OUT="$XR/q3.out" "$DIR/scripts/xhci-vs-qemu.sh" "$XR/xref3.img" "$XRK" --qemu-only >"$XR/q3.log" 2>&1 \
       && [ "$(sed -n 's/^key //p' "$XR/q3.out")" = "$(sed 's/ /-/g' "$XRK")" ] \
       && [ "$(grep -c '^report ' "$XR/q3.out")" -eq "$XRWANT" ] \
       && [ "$(sed -n '/^kbd polling$/,$p' "$XR/q3.out" | grep -c '^evt cmd [0-9]* 0 01 ')" -eq 2 ] \
       && grep -qx 'stage keyboard ok' "$XR/q3.out" && ! grep -q '^E ' "$XR/q3.out"; then
        echo "  PASS: the reference driver types under qemu-xhci + usb-kbd: $(grep -c '^key ' "$XR/q3.out") keys, $XRWANT boot reports, the rings wrapped, a clean teardown"
    else
        echo "  FAIL: the reference driver's keyboard stage under QEMU (want $XRWANT reports)"; fail=1
        tail -5 "$XR/q3.out" "$XR/q3.log" 2>/dev/null | sed 's/^/      /'
    fi
    # --xhci IS THE MULTIBOOT MACHINE'S: exit 20 with --uefi, its own message.
    "$XE" --xhci --uefi="$XR" >/dev/null 2>"$XR/e20.err"; XRC=$?
    if [ "$XRC" -eq 20 ] && grep -q -- '--xhci with --uefi' "$XR/e20.err"; then
        echo "  PASS: --xhci with --uefi is refused, exit 20"
    else
        echo "  FAIL: --xhci with --uefi exited $XRC"; sed 's/^/      /' "$XR/e20.err" | head -3; fail=1
    fi
    # STAGE 1, THE MODEL HELD TO QEMU: the whole transcript, line for line,
    # outside the declared differences -- the 11 pre-reset lines that are the
    # state SeaBIOS leaves (scripts/xhci-qemu-exceptions.txt argues each).
    XRX="$(grep -c '^[a-z]' "$DIR/scripts/xhci-qemu-exceptions.txt")"
    if [ "$XRX" -eq 11 ] && XE="$XE" XHCI_OUT="$XR/c1" "$DIR/scripts/xhci-vs-qemu.sh" "$XR/xref1.img" /dev/null >"$XR/c1.log" 2>&1; then
        echo "  PASS: morgana-x86 --xhci matches qemu-xhci through the controller stage (11 declared differences, all pre-reset)"
    else
        echo "  FAIL: morgana-x86 --xhci differs from qemu-xhci in the controller stage (exceptions: $XRX, want 11)"; sed 's/^/      /' "$XR/c1.log" | head -12; fail=1
    fi
    # STAGE 2, HELD TO QEMU: ports, slots, contexts, EP0's control transfers
    # and QEMU's usb-kbd, line for line.
    if XE="$XE" XHCI_OUT="$XR/c2" "$DIR/scripts/xhci-vs-qemu.sh" "$XR/xref2.img" /dev/null >"$XR/c2.log" 2>&1; then
        echo "  PASS: morgana-x86 --xhci matches qemu-xhci through the device stage: port reset, Enable Slot, Address Device (BSR 1, then 0), EP0 with a short packet, usb-kbd"
    else
        echo "  FAIL: morgana-x86 --xhci differs from qemu-xhci in the device stage"; sed 's/^/      /' "$XR/c2.log" | head -12; fail=1
    fi
    # STAGE 3, HELD TO QEMU AND TYPED AT: the same key file through QMP
    # send-key and through --usb-keys=; reports, keys and the teardown line
    # for line. Point 2 of the trust bar: the model matches qemu-xhci wherever
    # QEMU works.
    if XE="$XE" XHCI_OUT="$XR/c3" "$DIR/scripts/xhci-vs-qemu.sh" "$XR/xref3.img" "$XRK" >"$XR/c3.log" 2>&1; then
        echo "  PASS: morgana-x86 --xhci matches qemu-xhci typed at: Configure Endpoint, interrupt-IN, $XRWANT reports through wrapped rings, Stop Endpoint, Reset Device"
    else
        echo "  FAIL: morgana-x86 --xhci differs from qemu-xhci in the keyboard stage"; sed 's/^/      /' "$XR/c3.log" | head -12; fail=1
    fi
    # THE STRICT CATALOGUE (tests/fixtures/x86_xhci_strict_witness.kr): each
    # violation answered as the xHCI spec names it (the cc the driver sees), or
    # where the spec leaves it undefined, a named stop -- the model's choice,
    # ledgered in docs/g815-provisional.md.
    XRS=1
    "$KRC" $XEFLAGS "$DIR/tests/fixtures/x86_xhci_strict_witness.kr" -o "$XR/strict.img" >/dev/null 2>&1 || XRS=0
    xxs() {   # letter, then `status=CC` or the stop's words
        local out
        out="$(printf "$1\n" | timeout 60 "$XE" --xhci "$XR/strict.img" 0x400000 400000000 2>"$XR/strict-$1.err" | tr -d '\r')"
        case "$2" in
            status=*) printf '%s\n' "$out" | grep -qx "$2" || { XRS=0; echo "      letter $1: wanted $2, got: $(printf '%s\n' "$out" | grep '^status=\|^then=' | tr '\n' ' ') $(tail -1 "$XR/strict-$1.err")"; } ;;
            *) tail -1 "$XR/strict-$1.err" | grep -qF "$2" || { XRS=0; echo "      letter $1: wanted the stop \"$2\", got: $(tail -1 "$XR/strict-$1.err")"; } ;;
        esac
    }
    xxs a status=0b
    xxs b status=05
    xxs c status=05
    xxs d "an xHCI request this model refuses (DMA outside RAM (the event ring segment table, §6.5))"
    xxs e "(HCRST while running (§5.4.1: undefined; the model's choice, P-022))"
    xxs f "(a 1-byte access to USBCMD (§5.1; the model's choice, P-024))"
    xxs h "(a doorbell for a disabled slot or endpoint (§4.7: undefined; the model's choice, P-025))"
    xxs i status=13
    xxs j status=05
    xxs k status=15
    xxs l status=13
    xxs m status=01
    xxs n status=04
    xxs o status=11
    xxs p status=0d
    xxs r "(a doorbell while bus mastering is off: the controller cannot fetch its ring)"
    xxs s "(DMA outside RAM (the command ring, §4.9.3))"
    printf 'k\n' | timeout 60 "$XE" --xhci "$XR/strict.img" 0x400000 400000000 2>/dev/null | tr -d '\r' | grep -qx 'then=00' || { XRS=0; echo "      letter k: an event was posted past the Event Ring Full Error"; }
    if [ "$XRS" -eq 1 ]; then
        echo "  PASS: the xHCI model is strict: Slot Not Enabled, TRB Errors, Context State (Configure Endpoint on a Default slot, Reset Endpoint on a running one), Event Ring Full (and recovery once drained), USB Transaction Error on a port never reset, Parameter Error for an illegal MPS0, a short packet from a smaller device MPS0 answered as the spec names them; DMA outside RAM (event segment table, command ring), HCRST running, a byte USBCMD write, a disabled endpoint's doorbell and a doorbell without bus mastering stopped and named"
    else
        echo "  FAIL: the xHCI model's strict catalogue"; fail=1
    fi
    # EVERYTHING FROM HERE TO THE REFUSALS BOOTS THE LAPTOP, which needs its
    # ACPI tables (MORGANA_G815_ACPI; see the g815 section). Without them these
    # rows SKIP as one.
    xg815_acpi
    if [ -z "$XGACPI" ]; then
        echo "  SKIP: MORGANA_G815_ACPI is not set, so the xHCI rows under --machine=g815 did not run"
    else
    # THE LAPTOP'S 80:14.0 (point 1): the reference driver's UEFI build, its
    # reads-only snapshot taken before ExitBootServices, against boot 5's
    # registers (tests/fixtures/g815/xhci-regs-expect.txt) -- only the values
    # nobody has read may differ (scripts/g815-xhci-provisional.txt), and the
    # row says how many there are until the dump app's bytes replace them.
    # Then, with --xhci-ebs=halted, the controller stage runs on it with the
    # event ring above 4 GiB (AC64's high dwords carried).
    XRU="$XR/uefi"; rm -rf "$XRU"; mkdir -p "$XRU/EFI/BOOT"
    XRUOK=1
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_xhci_ref.kr" -o "$XRU/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || XRUOK=0
    if [ "$XRUOK" -eq 1 ]; then
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --usb-keys="$XRK" --uefi="$XRU" 3000000000 </dev/null 2>"$XR/g815h.err" | tr -d '\r' > "$XR/g815h.out"
    fi
    grep -v '^#' "$DIR/tests/fixtures/g815/xhci-regs-expect.txt" > "$XR/regs-expect.txt"
    grep '^reg pre\.' "$XR/g815h.out" > "$XR/regs-got.txt" 2>/dev/null
    XRP="$(grep -c '^[a-z]' "$DIR/scripts/g815-xhci-provisional.txt")"
    XRE="$(grep -c '^[a-z]' "$DIR/scripts/g815-xhci-exceptions.txt")"
    if [ "$XRUOK" -eq 1 ] && [ "$XRE" -eq 0 ] && python3 -I "$DIR/scripts/report-diff.py" "$XR/regs-expect.txt" "$XR/regs-got.txt" "$DIR/scripts/g815-xhci-exceptions.txt" --may "$DIR/scripts/g815-xhci-provisional.txt" >"$XR/regs.diff" 2>&1; then
        echo "  PASS: the laptop's 80:14.0 presents boot 5's registers, line for line ($(wc -l < "$XR/regs-expect.txt") lines; point 1 provisional: $XRP values unread)"
    else
        echo "  FAIL: the laptop's 80:14.0 differs from boot 5 (declared differences: $XRE, want 0)"; sed 's/^/      /' "$XR/regs.diff" | head -10; fail=1
    fi
    if grep -qx 'stage controller ok' "$XR/g815h.out" && grep -qx 'reg ring.high 00000001' "$XR/g815h.out" \
       && grep -qx 'reg scratchpad 00000022' "$XR/g815h.out" && grep -qx 'reg handoff.ms 00000000' "$XR/g815h.out" && ! grep -q '^E 475' "$XR/g815h.out"; then
        echo "  PASS: with --xhci-ebs=halted the reference driver brings up 80:14.0: owned already, 34 scratchpads, the event ring above 4 GiB"
    else
        echo "  FAIL: the controller stage on the laptop's 80:14.0 (--xhci-ebs=halted)"; tail -3 "$XR/g815h.out" "$XR/g815h.err" | sed 's/^/      /'; fail=1
    fi
    # A BROKEN REFERENCE DRIVER (point 4): the UEFI build from a copy of
    # tests/guest/x86/xhci-ref/ with one tests/fixtures/xhci/broken-*.patch
    # applied. xr_bk NAME -> $XR/bk-NAME/esp, or 1 when it does not apply/build.
    xr_bk() {
        local T="$XR/bk-$1"
        rm -rf "$T"; mkdir -p "$T/tests/guest/x86" "$T/tests/fixtures" "$T/esp/EFI/BOOT"
        cp -r "$DIR/tests/guest/x86/xhci-ref" "$T/tests/guest/x86/"
        cp "$DIR/tests/guest/x86/uefi.kr" "$T/tests/guest/x86/"
        cp "$DIR/tests/fixtures/x86_uefi_xhci_ref.kr" "$T/tests/fixtures/"
        ln -s "$DIR/ci" "$T/ci"
        (cd "$T/tests/guest/x86/xhci-ref" && patch -s -p1 < "$DIR/tests/fixtures/xhci/$1.patch") >/dev/null 2>&1 || return 1
        "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$T/tests/fixtures/x86_uefi_xhci_ref.kr" -o "$T/esp/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || return 1
        return 0
    }
    # THE HANDOFF, AND THE ONE ROW THAT WAITS OUT ITS SECOND: --xhci-ebs=running
    # is D1 §5.1(b) -- running, BIOS-owned, no SMI armed, so the BIOS never
    # sees the request and E475 is certain after 1 s; the driver then takes
    # the controller and types every key. A key arrives before it halts the
    # controller, and the firmware's armed transfer takes it into boot-services
    # memory (said on stderr). 3.4 G steps: about five minutes.
    timeout 900 "$XE" --machine=g815 $XGACPI --xhci-ebs=running --usb-keys="$XRK" --uefi="$XRU" 6000000000 </dev/null 2>"$XR/g815r.err" | tr -d '\r' > "$XR/g815r.out"
    if [ "$(sed -n 's/^key //p' "$XR/g815r.out")" = "$(sed 's/ /-/g' "$XRK")" ] && grep -qx 'E 475 handoff timeout' "$XR/g815r.out" \
       && grep -qx 'stage keyboard ok' "$XR/g815r.out" && grep -q '^xhci: firmware TRB completed into boot-services memory' "$XR/g815r.err" \
       && [ "$(sed -n '/^E 475/,$p' "$XR/g815r.out" | grep -c '^stage keyboard ok')" -eq 1 ]; then
        echo "  PASS: --xhci-ebs=running: the BIOS never releases, E475 after 1 s, the driver takes 80:14.0 and types every key; the firmware's armed transfer took one into boot-services memory"
    else
        echo "  FAIL: the handoff under --xhci-ebs=running"; tail -3 "$XR/g815r.out" "$XR/g815r.err" | sed 's/^/      /'; fail=1
    fi
    # BEFORE ExitBootServices the firmware answers the request: after 10 ms
    # (P-030), 900 ms (late) or never (tests/fixtures/x86_uefi_xhci_handoff_witness.kr).
    XRH="$XR/hand"; rm -rf "$XRH"; mkdir -p "$XRH/EFI/BOOT"
    XRHOK=1
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_xhci_handoff_witness.kr" -o "$XRH/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || XRHOK=0
    for xv in ":released at 0" "late:released at 900" "never:timeout"; do
        XVA=""; [ -n "${xv%%:*}" ] && XVA="--xhci-variant=${xv%%:*}"
        timeout 120 "$XE" --machine=g815 $XGACPI $XVA --uefi="$XRH" </dev/null 2>/dev/null | tr -d '\r' | grep -qx "${xv#*:}" || { XRHOK=0; echo "      handoff ${xv%%:*}: not '${xv#*:}'"; }
    done
    if [ "$XRHOK" -eq 1 ]; then
        echo "  PASS: before ExitBootServices the BIOS releases ownership after 10 ms, 900 ms with --xhci-variant=late, never with never"
    else
        echo "  FAIL: the BIOS's side of the handoff"; fail=1
    fi
    # BROKEN DRIVER 1, NO HANDOFF: harmless where nobody owns the controller
    # (halted), stopped where the BIOS does (running) -- an operational write
    # while BIOS Owned is set (P-031).
    if xr_bk broken-no-handoff; then
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --usb-keys="$XRK" --uefi="$XR/bk-broken-no-handoff/esp" 3000000000 </dev/null 2>/dev/null | tr -d '\r' > "$XR/bk1h.out"
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=running --uefi="$XR/bk-broken-no-handoff/esp" 3000000000 </dev/null 2>"$XR/bk1r.err" >/dev/null
        if grep -qx 'stage controller ok' "$XR/bk1h.out" && tail -1 "$XR/bk1r.err" | grep -qF "(an operational write while the BIOS owns the controller (§7.1.1; the model's choice, P-031))"; then
            echo "  PASS: broken driver 1 (no handoff) runs where nobody owns 80:14.0 and is stopped where the BIOS does"
        else
            echo "  FAIL: broken driver 1 (no handoff) did not fail visibly"; tail -1 "$XR/bk1r.err" | sed 's/^/      /'; fail=1
        fi
    else
        echo "  FAIL: tests/fixtures/xhci/broken-no-handoff.patch does not apply or build"; fail=1
    fi
    # BROKEN DRIVER 1b, ASKS AND DOES NOT WAIT: OS Owned set, then straight on
    # -- still the BIOS's controller (BIOS Owned is what counts, §7.1.1).
    if xr_bk broken-handoff-nowait; then
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=running --uefi="$XR/bk-broken-handoff-nowait/esp" 3000000000 </dev/null 2>"$XR/bk1b.err" >/dev/null
        if tail -1 "$XR/bk1b.err" | grep -qF "(an operational write while the BIOS owns the controller (§7.1.1; the model's choice, P-031))"; then
            echo "  PASS: broken driver 1b (asks for ownership, does not wait) is stopped: BIOS Owned is still set"
        else
            echo "  FAIL: broken driver 1b (asks, does not wait) did not fail visibly"; tail -1 "$XR/bk1b.err" | sed 's/^/      /'; fail=1
        fi
    else
        echo "  FAIL: tests/fixtures/xhci/broken-handoff-nowait.patch does not apply or build"; fail=1
    fi
    # BROKEN DRIVERS 2a-2c, THE SCRATCHPAD (§4.20): 80:14.0 asks for 34
    # buffers (HCSPARAMS2), and at R/S the array must be in DCBAA[0], every
    # entry a page of RAM of its own. Missing, one short, or one page shared:
    # Host Controller Error (P-033), the controller stays halted -- the driver
    # times out waiting for it to run and prints USBSTS, HCE and HCH.
    for xb in broken-no-scratchpad broken-short-scratchpad broken-dup-scratchpad; do
        if xr_bk "$xb"; then
            timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --uefi="$XR/bk-$xb/esp" 3000000000 </dev/null 2>/dev/null | tr -d '\r' > "$XR/$xb.out"
            if grep -qx 'reg usbsts 00001001' "$XR/$xb.out" && grep -qx 'E 476 run timeout' "$XR/$xb.out" && ! grep -q '^stage controller ok' "$XR/$xb.out"; then
                echo "  PASS: $xb: Host Controller Error at R/S, the controller stays halted (E476, USBSTS 1001)"
            else
                echo "  FAIL: $xb did not fail visibly"; tail -3 "$XR/$xb.out" | sed 's/^/      /'; fail=1
            fi
        else
            echo "  FAIL: tests/fixtures/xhci/$xb.patch does not apply or build"; fail=1
        fi
    done
    # BROKEN DRIVER 3, THE CONTEXT SIZE: --xhci-variant=csz1 is 80:14.0 with
    # HCCPARAMS1.CSZ = 1 (64-byte contexts; the laptop's is 0, measured). The
    # driver reads CSZ and types; a driver that assumes 32-byte contexts puts
    # EP0's context where the Slot Context's root port is read, and Address
    # Device fails (cc 5) -- and the same broken driver types on the measured
    # controller, which is why the variant exists.
    timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --xhci-variant=csz1 --usb-keys="$XRK" --uefi="$XRU" 3000000000 </dev/null 2>/dev/null | tr -d '\r' > "$XR/csz1.out"
    XRC=0
    [ "$(sed -n 's/^key //p' "$XR/csz1.out")" = "$(sed 's/ /-/g' "$XRK")" ] && grep -qx 'reg hccparams1 20007fc5' "$XR/csz1.out" && XRC=1
    if xr_bk broken-csz; then
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --xhci-variant=csz1 --usb-keys="$XRK" --uefi="$XR/bk-broken-csz/esp" 3000000000 </dev/null 2>/dev/null | tr -d '\r' > "$XR/bkcsz.out"
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --usb-keys="$XRK" --uefi="$XR/bk-broken-csz/esp" 3000000000 </dev/null 2>/dev/null | tr -d '\r' > "$XR/bkcsz0.out"
        grep -qx 'E 502 cc 05' "$XR/bkcsz.out" && ! grep -q '^key ' "$XR/bkcsz.out" \
            && [ "$(sed -n 's/^key //p' "$XR/bkcsz0.out")" = "$(sed 's/ /-/g' "$XRK")" ] || XRC=0
    else
        XRC=0; echo "      tests/fixtures/xhci/broken-csz.patch does not apply or build"
    fi
    if [ "$XRC" -eq 1 ]; then
        echo "  PASS: --xhci-variant=csz1: the driver lays contexts out at 64 bytes and types; broken driver 3 (32-byte contexts) fails Address Device there (cc 5) and types on the measured CSZ 0"
    else
        echo "  FAIL: the CSZ=1 variant or broken driver 3"; tail -2 "$XR/csz1.out" "$XR/bkcsz.out" "$XR/bkcsz0.out" 2>/dev/null | sed 's/^/      /'; fail=1
    fi
    # THE LAPTOP'S KEYBOARD, MPS0 AND SPEED (point 5; D1 §7.3's MPS0 and
    # low-speed paths): the measured keyboard (MPS0 64, so Evaluate Context
    # runs) types, and its descriptors as the driver reads them are the bytes
    # read from the laptop (tests/fixtures/g815/kbd-0b05-19b6.txt). The
    # variants -- MPS0 8, a low-speed keyboard, a USB2 PSI table with speed IDs
    # 5-7 -- type too. Broken driver 4 never re-evaluates MPS0: babble (cc 3)
    # on the measured keyboard, fine on mps8. Broken driver 4b reads speed IDs
    # as the defaults: lost under psi, fine on the measured table.
    xrk() {   # out-file, extra flags..., then the ESP last
        local o="$1"; shift
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --usb-keys="$XRK" "$@" 3000000000 </dev/null 2>/dev/null | tr -d '\r' > "$o"
    }
    xrtyped() { [ "$(sed -n 's/^key //p' "$1")" = "$(sed 's/ /-/g' "$XRK")" ]; }
    XRM=1
    xrk "$XR/kbd.out" --uefi="$XRU"
    xrtyped "$XR/kbd.out" && grep -qx 'reg evaluate.mps0 00000040' "$XR/kbd.out" || { XRM=0; echo "      the measured keyboard did not type, or MPS0 was not re-evaluated to 64"; }
    [ "$(sed -n 's/^desc device //p' "$XR/kbd.out" | head -1)" = "$(sed -n 's/^DESC device //p' "$DIR/tests/fixtures/g815/kbd-0b05-19b6.txt")" ] \
        && [ "$(sed -n 's/^desc config //p' "$XR/kbd.out" | head -1)" = "$(sed -n 's/^DESC config //p' "$DIR/tests/fixtures/g815/kbd-0b05-19b6.txt")" ] \
        || { XRM=0; echo "      the keyboard's descriptors are not the bytes read from the laptop"; }
    xrk "$XR/mps8.out" --xhci-variant=mps8 --uefi="$XRU"
    xrtyped "$XR/mps8.out" && ! sed -n '/^reg portsc.4 /,/^reg portsc.5 /p' "$XR/mps8.out" | grep -q '^reg evaluate.mps0' || { XRM=0; echo "      mps8: did not type, or evaluated the keyboard anyway"; }
    xrk "$XR/ls.out" --xhci-variant=lowspeed --uefi="$XRU"
    xrtyped "$XR/ls.out" && grep -qx 'reg speed.4 ls' "$XR/ls.out" || { XRM=0; echo "      lowspeed: did not type at low speed"; }
    xrk "$XR/psi.out" --xhci-variant=psi --uefi="$XRU"
    xrtyped "$XR/psi.out" && grep -qx 'reg speed.4 fs' "$XR/psi.out" && grep -qx 'reg portsc.4 00001603' "$XR/psi.out" || { XRM=0; echo "      psi: did not type at full speed through speed ID 5"; }
    if xr_bk broken-no-evaluate && xr_bk broken-default-psiv; then
        xrk "$XR/bk4.out" --uefi="$XR/bk-broken-no-evaluate/esp"
        xrk "$XR/bk4m.out" --xhci-variant=mps8 --uefi="$XR/bk-broken-no-evaluate/esp"
        xrk "$XR/bk4b.out" --xhci-variant=psi --uefi="$XR/bk-broken-default-psiv/esp"
        xrk "$XR/bk4bm.out" --uefi="$XR/bk-broken-default-psiv/esp"
        # on mps8 the keyboard enumerates -- and the laptop's Bluetooth (port 14,
        # MPS0 64) then babbles, as it would for such a driver on the laptop
        grep -qx 'E 502 cc 03' "$XR/bk4.out" && ! grep -q '^desc config' "$XR/bk4.out" \
            && sed -n '/^reg portsc.4 /,/^reg portsc.5 /p' "$XR/bk4m.out" | grep -q '^desc config ' && grep -qx 'skip 5 0e' "$XR/bk4m.out" \
            && [ "$(sed -n '/^reg portsc.14 /,$p' "$XR/bk4m.out" | grep -c '^E 502 cc 03$')" -eq 1 ] || { XRM=0; echo "      broken driver 4 (no Evaluate Context) did not babble on the measured keyboard, or babbled on mps8's"; }
        grep -qx 'E 502 cc 0 unknown speed id' "$XR/bk4b.out" && xrtyped "$XR/bk4bm.out" || { XRM=0; echo "      broken driver 4b (default speed IDs) did not fail under psi, or failed on the measured table"; }
    else
        XRM=0; echo "      a broken-driver patch (no-evaluate, default-psiv) does not apply or build"
    fi
    if [ "$XRM" -eq 1 ]; then
        echo "  PASS: the laptop's keyboard (its measured bytes, MPS0 64) types; so do MPS0 8, low speed and speed IDs 5-7; broken driver 4 (no Evaluate: babble, cc 3, on the keyboard; with mps8 at the Bluetooth instead) fails where it should and only there; broken driver 4b (default speed IDs) cannot place speed ID 5 under psi -- its own decode is what fails, as the deprecated Slot Context speed gives the model nothing to refuse"
    else
        echo "  FAIL: the laptop keyboard, its variants or broken drivers 4/4b"; fail=1
    fi
    # BROKEN DRIVER 6, NO SET_PROTOCOL: the laptop keyboard after a reset is in
    # the report protocol (HID §7.2.6), whose reports nobody has measured
    # (P-034): polled there, it is a named stop -- a driver that skips
    # SET_PROTOCOL(boot) would get report-protocol data on the laptop.
    if xr_bk broken-no-protocol; then
        timeout 300 "$XE" --machine=g815 $XGACPI --xhci-ebs=halted --usb-keys="$XRK" --uefi="$XR/bk-broken-no-protocol/esp" 3000000000 </dev/null 2>"$XR/bk6.err" >/dev/null
        if tail -1 "$XR/bk6.err" | grep -qF "(the laptop keyboard polled in the report protocol: its reports there are unmeasured (P-034); a boot keyboard driver sends SET_PROTOCOL(boot))"; then
            echo "  PASS: broken driver 6 (no SET_PROTOCOL) is stopped when it polls the keyboard in the report protocol"
        else
            echo "  FAIL: broken driver 6 (no SET_PROTOCOL) did not fail visibly"; tail -1 "$XR/bk6.err" | sed 's/^/      /'; fail=1
        fi
    else
        echo "  FAIL: tests/fixtures/xhci/broken-no-protocol.patch does not apply or build"; fail=1
    fi
    # BROKEN DRIVER 5, EP0 STALL (D1 §7.3): --xhci-variant=stall, the keyboard
    # STALLs its first SET_IDLE. Stall Error (cc 6) halts EP0 (§4.8.3); the
    # driver issues Reset Endpoint (§4.6.8) and Set TR Dequeue Pointer
    # (§4.6.10), both Success, retries once and types. A driver that just
    # retries rings a Halted endpoint's doorbell, which is ignored (§4.7):
    # the transfer never completes (E501).
    XRT=1
    xrk "$XR/stall.out" --xhci-variant=stall --uefi="$XRU"
    xrtyped "$XR/stall.out" && grep -q '^evt xfer [0-9]* 1 06 ' "$XR/stall.out" \
        && [ "$(sed -n '/^evt xfer [0-9]* 1 06 /,$p' "$XR/stall.out" | sed -n '2,3p' | grep -c '^evt cmd [0-9]* 0 01 ')" -eq 2 ] || { XRT=0; echo "      stall: no Stall Error, no Reset Endpoint + Set TR Dequeue, or no typing"; }
    if xr_bk broken-stall-ignored; then
        xrk "$XR/bk5.out" --xhci-variant=stall --uefi="$XR/bk-broken-stall-ignored/esp"
        grep -qx 'E 501 transfer timeout' "$XR/bk5.out" && ! grep -q '^key ' "$XR/bk5.out" || { XRT=0; echo "      broken driver 5 (STALL ignored) did not time out"; }
    else
        XRT=0; echo "      tests/fixtures/xhci/broken-stall-ignored.patch does not apply or build"
    fi
    if [ "$XRT" -eq 1 ]; then
        echo "  PASS: an EP0 STALL only Reset Endpoint and Set TR Dequeue clear: the driver recovers and types; broken driver 5 (retries, ignoring it) times out"
    else
        echo "  FAIL: the EP0 STALL path or broken driver 5"; fail=1
    fi
    # THE OTHER DEVICES ON 80:14.0 AND THE OTHER TWO xHCIs. The camera (port
    # 5) and the Bluetooth (port 14) answer enumeration from their measured
    # bytes -- as the driver reads them, equal to the fixture's (the camera's
    # configuration to the driver's 255 bytes) -- and the driver, enumerating
    # every connected port, sets them aside and types on port 4.
    XRF5="$DIR/tests/fixtures/g815/usb-ports-5-14-19.txt"
    if grep -qx 'skip 5 0e' "$XR/kbd.out" && grep -qx 'skip 14 e0' "$XR/kbd.out" && xrtyped "$XR/kbd.out" \
       && [ "$(grep -c '^desc device ' "$XR/kbd.out")" -eq 3 ] \
       && [ "$(sed -n 's/^desc device //p' "$XR/kbd.out" | sed -n '2,3p')" = "$(sed -n 's/^DESC device //p' "$XRF5")" ] \
       && [ "$(sed -n 's/^desc config //p' "$XR/kbd.out" | sed -n '2p')" = "$(sed -n 's/^DESC config //p' "$XRF5" | head -1 | cut -c1-510)" ] \
       && [ "$(sed -n 's/^desc config //p' "$XR/kbd.out" | sed -n '3p')" = "$(sed -n 's/^DESC config //p' "$XRF5" | sed -n '2p')" ]; then
        echo "  PASS: 80:14.0's camera (port 5, HS) and Bluetooth (port 14) enumerate from their measured bytes and are set aside; the keyboard on port 4 types"
    else
        echo "  FAIL: the camera and Bluetooth on 80:14.0"; grep '^skip\|^E ' "$XR/kbd.out" | sed 's/^/      /'; fail=1
    fi
    # D1's X2a: bus mastering off on all three right after ExitBootServices,
    # with --xhci-ebs=running (all three running). What a running controller
    # does then is unmeasured: each answer has its expectation, written from
    # boot 5 and the rules (tests/fixtures/xhci/x2a-expect-*.txt); with no
    # --xhci-bmecut= the cut is a named stop.
    XRX2=1
    rm -rf "$XR/x2a"; mkdir -p "$XR/x2a/EFI/BOOT"
    "$KRC" --asm-strict --arch=x86_64 --target=none --emit=uefi "$DIR/tests/fixtures/x86_uefi_xhci_x2a_witness.kr" -o "$XR/x2a/EFI/BOOT/BOOTX64.EFI" >/dev/null 2>&1 || XRX2=0
    for xm in hse quiet; do
        timeout 120 "$XE" --machine=g815 $XGACPI --xhci-ebs=running --xhci-bmecut=$xm --uefi="$XR/x2a" </dev/null 2>/dev/null | tr -d '\r' > "$XR/x2a-$xm.out"
        sed '1,/^---$/d' "$DIR/tests/fixtures/xhci/x2a-expect-$xm.txt" | cmp -s - "$XR/x2a-$xm.out" || { XRX2=0; echo "      X2a under --xhci-bmecut=$xm differs from tests/fixtures/xhci/x2a-expect-$xm.txt"; }
    done
    timeout 120 "$XE" --machine=g815 $XGACPI --xhci-ebs=running --uefi="$XR/x2a" </dev/null 2>&1 >/dev/null | tail -1 \
        | grep -qF "(bus mastering cut from a running xHCI: what it does is unmeasured, choose --xhci-bmecut=hse or --xhci-bmecut=quiet (D1 §5.2))" || { XRX2=0; echo "      a bus-master cut with no --xhci-bmecut= was not stopped"; }
    "$XE" --machine=g815 $XGACPI --xhci-bmecut=bogus --uefi="$XRU" >/dev/null 2>"$XR/eb21.err"; XB21=$?
    "$XE" --xhci-bmecut=hse "$XR/xref1.img" 0x400000 1000 >/dev/null 2>"$XR/eb22.err"; XB22=$?
    [ "$XB21" -eq 21 ] && grep -q 'the answers are hse and quiet' "$XR/eb21.err" && [ "$XB22" -eq 22 ] && grep -q 'bus-master cut, and there is no laptop' "$XR/eb22.err" || { XRX2=0; echo "      --xhci-bmecut= refusals: $XB21, $XB22"; }
    if [ "$XRX2" -eq 1 ]; then
        echo "  PASS: X2a on all three xHCIs: hse (HSE, halted) and quiet (runs on) as written; no answer chosen is a named stop; --xhci-bmecut= refused with another value (21) and without the laptop (22)"
    else
        echo "  FAIL: X2a's bus-master cut"; fail=1
    fi
    fi  # [ -n "$XGACPI" ]
    # --xhci-ebs='s REFUSALS: 21 a value that is not a state; 22 no laptop.
    "$XE" --machine=g815 $XGACPI --xhci-ebs=bogus --uefi="$XRU" >/dev/null 2>"$XR/e21.err"; XR21=$?
    "$XE" --xhci-ebs=halted "$XR/xref1.img" 0x400000 1000 >/dev/null 2>"$XR/e22.err"; XR22=$?
    if [ "$XR21" -eq 21 ] && grep -q 'the states are halted and running' "$XR/e21.err" && [ "$XR22" -eq 22 ] && grep -q 'no laptop without --machine=g815' "$XR/e22.err"; then
        echo "  PASS: --xhci-ebs= is refused with another value (21) and without the laptop (22)"
    else
        echo "  FAIL: --xhci-ebs='s refusals: $XR21, $XR22"; fail=1
    fi
    # --usb-keys='s REFUSALS, each its own status and words: no keyboard on the
    # machine (23); a file that will not open, or a key it does not know (24).
    printf 'nosuchkey\n' > "$XR/badkey.txt"
    XRF=1
    "$XE" --usb-keys="$XRK" "$XR/xref3.img" 0x400000 1000 >/dev/null 2>"$XR/e23.err"; [ $? -eq 23 ] && grep -q 'no keyboard' "$XR/e23.err" || { XRF=0; echo "      exit 23: $(tail -1 "$XR/e23.err")"; }
    "$XE" --xhci --usb-keys=/nonexistent/keys "$XR/xref3.img" 0x400000 1000 >/dev/null 2>"$XR/e24a.err"; [ $? -eq 24 ] && grep -q 'unreadable' "$XR/e24a.err" || { XRF=0; echo "      exit 24 (unreadable): $(tail -1 "$XR/e24a.err")"; }
    "$XE" --xhci --usb-keys="$XR/badkey.txt" "$XR/xref3.img" 0x400000 1000 >/dev/null 2>"$XR/e24b.err"; [ $? -eq 24 ] && grep -q 'unknown key nosuchkey' "$XR/e24b.err" || { XRF=0; echo "      exit 24 (unknown key): $(tail -1 "$XR/e24b.err")"; }
    if [ "$XRF" -eq 1 ]; then
        echo "  PASS: --usb-keys= is refused with no keyboard (23), an unreadable file and an unknown key (24, each named)"
    else
        echo "  FAIL: --usb-keys='s refusals"; fail=1
    fi
fi

echo "=== morgana-a64 vs qemu on ApexRift's guests (external: MORGANA_APEXRIFT) ==="
AX="${MORGANA_APEXRIFT:-}"
if [ -z "$AX" ]; then
    echo "  SKIP: MORGANA_APEXRIFT is not set; a64_pwrap/a64_timer/a64_spin/a64_sched and arm64_preempt did not run"
elif [ ! -d "$AX/tests/fixtures" ]; then
    echo "  FAIL: MORGANA_APEXRIFT=$AX is not an ApexRift checkout (no tests/fixtures)"; fail=1
else
    for f in a64_pwrap_witness:3000000:12 a64_timer_witness:3000000:12 a64_spin_witness:3000000:12 a64_sched_witness:200000000:25; do
        n="${f%%:*}"; rest="${f#*:}"; steps="${rest%%:*}"; secs="${rest#*:}"
        out="$(QEMU_SECS=$secs EMU_STEPS=$steps "$DIR/scripts/a64-vs-qemu.sh" "$AX/tests/fixtures/$n.kr" 2>&1)"
        if printf '%s' "$out" | grep -q '^PASS:'; then
            echo "  PASS: $n agrees with qemu byte for byte"
        else
            echo "  FAIL: $n differs from qemu"; fail=1
            printf '%s\n' "$out" | sed 's/^/      /' | head -12
        fi
    done
    preout="$(QEMU_SECS=25 EMU_STEPS=800000000 "$DIR/scripts/a64-vs-qemu.sh" "$AX/tests/arm64_preempt.kr" 2>&1)"
    if printf '%s' "$preout" | grep -q '^PASS:'; then
        echo "  PASS: arm64_preempt agrees with qemu byte for byte"
    else
        echo "  FAIL: arm64_preempt differs from qemu"; fail=1
        printf '%s\n' "$preout" | sed 's/^/      /' | head -14
    fi
fi

if [ -n "$AX" ] && [ -d "$AX/tests/fixtures" ]; then
# --- per-device decision logging ------------------------------------------------
#
# THE PROPERTY THAT MAKES THE FEATURE USABLE is that turning it on changes
# nothing the guest can see. morgana-a64's whole worth rests on its stdout matching
# QEMU byte for byte; a log on that stream would have to be off during the only
# test that matters, which is the same as not having it. So it goes to stderr and
# this row requires stdout to be IDENTICAL with and without --devlog.
#
# AND IT MUST SAY SOMETHING. "Identical stdout" is satisfied perfectly by a flag
# that does nothing, so the log has to contain both kinds of decision: one the
# model ACCEPTED and one it DROPPED. The dropped one is the reason the feature
# exists -- a64_timer_witness configures the PL011's baud divisors and control
# register, this model implements only the data register, and every one of those
# writes disappears. Nothing inside the guest can tell that from hardware that
# accepted them, and QEMU will not tell you either.
echo "=== morgana-a64 device logging (external: ApexRift's a64_timer_witness) ==="
DW="$(mktemp -d)"
if "$KRC_E" --asm-strict --freestanding --arch=arm64 --target=none --emit=image --image-header         --stack-top=0x40800000 --load-addr=0x40080000         "$AX/tests/fixtures/a64_timer_witness.kr" -o "$DW/img" >/dev/null 2>&1    && "$KRC_E" --asm-strict --arch=x86_64 --target=linux --emit=elfexe "$DIR/src/morgana-a64.kr"         -o "$DW/emu" >/dev/null 2>&1; then
    "$DW/emu" "$DW/img" 0x40200000 3000000 >"$DW/plain.out" 2>"$DW/plain.err"
    "$DW/emu" --devlog "$DW/img" 0x40200000 3000000 >"$DW/log.out" 2>"$DW/log.err"
    if cmp -s "$DW/plain.out" "$DW/log.out"; then
        echo "  PASS: --devlog leaves the guest transcript byte-identical"
    else
        echo "  FAIL: --devlog changed the guest transcript"; fail=1
    fi
    nacc="$(grep -c 'DR: character emitted' "$DW/log.err" 2>/dev/null || true)"
    ndrop="$(grep -c 'IGNORED: only DR is modelled' "$DW/log.err" 2>/dev/null || true)"
    if [ "${nacc:-0}" -gt 0 ] && [ "${ndrop:-0}" -gt 0 ]; then
        echo "  PASS: the log names both accepted ($nacc) and dropped ($ndrop) device writes"
    else
        echo "  FAIL: the log has accepted=$nacc dropped=$ndrop -- it must show both"; fail=1
        head -5 "$DW/log.err" | sed 's/^/      /'
    fi
    # THE INTERRUPT REASONS, which are the "queued, dropped, and why" half.
    # "My timer interrupt never fires" has eight answers in emu_irq_why and they
    # send a reader to eight different places; a bare "not pending" makes the
    # emulator as unhelpful as the silicon. Both a NOT-YET reason and the
    # delivering state must appear, so a log that only ever prints one of them --
    # which is what a stuck reason code looks like -- fails.
    nque="$(grep -c 'queued: CVAL is in the future' "$DW/log.err" 2>/dev/null || true)"
    ndel="$(grep -c 'DELIVERABLE: every gate is open' "$DW/log.err" 2>/dev/null || true)"
    if [ "${nque:-0}" -gt 0 ] && [ "${ndel:-0}" -gt 0 ]; then
        echo "  PASS: the log names why an interrupt waits ($nque) and when it goes ($ndel)"
    else
        echo "  FAIL: interrupt reasons queued=$nque deliverable=$ndel -- both must appear"; fail=1
        grep '^\[irq\]' "$DW/log.err" | head -5 | sed 's/^/      /'
    fi

    # WITHOUT THE FLAG IT MUST BE SILENT, or the row above would pass on an
    # emulator that logs unconditionally -- which would break every comparison.
    if ! grep -qE '^\[(dev|irq)\]' "$DW/plain.err" 2>/dev/null; then
        echo "  PASS: no device log without the flag"
    else
        echo "  FAIL: morgana-a64 logs devices even without --devlog"; fail=1
    fi
else
    echo "  FAIL: could not build morgana-a64 or the timer witness for the device-log row"; fail=1
fi
rm -rf "$DW"
else
    echo "  SKIP: MORGANA_APEXRIFT is not set; the --devlog rows (they read a64_timer_witness) did not run"
fi

exit $fail
