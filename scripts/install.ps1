<#
.SYNOPSIS
    Fix Codex "Skydive" on machines where the OpenAI.Codex MSIX package lives on a
    non-system AppX volume (e.g. D:\WindowsApps).

.DESCRIPTION
    1. Retargets the per-user AppExecLink execution alias (chatgpt-desktop.exe) from the
       nominal C:\Program Files\WindowsApps\<pkg>\app\ChatGPT.exe to the real
       D:\WindowsApps\<pkg>\app\ChatGPT.exe, so the Codex host process gets a D: PEB image path.
    2. Sets HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\EnableSecureUIAPaths = 0
       (one UAC prompt) so the D:-located UIAccess binary Skydive.exe can receive UIAccess.
    3. Installs persistence: %LOCALAPPDATA%\SkydiveFix\ (repair script + tools), a Startup folder
       VBS that re-applies the alias patch at every logon, and a desktop shortcut.

    Run:  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1
    Undo: powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1
#>
[CmdletBinding()]
param(
    [string]$PackageName = 'OpenAI.Codex',
    [string]$AliasFileName = 'chatgpt-desktop.exe',
    [string]$AppEntryId = 'App',
    [string]$RelativeExe = 'app\ChatGPT.exe',
    [string]$ShortcutName = 'Codex (Skydive修复).lnk',
    [switch]$SkipRegistry,
    [switch]$SkipPersistence,
    [switch]$NoShortcut,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$repoRoot   = Split-Path -Parent $PSScriptRoot
$installDir = Join-Path $env:LOCALAPPDATA 'SkydiveFix'
$backupDir  = Join-Path $installDir 'backup'
$regPath    = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$regName    = 'EnableSecureUIAPaths'

function Write-Step([string]$m) { Write-Host "[*] $m" }

Write-Host '=== Skydive D: drive fix - install ==='

# --- 1. locate package and the real (junction-resolved) exe path -----------
$pkg = Get-CodexPackage -PackageName $PackageName
if (-not $pkg) {
    Write-Host "[!] Package '$PackageName' not found. Is the Codex desktop app installed?"
    exit 1
}
$pfn  = $pkg.PackageFamilyName
$full = $pkg.PackageFullName
$paths = Get-RealExePath -Package $pkg -RelativeExe $RelativeExe
Write-Host "    package      : $full"
Write-Host "    install dir  : $($pkg.InstallLocation)"
if (-not $paths) {
    Write-Host "[!] Could not locate / resolve '$RelativeExe' inside the package."
    exit 1
}
Write-Host "    real exe     : $($paths.Real)"
if ($paths.Real -ieq $paths.Nominal) {
    Write-Host '[i] The package is on the system volume (no junction). Nothing to patch - this fix is only needed for packages on another AppX volume (D:\WindowsApps, ...).'
    exit 0
}

# --- 2. patch the AppExecLink alias ------------------------------------------
$alias = Get-AliasPath -Package $pkg -AliasFileName $AliasFileName
if (-not (Test-Path -LiteralPath $alias)) {
    Write-Host "[!] Alias not found: $alias"
    Write-Host '    Start Codex once (or re-register the package) so Windows recreates the alias, then re-run this script.'
    exit 1
}
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\applink.cs') -Destination (Join-Path $installDir 'applink.cs') -Force
$applink = Get-ApplinkExe -ToolsDir $installDir
$curTarget = Get-AliasTarget -ApplinkExe $applink -AliasPath $alias
Write-Host "    alias        : $alias"
Write-Host "    alias target : $curTarget"

if ($curTarget -ieq $paths.Real) {
    Write-Host '[=] Alias already points to the real path. Nothing to change.'
} else {
    Write-Step "Retargeting alias -> $($paths.Real)"
    $rawBak  = Join-Path $backupDir ($AliasFileName + '.reparse.bin')
    $fileBak = Join-Path $backupDir ($AliasFileName + '.orig')
    if (-not (Test-Path -LiteralPath $rawBak)) { & $applink backup $alias $rawBak | Out-Null }
    try {
        if (-not (Test-Path -LiteralPath $fileBak)) { Move-Item -LiteralPath $alias -Destination $fileBak }
        else { Remove-Item -LiteralPath $alias -Force }
        [IO.File]::WriteAllBytes($alias, [byte[]]@())
        $out = (& $applink rawset $alias $pfn "$pfn!$AppEntryId" $paths.Real 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) { throw $out.Trim() }
    } catch {
        Write-Host "[!] Failed to patch the alias: $($_.Exception.Message)"
        try {
            if (Test-Path -LiteralPath $alias) { Remove-Item -LiteralPath $alias -Force }
            [IO.File]::WriteAllBytes($alias, [byte[]]@())
            if (Test-Path -LiteralPath $rawBak) { & $applink rawfile $alias $rawBak | Out-Null }
            Write-Host '[i] Original alias restored from backup.'
        } catch { Write-Host '[!] Could not restore the alias automatically. Re-register the package to regenerate it.' }
        exit 1
    }
    $newTarget = Get-AliasTarget -ApplinkExe $applink -AliasPath $alias
    if ($newTarget -ine $paths.Real) { Write-Host "[!] Verification failed, alias target is: $newTarget"; exit 1 }
    Write-Host "[+] Alias retargeted: $newTarget"
}

# --- 3. EnableSecureUIAPaths = 0 (admin) -------------------------------------
if ($SkipRegistry) {
    Write-Host '[i] -SkipRegistry: registry not checked.'
} else {
    $cur = $null
    $rp = Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
    if ($rp) { $cur = $rp.$regName }
    if ($cur -eq 0) {
        Write-Host '[=] EnableSecureUIAPaths is already 0.'
    } else {
        Write-Step "EnableSecureUIAPaths = '$cur' -> needs 0 (the UIAccess binary lives on D:)"
        $helper = Join-Path $PSScriptRoot 'allow-uiaaccess.ps1'
        if (Test-IsAdmin) {
            & $helper
        } elseif (-not $NoElevate) {
            Write-Host '    A UAC prompt will appear (only for this registry value).'
            try {
                Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$helper`"")
            } catch { Write-Host '[!] Elevation was cancelled or failed.' }
        }
        $rp = Get-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue
        $cur = if ($rp) { $rp.$regName } else { $null }
        if ($cur -eq 0) { Write-Host '[+] EnableSecureUIAPaths = 0' }
        else { Write-Host "[!] EnableSecureUIAPaths is still '$cur'. Run scripts\allow-uiaaccess.ps1 as administrator, then re-run install.ps1." }
    }
}

# --- 4. persistence: repair script, Startup VBS, desktop shortcut ------------
if ($SkipPersistence) {
    Write-Host '[i] -SkipPersistence: startup auto-repair not installed.'
} else {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'common.ps1')      -Destination (Join-Path $installDir 'common.ps1')      -Force
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fix-alias.ps1')   -Destination (Join-Path $installDir 'fix-alias.ps1')   -Force
    $startup = [Environment]::GetFolderPath('Startup')
    $vbsPath = Join-Path $startup 'SkydiveAliasFix.vbs'
    $fixScript = Join-Path $installDir 'fix-alias.ps1'
    $vbs = @'
Set sh = CreateObject("WScript.Shell")
sh.Run "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""{0}""", 0, False
'@ -f $fixScript
    Set-Content -LiteralPath $vbsPath -Value $vbs -Encoding Unicode
    Write-Host "[+] Startup auto-repair installed: $vbsPath"

    if (-not $NoShortcut) {
        $desktop = [Environment]::GetFolderPath('Desktop')
        $lnkPath = Join-Path $desktop $ShortcutName
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut($lnkPath)
        $lnk.TargetPath = $alias
        $lnk.Description = 'Launch Codex through the D:-retargeted AppExecLink alias (needed for Skydive)'
        $lnk.Save()
        Write-Host "[+] Desktop shortcut: $lnkPath"
    }
}

Write-Host ''
Write-Host '=== Done. Next steps ==='
Write-Host '  1. Fully quit Codex (tray icon -> Quit; no ChatGPT.exe left in Task Manager).'
Write-Host "  2. Start Codex from the desktop shortcut '$ShortcutName' (or run the alias exe directly)."
Write-Host '  3. Click Skydive in Codex.'
Write-Host '  Verify with:  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify.ps1'
Write-Host '  Undo   with:  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1'
exit 0
