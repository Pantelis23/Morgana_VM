# SPDX-License-Identifier: GPL-3.0-only
# x86-clock-mask.sed -- the numbers ApexRift's [clock] line MEASURES.
#
# With a local APIC the kernel prints, once, at boot:
#   [clock] lapic xapic periodic 100 Hz, lapic 999870591 (div 1, hv: bus rate),
#           tsc 4699982125 (pmtmr), arat 0 invtsc 0, 8259 on (ps2)
# The lapic and tsc figures are rates the kernel measured against the PM timer.
# QEMU's clocks are the host's, so under QEMU they change on EVERY run (three
# runs: 999939124, 999919781, 999933711); under morgana-x86 they are the same
# every time. No emulator can match them byte for byte, so the comparison
# replaces exactly those two numbers with N on both sides and nothing else:
# the mode, the divide, the rank, ARAT, invtsc and the 8259 must still agree.
# test.sh checks morgana-x86's own two numbers separately.
#
# Approved by the user 2026-11-10 as the meaning of "byte-identical" for the
# APIC rows. The PIT-only rows (--no-apic) are compared unmasked.
#
# Booted through UEFI the tsc part carries a third measured number, the rate
# against the firmware's Stall: `tsc N (pmtmr; hv: stall N, not compared)`.
# It is masked the same way (the UEFI design, 2026-11-10), and only it.
/^\[clock\] lapic /s/, lapic [0-9][0-9]* (div /, lapic N (div /
/^\[clock\] lapic /s/), tsc [0-9][0-9]* (/), tsc N (/
/^\[clock\] lapic /s/(pmtmr; hv: stall [0-9][0-9]*, not compared)/(pmtmr; hv: stall N, not compared)/
