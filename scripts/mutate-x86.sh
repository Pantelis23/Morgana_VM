#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Mutation campaign for morgana-x86's local APIC, ACPI tables, PM timer, the
# --net wire, the RTL8125 and the UEFI firmware model (--uefi).
#
# WHAT IT PROVES. Every row the APIC work added passes; this shows each can
# FAIL. Each mutant below breaks one thing in src/morgana-x86.kr, the whole gate
# runs against the mutated machine, and the mutant must turn at least one row
# red. The FAIL lines that killed it are recorded, so the campaign says WHICH
# row guards each behaviour, not only that something did.
#
# IT NEVER TOUCHES THE WORKING TREE. Each mutant runs in its own scratch copy
# of HEAD (git archive), so a hand edit in progress cannot be overwritten by a
# restore the way an in-place campaign can (see mutate-a64-machine.sh's
# hazard note). It mutates HEAD, so commit first: uncommitted changes are not
# in the copies, and the script refuses to start with src/morgana-x86.kr or
# test.sh dirty rather than test something other than what is on disk.
#
# THE KERNEL ROWS NEED MORGANA_X86_KERNEL, an ApexRift image with the LAPIC
# clock (the d0 branch, timer spec 2026-11-01). Without one the mutants aimed
# at the kernel rows are reported SURVIVED-UNTESTED, never killed. The same
# holds for MORGANA_X86_UEFI (the UEFI kernel row's ESP) and MORGANA_TAP, and
# for MORGANA_G815_ACPI (the laptop's tables, which every g815 boot needs).
#
#   scripts/mutate-x86.sh [-j N] [ID ...]
#
# Exit 0 only when every mutant run was killed and every EXPECTED survivor
# survived (an expected survivor is a behaviour no row can see, written down
# with the reason; one that starts dying means a row now covers it, and the
# note should go).
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$DIR" || exit 1
JOBS=6
if [ "${1:-}" = "-j" ]; then JOBS="$2"; shift 2; fi
if ! git diff --quiet HEAD -- src test.sh tests scripts || [ -n "$(git ls-files --others --exclude-standard -- src tests scripts)" ]; then
    echo "refusing to run: src/, test.sh, tests/ or scripts/ differ from HEAD," >&2
    echo "and the campaign mutates HEAD. Commit first." >&2
    exit 2
fi
[ -x ci/.krc/kernrift/build/krc2 ] || { echo "no compiler in ci/.krc (ci/bootstrap-krc.sh)" >&2; exit 2; }

