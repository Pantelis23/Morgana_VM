# G815DUMP — a read-only record of the laptop's firmware

`dump.kr` is a UEFI application. It records what the ASUS ROG Strix G18
G815LW's firmware hands a boot loader, so that morgana-x86 `--machine=g815`
can replace its invented values (`docs/g815-provisional.md`) with the laptop's
own. **Fable reviews it before it goes on a stick** (the standing rule).

## What it reads

| File | What it holds |
|---|---|
| `entry.txt` | CR0, CR3, CR4, EFER, rsp and the System Table's address, as the firmware entered it |
| `cfg.txt` | the EFI configuration table: each GUID and pointer |
| `rsdp.bin`, `xsdt.bin` | the RSDP and the XSDT |
| `acpi-SIG-N.bin` | FACP, APIC, HPET, DMAR, MCFG, every SSDT, and the FADT's DSDT and FACS. No other table: MSDM holds the Windows licence key |
| `pci-BB-DD-F.bin` | every present function's 4 KiB configuration space, read through ECAM (memory reads of MCFG's window). Never through 0xCF8, which is an I/O write, and never behind a BAR |
| `mmap.bin`, `mmap.txt` | GetMemoryMap, raw and one line per descriptor |
| `cpuid.txt` | every CPUID leaf |
| `msr.txt` | APIC_BASE, PAT, the MTRRs, ARCH_CAPABILITIES and XAPIC_DISABLE_STATUS: only MSRs the boot reports show the laptop has, each read only when CPUID enumerates it |
| `apic.txt` | the x2APIC's registers, read only |
| `gop.txt` | GOP's current mode and every mode QueryMode lists |
| `XHCI8014.BIN`, `xhci8014.txt` | **The user's one exception to "never behind a BAR" (2026-11-13).** The PCH xHCI's (8086:7f6e at 80:14.0) capability registers (offset 0 to CAPLENGTH) and every extended capability up to its next pointer: the Supported Protocols with their PSI dwords, USB Legacy Support's two dwords, and the vendor capabilities. Reads only, through `xhci_cap_read`, which refuses any offset outside those extents: no operational, runtime or doorbell register. Stored as (offset, value) dword pairs, and one line each |
| `HIDRD0.BIN`, `HIDRD1.BIN`, `usb.txt` | The keyboard's (0b05:19b6) two HID report descriptors, through the firmware's EFI_USB_IO_PROTOCOL: the device and interface descriptors the firmware already holds, and GET_DESCRIPTOR requests on EP0 only (standard 0x80 for the configuration, class 0x81 for the report descriptors), through `usb_getdesc`, which refuses any other request. Never a port reset, never a SET request, never another endpoint |

## What it never does

It never:
- writes an I/O port;
- writes an MSR;
- calls a Runtime Service (SetVariable among them);
- reads behind a BAR, except 80:14.0's capability space (above);
- sends a USB request other than GET_DESCRIPTOR, or calls any USB I/O member but the device and interface descriptors and UsbControlTransfer (UsbPortReset never);
- touches a network device;
- calls ExitBootServices.

Its only writes are its own files in `\G815DUMP\` on the stick it was loaded from. It reports progress through ConOut (the laptop has no legacy COM1). When done, it waits 3 s and returns to the firmware.

`scripts/g815-dump-check.sh` holds the source to this list: the BAR is read only inside `xhci_cap_read`, which must keep its bound; UsbControlTransfer is called only from `usb_getdesc`, which must keep its GET_DESCRIPTOR guard; no USB I/O member but those three is reached. test.sh runs the app under `--machine=g815` with `--devlog`, and requires these:
- no read behind a BAR but 80:14.0's capability registers (below 0x80) and extended capabilities (0x8000 on);
- `XHCI8014.BIN` holding the registers g815 models for 80:14.0, and the HID report descriptors at their lengths (the firmware model's EFI_USB_IO answers GET_DESCRIPTOR only: anything else is a named stop);
- its ACPI files byte-equal to the laptop's tables;
- its CPUID and MTRRs as g815 serves them.

## On the stick: a second partition, never a boot variable

Making a firmware boot entry (`Boot####`, efibootmgr or the firmware setup) WRITES A UEFI VARIABLE. That is exactly what the read-only condition forbids. So the app is not registered anywhere. It goes on a second FAT32 partition of the same stick, as that partition's own default loader:

1. **Partition 1** (ESP, first): ApexRift as `tools/make-usb.sh` makes it, its `\EFI\BOOT\BOOTX64.EFI` unchanged. This stays the stick's default boot.
2. **Partition 2**: a small FAT32 partition (32 MiB is plenty), volume label `G815DUMP`, ESP type, holding only `\EFI\BOOT\BOOTX64.EFI` = this app.

   Build it:

   ```
   krc --asm-strict --arch=x86_64 --target=none --emit=uefi tools/g815-dump/dump.kr -o BOOTX64.EFI
   ```

At the laptop, press F8 for the firmware's one-time boot menu. It lists each FAT partition's removable-media loader on its own line (the second labelled from partition 2). Choosing it once writes nothing to NVRAM: it is a one-time choice, not a boot-order change. Booting without F8 boots partition 1, ApexRift, as always.

The app writes `\G815DUMP\` on partition 2, its own volume, and returns to the menu after 3 s. The run leaves:
- partition 1 untouched;
- no variable written;
- no device programmed.

## Before anything from it is committed

`scripts/g815-import-dump.sh DUMPDIR` copies a dump into `tests/fixtures/g815/dump/`, after two screens:

- **PCI serial numbers are blanked.** Every PCI Express Device Serial Number capability (extended capability 0x0003) has its 8 serial bytes zeroed in the `pci-*.bin` copies, and the script says how many.
- **Every file is screened for the laptop's identifiers.** The SMBIOS serial numbers and the UUID are read over `ssh laptop` and never leave it: only their SHA-256 digests and lengths cross. The screen runs as ASCII, UTF-16LE and the UUID's raw bytes in both byte orders, and refuses the import if any file contains one.

SMBIOS itself is never read by the app.
