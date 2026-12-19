# allow-uiaaccess.ps1 - set / restore EnableSecureUIAPaths (administrator required).
#
#   Set 0 (needed by the Skydive D: fix):
#       powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\allow-uiaaccess.ps1
#   Restore the original value (default 1, or whatever was recorded before the first run):
#       powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\allow-uiaaccess.ps1 -Revert
#
# The original value is recorded once in %ProgramData%\SkydiveFix\EnableSecureUIAPaths.original.txt.
# Security note: 0 disables the "UIAccess binaries must live in a secure path" check machine-wide.

param([switch]$Revert)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-IsAdmin)) {
    Write-Host '[!] This script must run as administrator.'
    exit 1
}

$regPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$regName = 'EnableSecureUIAPaths'
$store   = Join-Path $env:ProgramData 'SkydiveFix'
$marker  = Join-Path $store 'EnableSecureUIAPaths.original.txt'

$cur = $null
$rp = Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
if ($rp) { $cur = $rp.$regName }

if ($Revert) {
    $val = 1
    $remove = $false
    if (Test-Path -LiteralPath $marker) {
        $t = (Get-Content -LiteralPath $marker -Raw).Trim()
        if ($t -eq 'absent') { $remove = $true }
        elseif ($t -match '^\d+$') { $val = [int]$t }
    }
    if ($remove) {
        Remove-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
        Write-Host '[+] Restored: EnableSecureUIAPaths removed (it was absent originally).'
    } else {
        New-ItemProperty -Path $regPath -Name $regName -Value $val -PropertyType DWord -Force | Out-Null
        Write-Host "[+] Restored: EnableSecureUIAPaths = $val"
    }
    Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
    exit 0
}

New-Item -ItemType Directory -Path $store -Force | Out-Null
if (-not (Test-Path -LiteralPath $marker)) {
    $origText = if ($null -eq $cur) { 'absent' } else { "$cur" }
    Set-Content -LiteralPath $marker -Value $origText -Encoding ASCII
}
New-ItemProperty -Path $regPath -Name $regName -Value 0 -PropertyType DWord -Force | Out-Null
Write-Host '[+] EnableSecureUIAPaths = 0 (original value recorded for -Revert).'
exit 0
