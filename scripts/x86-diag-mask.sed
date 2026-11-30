# SPDX-License-Identifier: GPL-3.0-only
# x86-diag-mask.sed -- the numbers ApexRift's +diag boot MEASURES, and only
# those (the user's rule, 2026-11-10: a mask hides measurements, never facts).
# A ZERO IS NEVER MASKED: a count that did not move is a stopped clock, a
# fact worth seeing; the tick rate is masked only as 99 or 100.
#
# The +diag screen (ConOut, mirrored on serial), its [hold] lines and
# \EFI\BOOT\REPORT.TXT carry counts the kernel took across a firmware Stall
# and rates computed from them. QEMU's come from the host's clocks and change
# on every run; morgana-x86's are exact. Each line below names the field it
# masks; everything around it -- the init count, the divide, the LVTs, the
# table facts -- must still agree. Applied with scripts/x86-clock-mask.sed
# (the [clock] boot line) after it.
#
# `apic regs ... cur 93c858 div b`: the current count, read at an instant
/^  apic regs /s/ cur [1-9a-f][0-9a-f]* div / cur N div /
# `apic timer    cur 524325 -> 9350113 across 1 ms Stall`
/^  apic timer /s/cur [1-9][0-9]* -> [1-9][0-9]* across/cur N -> N across/
# `pmtmr         4697250 -> 4701406 (+4156) across 1 ms Stall`
/^  pmtmr /s/[1-9][0-9]* -> [1-9][0-9]* (+[1-9][0-9]*) across/N -> N (+N) across/
# `tsc           4706119400 Hz across a 50 ms Stall   pmtmr says 4700059753`
/^  tsc  /s/[1-9][0-9]* Hz across/N Hz across/
/^  tsc  /s/pmtmr says [1-9][0-9]*/pmtmr says N/
# `tsc raw       pm 4701547 -> 4880755 in 235305970 cycles` (and under [hold])
/^  tsc raw /s/pm [1-9][0-9]* -> [1-9][0-9]* in [1-9][0-9]* cycles/pm N -> N in N cycles/
/^\[hold\] tsc raw /s/pm [1-9][0-9]* -> [1-9][0-9]* in [1-9][0-9]* cycles/pm N -> N in N cycles/
# the report's size: its text holds the measured numbers above, whose digit
# counts move with the host
/^  report /s/, [1-9][0-9]* bytes$/, N bytes/
/^\[hold\] REPORT.TXT saved/s/, [1-9][0-9]* bytes$/, N bytes/
# `[hold] clock tsc 4699911624 pmtmr ...`, `[hold] clock lapic 999923833 div 1 count 9999238 ...`
/^\[hold\] clock tsc /s/clock tsc [1-9][0-9]* /clock tsc N /
/^\[hold\] clock lapic /s/clock lapic [1-9][0-9]* div \([0-9]*\) count [1-9][0-9]* /clock lapic N div \1 count N /
# `[hold] tsc 4700 MHz, timed across the firmware pause`
/^\[hold\] tsc [0-9]/s/tsc [1-9][0-9]* MHz/tsc N MHz/
# `[hold] handover timer: init 989680 cur 2cd41b div b ...`
/^\[hold\] handover timer: /s/ cur [1-9a-f][0-9a-f]* div / cur N div /
# `[hold] clock lapic xapic periodic 100 Hz, 8259 on (ps2), first 1 rate 100`:
# the ticks the kernel counted in a second of TSC (QEMU: 99 or 100, by run)
/^\[hold\] clock lapic xapic /s/ rate \(99\|100\)$/ rate N/
