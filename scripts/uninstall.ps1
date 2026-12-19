<#
.SYNOPSIS
    Undo everything install.ps1 did.

.DESCRIPTION
    1. Restores chatgpt-desktop.exe AppExecLink alias target to the nominal package path
       (InstallLocation\app\ChatGPT.exe, i.e. the C:\Program Files\WindowsApps\... form).
    2. Removes the Startup auto-repair VBS, the desktop shortcut and %LOCALAPPDATA%\SkydiveFix.
    3. Restores EnableSecureUIAPaths to its recorded original value (default 1) - needs UAC,
       skip with -KeepRegistry.

    Preview:  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1 -WhatIf
    Run:      powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$PackageName = 'OpenAI.Codex',
    [string]$AliasFileName = 'chatgpt-desktop.exe',
    [string]$AppEntryId = 'App',
    [string]$RelativeExe = 'app\ChatGPT.exe',
    [string]$ShortcutName = 'Codex (Skydive修复).lnk',
    [switch]$KeepRegistry,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
# Keep -WhatIf for our own ShouldProcess calls only; do not forward it to read-only Appx cmdlets.
$WhatIfPreference = $false
. (Join-Path $PSScriptRoot 'common.ps1')

$installDir = Join-Path $env:LOCALAPPDATA 'SkydiveFix'
$regPath    = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$regName    = 'EnableSecureUIAPaths'

Write-Host '=== Skydive D: drive fix - uninstall ==='

# --- 1. restore alias to the nominal path ------------------------------------
$pkg = Get-CodexPackage -PackageName $PackageName
if ($pkg) {
    $paths = Get-RealExePath -Package $pkg -RelativeExe $RelativeExe
    if ($paths -and ($paths.Real -ine $paths.Nominal)) {
        $alias = Get-AliasPath -Package $pkg -AliasFileName $AliasFileName
        if (Test-Path -LiteralPath $alias) {
            $applink = Join-Path $installDir 'applink.exe'
            if (-not (Test-Path -LiteralPath $applink)) {
                $tmp = Join-Path $env:TEMP 'SkydiveFix-uninstall'
                New-Item -ItemType Directory -Path $tmp -Force | Out-Null
                Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\applink.cs') -Destination (Join-Path $tmp 'applink.cs') -Force
                $applink = Get-ApplinkExe -ToolsDir $tmp
            }
            $cur = Get-AliasTarget -ApplinkExe $applink -AliasPath $alias
            if ($cur -ieq $paths.Nominal) {
                Write-Host '[=] Alias already points to the nominal path.'
            } elseif ($PSCmdlet.ShouldProcess($alias, "Restore AppExecLink target -> $($paths.Nominal)")) {
                Remove-Item -LiteralPath $alias -Force
                [IO.File]::WriteAllBytes($alias, [byte[]]@())
                & $applink rawset $alias $pkg.PackageFamilyName "$($pkg.PackageFamilyName)!$AppEntryId" $paths.Nominal | Out-Null
                $t = Get-AliasTarget -ApplinkExe $applink -AliasPath $alias
                if ($t -ieq $paths.Nominal) { Write-Host "[+] Alias restored -> $t" }
                else { Write-Host "[!] Alias restore verification: target is '$t' (expected '$($paths.Nominal)')" }
            }
        } else {
            Write-Host "[i] Alias not present, nothing to restore: $alias"
        }
    } else {
        Write-Host '[i] Package is on the system volume - no alias patch to undo.'
    }
} else {
    Write-Host "[i] Package '$PackageName' not found - skipping alias restore."
}

# --- 2. remove persistence / helper files ------------------------------------
$vbs = Join-Path ([Environment]::GetFolderPath('Startup')) 'SkydiveAliasFix.vbs'
if (Test-Path -LiteralPath $vbs) {
    if ($PSCmdlet.ShouldProcess($vbs, 'Remove startup auto-repair')) { Remove-Item -LiteralPath $vbs -Force; Write-Host "[+] Removed $vbs" }
}
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) $ShortcutName
if (Test-Path -LiteralPath $lnk) {
    if ($PSCmdlet.ShouldProcess($lnk, 'Remove desktop shortcut')) { Remove-Item -LiteralPath $lnk -Force; Write-Host "[+] Removed $lnk" }
}
if (Test-Path -LiteralPath $installDir) {
    if ($PSCmdlet.ShouldProcess($installDir, 'Remove tool / repair directory')) { Remove-Item -LiteralPath $installDir -Recurse -Force; Write-Host "[+] Removed $installDir" }
}

# --- 3. restore EnableSecureUIAPaths -----------------------------------------
if ($KeepRegistry) {
    Write-Host '[i] -KeepRegistry: EnableSecureUIAPaths left as-is.'
} else {
    $rp = Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
    $cur = if ($rp) { $rp.$regName } else { $null }
    if ($cur -ne 0) {
        Write-Host "[i] EnableSecureUIAPaths = '$cur' (not 0) - nothing to restore."
    } else {
        $helper = Join-Path $PSScriptRoot 'allow-uiaaccess.ps1'
        if ($PSCmdlet.ShouldProcess($regName, 'Restore original value (default 1) - needs administrator')) {
            if (Test-IsAdmin) {
                & $helper -Revert
            } elseif (-not $NoElevate) {
                Write-Host '    A UAC prompt will appear (only for this registry value).'
                try {
                    Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$helper`"", '-Revert')
                } catch { Write-Host '[!] Elevation was cancelled or failed.' }
                $rp = Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
                $cur = if ($rp) { $rp.$regName } else { $null }
                if ($cur -eq 0) { Write-Host '[!] EnableSecureUIAPaths is still 0. Run scripts\allow-uiaaccess.ps1 -Revert as administrator.' }
                else { Write-Host "[+] EnableSecureUIAPaths restored to '$cur'." }
            } else {
                Write-Host '[!] Not elevated (-NoElevate): run scripts\allow-uiaaccess.ps1 -Revert as administrator.'
            }
        }
    }
}

Write-Host ''
Write-Host '=== Done. Restart Codex (the normal Start Menu icon works again, as before the fix). ==='
exit 0