W="$(mktemp -d "${TMPDIR:-/tmp}/morgana-mut-XXXXXX")"
# EACH MUTANT IS ITS OWN PROCESS GROUP (setsid), and the EXIT trap kills the
# groups, not just the shells: killing only the job shell left its test.sh,
# QEMU and morgana-x86 running in a directory that was then deleted (review).
# INT and TERM only exit; the cleanup is the EXIT trap's, once.
PGIDS=""
cleanup() {
    for g in $PGIDS; do kill -- "-$g" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$W"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
# ONE copy of the compiler, read-only from every mutant's tree.
cp -rL ci/.krc "$W/krc"

# id | expect (kill / survive: why) | file | old | new -- old must occur once.
cat > "$W/mutants.txt" <<'MUTANTS'
@@ M01 kill VER reports another version
src/morgana-x86.kr
static uint64 XE_LA_VER = 0x50014              // the version register: QEMU's; g815 0x1060015
>>>
static uint64 XE_LA_VER = 0x50015              // the version register: QEMU's; g815 0x1060015
@@ M02 kill the TPR drops its subclass
src/morgana-x86.kr
    if idx == 0x08 { xe_la_tpr = v & 0xFF  return 1 }
>>>
    if idx == 0x08 { xe_la_tpr = v & 0xF0  return 1 }
@@ M03 kill PPR ignores what is in service
src/morgana-x86.kr
    if (xe_la_tpr >> 4) >= (isrv >> 4) { return xe_la_tpr }
>>>
    if 1 == 1 { return xe_la_tpr }
@@ M04 kill an equal priority class is not held back
src/morgana-x86.kr
    if ppr != 0 { if (v & 0xF0) <= (ppr & 0xF0) { return 0 } }
>>>
    if ppr != 0 { if (v & 0xF0) < (ppr & 0xF0) { return 0 } }
@@ M05 kill EOI retires nothing
src/morgana-x86.kr
    if v == 256 { return }
    xe_la_clr(xe_la_isr, v)
>>>
    if v == 256 { return }
@@ M06 kill SVR[8] clear does not hold delivery
src/morgana-x86.kr
    if xe_apic_en() == 0 { return 0 }
    if (xe_la_svr & 0x100) == 0 { return 0 }
>>>
    if xe_apic_en() == 0 { return 0 }
@@ M07 kill a masked LINT0 still passes the 8259
src/morgana-x86.kr
    if xe_apic_en() == 0 { return 1 }
    if (xe_la_lvt[3] & 0x10000) != 0 { return 0 }
>>>
    if xe_apic_en() == 0 { return 1 }
@@ M08 survive EN=0 routes INTR past LINT0 (SDM); QEMU's TCG and KVM's in-kernel 8259 differ and no row can ask
src/morgana-x86.kr
    if xe_apic_en() == 0 { return 1 }
    if (xe_la_lvt[3] & 0x10000) != 0 { return 0 }
>>>
    if xe_apic_cpu == 0 { return 1 }
    if (xe_la_lvt[3] & 0x10000) != 0 { return 0 }
@@ M09 kill a periodic timer runs once
src/morgana-x86.kr
    if (lvt & 0x20000) != 0 {
        if xe_la_init == 0 { return }
>>>
    if 0 != 0 {
        if xe_la_init == 0 { return }
@@ M10 kill the divide is off by one power of two
src/morgana-x86.kr
    xe_la_shift = (c + 1) & 7
>>>
    xe_la_shift = (c + 2) & 7
@@ M11 kill the divide keeps bit 2
src/morgana-x86.kr
    xe_la_div = v & 0xB
>>>
    xe_la_div = v & 0xF
@@ M12 kill the timer LVT keeps undefined bits
src/morgana-x86.kr
    if n == 0 { return 0x300FF }
>>>
    if n == 0 { return 0x3FFFF }
@@ M13 kill clearing SVR[8] masks nothing
src/morgana-x86.kr
        while i < 6 { xe_la_lvt[i] = xe_la_lvt[i] | 0x10000  i = i + 1 }
        xe_la_armed = 0
>>>
        xe_la_armed = 0
@@ M14 kill an LVT written while SVR[8] is clear can be unmasked
src/morgana-x86.kr
    if (xe_la_svr & 0x100) == 0 { v = v | 0x10000 }
>>>
    if 0 != 0 { v = v | 0x10000 }
@@ M15 survive the ESR latch: no row raises an APIC error yet (the laptop's ESR 0x40 is item 3's g815 row)
src/morgana-x86.kr
        xe_la_esr = xe_la_esr_pend
>>>
        xe_la_esr = 0
@@ M16 survive a vector below 16 is accepted: QEMU accepts it, KVM is unmeasured, the laptop's ESR 0x40 is item 3's g815 row
src/morgana-x86.kr
    if v < 16 {
        // SDM ESR bit 6, Receive Illegal Vector: "in an interrupt generated
>>>
    if v < 0 {
        // SDM ESR bit 6, Receive Illegal Vector: "in an interrupt generated
@@ M17 kill the PM timer runs at twice its rate
src/morgana-x86.kr
static uint64 XE_PM_HZ = 3579545
>>>
static uint64 XE_PM_HZ = 7159090
@@ M18 kill the PM timer is 32 bits wide
src/morgana-x86.kr
fn xe_pm_timer() -> uint64 { return xe_scaled(XE_PM_HZ) & 0xFFFFFF }
>>>
fn xe_pm_timer() -> uint64 { return xe_scaled(XE_PM_HZ) & 0xFFFFFFFF }
@@ M19 kill hlt does not wake for the APIC timer
src/morgana-x86.kr
                if have == 0 || xe_la_next_step < next { next = xe_la_next_step }
                have = 1
>>>
                have = have
@@ M20 kill the timer never fires
src/morgana-x86.kr
    xe_la_fires = xe_la_fires + 1
    xe_la_local(0)
>>>
    xe_la_fires = xe_la_fires + 1
@@ M21 kill the periodic count does not reload
src/morgana-x86.kr
    if (xe_la_lvt[0] & 0x20000) != 0 { return xe_la_init - (d % (xe_la_init + 1)) }
>>>
    if (xe_la_lvt[0] & 0x20000) != 0 { return xe_la_init - d }
@@ M22 kill a finished one-shot counts on below 0
src/morgana-x86.kr
    if d >= xe_la_init { return 0 }
    return xe_la_init - d
>>>
    return xe_la_init - d
@@ M23 kill a RIP-relative store ignores the immediate after it
src/morgana-x86.kr
    if xe_riprel != 0 { xe_mod_rm = xe_mod_rm + 1 }
>>>
    if xe_riprel != 0 { xe_mod_rm = xe_mod_rm + 0 }
@@ M24 kill the FADT names another PM timer port
src/morgana-x86.kr
    store32(xe_mem + f + 76, 0x608)              // PM_TMR_BLK: xe_pm_timer
>>>
    store32(xe_mem + f + 76, 0x60C)              // PM_TMR_BLK: xe_pm_timer
@@ M25 kill the MADT's NMI is on LINT0
src/morgana-x86.kr
    store16(xe_mem + p + 3, 0)  store8(xe_mem + p + 5, 1)
>>>
    store16(xe_mem + p + 3, 0)  store8(xe_mem + p + 5, 0)
@@ M26 kill the RSDP checksum is wrong
src/morgana-x86.kr
    xe_acpi_sum(q, 20, 8)
>>>
    store8(xe_mem + q + 8, 1)
@@ M28 kill CPUID.1:EDX[9] ignores IA32_APIC_BASE.EN
src/morgana-x86.kr
    uint64 apic = xe_apic_en() << 9
>>>
    uint64 apic = xe_apic_cpu << 9
@@ M29 kill clearing EN resets the registers (KVM keeps them)
src/morgana-x86.kr
    xe_apic_msr = b | (xe_apic_msr & 0x100) | (en << 11) | (ex << 10)
>>>
    if oen != 0 { if en == 0 { xe_apic_reset() } }
    xe_apic_msr = b | (xe_apic_msr & 0x100) | (en << 11) | (ex << 10)
@@ M30 kill the x2APIC EOI read is not refused
src/morgana-x86.kr
    if idx == 0x0B { xe_gp("a read of the x2APIC EOI register")  return 0 }
>>>
    if idx == 0x0B { return 0 }
@@ M31 kill the x2APIC LDR is not derived from the ID
src/morgana-x86.kr
    if idx == 0x0D { return ((xe_la_id >> 4) << 16) | (1 << (xe_la_id & 15)) }
>>>
    if idx == 0x0D { return 0 }
@@ M32 kill SELF IPI requests nothing
src/morgana-x86.kr
        xe_la_accept(val & 0xFF)
        return
>>>
        return
@@ M33 kill disabled -> x2APIC is allowed
src/morgana-x86.kr
        if oen == 0 { xe_gp("IA32_APIC_BASE: disabled straight to x2APIC")  return }
>>>
        if oen == 2 { xe_gp("IA32_APIC_BASE: disabled straight to x2APIC")  return }
@@ M34 kill the xAPIC page is decoded in x2APIC mode
src/morgana-x86.kr
    if xe_apic_x2() != 0 {
        // SDM: in x2APIC mode the xAPIC page is not decoded.
>>>
    if 0 != 0 {
        // SDM: in x2APIC mode the xAPIC page is not decoded.
@@ M35 kill an ICR write is accepted silently
src/morgana-x86.kr
    if idx == 0x30 {
        xe_stop_note(XE_APIC, "an ICR write: IPIs are not modelled (one CPU)")
        return
    }
    // The read-only registers
>>>
    if idx == 0x30 { return }
    // The read-only registers
@@ M36 kill the 8259 outranks the APIC no longer (APIC first)
src/morgana-x86.kr
    uint64 irq = xe_pic_ready()
    if irq != 8 {
        if xe_pic_accepted() != 0 {
>>>
    uint64 irq = xe_pic_ready()
    if xe_la_pending() != 0 { irq = 8 }
    if irq != 8 {
        if xe_pic_accepted() != 0 {
@@ M37 kill there is no APIC by default
src/morgana-x86.kr
static uint64 xe_apic_cpu = 1                 // the CPU has a local APIC (--no-apic: 0)
>>>
static uint64 xe_apic_cpu = 0                 // the CPU has a local APIC (--no-apic: 0)
@@ M38 kill SeaBIOS's LINT0 is not left open
src/morgana-x86.kr
    xe_la_lvt[3] = 0x8700
>>>
    xe_la_lvt[3] = 0x18700
@@ M39 kill the TSC-to-APIC clock ratio is off (APIC at 2 GHz)
src/morgana-x86.kr
static uint64 XE_LA_HZ = 1000000000
>>>
static uint64 XE_LA_HZ = 2000000000
@@ M40 survive hlt wakes for a timer on an illegal vector: QEMU delivers such a vector, so no reference asks (item 3's g815 firmware timer, 0x20005)
src/morgana-x86.kr
    if v >= 16 { return xe_la_passes(v) }
    uint64 e = xe_la_lvt[5]
>>>
    if v >= 0 { return 1 }
    uint64 e = xe_la_lvt[5]
@@ M41 kill the APIC page may move into RAM
src/morgana-x86.kr
    if en != 0 && b < XE_RAM {
>>>
    if en != 0 && b < 0 {
@@ M42 kill a fixed-mode LINT0 passes the 8259 as if ExtINT
src/morgana-x86.kr
                if ((xe_la_lvt[3] >> 8) & 7) != 7 {
>>>
                if ((xe_la_lvt[3] >> 8) & 7) == 9 {
@@ M44 kill disabling the APIC leaves its timer armed
src/morgana-x86.kr
    if en == 0 { xe_la_armed = 0 }
>>>
    if en == 2 { xe_la_armed = 0 }
@@ M45 kill a 16-bit immediate is fetched as 32 bits
src/morgana-x86.kr
    if size == 2 { return xe_fetch16() }
    return xe_sx32(xe_fetch32())
>>>
    return xe_sx32(xe_fetch32())
@@ M46 kill a RIP-relative store ignores a 16-bit immediate after it
src/morgana-x86.kr
    if xe_riprel != 0 { xe_mod_rm = xe_mod_rm + 2 }
>>>
    if xe_riprel != 0 { xe_mod_rm = xe_mod_rm + 0 }
@@ M47 kill the IOAPIC reads as an unnamed address outside RAM
src/morgana-x86.kr
    if a >= 0xFEC01000 { return 0 }
    xe_stop_note
>>>
    if a >= 0 { return 0 }
    xe_stop_note
@@ M48 kill --no-apic answers the x2APIC MSRs
src/morgana-x86.kr
    if xe_apic_cpu == 0 { xe_gp("an x2APIC MSR on a CPU without a local APIC (--no-apic)")  return 0 }
>>>
    if xe_apic_cpu == 0 { return 0 }
@@ M49 kill --no-apic --x2apic is accepted
src/morgana-x86.kr
        if xe_x2cap != 0 {
            // Exit 3
>>>
        if xe_x2cap == 9 {
            // Exit 3
@@ M50 survive SELF IPI with an illegal vector sets no Send Illegal Vector: no row raises an APIC error yet (item 3)
src/morgana-x86.kr
        if (val & 0xFF) < 16 { xe_la_error(0x20) }
>>>
        if (val & 0xFF) < 0 { xe_la_error(0x20) }
@@ M51 kill the UDP link sends to the wrong port
src/morgana-x86.kr
        uint64 r = h_udp_send(xe_net_fd, f, len, xe_net_rip, xe_net_rport)
>>>
        uint64 r = h_udp_send(xe_net_fd, f, len, xe_net_rip, xe_net_rport + 1)
@@ M52 kill the UDP link is never polled
src/morgana-x86.kr
            if xe_net_live() != 0 { xe_net_poll() }
            // RX descriptors handed back
>>>
            // RX descriptors handed back
@@ M53 kill a bad --net value is accepted as the gateway
src/morgana-x86.kr
        if xe_net_parse(xe_net_arg) == 0 {
>>>
        if xe_net_parse(xe_net_arg) == 9 {
@@ M54 kill the RTL8125 reports another XID
src/morgana-x86.kr
        v = (v & 0x030FFFFF) | (0x688 << 20)
>>>
        v = (v & 0x030FFFFF) | (0x689 << 20)
@@ M55 kill TxConfig's XID can be written over
src/morgana-x86.kr
        v = (v & 0x030FFFFF) | (0x688 << 20)
>>>
        v = v | (0x688 << 20)
@@ M56 kill MAC0_BKP is not the firmware's MAC
src/morgana-x86.kr
        xe_rtl_s8(0x19E0 + i, load8(XE_RTL_MAC + i))
>>>
        xe_rtl_s8(0x19E0 + i, 0)
@@ M57 kill the firmware did not leave RE|TE on
src/morgana-x86.kr
    xe_rtl_s8(0x37, 0x0C)                         // RE | TE: the UEFI driver left it running
>>>
    xe_rtl_s8(0x37, 0x00)                         // RE | TE: the UEFI driver left it running
@@ M58 kill TX_EMPTY never rises after StopReq
src/morgana-x86.kr
        if (xe_rtl_r8(0x37) & 0x04) == 0 || xe_rtl_stopped != 0 { v = v | 0x20 }   // TX_EMPTY
>>>
        if (xe_rtl_r8(0x37) & 0x04) == 9 { v = v | 0x20 }   // TX_EMPTY
@@ M59 kill IntrMitigate never says 0x0103
src/morgana-x86.kr
    if o == 0xE2 { if xe_rtl_stopped != 0 { v = (v | 0x0103) & 0xFFFF } }
>>>
    if o == 0xE2 { if xe_rtl_stopped == 9 { v = (v | 0x0103) & 0xFFFF } }
@@ M60 kill clearing NOW_IS_OOB also clears LINK_LIST_RDY
src/morgana-x86.kr
        xe_rtl_s8(0xD3, (v & 0x8C) | 0x02)                 // LINK_LIST_RDY is the chip's
>>>
        xe_rtl_s8(0xD3, v & 0x8C)                          // LINK_LIST_RDY is the chip's
@@ M61 kill CmdReset never clears
src/morgana-x86.kr
static uint64 XE_RTL_RESET_STEPS = 1000       // CmdReset clears 20 us after it is set
>>>
static uint64 XE_RTL_RESET_STEPS = 100000000000 // CmdReset clears 20 us after it is set
@@ M62 kill CmdReset clears at once (no pending read)
src/morgana-x86.kr
static uint64 XE_RTL_RESET_STEPS = 1000       // CmdReset clears 20 us after it is set
>>>
static uint64 XE_RTL_RESET_STEPS = 0          // CmdReset clears 20 us after it is set
@@ M63 kill a reset leaves the TX ring pointer where it was
src/morgana-x86.kr
    xe_rtl_tx_cur = 0
    xe_rtl_rx_cur = 0
    xe_rtl_s32(0x3C, 0)
>>>
    xe_rtl_rx_cur = 0
    xe_rtl_s32(0x3C, 0)
@@ M64 kill TX DMA without bus mastering
src/morgana-x86.kr
    if xe_rtl_bm() == 0 {
        xe_rtl_tx_nobm = xe_rtl_tx_nobm + 1
>>>
    if xe_rtl_bm() == 9 {
        xe_rtl_tx_nobm = xe_rtl_tx_nobm + 1
@@ M65 kill BUS_MASTER cannot be set
src/morgana-x86.kr
    xe_rtl_cw(0x04, 2, 0x0007, 0x0407)            // IO, MEMORY, BUS_MASTER, INTX_DISABLE
>>>
    xe_rtl_cw(0x04, 2, 0x0007, 0x0403)            // IO, MEMORY, BUS_MASTER, INTX_DISABLE
@@ M66 kill Link Control's ASPM bits cannot be cleared
src/morgana-x86.kr
    xe_rtl_cw(0x80, 2, 0x0142, 0x0FFF)            // Link Control: ASPM L1 on, as firmware leaves it
>>>
    xe_rtl_cw(0x80, 2, 0x0142, 0x0FFC)            // Link Control: ASPM L1 on, as firmware leaves it
@@ M67 kill the FCS is not counted in the RX length
src/morgana-x86.kr
        uint64 total = len + 4
>>>
        uint64 total = len
@@ M68 kill the FCS is the wrong CRC
src/morgana-x86.kr
            if (c & 1) != 0 { c = (c >> 1) ^ 0xEDB88320 } else { c = c >> 1 }
            k = k + 1
        }
        i = i + 1
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF
}
// Does RxConfig accept
>>>
            if (c & 1) != 0 { c = (c >> 1) ^ 0xEDB88321 } else { c = c >> 1 }
            k = k + 1
        }
        i = i + 1
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF
}
// Does RxConfig accept
@@ M69 kill AcceptMyPhys is not consulted
src/morgana-x86.kr
    if me != 0 { return (rc >> 1) & 1 }                    // AcceptMyPhys
>>>
    if me != 0 { return 1 }                                // AcceptMyPhys
@@ M70 kill the RXDV gate does not stop reception
src/morgana-x86.kr
    if why == 0 { if ((xe_rtl_r32(0xF0) >> 19) & 1) != 0 { why = "the RXDV gate is on" } }
>>>
    if why == 0 { if ((xe_rtl_r32(0xF0) >> 19) & 1) == 9 { why = "the RXDV gate is on" } }
@@ M71 kill TX ignores RingEnd
src/morgana-x86.kr
        if (o1 & 0x40000000) != 0 { xe_rtl_tx_cur = 0 } else { xe_rtl_tx_cur = xe_rtl_tx_cur + 1 }
        guard = guard + 1
>>>
        xe_rtl_tx_cur = xe_rtl_tx_cur + 1
        guard = guard + 1
@@ M72 kill RX drops RingEnd from the descriptor it fills
src/morgana-x86.kr
            uint64 st = o1 & 0x40000000
>>>
            uint64 st = 0
@@ M73 kill TX leaves DescOwn set
src/morgana-x86.kr
        xe_st(d, 4, o1 & 0x7FFFFFFF)                       // DescOwn cleared
>>>
        xe_st(d, 4, o1)                                    // DescOwn cleared
@@ M74 kill IntrStatus is a plain register, not write-1-to-clear
src/morgana-x86.kr
        xe_rtl_s32(0x3C, xe_rtl_r32(0x3C) & (0xFFFFFFFF ^ v))
>>>
        xe_rtl_s32(0x3C, v)
@@ M75 kill TxOK is never raised
src/morgana-x86.kr
            xe_rtl_s32(0x3C, xe_rtl_r32(0x3C) | 0x04)      // TxOK
>>>
            xe_rtl_s32(0x3C, xe_rtl_r32(0x3C) | 0x00)      // TxOK
@@ M76 kill the MAC OCP 0xe00e bit 13 never falls
src/morgana-x86.kr
            if reg == 0xE098 { store16(xe_rtl_ocp + 0xE00E, load16(xe_rtl_ocp + 0xE00E) & 0xDFFF) }   // bit 13 falls
>>>
            if reg == 0xE099 { store16(xe_rtl_ocp + 0xE00E, load16(xe_rtl_ocp + 0xE00E) & 0xDFFF) }   // bit 13 falls
@@ M77 kill a PHY OCP read never raises the flag
src/morgana-x86.kr
            xe_rtl_s32(0xB8, 0x80000000 | (v & 0x7FFF0000) | load16(xe_rtl_phy + reg))
>>>
            xe_rtl_s32(0xB8, (v & 0x7FFF0000) | load16(xe_rtl_phy + reg))
@@ M78 kill the MAC can be written while Cfg9346 is locked
src/morgana-x86.kr
    if o < 6 { if unlocked == 0 {
>>>
    if o < 6 { if unlocked == 9 {
@@ M79 kill memory decode off still decodes
src/morgana-x86.kr
fn xe_rtl_mmio_wr(uint64 o, uint64 n, uint64 v) {
    if (xe_rtl_cmd() & 2) == 0 {
>>>
fn xe_rtl_mmio_wr(uint64 o, uint64 n, uint64 v) {
    if (xe_rtl_cmd() & 2) == 9 {
@@ M80 kill an unknown RTL8125 register is plain storage
src/morgana-x86.kr
            xe_stop_note(XE_RTL, "an RTL8125 register this model does not have")
            return 0
>>>
            i = i
@@ M81 kill the BAR walk sees BAR1 as a memory BAR
src/morgana-x86.kr
    xe_rtl_cw(0x18, 4, XE_RTL_BAR2 | 4, 0xFFFF0000)
>>>
    xe_rtl_cw(0x14, 4, 0x4, 0)
    xe_rtl_cw(0x18, 4, XE_RTL_BAR2 | 4, 0xFFFF0000)
@@ M82 kill a frame is DMA'd through an RX ring no driver programmed
src/morgana-x86.kr
    if why == 0 { if xe_rtl_rxbase_set == 0 { why
>>>
    if why == 9 { if xe_rtl_rxbase_set == 0 { why
@@ M83 kill a reset leaves the receive FIFO full
src/morgana-x86.kr
    xe_rxq_n = 0                                           // the receive FIFO goes with it
>>>
    xe_rxq_n = xe_rxq_n                                    // the receive FIFO goes with it
@@ M84 kill a special register can be reached at another width
src/morgana-x86.kr
            if o != so || n != sw {
>>>
            if o != so {
@@ M85 kill a doorbell is answered with a TX ring no driver programmed
src/morgana-x86.kr
    if xe_rtl_txbase_set == 0 {
        xe_stop_note
>>>
    if xe_rtl_txbase_set == 9 {
        xe_stop_note
@@ M86 kill no descriptor raises no RxOverflow
src/morgana-x86.kr
                xe_rtl_s32(0x3C, xe_rtl_r32(0x3C) | 0x10)  // RxOverflow: no descriptor
>>>
                xe_rtl_s32(0x3C, xe_rtl_r32(0x3C) | 0x00)  // RxOverflow: no descriptor
@@ M87 kill the UDP link takes datagrams from anyone
src/morgana-x86.kr
            if n == 0xFFFFFFFFFFFFFFFE { xe_dlog("NET: a datagram not from the UDP peer, ignored", 0, 0)  continue }
>>>
            if n == 0xFFFFFFFFFFFFFFFD { xe_dlog("NET: a datagram not from the UDP peer, ignored", 0, 0)  continue }
@@ M88 survive a missing tap is attached to: only root's TUNSETIFF would create one, and the gate does not run as root
src/morgana-x86.kr
        if h_tap_exists(xe_net_tap) == 0 { return 0 }
>>>
        if h_tap_exists(xe_net_tap) == 9 { return 0 }
@@ M89 kill a short frame off the wire is not padded to 60 (needs MORGANA_TAP)
src/morgana-x86.kr
    if len < 60 {
        memset(xe_wire_pad, 0, 64)
>>>
    if len < 0 {
        memset(xe_wire_pad, 0, 64)
@@ M90 kill the System Table's signature is wrong
src/morgana-uefi.kr
    xe_fw_hdr(st, 0x5453595320494249, XE_UEFI_REV, 120)          // "IBI SYST"
>>>
    xe_fw_hdr(st, 0x5453595320494248, XE_UEFI_REV, 120)          // "IBI SYST"
@@ M91 kill an unmodelled firmware service answers EFI_SUCCESS instead of stopping
src/morgana-uefi.kr
            xe_fw_refuse(n)
            return
>>>
            st = EFI_SUCCESS
@@ M92 kill the application is entered with IF clear (OVMF's is set; the facts row)
src/morgana-uefi.kr
    xe_if = 1
    // The data selectors
>>>
    xe_if = 0
    // The data selectors
@@ M93 kill the entry stack is not as a call leaves it (rsp 8 mod 16)
src/morgana-uefi.kr
    uint64 rsp = XE_FW_ENTRY_RSP
>>>
    uint64 rsp = XE_FW_ENTRY_RSP - 8
@@ M94 kill a missing BOOTX64.EFI is reported as not a PE
src/morgana-uefi.kr
    if h == 0 || h_is_err(h) != 0 {
>>>
    if h == 1 {
@@ M95 kill a PE with a relocation directory is loaded anyway
src/morgana-uefi.kr
    if why == 0 { if load32(buf + opt + 112 + 5 * 8 + 4) != 0 {
>>>
    if why == 9 { if load32(buf + opt + 112 + 5 * 8 + 4) != 0 {
@@ M96 kill ConOut.OutputString writes nothing
src/morgana-uefi.kr
        xe_uart_put(c & 0xFF)
>>>
        xe_uart_put(0)
@@ M97 kill a carve leaves the old range overlapping the new one
src/morgana-uefi.kr
            xe_map_put(hi, b, u, ua)
>>>
            xe_map_put(lo, b, u, ua)
@@ M98 kill a pool is reported as EfiConventionalMemory
src/morgana-uefi.kr
    xe_pool_t[xe_pool_n] = t
>>>
    xe_pool_t[xe_pool_n] = 7
@@ M99 kill ExitBootServices accepts a stale map key
src/morgana-uefi.kr
    if xe_fw_arg(1) != xe_map_key { return EFI_INVALID_PARAMETER }
>>>
    if 0 != 0 { return EFI_INVALID_PARAMETER }
@@ M100 kill the descriptor size is 40, not OVMF's 48
src/morgana-uefi.kr
static uint64 XE_DESC = 48
>>>
static uint64 XE_DESC = 40
@@ M101 kill a Boot Service still answers after ExitBootServices
src/morgana-uefi.kr
    if xe_ebs_done != 0 && (
>>>
    if xe_ebs_done == 2 && (
@@ M102 kill AllocatePool leaves the map key where it was
src/morgana-uefi.kr
    xe_map_key = xe_map_key + 1
>>>
    xe_map_key = xe_map_key + 0
@@ M103 kill a too-small GetMemoryMap does not say how much it needs
src/morgana-uefi.kr
    if have < need { xe_st(psize, 8, need)  return EFI_BUFFER_TOO_SMALL }
>>>
    if have < need { xe_st(psize, 8, 0)  return EFI_BUFFER_TOO_SMALL }
@@ M104 kill GetMemoryMap's fifth argument (the version, on the stack) is not written
src/morgana-uefi.kr
    if pver != 0 { xe_st(pver, 4, 1) }
>>>
    if pver != 0 { xe_st(pver, 4, 0) }
@@ M105 kill RaiseTPL returns the new level, not the old
src/morgana-uefi.kr
    xe_tpl = t
    return old
>>>
    xe_tpl = t
    return t
@@ M106 kill RAM above 4 GiB is missing from the map
src/morgana-uefi.kr
    if xe_ram_hi_end > xe_ram_hi_base { xe_map_put(
>>>
    if 0 != 0 { xe_map_put(
@@ M107 kill `..` above the ESP's root is followed instead of refused
src/morgana-uefi.kr
            if n == 0 { return EFI_INVALID_PARAMETER }         // above the root (measured)
>>>
            if n == 9999 { return EFI_INVALID_PARAMETER }         // above the root (measured)
@@ M108 kill a fifth argument is read from [rsp+32], the shadow space
src/morgana-uefi.kr
    return xe_ld(xe_reg(4) + 40 + (i - 4) * 8, 8)
>>>
    return xe_ld(xe_reg(4) + 32 + (i - 4) * 8, 8)
@@ M109 kill SetPosition(0xFFFFFFFFFFFFFFFF) seeks to the start, not the end
src/morgana-uefi.kr
    if pos == 0xFFFFFFFFFFFFFFFF { r = h_lseek(xe_file_fd[i], 0, 2) }
>>>
    if pos == 0xFFFFFFFFFFFFFFFF { r = h_lseek(xe_file_fd[i], 0, 0) }
@@ M110 kill File.Delete leaves the file on the host
src/morgana-uefi.kr
    if h_is_err(dfd) == 0 { r = h_unlinkat(dfd, base, 0)  h_close(dfd) }
>>>
    if h_is_err(dfd) == 0 { r = 0  h_close(dfd) }
@@ M111 kill LocateProtocol finds a GOP on a machine with no display
src/morgana-uefi.kr
        if xe_gop == 0 { return EFI_NOT_FOUND }  // no display: -vga none (measured)
>>>
        if xe_gop == 2 { return EFI_NOT_FOUND }  // no display: -vga none (measured)
@@ M112 kill Stall advances no time
src/morgana-uefi.kr
        xe_stall_end = xe_steps + us * (XE_IPS / 1000000)
>>>
        xe_stall_end = xe_steps + us * 0
@@ M113 kill a name is resolved without RESOLVE_BENEATH (a symlink leads out of the ESP)
src/hostsys.kr
    h_open_how[2] = 0x08                       // RESOLVE_BENEATH
>>>
    h_open_how[2] = 0                       // RESOLVE_BENEATH
@@ M114 kill a '/' in a file name is passed to the host
src/morgana-uefi.kr
            if c < 0x20 || c > 0x7E || c == 47 {
>>>
            if c < 0x20 || c > 0x7E {
@@ M115 kill Delete through a read-only handle removes the file
src/morgana-uefi.kr
    if xe_file_rw[i] == 0 { xe_file_release(i)  return EFI_WARN_DELETE_FAILURE }
>>>
    if 0 != 0 { xe_file_release(i)  return EFI_WARN_DELETE_FAILURE }
@@ M117 kill a write through a read-only handle is attempted
src/morgana-uefi.kr
    if write != 0 && xe_file_rw[i] == 0 { return EFI_ACCESS_DENIED }
>>>
    if 0 != 0 { return EFI_ACCESS_DENIED }
@@ M118 kill Flush through a read-only handle succeeds
src/morgana-uefi.kr
    if xe_file_rw[i] == 0 && xe_file_dir[i] == 0 { return EFI_ACCESS_DENIED }
>>>
    if 0 != 0 { return EFI_ACCESS_DENIED }
@@ M119 kill the FADT is missing (its signature wrong)
src/morgana-q35.kr
    xe_hexput(xe_mem + 0x7f779000, "46414350
>>>
    xe_hexput(xe_mem + 0x7f779000, "46414351
@@ M120 kill one MADT byte differs from OVMF's (its checksum)
src/morgana-q35.kr
    xe_hexput(xe_mem + 0x7f778000, "41504943780000000388
>>>
    xe_hexput(xe_mem + 0x7f778000, "41504943780000000389
@@ M121 kill CMOS 0x5C (RAM above 4 GiB, middle byte) reads 0
src/morgana-x86.kr
    if idx == 0x5C { return (hi >> 8) & 255 }
>>>
    if idx == 0x5C { return 0 }
@@ M122 kill fw_cfg's RAM size leaves out RAM above 4 GiB
src/morgana-x86.kr
        if xe_ram_hi_end > xe_ram_hi_base { ram = ram + (xe_ram_hi_end - xe_ram_hi_base) }
>>>
        if 0 != 0 { ram = ram + (xe_ram_hi_end - xe_ram_hi_base) }
@@ M123 kill a q35 PCI function is missing from bus 0
src/morgana-uefi.kr
        if xe_q35_pci_bdf[i] == bdf { return i }
>>>
        if xe_q35_pci_bdf[i] == bdf && i != 1 { return i }
@@ M124 kill LINT0 is handed over masked
src/morgana-uefi.kr
        xe_la_lvt[3] = 0x700
        xe_la_lvt[4] = 0x400
        xe_la_lvt[0] = 0x20020
>>>
        xe_la_lvt[3] = 0x8700
        xe_la_lvt[4] = 0x400
        xe_la_lvt[0] = 0x20020
@@ M125 kill PAT is not the power-on value
src/morgana-x86.kr
static uint64 xe_pat = 0x0007040600070406
>>>
static uint64 xe_pat = 0x0007040600070407
@@ M126 kill `mov r, cs` reads a stale copy of CS
src/morgana-x86.kr
        if (xe_mod_reg & 7) == 1 { sv = xe_cs_sel }
>>>
        if 0 != 0 { sv = xe_cs_sel }
@@ M127 kill a write to the HPET is accepted instead of refused
src/morgana-x86.kr
        if xe_hpet_hit(a) != 0 { xe_hpet_wr()  return }
>>>
        if xe_hpet_hit(a) != 0 { return }
@@ M134 kill the HPET's capabilities are not OVMF's
src/morgana-uefi.kr
    if q == 0 { v = 0x009896808086A201  if xe_g815 != 0 { v = 0x031ABA858086A701 } }
>>>
    if q == 0 { v = 0x009896808086A202  if xe_g815 != 0 { v = 0x031ABA858086A701 } }
@@ M128 kill PCIe ECAM is read as nothing instead of refused
src/morgana-uefi.kr
    if xe_g815 == 0 && a >= 0xE0000000 && a < 0xF0000000 { xe_stop_note
>>>
    if 0 != 0 && a < 0xF0000000 { xe_stop_note
@@ M129 kill a configuration-space write to a q35 function is accepted
src/morgana-x86.kr
            xe_stop_note(XE_Q35, "a configuration-space write to a q35 function (only their headers are modelled, read-only)")
>>>
            xe_dlog("PCI: a q35 configuration write, taken", xe_pci_addr, v)
@@ M130 kill the map's largest region (RAM above 4 GiB) starts 2 MiB late (needs MORGANA_X86_UEFI)
src/morgana-uefi.kr
    if xe_ram_hi_end > xe_ram_hi_base { xe_map_put(xe_ram_hi_base, xe_ram_hi_end, 7, 0xF) }
>>>
    if xe_ram_hi_end > xe_ram_hi_base { xe_map_put(xe_ram_hi_base + 0x200000, xe_ram_hi_end, 7, 0xF) }
@@ M131 kill the image is not placed where OVMF places it (needs MORGANA_X86_UEFI)
src/morgana-uefi.kr
    xe_img_base = xe_q35_img_end() - span
>>>
    xe_img_base = xe_q35_img_end() - span - 0x1000
@@ M132 kill the stall mask is widened past the stall figure (the mask self-test)
scripts/x86-clock-mask.sed
/^\[clock\] lapic /s/(pmtmr; hv: stall [0-9][0-9]*, not compared)/(pmtmr; hv: stall N, not compared)/
>>>
/^\[clock\] lapic /s/(pmtmr; hv: stall [0-9][0-9]*, not compared).*/(pmtmr; hv: stall N, not compared)/
@@ M133 kill the firmware's page tables map nothing (needs MORGANA_X86_UEFI)
src/morgana-uefi.kr
    while g < 1024 {
>>>
    while g < 0 {
@@ M135 kill a wide read at 0xCFF runs past a q35 function's 256-byte header
src/morgana-x86.kr
                if qr + qi < 256 { qb = load8(xe_q35_pci + qf * 256 + qr + qi) }
>>>
                if 1 == 1 { qb = load8(xe_q35_pci + qf * 256 + qr + qi) }
@@ M136 kill a guest range that wraps past 2^64 counts as RAM
src/morgana-x86.kr
    if a + n < a { return 0 }
>>>
    if a + n < 0 { return 0 }
@@ M137 kill LocateProtocol answers EFI_NOT_FOUND for a GUID it does not know
src/morgana-uefi.kr
    xe_fw_guid_stop("BootServices.LocateProtocol", lo, hi)
    return 0
>>>
    return EFI_NOT_FOUND
@@ M138 kill LocateProtocol does not find the ESP's SimpleFileSystem
src/morgana-uefi.kr
    if lo == XE_SFS_LO && hi == XE_SFS_HI { xe_st(out, 8, xe_fw_sfs)  return EFI_SUCCESS }
>>>
    if 0 != 0 { xe_st(out, 8, xe_fw_sfs)  return EFI_SUCCESS }
@@ M139 kill HandleProtocol answers EFI_UNSUPPORTED for a GUID it does not know
src/morgana-uefi.kr
    if ifc == 0 { xe_fw_guid_stop("BootServices.HandleProtocol", lo, hi)  return 0 }
>>>
    if ifc == 0 { return EFI_UNSUPPORTED }
@@ M140 kill the console-out handle does not answer SimpleTextOutput
src/morgana-uefi.kr
        if lo == XE_STO_LO && hi == XE_SFS_HI { ifc = xe_fw_conout }
>>>
        if 0 != 0 { ifc = xe_fw_conout }
@@ M141 kill a section away from its file offset is loaded flat anyway
src/morgana-uefi.kr
            if raw != 0 && (ptr != load32(sp + 12) || ptr + raw > n) {
>>>
            if raw != 0 && (0 != 0 || ptr + raw > n) {
@@ M142 kill --uefi with a card or a disk is accepted
src/morgana-x86.kr
    if xe_uefi != 0 && (xe_nic != 0 || xe_rtl != 0 || xe_disk_path != 0) {
>>>
    if xe_uefi == 2 && (xe_nic != 0 || xe_rtl != 0 || xe_disk_path != 0) {
@@ M143 kill Stall of any length is accepted
src/morgana-uefi.kr
    if us > XE_STALL_MAX {
>>>
    if 0 != 0 {
@@ M144 kill AllocatePool of more than the machine's RAM is attempted
src/morgana-uefi.kr
    if size > XE_RAM + (xe_ram_hi_end - xe_ram_hi_base) {
>>>
    if 0 != 0 {
@@ M145 kill a closed File handle's object is reused by the next open
src/morgana-uefi.kr
            xe_file_obj[i] = xe_file_new_obj()
>>>
            if xe_file_obj[i] == 0 { xe_file_obj[i] = xe_file_new_obj() }
@@ M146 kill SetPosition past 2^63 is handed to the host
src/morgana-uefi.kr
        if pos >= 0x8000000000000000 { xe_stop_note(XE_UEFI, "File.SetPosition beyond 2^63")  return 0 }
>>>
        if 0 != 0 { xe_stop_note(XE_UEFI, "File.SetPosition beyond 2^63")  return 0 }
@@ M147 kill an empty --uefi= is accepted
src/morgana-uefi.kr
    if load8(xe_esp) == 0 {
>>>
    if 0 != 0 {
@@ M148 kill the runtime data overlaps a configuration-table pointer (the guard fires)
src/morgana-uefi.kr
static uint64 XE_FW_RTDATA = 0x7F58A000
>>>
static uint64 XE_FW_RTDATA = 0x7F589000
@@ M149 kill a same-ring interrupt sets SS to 0x10
src/morgana-x86.kr
    if new_cpl != cpl_was { xe_ss_sel = 0 }
>>>
    if new_cpl == 0 { xe_ss_sel = 0x10 }
@@ M150 kill sidt stores nothing
src/morgana-x86.kr
                xe_st(xe_mod_rm, 2, xe_idt_lim)
>>>
                xe_st(xe_mod_rm, 2, 0)
@@ M151 kill an ESP path too long to keep is truncated instead of refused
src/morgana-uefi.kr
    if cstr_len(xe_esp) > 400 {
>>>
    if cstr_len(xe_esp) > 4000 {
@@ M152 kill CPUID's family/model is not qemu64's
src/morgana-x86.kr
    if leaf == 1 { xe_cpuid_set(0x60FB1,
>>>
    if leaf == 1 { xe_cpuid_set(0x60FB2,
@@ M153 kill CPUID's highest basic leaf is 1 again
src/morgana-x86.kr
    if leaf == 0 { xe_cpuid_set(0xD,
>>>
    if leaf == 0 { xe_cpuid_set(0x1,
@@ M154 kill CPUID drops the hypervisor bit
src/morgana-x86.kr
0x80002001 | (xe_x2cap << 21)
>>>
0x00002001 | (xe_x2cap << 21)
@@ M155 kill CPUID reports an APIC under --no-apic
src/morgana-x86.kr
    uint64 apic = xe_apic_en() << 9
>>>
    uint64 apic = 1 << 9
@@ M156 kill the UEFI app is entered with CR4 0x620, not OVMF's 0x668
src/morgana-uefi.kr
    xe_cr4 = 0x668
>>>
    xe_cr4 = 0x620
@@ M157 kill MTRR_DEF_TYPE's enable bit is clear
src/morgana-x86.kr
    if msr == 0x2FF { return 0xC06 }
>>>
    if msr == 0x2FF { return 0x406 }
@@ M158 kill the first variable MTRR's base is not the firmware's
src/morgana-x86.kr
    if msr == 0x200 { return 0x80000000 }
>>>
    if msr == 0x200 { return 0x90000000 }
@@ M159 kill OVMF's 64-bit window MTRR is missing under --uefi
src/morgana-x86.kr
        if msr == 0x202 { return 0xC000000000 }
>>>
        if msr == 0x202 { return 0 }
@@ M160 kill SeaBIOS's write-protected fixed ranges read as UC
src/morgana-x86.kr
        return 0x0505050505050505
>>>
        return 0
@@ M161 kill an MTRR write is accepted
src/morgana-x86.kr
            if xe_mtrr_is(msr) != 0 {
                xe_stop_note(XE_MSR
>>>
            if 0 != 0 {
                xe_stop_note(XE_MSR
@@ M162 kill the firmware's timer is not running at entry
src/morgana-uefi.kr
        xe_la_mmio_wr(0x380, 4, 0x989680)
>>>
        xe_la_mmio_wr(0x380, 4, 0)
@@ M163 kill the firmware's tick is not acknowledged
src/morgana-uefi.kr
        xe_fw_ticks = xe_fw_ticks + 1
        xe_la_eoi()
>>>
        xe_fw_ticks = xe_fw_ticks + 1
@@ M164 kill ExitBootServices leaves the timer unmasked
src/morgana-uefi.kr
    xe_la_lvt_write(0, xe_la_lvt[0] | 0x10000)
>>>
    xe_la_lvt_write(0, xe_la_lvt[0] | 0)
@@ M165 kill the firmware's timer divides by 2, not 1
src/morgana-uefi.kr
        xe_la_mmio_wr(0x3E0, 4, 0xB)
>>>
        xe_la_mmio_wr(0x3E0, 4, 0x0)
@@ M166 kill the firmware's IDT is not at OVMF's address
src/morgana-uefi.kr
static uint64 XE_FW_IDT = 0x7F093018
>>>
static uint64 XE_FW_IDT = 0x7F093028
@@ M167 kill the System Table is not where OVMF puts it
src/morgana-uefi.kr
static uint64 XE_FW_ST_AT = 0x7F5EC018
>>>
static uint64 XE_FW_ST_AT = 0x7F5EC028
@@ M168 kill the app's entry rsp is 16 off OVMF's
src/morgana-uefi.kr
static uint64 XE_FW_ENTRY_RSP = 0x7FE8E798
>>>
static uint64 XE_FW_ENTRY_RSP = 0x7FE8E788
@@ M169 kill neighbouring map regions of different types are merged
src/morgana-uefi.kr
xe_map_e[w - 1] == xe_map_s[i] && xe_map_t[w - 1] == xe_map_t[i] && xe_map_a[w - 1] == xe_map_a[i]
>>>
xe_map_e[w - 1] == xe_map_s[i] && xe_map_a[w - 1] == xe_map_a[i]
@@ M170 kill the diag mask hides a fact (the timer's initial count)
scripts/x86-diag-mask.sed
/^  apic regs /s/ cur [1-9a-f][0-9a-f]* div / cur N div /
>>>
/^  apic regs /s/ init [0-9a-f]* cur [1-9a-f][0-9a-f]* div / init N cur N div /
@@ M171 kill File.Write writes one byte short (needs MORGANA_X86_UEFI_DIAG)
src/morgana-uefi.kr
        done = h_write_all(xe_file_fd[i], xe_mem + buf, n)
>>>
        done = h_write_all(xe_file_fd[i], xe_mem + buf, n - 1)
@@ M172 kill Stall jumps to its deadline in one step (ticks inside it merge)
src/morgana-uefi.kr
    if xe_la_armed != 0 && xe_la_next_step > xe_steps && xe_la_next_step < nxt { nxt = xe_la_next_step }
>>>
    if 0 != 0 { nxt = xe_la_next_step }
@@ M173 kill a firmware tick after ExitBootServices is answered
src/morgana-uefi.kr
    if v == 0x20 && xe_ebs_done != 0 {
>>>
    if v == 0x20 && xe_ebs_done == 2 {
@@ M174 kill a register form of 0F 01 /3 runs as lidt
src/morgana-x86.kr
            if xe_mod_reg == 3 && xe_mod_isreg == 0 {      // lidt
>>>
            if xe_mod_reg == 3 {      // lidt
@@ M175 kill an MSR the machine does not keep reads as 0
src/morgana-x86.kr
            if xe_msr_kept(msr) == 0 && xe_mtrr_is(msr) == 0 { xe_msr_refuse("rdmsr", msr)  return }
>>>
            if 0 != 0 { xe_msr_refuse("rdmsr", msr)  return }
@@ M176 kill 0x80000001's APIC bit follows IA32_APIC_BASE.EN
src/morgana-x86.kr
0x2193F9FD | (xe_apic_cpu << 9)
>>>
0x2193F9FD | apic
@@ M177 kill the diag mask hides a zero (a stopped pm timer)
scripts/x86-diag-mask.sed
/^  pmtmr /s/[1-9][0-9]* -> [1-9][0-9]* (+[1-9][0-9]*) across/N -> N (+N) across/
>>>
/^  pmtmr /s/[0-9][0-9]* -> [0-9][0-9]* (+[0-9][0-9]*) across/N -> N (+N) across/
@@ M178 kill a jump into the firmware's handlers is taken as an interrupt
src/morgana-uefi.kr
    if xe_fw_vec_expect != v + 1 {
>>>
    if 0 != 0 {
@@ M179 kill the 0F 01 stop names no opcode
src/morgana-x86.kr
            xe_bad_op = 0x0F01                         // named, with where (was 0 at 0)
>>>
            xe_bad_op = 0                         // named, with where (was 0 at 0)
@@ M180 kill a GOP mode's width is not OVMF's
src/morgana-uefi.kr
    store32(xe_mem + ip + 4, XE_GOP_W[i])
>>>
    store32(xe_mem + ip + 4, XE_GOP_W[i] + 1)
@@ M181 kill the GOP framebuffer base is not the VGA's BAR0
src/morgana-uefi.kr
    store64(xe_mem + mode + 24, XE_GOP_FB)
>>>
    store64(xe_mem + mode + 24, XE_GOP_FB + 0x1000)
@@ M182 kill QueryMode is missing OVMF's last mode
src/morgana-uefi.kr
static uint64 XE_GOP_NMODES = 30                 // OVMF's QueryMode list; g815's own
>>>
static uint64 XE_GOP_NMODES = 29                 // OVMF's QueryMode list; g815's own
@@ M183 kill GOP SetMode is answered instead of refused
src/morgana-uefi.kr
    else { if n == XE_SV_GOP && xe_gop != 0 { st = xe_fw_gop_query() }
>>>
    else { if n >= XE_SV_GOP && n <= XE_SV_GOP + 1 && xe_gop != 0 { st = xe_fw_gop_query() }
@@ M184 kill the std VGA's register BAR is answered
src/morgana-uefi.kr
    if a >= XE_GOP_REGS && a < XE_GOP_REGS + 0x1000 {
>>>
    if 0 != 0 {
@@ M185 kill a legacy VGA read is answered under --uefi
src/morgana-uefi.kr
    if isout != 0 && (port == 0x3D4 || port == 0x3D5) { return 1 }
>>>
    if (port == 0x3D4 || port == 0x3D5 || port == 0x3DA) { return 1 }
@@ M186 kill a framebuffer write is dropped
src/morgana-x86.kr
            while fj < n { store8(xe_gop_fbm + a - XE_GOP_FB + fj, (v >> (fj * 8)) & 255)  fj = fj + 1 }
>>>
            while fj < n { store8(xe_gop_fbm + a - XE_GOP_FB + fj, 0)  fj = fj + 1 }
@@ M187 kill --gop runs on the -vga none data set
src/morgana-uefi.kr
fn xe_q35_set_blobs() { if xe_g815 != 0 { xe_g815_blobs() } else { if xe_gop != 0 { xe_q35g_blobs() } else { xe_q35_blobs() } } }
>>>
fn xe_q35_set_blobs() { if xe_g815 != 0 { xe_g815_blobs() } else { if xe_gop == 2 { xe_q35g_blobs() } else { xe_q35_blobs() } } }
@@ M188 kill --until-serial never stops the machine
src/morgana-x86.kr
    if hit != 0 { xe_stop_note(XE_UNTIL, xe_until_serial) }
>>>
    if hit == 2 { xe_stop_note(XE_UNTIL, xe_until_serial) }
@@ M189 kill --until-serial takes any line for its line
src/morgana-x86.kr
        if k >= xe_ser_n || load8(xe_ser_line + k) != load8(xe_until_serial + k) { hit = 0  break }
>>>
        if k >= xe_ser_n || load8(xe_ser_line + k) != load8(xe_until_serial + k) { break }
@@ M190 kill the --gop framebuffer dump is one line short
src/morgana-x86.kr
            if h_write_all(gfd, xe_gop_fbm, 1280 * 800 * 4) != 1280 * 800 * 4 {
>>>
            if h_write_all(gfd, xe_gop_fbm, 1280 * 799 * 4) != 0 {
@@ M191 kill the desktop mask is widened onto the pointer text (its self-test)
scripts/x86-desk-mask.txt
928 7 1000 23 the frame-time label's number
>>>
928 7 1030 23 the frame-time label's number
@@ M192 kill the --gop framebuffer dump is shifted a pixel (needs MORGANA_X86_UEFI_GOP)
src/morgana-x86.kr
            if h_write_all(gfd, xe_gop_fbm, 1280 * 800 * 4) != 1280 * 800 * 4 {
>>>
            if h_write_all(gfd, xe_gop_fbm + 4, 1280 * 800 * 4) != 1280 * 800 * 4 {
@@ M193 kill --until-serial stops a line late
src/morgana-x86.kr
    if hit != 0 { xe_stop_note(XE_UNTIL, xe_until_serial) }
>>>
    if hit != 0 { xe_until_serial = "after" }
@@ M194 kill an empty --until-serial= is accepted
src/morgana-x86.kr
        if ul == 0 || ul > 511 {
>>>
        if 0 != 0 {
@@ M195 kill --fb under --uefi without --gop is accepted
src/morgana-x86.kr
        if xe_fb_path != 0 && xe_gop == 0 && xe_machine_arg == 0 {
>>>
        if 0 != 0 {
@@ M196 kill --fb under --uefi advertises a ramfb
src/morgana-x86.kr
        xe_ramfb_on = 0
>>>
        xe_ramfb_on = xe_ramfb_on
@@ M197 kill QueryMode hands out the shared answer, not a copy
src/morgana-uefi.kr
    xe_st(pinf, 8, copy)
>>>
    xe_st(pinf, 8, xe_fw_gop_info + 36 + n * 36)
@@ M198 kill QueryMode on a This that is not the GOP is answered
src/morgana-uefi.kr
    if xe_fw_arg(0) != xe_fw_gop { xe_stop_note
>>>
    if 0 != 0 { xe_stop_note
@@ M199 kill the ticks mask is moved off the ticks value (its self-test)
scripts/x86-desk-mask.txt
1141 127 1205 145 the sysmon window's ticks value
>>>
1241 127 1279 145 the sysmon window's ticks value
@@ M200 kill the desktop row's stop at --until-serial reaching the line is a failure status
src/morgana-x86.kr
    if xe_why == XE_UNTIL { return 0 }         // the line asked for: an orderly end too
>>>
    if xe_why == XE_UNTIL { return 1 }         // the line asked for: an orderly end too
@@ M201 kill report-diff forgives a difference outside the named fields (its self-test)
scripts/report-diff.py
    return a is not None and a == b
>>>
    return a is not None
@@ M202 kill report-diff stays silent about an exception that forgives nothing (its self-test)
scripts/report-diff.py
        if not e['used'] and not e['may'] and e['line'] in compared:
>>>
        if 0 and not e['used'] and not e['may'] and e['line'] in compared:
@@ M203 kill report-diff --common compares no shared label (its self-test)
scripts/report-diff.py
            if k in ck:
>>>
            if False:
@@ M204 kill the g815 exception list gains an entry without the count changing
scripts/g815-report-exceptions.txt
# one means changing that number with an argument, never in passing.
>>>
# one means changing that number with an argument, never in passing.
line	^  /bin from ESP	an entry slipped in without the count being changed
@@ M205 kill a PROVISIONAL tag has no row in docs/g815-provisional.md
docs/g815-provisional.md
| P-005 | `scripts/g815-tables.sh` FACS |
>>>
| X-005 | `scripts/g815-tables.sh` FACS |
@@ M206 kill docs/g815-provisional.md keeps a row no tag uses
docs/g815-provisional.md
| P-001 | `scripts/g815-tables.sh` (the RSDP it places; `XE_G815_RSDP` is set from it) |
>>>
| P-099 | a value since measured | gone | struck late | - |
| P-001 | `scripts/g815-tables.sh` (the RSDP it places; `XE_G815_RSDP` is set from it) |
@@ M207 kill --machine=g815 is accepted without --uefi
src/morgana-x86.kr
        if xe_uefi == 0 {
            xe_msg("morgana-x86: --machine=g815 needs --uefi=ESPDIR: the laptop boots a UEFI application\n")
>>>
        if 0 != 0 {
            xe_msg("morgana-x86: --machine=g815 needs --uefi=ESPDIR: the laptop boots a UEFI application\n")
@@ M208 kill an unknown --machine= name is taken for a machine
src/morgana-x86.kr
        if cstr_eq(xe_machine_arg, "q35") == 0 && cstr_eq(xe_machine_arg, "g815") == 0 {
>>>
        if 0 != 0 {
@@ M209 kill --rtl8125 with --machine=g815 is answered as q35's refusal, not g815's
src/morgana-x86.kr
        if xe_nic != 0 || xe_rtl != 0 || xe_disk_path != 0 {
            xe_msg("morgana-x86: --machine=g815 with
>>>
        if xe_nic != 0 || xe_disk_path != 0 {
            xe_msg("morgana-x86: --machine=g815 with
@@ M210 kill the g815 image is placed a page low (needs MORGANA_G815_APEX)
src/morgana-g815.kr
static uint64 XE_G815_IMG_END = 0x47815000
>>>
static uint64 XE_G815_IMG_END = 0x47814000
@@ M211 kill g815's CPUID leaf 0x15 says another numerator
src/morgana-g815.kr
    if leaf == 0x15 { xe_cpuid_set(2, 160, 38400000, 0)  return }
>>>
    if leaf == 0x15 { xe_cpuid_set(2, 161, 38400000, 0)  return }
@@ M212 kill g815's MTRR3 (the framebuffer's) is write-back, not uncached
src/morgana-g815.kr
    if msr == 0x206 { return 0x8000000000 }
>>>
    if msr == 0x206 { return 0x8000000006 }
@@ M213 kill g815 answers an MSR its reports do not show
src/morgana-x86.kr
    if xe_g815 != 0 { if msr == 0xBD || msr == 0x10A || msr == 0x6E0 { return 1 } }
>>>
    if xe_g815 != 0 { if msr == 0xBD || msr == 0x10A || msr == 0x6E0 || msr == 0x179 { return 1 } }
@@ M214 kill g815 says 39 physical address bits
src/morgana-g815.kr
    if leaf == 0x80000008 { xe_cpuid_set(0x302A, 0, 0, 0)  return }
>>>
    if leaf == 0x80000008 { xe_cpuid_set(0x3027, 0, 0, 0)  return }
@@ M215 kill g815 enters with the APIC in xAPIC mode
src/morgana-uefi.kr
        xe_apic_msr = 0xFEE00D00
>>>
        xe_apic_msr = 0xFEE00900
@@ M216 kill g815's firmware leaves the APIC timer masked
src/morgana-uefi.kr
        xe_la_lvt[0] = 0x20005
>>>
        xe_la_lvt[0] = 0x30005
@@ M217 kill g815's ESR holds nothing for the illegal vector 5
src/morgana-uefi.kr
        xe_la_esr_pend = 0x40
>>>
        xe_la_esr_pend = 0
@@ M218 kill g815's PIT raises IRQ0
src/morgana-x86.kr
fn xe_pit_wired() -> uint64 { if xe_g815 != 0 { return 0 }  return 1 }
>>>
fn xe_pit_wired() -> uint64 { return 1 }
@@ M219 kill g815's HPET runs at its 19.2 MHz label, not the measured rate
src/morgana-uefi.kr
static uint64 XE_G815_HPET_HZ = 18874311
>>>
static uint64 XE_G815_HPET_HZ = 19200000
@@ M220 kill g815's APIC timer counts at QEMU's 1 GHz, not the crystal
src/morgana-g815.kr
    XE_LA_HZ = 38400000
>>>
    XE_LA_HZ = 1000000000
@@ M221 kill g815's TSC runs at q35's 1 GHz
src/morgana-g815.kr
    XE_TSC_HZ = XE_G815_HZ
>>>
    XE_TSC_HZ = 1000000000
@@ M222 kill g815's x2APIC can be switched back to xAPIC
src/morgana-x86.kr
    if xe_g815 != 0 && (ex == 0 || en == 0) {
>>>
    if 0 != 0 {
@@ M223 kill g815's PM timer is at q35's 0x608
src/morgana-x86.kr
fn xe_pm_port() -> uint64 { if xe_g815 != 0 { return 0x1808 }  return 0x608 }
>>>
fn xe_pm_port() -> uint64 { return 0x608 }
@@ M224 kill g815's entry stack is 16 bytes off (needs MORGANA_G815_APEX)
src/morgana-g815.kr
static uint64 XE_G815_ENTRY_RSP = 0x4AD97AF8
>>>
static uint64 XE_G815_ENTRY_RSP = 0x4AD97B08
@@ M225 kill g815's pools eat into the measured conventional run below the image (needs MORGANA_G815_APEX)
src/morgana-uefi.kr
    if xe_pool_lo == 0 { xe_pool_lo = xe_img_base  if xe_g815 != 0 { xe_pool_lo = XE_G815_POOL_TOP } }
>>>
    if xe_pool_lo == 0 { xe_pool_lo = xe_img_base }
@@ M226 kill g815's map loses the legacy hole (needs MORGANA_G815_APEX)
src/morgana-g815.kr
    if xe_map_outside == 0 { xe_map_put(0xA0000, 0x100000, 0, 0x1) }
>>>
    if xe_map_outside == 0 { }
@@ M227 kill g815's 26-port xHCI has port 19 disconnected (needs MORGANA_G815_APEX)
src/morgana-g815-pci.kr
    xe_g815_xhci_off[155] = 0x5a0  xe_g815_xhci_val[155] = 0x1203
>>>
    xe_g815_xhci_off[155] = 0x5a0  xe_g815_xhci_val[155] = 0x2a0
@@ M228 kill g815's configuration space ignores the bus number
src/morgana-uefi.kr
    if xe_g815 == 0 && ((addr >> 16) & 0xFF) != 0 { return XE_Q35_NONE }
>>>
    if ((addr >> 16) & 0xFF) != 0 { return XE_Q35_NONE }
@@ M229 kill the RTL8125's MAC address ends 1e, not the laptop's 1d
src/morgana-x86.kr
store8(XE_RTL_MAC + 5, 0x1D)
>>>
store8(XE_RTL_MAC + 5, 0x1E)
@@ M230 kill a write to one of g815's xHCIs is taken silently
src/morgana-g815.kr
            xe_stop_note(XE_G815, "a write to an xHCI (its registers are boot 5's read-only snapshot; the working xHCI is queue item 4)")
>>>
            xe_g815_hit = 1
@@ M231 kill g815's GSTS.TES does not follow GCMD.TE
src/morgana-g815.kr
            xe_g815_gsts[1] = (xe_g815_gsts[1] & 0x7FFFFFFF) | (v & 0x80000000)
>>>
            xe_g815_gsts[1] = xe_g815_gsts[1]
@@ M232 kill g815's System Table is a page off (needs MORGANA_G815_APEX)
src/morgana-g815.kr
static uint64 XE_G815_ST = 0x63F58018
>>>
static uint64 XE_G815_ST = 0x63F59018
@@ M233 kill g815's ExitBootServices leaves VT-d translating (needs MORGANA_G815_APEX)
src/morgana-g815.kr
    xe_g815_gsts[1] = xe_g815_gsts[1] & 0x7FFFFFFF
>>>
    xe_g815_gsts[1] = xe_g815_gsts[1]
@@ M234 kill g815's ExitBootServices leaves both NICs mastering (needs MORGANA_G815_APEX)
src/morgana-g815.kr
    store16(xe_rtl_cfg + 4, load16(xe_rtl_cfg + 4) & 0xFFFB)
>>>
    store16(xe_rtl_cfg + 4, load16(xe_rtl_cfg + 4))
@@ M235 kill g815's ExitBootServices masks the APIC timer as OVMF's does (needs MORGANA_G815_APEX)
src/morgana-uefi.kr
    if xe_g815 != 0 { xe_g815_ebs() } else {
>>>
    if 0 != 0 { xe_g815_ebs() } else {
@@ M236 kill a COMMAND write to one of g815's functions is not taken
src/morgana-g815.kr
    store16(h + 4, (load16(h + 4) & (0 - 0x0547 - 1)) | (v & 0x0547))
>>>
    store16(h + 4, load16(h + 4))
@@ M237 kill g815's framebuffer pitch is 2560, not 4096 (needs MORGANA_G815_APEX)
src/morgana-g815.kr
static uint64 XE_G815_PPSL = 4096
>>>
static uint64 XE_G815_PPSL = 2560
@@ M238 kill g815's framebuffer is at 0xe000000000 (needs MORGANA_G815_APEX)
src/morgana-g815.kr
static uint64 XE_G815_FB = 0xE400000000
>>>
static uint64 XE_G815_FB = 0xE000000000
@@ M239 kill g815 has no display (needs MORGANA_G815_APEX)
src/morgana-x86.kr
        xe_gop = 1                             // the laptop has its display
>>>
        xe_gop = 0
@@ M240 kill report-diff fails a --may entry that forgives nothing (its self-test)
scripts/report-diff.py
        if not e['used'] and not e['may'] and e['line'] in compared:
>>>
        if not e['used'] and e['line'] in compared:
@@ M241 kill g815 charges write-combining per store, not per 64-byte line
src/morgana-g815.kr
        if (a >> 6) != xe_wc_line { xe_wc_line = a >> 6  xe_steps = xe_steps + XE_G815_TXN }
>>>
        if 1 == 1 { xe_wc_line = a >> 6  xe_steps = xe_steps + XE_G815_TXN }
@@ M242 kill g815 treats PAT WC under MTRR UC as UC
src/morgana-g815.kr
    if mt == 0 { if pt == 1 { t = 1 } }
>>>
    if mt == 0 { }
@@ M243 kill g815 ignores the MTRRs (the framebuffer's WB PAT index stays WB)
src/morgana-g815.kr
        if (m & 0x800) != 0 {
            uint64 b = xe_g815_mtrr_rd(0x200 + i * 2)
>>>
        if 0 != 0 {
            uint64 b = xe_g815_mtrr_rd(0x200 + i * 2)
@@ M244 kill g815 counts a rep string instruction once
src/morgana-x86.kr
fn xe_rep_time(uint64 rep, uint64 n) { if xe_g815 != 0 && rep != 0 && n > 1 { xe_steps = xe_steps + n - 1 } }
>>>
fn xe_rep_time(uint64 rep, uint64 n) { }
@@ M245 kill g815's uncached transaction costs 2 cycles, not 307 (needs MORGANA_G815_APEX)
src/morgana-g815.kr
static uint64 XE_G815_TXN = 307
>>>
static uint64 XE_G815_TXN = 2
@@ M246 kill --fb-sweeps reports a sweep ending where it began (needs MORGANA_G815_APEX)
src/morgana-x86.kr
        xe_msg_dec(xe_sweep_t0 - 1)  xe_msg(" us to ")  xe_msg_dec(xe_scaled(1000000))
>>>
        xe_msg_dec(xe_sweep_t0 - 1)  xe_msg(" us to ")  xe_msg_dec(xe_sweep_t0 - 1)
@@ M247 kill --fb-sweeps without a display is accepted
src/morgana-x86.kr
    if xe_sweeps != 0 && xe_gop == 0 && xe_machine_arg == 0 {
>>>
    if 0 != 0 {
@@ M248 kill g815 keeps a page's memory type across a CR3 reload
src/morgana-x86.kr
            if xe_mod_reg == 3 { xe_cr3 = v  xe_mt_gen = xe_mt_gen + 1 }
>>>
            if xe_mod_reg == 3 { xe_cr3 = v }
@@ M249 kill the dump app writes an MSR (scripts/g815-dump-check.sh)
tools/g815-dump/dump.kr
    msr_line(0x1B)
>>>
    msr_line(0x1B)  wrmsr(0x277, rdmsr(0x277))
@@ M250 kill the dump app writes COM1, which the laptop does not have
tools/g815-dump/dump.kr
    ST = st
>>>
    ST = st  wrs("x")
@@ M251 kill the dump app copies a table outside its list
tools/g815-dump/dump.kr
            uint64 keep = 0
>>>
            uint64 keep = 1
@@ M252 kill the dump app reads behind a BAR (80:14.0's xHCI)
tools/g815-dump/dump.kr
    BS = st_bs(st)
>>>
    BS = st_bs(st)
    if load32(0x8000200000) == 0x12345 { TP = 1 }
@@ M253 kill the dump app reaches the Runtime Services table
tools/g815-dump/dump.kr
    uint64 hp = load64(BS + 152)
>>>
    uint64 hp = load64(BS + 152) + (st_rt(st) & 0)
@@ M254 kill --machine=g815 with --no-apic is accepted
src/morgana-x86.kr
        if xe_apic_cpu == 0 {
            xe_msg("morgana-x86: --machine=g815 with --no-apic
>>>
        if 0 != 0 {
            xe_msg("morgana-x86: --machine=g815 with --no-apic
@@ M255 kill a framebuffer store through page tables outside RAM reads the host
src/morgana-g815.kr
    if xe_in_ram(p, 8) == 0 { xe_g815_pte_bad = 1  return 0 }
>>>
    if 0 != 0 { xe_g815_pte_bad = 1  return 0 }
@@ M256 kill report-diff --common passes a candidate that drops undeclared lines (its self-test)
scripts/report-diff.py
            if i not in compared and i not in named:
>>>
            if 0 and i not in compared and i not in named:
@@ M257 kill report-diff keys a memory-map line on its page count (its self-test)
scripts/report-diff.py
            label = ' '.join(s.split()[:4])
>>>
            label = label
@@ M258 kill a report's measured TSC and HPET rates are not held to the laptop's (needs MORGANA_G815_APEX)
scripts/g815-rates.py
    near('hpet says / tsc', hp / tsc, 3125935138 / 3072909920, 0.001)
>>>
    near('hpet says / tsc', hp / tsc, hp / tsc, 0.001)
@@ M259 kill the import keeps a PCIe serial number (its self-test)
scripts/g815-import-dump.py
            b[off + 4:off + 12] = bytes(8)
>>>
            b[off + 4:off + 12] = b[off + 4:off + 12]
@@ M260 kill the import misses an identifier (its self-test)
scripts/g815-import-dump.py
            if hashlib.sha256(data[i:i + n]).hexdigest() in hs:
>>>
            if hashlib.sha256(data[i:i + n]).hexdigest() in hs and n > 99:
@@ M261 kill the dump app reads a fixed-range MTRR the kernel never reads
tools/g815-dump/dump.kr
        msr_line(0x2FF)
>>>
        msr_line(0x2FF)  msr_line(0x250)
@@ M262 kill an xHCI event TRB is written without its cycle bit
src/morgana-xhci.kr
    xx_dma_wr(c, t + 12, 4, (ctl & 0xFFFFFFFE) | xx_er_pcs[c], "DMA outside RAM (an event TRB, §4.9.4)")
>>>
    xx_dma_wr(c, t + 12, 4, (ctl & 0xFFFFFFFE), "DMA outside RAM (an event TRB, §4.9.4)")
@@ M263 kill HCRST leaves Controller Not Ready set
src/morgana-xhci.kr
    xx_usbsts[c] = 1                                       // HCH
>>>
    xx_usbsts[c] = 0x801                                   // HCH
@@ M264 kill --xhci with --uefi is not refused
src/morgana-x86.kr
    if xe_xhci_on != 0 && xe_uefi != 0 {
>>>
    if xe_xhci_on != 0 && xe_uefi != 0 && xe_uefi == 7 {
@@ M265 kill Address Device reads the input context at a fixed 32-byte stride (killed under --xhci-variant=csz1, Task 11)
src/morgana-xhci.kr
    uint64 cs = xx_csz(c)
    uint64 bsr = (ctl >> 9) & 1
>>>
    uint64 cs = 32
    uint64 bsr = (ctl >> 9) & 1
@@ M266 kill a port reset never sets PRC
src/morgana-xhci.kr
            xx_port_change(c, p, 0x200000)                                    // PRC
>>>
            xx_port_change(c, p, 0)                                    // PRC
@@ M267 kill a short data stage is reported as Success
src/morgana-xhci.kr
                    if got < da_len && (da_ctl & 0x24) != 0 { xx_xfer_event(c, s, 1, da_trb, 13, da_len - got) }
>>>
                    if got < da_len && (da_ctl & 0x24) != 0 { xx_xfer_event(c, s, 1, da_trb, 1, 0) }
@@ M268 kill an interrupt ring's Link TRB ignores Toggle Cycle
src/morgana-xhci.kr
        uint64 prm = xx_dma_rd(c, t, 8, "DMA outside RAM (a transfer ring, §4.9.2)")
        if ty == 6 {
            if (ctl & 2) != 0 { xx_ep_ccs[e] = xx_ep_ccs[e] ^ 1 }
>>>
        uint64 prm = xx_dma_rd(c, t, 8, "DMA outside RAM (a transfer ring, §4.9.2)")
        if ty == 6 {
            if (ctl & 2) == 7 { xx_ep_ccs[e] = xx_ep_ccs[e] ^ 1 }
@@ M269 kill the event ring wraps without flipping the producer cycle
src/morgana-xhci.kr
    if xx_er_i[c] == xx_er_size[c] { xx_er_i[c] = 0  xx_er_pcs[c] = xx_er_pcs[c] ^ 1 }
>>>
    if xx_er_i[c] == xx_er_size[c] { xx_er_i[c] = 0 }
@@ M270 kill a chord's keys are released in press order, not reverse
src/morgana-usb.kr
        while k > 0 {
            k = k - 1
            uint64 u = ud_qcode(ud_w[k])
>>>
        uint64 kk = 0
        while kk < nw {
            k = kk  kk = kk + 1
            uint64 u = ud_qcode(ud_w[k])
@@ M271 kill --usb-keys= with no keyboard exits 24, not 23
src/morgana-x86.kr
            return 23
>>>
            return 24
@@ M272 kill a full event ring posts no Event Ring Full Error (killed by the strict witness's letter k, Task 7)
src/morgana-xhci.kr
        xx_er_full[c] = 1
        p = 0  st = 21 << 24  ctl = 37 << 10
>>>
        xx_er_full[c] = 1
        return
@@ M273 kill a command for a slot not enabled succeeds (strict letter a)
src/morgana-xhci.kr
        xx_cmd_done(c, t, 11, s)
        return 0
>>>
        xx_cmd_done(c, t, 1, s)
        return 0
@@ M274 kill Address Device accepts an input context without exactly A0|A1 (strict letter b)
src/morgana-xhci.kr
    if xx_r32(c, ic) != 0 || xx_r32(c, ic + 4) != 3 { xx_cmd_done(c, t, 5, s)  return }
>>>
    if xx_r32(c, ic) != 0 || xx_r32(c, ic + 4) == 99 { xx_cmd_done(c, t, 5, s)  return }
@@ M275 kill a reserved command TRB type completes with Success (strict letter c)
src/morgana-xhci.kr
            else { if ty < 9 || ty > 23 { xx_cmd_done(c, t, 5, 0) }    // not a command TRB type: TRB Error (§4.6, §6.4.6)
>>>
            else { if ty < 9 || ty > 23 { xx_cmd_done(c, t, 1, 0) }    // not a command TRB type: TRB Error (§4.6, §6.4.6)
@@ M276 kill DMA outside RAM is not refused (strict letter d)
src/morgana-xhci.kr
fn xx_dma_rd(uint64 c, uint64 a, uint64 n, uint64 what) -> uint64 {
    if xe_in_ram(a, n) == 0 { xx_refuse(what)  return 0 }
>>>
fn xx_dma_rd(uint64 c, uint64 a, uint64 n, uint64 what) -> uint64 {
    if xe_in_ram(a, n) == 0 { return 0 }
@@ M277 kill HCRST while running is accepted (strict letter e)
src/morgana-xhci.kr
            if (xx_usbsts[c] & 1) == 0 { xx_refuse("HCRST while running (§5.4.1: undefined; the model's choice, P-022)")  return }
>>>
            if (xx_usbsts[c] & 1) == 7 { xx_refuse("HCRST while running (§5.4.1: undefined; the model's choice, P-022)")  return }
@@ M278 kill a write of the wrong width is accepted (strict letter f)
src/morgana-xhci.kr
    if xx_width_ok(c, off, n, 1) == 0 || off < 4 { xx_width_refuse(n, xx_regname(c, off))  return }
>>>
    if off < 4 { xx_width_refuse(n, xx_regname(c, off))  return }
@@ M279 kill a doorbell for a disabled slot or endpoint is ignored, not refused (strict letter h)
src/morgana-xhci.kr
        xx_refuse("a doorbell for a disabled slot or endpoint (§4.7: undefined; the model's choice, P-025)")
        return
>>>
        return
@@ M280 kill Configure Endpoint on a Default slot succeeds (strict letter i)
src/morgana-xhci.kr
    if xx_sl_state[si] < 3 { xx_cmd_done(c, t, 19, s)  return }
    uint64 ic = p & 0xFFFFFFFFFFFFFFF0
>>>
    if xx_sl_state[si] < 2 { xx_cmd_done(c, t, 19, s)  return }
    uint64 ic = p & 0xFFFFFFFFFFFFFFF0
@@ M281 kill a Data stage longer than 64 KiB is run (strict letter j)
src/morgana-xhci.kr
                if da_len > 0x10000 { xx_xfer_event(c, s, 1, t, 5, 0)  return }
>>>
                if da_len > 0x1FFFF { xx_xfer_event(c, s, 1, t, 5, 0)  return }
@@ M282 kill the laptop's 80:14.0 shows another HCSPARAMS1 (the point-1 diff)
src/morgana-g815.kr
        if o == 0x04 { store64(r + XXC_HCS1, v) }
>>>
        if o == 0x04 { store64(r + XXC_HCS1, v ^ 0x100) }
@@ M283 kill an xHCI read after ExitBootServices with no --xhci-ebs= is answered (refuse letter g)
src/morgana-xhci.kr
    if xx_unmeasured(c, off) != 0 { return 0 }
>>>
    uint64 unused_m283 = 0
@@ M284 kill the xHCI's DMA writes drop the high dword of an address above 4 GiB
src/morgana-xhci.kr
fn xx_dma_wr(uint64 c, uint64 a, uint64 n, uint64 v, uint64 what) {
>>>
fn xx_dma_wr(uint64 c, uint64 a0, uint64 n, uint64 v, uint64 what) {
    uint64 a = a0 & 0xFFFFFFFF
@@ M285 kill --xhci-ebs= with another value exits 22, not 21
src/morgana-x86.kr
            xe_msg("morgana-x86: --xhci-ebs=")  xe_msg(xe_xhci_ebs_arg)  xe_msg(": the states are halted and running\n")
            return 21
>>>
            xe_msg("morgana-x86: --xhci-ebs=")  xe_msg(xe_xhci_ebs_arg)  xe_msg(": the states are halted and running\n")
            return 22
@@ M286 kill --xhci-variant=late releases at once
src/morgana-xhci.kr
            if xx_variant == 1 { ms = 900 }
>>>
            if xx_variant == 1 { ms = 10 }
@@ M287 kill the handoff rule stops only while OS Owned is clear (broken driver 1b)
src/morgana-xhci.kr
    if lg != 0 && (xx_legsup[c] & 0x10000) != 0 && off < 0x8000 {
>>>
    if lg != 0 && (xx_legsup[c] & 0x1010000) == 0x10000 && off < 0x8000 {
@@ M288 kill --xhci-ebs=running leaves the controller as halted does
src/morgana-xhci.kr
        if xx_cfg(c, XXC_G815) != 0 && xx_ebs_mode == 1 {
>>>
        if xx_cfg(c, XXC_G815) != 0 && xx_ebs_mode != 0 {
@@ M289 kill a zero DCBAA[0] is taken as "no scratchpad" (broken driver 2a)
src/morgana-xhci.kr
    uint64 arr = load64(xe_mem + dc)
>>>
    uint64 arr = load64(xe_mem + dc)
    if arr == 0 { return 1 }
@@ M290 kill a zero scratchpad entry is accepted (broken driver 2b)
src/morgana-xhci.kr
        if p == 0 || (p & 0xFFF) != 0 || xe_in_ram(p, 4096) == 0
>>>
        if (p & 0xFFF) != 0 || xe_in_ram(p, 4096) == 0
@@ M291 kill two scratchpad entries may share a page (broken driver 2c)
src/morgana-xhci.kr
            if load64(xe_mem + arr + j * 8) == p {
>>>
            if load64(xe_mem + arr + j * 8) == p + 1 {
@@ M292 kill the controller lays contexts out at 32 bytes whatever CSZ says (--xhci-variant=csz1)
src/morgana-xhci.kr
fn xx_csz(uint64 c) -> uint64 { if ((xx_cfg(c, XXC_HCC1) >> 2) & 1) != 0 { return 64 }  return 32 }
>>>
fn xx_csz(uint64 c) -> uint64 { if ((xx_cfg(c, XXC_HCC1) >> 2) & 1) != 0 { return 32 }  return 32 }
@@ M293 kill a packet longer than EP0's MPS0 is not babble (broken driver 4)
src/morgana-usb.kr
    if first > mps0 { return UD_BABBLE }
>>>
    if first > mps0 + 4096 { return UD_BABBLE }
@@ M294 kill the low-speed keyboard reports full speed (--xhci-variant=lowspeed)
src/morgana-usb.kr
            ud_speed_v[d] = 2
>>>
            ud_speed_v[d] = 1
@@ M295 kill one byte of the laptop keyboard's measured descriptor changed
src/morgana-usb.kr
    ud_hex(UD_G815_KBD_DEV, "1201000200000040050bb619180301020001")
>>>
    ud_hex(UD_G815_KBD_DEV, "1201000200000040050bb619180301020002")
@@ M296 kill a port's speed ID ignores its protocol's PSI table (--xhci-variant=psi)
src/morgana-xhci.kr
                    if r == bps { return psi & 15 }
>>>
                    if r == bps { return sp }
@@ M297 kill a Halted endpoint's doorbell runs it (broken driver 5)
src/morgana-xhci.kr
    if xx_ep_state[xx_ei(c, s, dci)] == 3 { xx_ep_state[xx_ei(c, s, dci)] = 1 }
>>>
    if xx_ep_state[xx_ei(c, s, dci)] == 3 || xx_ep_state[xx_ei(c, s, dci)] == 2 { xx_ep_state[xx_ei(c, s, dci)] = 1 }
@@ M298 kill Reset Endpoint is accepted on a Running endpoint (strict letter l)
src/morgana-xhci.kr
    if dci == 0 || xx_ep_state[e] != 2 { xx_cmd_done(c, t, 19, s)  return }
    xx_ep_state[e] = 3
>>>
    if dci == 0 || (xx_ep_state[e] != 2 && xx_ep_state[e] != 1) { xx_cmd_done(c, t, 19, s)  return }
    xx_ep_state[e] = 3
@@ M299 kill --xhci-bmecut=hse leaves R/S set (X2a)
src/morgana-xhci.kr
            xx_usbcmd[c] = xx_usbcmd[c] & 0xFFFFFFFE       // R/S cleared by the controller
>>>
            xx_usbcmd[c] = xx_usbcmd[c]       // R/S cleared by the controller
@@ M300 kill the camera on port 5 presents the keyboard's configuration
src/morgana-usb.kr
        ud_cfg[d] = UD_G815_CAM_CFG  ud_cfg_len[d] = 1250
>>>
        ud_cfg[d] = UD_G815_KBD_CFG  ud_cfg_len[d] = 59
@@ M301 kill a firmware-owned xHCI accepts an MMIO write (refuse letter q)
src/morgana-xhci.kr
    if xx_cfg(c, XXC_THIN) != 0 {
>>>
    if xx_cfg(c, XXC_THIN) == 7 {
@@ M302 kill the dump app's xhci_cap_read loses its bound (scripts/g815-dump-check.sh)
tools/g815-dump/dump.kr
    if cap_ok(off) == 0 { return 0xFFFFFFFFFFFFFFFF }
>>>
    uint64 unbounded_m302 = 0
@@ M303 kill the firmware's USB I/O answers a request other than GET_DESCRIPTOR
src/morgana-uefi.kr
    if (rt != 0x80 && rt != 0x81) || ((setup >> 8) & 0xFF) != 6 || dir != 0 {
>>>
    if rt == 0x99 {
@@ M304 kill a full event ring stays full after the driver drains it (strict letter m)
src/morgana-xhci.kr
            xx_er_full[c] = 0                              // the driver has moved its dequeue: posting resumes (§4.9.4)
>>>
            uint64 unused_m304 = 0
@@ M305 kill Address Device (BSR 0) succeeds on a port that was never enabled (strict letter n)
src/morgana-xhci.kr
    if bsr == 0 && (xx_portsc[c * XX_PORTS + port - 1] & 2) == 0 { xx_cmd_done(c, t, 4, s)  return }
>>>
    if bsr == 7 && (xx_portsc[c * XX_PORTS + port - 1] & 2) == 0 { xx_cmd_done(c, t, 4, s)  return }
@@ M306 kill an EP0 Max Packet Size illegal at the device's speed is accepted (strict letter o)
src/morgana-xhci.kr
    if sp == 1 { return m == 8 || m == 16 || m == 32 || m == 64 }
>>>
    if sp == 1 { return m == 8 || m == 16 || m == 32 || m == 64 || m == 512 }
@@ M307 kill a device with a smaller MPS0 than the context's delivers its whole descriptor (strict letter p)
src/morgana-usb.kr
    if own < mps0 && n > own { return own }
>>>
    if own < mps0 && n > own + 4096 { return own }
@@ M308 kill a doorbell with bus mastering off runs the ring (strict letter r)
src/morgana-xhci.kr
        if xx_bme(c) == 0 && xx_bmecut_mode != 2 { xx_refuse("a doorbell while bus mastering is off: the controller cannot fetch its ring")  return }
>>>
        if xx_bme(c) == 7 && xx_bmecut_mode != 2 { xx_refuse("a doorbell while bus mastering is off: the controller cannot fetch its ring")  return }
@@ M309 kill the laptop keyboard sends boot reports in the report protocol (broken driver 6)
src/morgana-usb.kr
    if ud_kind[d] == UD_G815_KBD && ud_protocol[d] == 1 {
>>>
    if ud_kind[d] == UD_G815_KBD && ud_protocol[d] == 7 {
@@ M310 kill the dump app's xhci_cap_read loses its floor (scripts/g815-dump-check.sh)
tools/g815-dump/dump.kr
    if off >= XCAPLEN && off < XFLOOR { return 0xFFFFFFFFFFFFFFFF }
>>>
    uint64 unfloored_m310 = 0
@@ M311 kill --machine=g815 runs without its ACPI tables (exit 26)
src/morgana-x86.kr
        if xe_g815_acpi_path == 0 {
>>>
        if 0 != 0 {
@@ M312 kill a tables file placing a table outside the laptop's low RAM is loaded (exit 27)
src/morgana-g815.kr
        if a >= XE_G815_RAM_LO || l > XE_G815_RAM_LO - a { return 3 }
>>>
        uint64 unbounded_m312 = 0
@@ M313 kill the laptop's tables are read but never placed in guest memory
src/morgana-g815.kr
        memcpy(xe_mem + a, xe_g815_acpi + o + 16, l)
>>>
        uint64 unplaced_m313 = 0
MUTANTS

python3 -I - "$W/mutants.txt" "$W/list" <<'PY'
import sys
src = open(sys.argv[1]).read().split('@@ ')[1:]
with open(sys.argv[2], 'w') as out:
    for b in src:
        head, rest = b.split('\n', 1)
        mid, expect, why = head.split(' ', 2)
        f, body = rest.split('\n', 1)
        old, new = body.split('\n>>>\n', 1)
        if new.endswith('\n'): new = new[:-1]
        open(sys.argv[2] + '.' + mid + '.old', 'w').write(old)
        open(sys.argv[2] + '.' + mid + '.new', 'w').write(new)
        out.write('%s\t%s\t%s\t%s\n' % (mid, expect, f, why))
PY

# THE APPLY STEP AND ONE MUTANT'S RUN ARE THEIR OWN FILES, run as their own
# processes with stdin from /dev/null: the first version ran them as a shell
# function in the background inside a `while read` over the list, and the jobs
# read the list out from under the loop.
cat > "$W/apply.py" <<'PY'
import sys
p, o, n = sys.argv[1], open(sys.argv[2]).read(), open(sys.argv[3]).read()
s = open(p).read()
if s.count(o) != 1:
    sys.exit(1)
open(p, 'w').write(s.replace(o, n))
PY
cat > "$W/run-one.sh" <<'SH'
set -u
W="$1"; mid="$2"; expect="$3"; f="$4"; why="$5"; DIR="$6"
T="$W/t-$mid"
mkdir -p "$T"
git -C "$DIR" archive HEAD | tar -x -C "$T"
mkdir -p "$T/ci" && ln -s "$W/krc" "$T/ci/.krc"
if ! python3 -I "$W/apply.py" "$T/$f" "$W/list.$mid.old" "$W/list.$mid.new"; then
    printf '%s\tERROR\t%s\t%s\t(the original text is not in %s exactly once)\n' "$mid" "$expect" "$why" "$f" > "$W/r-$mid"
    exit 0
fi
gate() { ( cd "$T" && KRC="$W/krc/kernrift/build/krc2" ./test.sh > "$T/out.txt" 2>&1 ); \
         grep '^  FAIL: ' "$T/out.txt" | sed 's/^  FAIL: //' | head -4 | tr '\n' '|'; }
fails="$(gate)"
# A MUTANT THAT DOES NOT BUILD PROVES NOTHING about the rows: an error, not a kill.
if printf '%s' "$fails" | grep -q 'does not build'; then
    printf '%s\tERROR\t%s\t%s\t(the mutant does not build)\n' "$mid" "$expect" "$why" > "$W/r-$mid"
    rm -rf "$T"
    exit 0
fi
# A KILL MUST HAPPEN TWICE. Several rows compare against QEMU on the host's
# clock, and under six gates at once a flake would otherwise count as a kill
# and hide a survivor (review). A kill that does not repeat is FLAKY.
if [ -n "$fails" ]; then
    again="$(gate)"
    if [ -n "$again" ]; then verdict=KILLED; else verdict=FLAKY; fi
else
    verdict=SURVIVED
fi
if [ "$verdict" = SURVIVED ] && [ "$expect" = kill ] && [ -z "${MORGANA_X86_KERNEL:-}" ]; then
    verdict=SURVIVED-UNTESTED
fi
printf '%s\t%s\t%s\t%s\t%s\n' "$mid" "$verdict" "$expect" "$why" "$fails" > "$W/r-$mid"
rm -rf "$T"
SH

mapfile -t ROWS < "$W/list"
want=" $* "
n=0
for row in "${ROWS[@]}"; do
    IFS="$(printf '\t')" read -r mid expect f why <<< "$row"
    if [ "$#" -gt 0 ] && [ "${want#* $mid }" = "$want" ]; then continue; fi
    setsid bash "$W/run-one.sh" "$W" "$mid" "$expect" "$f" "$why" "$DIR" < /dev/null &
    PGIDS="$PGIDS $!"
    n=$((n + 1))
    if [ $((n % JOBS)) -eq 0 ]; then wait; fi
done
wait

bad=0
for r in "$W"/r-*; do
    IFS="$(printf '\t')" read -r mid verdict expect why fails < "$r"
    case "$verdict:$expect" in
        KILLED:kill)       echo "  $mid killed: $why -- by: ${fails%|}" ;;
        SURVIVED:survive)  echo "  $mid survived, as expected: $why" ;;
        KILLED:survive)    echo "  $mid KILLED but expected to survive (a row covers it now; drop the note): $why -- by: ${fails%|}"; bad=1 ;;
        SURVIVED:kill)     echo "  $mid SURVIVED: $why"; bad=1 ;;
        SURVIVED-UNTESTED:*) echo "  $mid not tested (no MORGANA_X86_KERNEL): $why"; bad=1 ;;
        FLAKY:*)           echo "  $mid FLAKY: failed once and passed on the rerun: $why"; bad=1 ;;
        *)                 echo "  $mid ERROR: $why $fails"; bad=1 ;;
    esac
done
exit "$bad"
