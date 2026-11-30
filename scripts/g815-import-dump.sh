#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Import a G815DUMP (tools/g815-dump/) into the repository, screened:
#
#   scripts/g815-import-dump.sh DUMPDIR [OUTDIR]   (default tests/fixtures/g815/dump)
#   scripts/g815-import-dump.sh --self-test
#
# 1. PCIe Device Serial Numbers are blanked: every pci-*.bin's extended
#    capability 0x0003 has its 8 serial bytes zeroed in the copy (the count is
#    printed, for the commit message).
# 2. Every file is screened for the laptop's identifiers -- the SMBIOS serial
#    numbers and the system UUID -- which are read over `ssh laptop` and NEVER
#    leave it: the laptop sends only each pattern's length and SHA-256 (as
#    ASCII, UTF-16LE, and the UUID's raw bytes in both byte orders), and every
#    window of that length in every file is hashed here. A hit refuses the
#    whole import (exit 1, naming the file and offset). Zero patterns from the
#    laptop is a refusal too: a screen against nothing proves nothing.
#
# --self-test runs both halves on synthetic files with made-up identifiers,
# no laptop. Exit 0 imported (or self-test passed); 1 refused; 2 usage.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" = --self-test ]; then exec python3 -I "$DIR/scripts/g815-import-dump.py" --self-test; fi
SRC="${1:-}"
OUT="${2:-$DIR/tests/fixtures/g815/dump}"
[ -n "$SRC" ] && [ -d "$SRC" ] || { echo "usage: $0 DUMPDIR [OUTDIR] | --self-test" >&2; exit 2; }
ENC="$(iconv -f utf-8 -t utf-16le <<'PS1' | base64 -w0
$ids = @()
$bios = Get-CimInstance Win32_BIOS
$prod = Get-CimInstance Win32_ComputerSystemProduct
$board = Get-CimInstance Win32_BaseBoard
foreach ($s in @($bios.SerialNumber, $prod.IdentifyingNumber, $board.SerialNumber, $prod.UUID)) {
  if ($s -and $s.Trim().Length -ge 4) {
    $t = $s.Trim()
    $ids += ,([Text.Encoding]::ASCII.GetBytes($t))
    $ids += ,([Text.Encoding]::Unicode.GetBytes($t))
  }
}
if ($prod.UUID) {
  $g = [Guid]::Parse($prod.UUID)
  $ids += ,($g.ToByteArray())
  $hex = $prod.UUID -replace '-', ''
  $raw = New-Object byte[] 16
  for ($i = 0; $i -lt 16; $i++) { $raw[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16) }
  $ids += ,$raw
}
$sha = [Security.Cryptography.SHA256]::Create()
foreach ($p in $ids) { "ID " + $p.Length + " " + (($sha.ComputeHash($p) | ForEach-Object { $_.ToString("x2") }) -join "") }
"END"
PS1
)"
DIGESTS="$(timeout 120 ssh -o BatchMode=yes laptop "powershell -NoProfile -NonInteractive -EncodedCommand $ENC" 2>/dev/null | tr -d '\r' | grep '^ID ')"
[ -n "$DIGESTS" ] || { echo "g815-import-dump: no identifier digests from the laptop (ssh laptop failed, or none found): refusing to import unscreened" >&2; exit 1; }
DIGESTS="$DIGESTS" exec python3 -I "$DIR/scripts/g815-import-dump.py" "$SRC" "$OUT"
