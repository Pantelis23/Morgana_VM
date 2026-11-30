# SPDX-License-Identifier: GPL-3.0-only
$ErrorActionPreference = 'Stop'
$src = @"
using System; using System.Runtime.InteropServices;
public static class FW {
  [DllImport("kernel32.dll")] public static extern uint GetSystemFirmwareTable(uint p, uint id, byte[] b, uint n);
}
"@
Add-Type -TypeDefinition $src
function Get-Table([string]$sig) {
  $id = [BitConverter]::ToUInt32([Text.Encoding]::ASCII.GetBytes($sig), 0)
  $n = [FW]::GetSystemFirmwareTable(0x41435049, $id, $null, 0)
  if ($n -eq 0) { return $null }
  $b = New-Object byte[] $n
  [void][FW]::GetSystemFirmwareTable(0x41435049, $id, $b, $n)
  return ,$b
}
# The identifiers never leave this process: only whether a table contains one.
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
function Has-Id([byte[]]$b) {
  foreach ($p in $ids) {
    $n = $p.Length
    for ($i = 0; $i -le $b.Length - $n; $i++) {
      if ($b[$i] -ne $p[0]) { continue }
      $ok = $true
      for ($j = 1; $j -lt $n; $j++) { if ($b[$i + $j] -ne $p[$j]) { $ok = $false; break } }
      if ($ok) { return $true }
    }
  }
  return $false
}
"IDS " + $ids.Count
"BIOS " + $bios.SMBIOSBIOSVersion + " " + $bios.ReleaseDate.ToString('yyyy-MM-dd')
foreach ($sig in @('FACP','APIC','HPET','DMAR','MCFG','DSDT','SSDT')) {
  $b = Get-Table $sig
  if ($b -eq $null) { "MISSING $sig"; continue }
  if (Has-Id $b) { "REFUSED $sig contains an identifier"; continue }
  "TABLE $sig " + $b.Length + " " + [Convert]::ToBase64String($b)
}
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'PCI\*' } | ForEach-Object {
  $loc = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName DEVPKEY_Device_LocationInfo -ErrorAction SilentlyContinue).Data
  $hw = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName DEVPKEY_Device_HardwareIds -ErrorAction SilentlyContinue).Data
  "PNP|" + $loc + "|" + ($hw -join ';') + "|" + $_.FriendlyName
}
"END"
