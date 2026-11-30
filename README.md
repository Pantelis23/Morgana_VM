# Morgana_VM

Two machine emulators written in [KernRift](https://github.com/Heniokhos-Systems/KernRift),
each held to one standard: run the same guest as QEMU and print the **same
transcript, byte for byte**.

## What it is, and what it is not

**Morgana is a test instrument for the [ApexRift](https://github.com/Pantelis23/ApexRift)
kernel, not a general-purpose emulator, and not an alternative to QEMU.**

It exists so that an ApexRift build can be run, compared and checked before it
goes onto real hardware. It is used to:

- boot ApexRift kernels and test guests, and compare their transcripts with
  QEMU's byte for byte;
- stand in for the two physical machines ApexRift targets (the author's ASUS ROG
  Strix G18 G815LW laptop, `--machine=g815`, and a Redmi Note 8 Pro,
  `--machine=begonia`), modelled from their own boot reports and registers, so a
  kernel that would hang or misbehave on them is caught first;
- preflight a phone kernel (`--preflight`), on the desktop or as an ARX on the
  phone itself.

What that means if you are looking for an emulator:

- **It models only what ApexRift uses.** Its machines are QEMU's `virt` and
  `q35` (with OVMF's UEFI interface, emulated rather than run) as ApexRift's
  tests configure them, plus the two physical profiles. The devices are the ones
  ApexRift's drivers touch. Anything else is not there.
- **It stops rather than guesses.** An unknown instruction or an unmodelled
  device access ends the run with a named reason. That is the point for a test
  instrument, and it means a general guest (Linux, a BIOS, another OS) will not
  get far.
- **It is an interpreter, and slow.** On a desktop, the phone kernel's 551 M
  instructions to its shell take about a minute; on the phone, 19 minutes. One
  core, no display window, no JIT.
- **QEMU stays the reference.** Morgana is checked against QEMU, not instead of
  it: every comparison in `./test.sh` needs `qemu-system-x86_64` or
  `qemu-system-aarch64`.

That may change as it grows, but today use QEMU for anything that is not
ApexRift.

## The two machines

- **`morgana-x86`** (`src/morgana-x86.kr`) — an x86_64 machine. It runs flat
  images from their first instruction (krc's 32-bit boot stub, the long-mode
  switch, then 64-bit code) and boots the real ApexRift kernel identically to
  QEMU. It has ring 0/3 privilege with both `int 0x80` and `SYSCALL`/`SYSRET`, a
  16550 UART, CMOS, the 8259 PIC and 8254 PIT with interrupt delivery, a local
  APIC (xAPIC, and x2APIC with `--x2apic`) with its timer, QEMU's ACPI tables and
  PM timer, VGA text, an e1000 (`--nic`) or the laptop's Realtek RTL8125
  (`--rtl8125`) on a wire that is the built-in gateway, a UDP link in QEMU's
  `-netdev dgram` format, or a host tap (`--net`), a file-backed virtio-blk disk
  (`--disk`), QEMU's ramfb over fw_cfg DMA (`--fb`), and an IA32_PAT MSR. With
  `--uefi=ESPDIR` it boots a UEFI application (`EFI/BOOT/BOOTX64.EFI` from a
  host directory) on a model of QEMU's q35 machine as OVMF hands it over:
  firmware tables and services emulated, not run, and the real ApexRift
  `BOOTX64.EFI` boots identically to QEMU+OVMF. `--machine=g815` makes that
  machine the author's ASUS ROG Strix G18 G815LW laptop instead, from its boot
  reports and its own firmware tables: ApexRift's `+diag` kernel writes the
  laptop's boot report there line for line, outside a declared list.
- **`morgana-a64`** (`src/morgana-a64.kr`) — an AArch64 machine: stage-1
  translation (TTBR0/TTBR1), EL0/EL1 with SVC, a GICv3 and the generic timer, the
  acquire/release and exclusive families, a generated device tree, and a second
  machine profile `--machine=begonia` (a Redmi Note 8 Pro's memory window, clock
  and SoC blocks). It is byte-identical to QEMU on every fixture it is gated on.
  `--devlog` names every device decision, and `--until-hlog` says whether a guest
  actually got to the point it was booting towards. Guest RAM is materialised in
  64 KiB chunks on first write (`--ram-cap=` bounds it), and `--preflight` is
  ApexRift's Stage-0 kernel check with its parameters fixed and an FNV-keyed
  verdict -- built as an ApexRift ARX (`scripts/a64-preflight-arx.sh`), it is
  the check the phone can run on a kernel before it `kexec`s it.

The name comes from *Fata Morgana*. Both were written inside the
[ApexRift](https://github.com/Pantelis23/ApexRift) kernel tree as `tools/x86emu.kr`
and `tools/a64emu.kr` and moved here with their history. Read
[`docs/EMULATOR.md`](docs/EMULATOR.md) for what each one models and why, what
each fixture exists to catch, and the bugs the comparisons found.

**The discipline both share:** an unknown instruction or an unmodelled device
access **stops the machine and says so**. It is never skipped or guessed at. The
guest's output goes to stdout, and the emulator's own reporting goes to stderr,
so turning a diagnostic on never changes what is compared.

## Layout

```
src/morgana-x86.kr      the x86_64 machine
src/morgana-a64.kr      the AArch64 machine
src/morgana-uefi.kr     the UEFI firmware morgana-x86 --uefi plays
src/morgana-q35.kr      q35 + OVMF's tables, PCI headers and memory map, as
                        measured (generated by scripts/q35-tables.sh)
src/morgana-q35-gop.kr  the same with a display (-vga std; --gop)
src/morgana-g815.kr     --machine=g815: the laptop, as its reports show it
src/morgana-g815-pci.kr (its ACPI tables are loaded at run time: --g815-acpi=)
                        its firmware tables and PCI view (generated by
                        scripts/g815-tables.sh and scripts/g815-pci.sh)
src/morgana-xhci.kr     the xHCI: QEMU's qemu-xhci (--xhci) and the laptop's three
src/morgana-usb.kr      the USB devices behind its ports (keyboards, camera, Bluetooth)
docs/g815-provisional.md every g815 value no measurement supports
scripts/xhci-vs-qemu.sh the reference xHCI driver under QEMU and morgana-x86, typed at
src/hostsys.kr          Linux syscalls morgana-x86 uses (from ApexRift's tools/)
scripts/x86-vs-qemu.sh  boot one x86_64 image under both, diff the transcripts
scripts/a64-vs-qemu.sh  the same for one arm64 fixture or Image
scripts/uefi-vs-ovmf.sh run one UEFI app or ESP under QEMU q35 + OVMF and
                        under morgana-x86 --uefi, diff the transcripts
scripts/q35-tables.sh   regenerate src/morgana-q35.kr (or, --vga std, the
                        display's set) from a measurement
scripts/fb-compare.py   two framebuffers compared pixel for pixel outside a
                        mask (scripts/x86-desk-mask.txt), with a self-test
scripts/x86-clock-mask.sed
                        the measured numbers on ApexRift's [clock] line,
                        masked for the APIC and UEFI comparisons
scripts/mutate-a64-dtb.sh, scripts/mutate-a64-machine.sh, scripts/mutate-x86.sh
                        mutation campaigns proving the rows can fail
tests/fixtures/         guest witnesses (KernRift, freestanding)
tests/guest/arm64/      the arm64 vector/MMU helpers those witnesses import
                        (copied from ApexRift's arch/arm64)
ci/KERNRIFT_PIN         the KernRift commit this is built and tested with
ci/bootstrap-krc.sh     builds that compiler into ci/.krc (gitignored)
ci/krc-provenance.sh    prints which compiler a run used
test.sh                 the gate
docs/EMULATOR.md        design notes
```

## Building

You need Linux x86_64, `git`, `make` and `curl` to bootstrap the compiler.

```sh
ci/bootstrap-krc.sh          # seed release -> pinned source -> fixed point, into ci/.krc
# from a local KernRift checkout instead (a pin not yet pushed):
#   KRC_REPO=../KernRift ci/bootstrap-krc.sh
KRC=ci/.krc/kernrift/build/krc2
$KRC --asm-strict --arch=x86_64 --target=linux --emit=elfexe src/morgana-x86.kr -o morgana-x86
$KRC --asm-strict --arch=x86_64 --target=linux --emit=elfexe src/morgana-a64.kr -o morgana-a64
```

Both emulators are Linux x86_64 host programs. The sources import KernRift's std
from `ci/.krc/kernrift/std/`, so that directory has to exist. If you already have
a built KernRift checkout at the same commit, `cp -rL` it into `ci/.krc/kernrift`
instead of bootstrapping, but don't symlink it. `KRC=/path/to/krc2` overrides the
compiler for the scripts and `test.sh`. `KRC_LOCAL=1` uses a sibling
`../KernRift/build/krc2`. Either way, `ci/krc-provenance.sh` reports which
compiler was used.

## Running

```sh
# x86_64: image, load address, step budget
./morgana-x86 [--devlog] [--trace] [--no-apic] [--x2apic] [--nic | --rtl8125]
              [--net=gateway|udp:LPORT:RHOST:RPORT|tap:NAME] [--disk FILE] \
              [--fb DUMP] [--screen] [--vga DUMP] [--xhci] [--usb-keys=FILE] \
              <image> [0x400000] [max-steps]
./morgana-x86 [--devlog] [--trace] ... --uefi=ESPDIR [max-steps]   # boots ESPDIR/EFI/BOOT/BOOTX64.EFI
              [--gop] [--until-serial=TEXT] [--fb DUMP]            # a display; stop at a line; dump it
              [--machine=g815] [--fb-sweeps]                       # the laptop instead of q35 + OVMF; time frames
              [--xhci-ebs=halted|running] [--xhci-bmecut=hse|quiet] [--xhci-variant=NAME]   # the laptop's xHCIs

# arm64: image, load address, step budget
./morgana-a64 [--devlog] [--machine=virt|begonia] [--until-hlog=TAG] [--ram-cap=MiB] \
              <image> [0x40200000] [max-steps]
./morgana-a64 --preflight          # Stage 0 on ./staged.img; verdict last on stderr; 0 pass, 1 fail
scripts/a64-preflight-arx.sh preflight.arx   # the same, as an ApexRift arm64 ARX
```

stdin is the guest's serial input. For example, to drive an ApexRift kernel
through a shell session:

```sh
printf 'uname\nmem\npoweroff\n' | ./morgana-x86 /path/to/apexrift.img 0x400000 300000000
```

To compare against QEMU directly:

```sh
printf 'uname\npoweroff\n' | scripts/x86-vs-qemu.sh /path/to/apexrift.img
APEX_XVQ_DISK_MB=16 scripts/x86-vs-qemu.sh /path/to/apexrift.img < session.txt   # with a virtio disk
scripts/a64-vs-qemu.sh tests/fixtures/a64_mmu_l3_witness.kr
scripts/a64-vs-qemu.sh /path/to/some/arm64/Image
```

Under `--uefi` the machine is instead QEMU's `-M q35 -m 4096 -nic none -vga
none` with OVMF (2 GiB below the 32-bit hole, 2 GiB above 4 GiB), and the
application is entered as OVMF enters it; `scripts/uefi-vs-ovmf.sh` compares
the two. The firmware data and the memory map are OVMF's as measured for one
fixed ESP, ApexRift's `BOOTX64.EFI` alone; another ESP boots, but its memory
figures may differ from OVMF's (docs/EMULATOR.md, "Booting UEFI").

The x86_64 machine is QEMU's `-m 512 -nic none`, default `qemu64` CPU, local APIC
included. `--no-apic` gives QEMU's `-cpu qemu64,-apic` instead (the PIT path), and
`--x2apic` offers x2APIC as KVM's `qemu64` does. With an APIC, ApexRift's kernel
prints two clock rates it measured, and QEMU's change on every run, so
`x86-vs-qemu.sh` masks exactly those two numbers in both transcripts
(`scripts/x86-clock-mask.sed`); `MORGANA_NO_APIC=1` compares the PIT path
unmasked. The arm64 machine is `-M virt,gic-version=3 -cpu cortex-a72 -m 512`. QEMU's loader
puts an arm64 Image at `0x40200000`, so that's the address to load it at here.

## Testing

```sh
./test.sh
```

It needs `qemu-system-x86_64`, `qemu-system-aarch64` and `qemu-img` on PATH,
plus the compiler in `ci/.krc`. With nothing else it runs:

- both emulators and every fixture build;
- morgana-x86 against QEMU on the UART, timer-interrupt, ramfb, local APIC and
  ACPI/PM-timer witnesses, plus the discipline rows: an unknown opcode stops the
  run and is named, and `--devlog` and `--trace` leave the guest transcript
  untouched;
- morgana-x86 `--uefi` against QEMU q35 + OVMF on five UEFI witness apps (the
  tables, the q35 platform, the memory services, files on the ESP and Stall),
  and the firmware's refusals, each a named stop. These need the `ovmf` package
  and `mtools` (the ESP is a FAT image) and SKIP without them;
- morgana-x86 `--x2apic` against QEMU on KVM (`-accel kvm -cpu qemu64,+x2apic`)
  on the x2APIC witness, and the eleven x2APIC rules the SDM answers with #GP
  (KVM confirms ten). These need a usable `/dev/kvm` and SKIP without one;
- morgana-x86 `--machine=g815`: the boot-5 kernel's `+diag` REPORT.TXT against
  the laptop's boot 5, line for line outside `scripts/g815-report-exceptions.txt`,
  its hold against boot 4's photo, the laptop's CPU, clocks and refusals
  (`MORGANA_G815_ACPI`, the laptop's ACPI tables, for every row that boots
  it; `MORGANA_G815_APEX`, the source tree of the kernel boot 5 ran, for the
  kernel rows; `MORGANA_G815_PREWC`, the tree from before its WC framebuffer
  mapping, for the slow-screen row; `MORGANA_G815_NEW`, a newer tree, held to
  the lines both print);
- morgana-x86 `--xhci`: the reference xHCI driver against QEMU's qemu-xhci and
  usb-kbd, typed at through QMP, line for line outside 11 declared pre-reset
  lines; the model's strict catalogue; under `--machine=g815` the laptop's
  80:14.0 against boot 5, the handoff, scratchpad, context-size, MPS0,
  low-speed, PSI and STALL paths, and a broken driver failing on each;
- morgana-a64 against QEMU on `a64_smoke`, the vector, MMU (EL1, L3, TTBR1),
  EL0 and atomics witnesses, and on accesses across a 64 KiB chunk boundary;
- the `--machine=begonia` profile rows that don't need a handset image, the
  guest-memory cap and the heartbeat among them;
- `--preflight`'s verdicts and exit statuses on fixtures (an unmodelled write,
  the cap, no image, an empty one, an extra argument), and the ARX build: an
  arm64 ARX under 16 MiB, a changed shim refused.

The rest compare against guests this repository doesn't contain. Each of these
rows prints `SKIP` until you supply its input:

| variable | what it is | rows it enables |
|---|---|---|
| `MORGANA_X86_KERNEL` | an ApexRift x86_64 `apexrift.img` (multiboot, load 0x400000) | whole-session byte identity with the APIC (two measured rates masked) and without it (unmasked), the measured rates at 1 GHz, `clockstray`, ring 3 by both doors and the `#GP` refusal, uptime determinism, e1000 arp/ping through the gateway and over a UDP link to a QEMU running the same kernel, VGA text screen, virtio-blk session and persistence |
| `MORGANA_TAP` | a tap you own whose host side is 10.0.2.2/24 (`ip tuntap add dev mtap0 mode tap user $USER`, then the address, as root, once) | the kernel's arp/ping answered by the host itself (needs `MORGANA_X86_KERNEL` too) |
| `MORGANA_X86_UEFI` | an ESP directory holding ApexRift's plain `EFI/BOOT/BOOTX64.EFI` alone (`krc --emit=uefi` from a d0 `git archive`, stamped) | its whole session under `--uefi` against QEMU q35 + OVMF (three measured clock numbers masked), and its clock figures at 1 GHz |
| `MORGANA_X86_UEFI_DIAG` | the same ESP with the kernel stamped `+diagq` (the gate's quick `+diag`) | its firmware screen, `[hold]` lines, session and `REPORT.TXT` under `--uefi` against QEMU q35 + OVMF, measured numbers masked; a second boot rewriting the report |
| `MORGANA_X86_UEFI_GOP` | the plain ESP again (the size the display's map was measured for) | with a display (`--gop` against `-vga std`): the serial transcript to the first desktop frame, and that frame pixel for pixel, four measured values masked |
| `MORGANA_APEXRIFT` | an ApexRift checkout | `a64_pwrap`/`a64_timer`/`a64_spin`/`a64_sched` witnesses and `tests/arm64_preempt.kr` against QEMU, the `--devlog` rows, and the pinned ARX shim against ApexRift's. Compiled from that tree, nothing written there |
| `MORGANA_BEGONIA_IMAGE` | ApexRift's `build-phone/Image` | the begonia per-block rows (PMIC, i2c, watchdog, touch, USB, GIC), `--until-hlog` to `KX SHELL` within the 192 MiB cap, and `--preflight`'s pass on it and fail on it cut to 1,500,000 bytes |

```sh
MORGANA_X86_KERNEL=~/ApexRift/apexrift.img MORGANA_APEXRIFT=~/ApexRift ./test.sh
```

The kernel rows assert things about ApexRift's own shell, such as the `ring3test`
and `ring3fast` commands and `write`/`cat` on its filesystem. Point them at an
ApexRift image, not at an arbitrary kernel.

The a64 mutation campaigns edit `src/morgana-a64.kr` in place, then restore it
(X1 in `scripts/mutate-a64-machine.sh` edits `scripts/a64-preflight-arx.sh`
too, and its exit trap restores that as well).
They refuse to start if it has uncommitted changes. `scripts/mutate-x86.sh`
runs each mutant through the whole gate in a scratch copy of HEAD and never
edits the working tree; it wants `MORGANA_X86_KERNEL` set to a kernel with
ApexRift's LAPIC clock. `scripts/mutate-a64-dtb.sh` needs
`MORGANA_APEXRIFT` (or `MORGANA_A64_PREEMPT`). `scripts/mutate-a64-machine.sh`
needs `MORGANA_BEGONIA_IMAGE`, or `MUTATE_NO_IMAGE=1` to run only the mutants
that need no image.

## Licence

GPL-3.0-only: the full text is in `LICENSE`, and every source file and script
says so at its top (`SPDX-License-Identifier: GPL-3.0-only`, after the
`#!` line in a script that has one).

The KernRift compiler and standard library this tree is built with are
Apache-2.0, fetched at build time and not part of the repository; see
`NOTICE`. So are the laptop profile's ACPI tables, which are ASUS's firmware:
`scripts/g815-fetch.sh` reads them from the laptop, and `--machine=g815` loads
them with `--g815-acpi=`.

Commit ids of ApexRift that older notes cited are left out: ApexRift's public
history starts afresh, so they would point nowhere.
