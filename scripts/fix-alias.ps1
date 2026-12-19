# fix-alias.ps1 - idempotent repair of the chatgpt-desktop.exe AppExecLink alias.
#
# Installed to %LOCALAPPDATA%\SkydiveFix\ and run silently at logon (SkydiveAliasFix.vbs in the
# Startup folder). It re-applies the D: target if Windows reset the alias (package update /
# re-registration) or if it is missing. Safe to run manually at any time.

$ErrorActionPreference = 'SilentlyContinue'
$root = $PSScriptRoot
. (Join-Path $root 'common.ps1')

$PackageName    = 'OpenAI.Codex'
$AliasFileName  = 'chatgpt-desktop.exe'
$AppEntryId     = 'App'
$RelativeExe    = 'app\ChatGPT.exe'
$backupDir      = Join-Path $root 'backup'
$log            = Join-Path $root 'fix-alias.log'

function Log([string]$m) { Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m) -Encoding UTF8 }

try {
    $pkg = Get-CodexPackage -PackageName $PackageName
    if (-not $pkg) { exit 0 }
    $pfn = $pkg.PackageFamilyName
    $paths = Get-RealExePath -Package $pkg -RelativeExe $RelativeExe
    if (-not $paths) { exit 0 }
    if ($paths.Real -ieq $paths.Nominal) { exit 0 }   # system volume: nothing to do

    $alias = Get-AliasPath -Package $pkg -AliasFileName $AliasFileName
    $applink = Join-Path $root 'applink.exe'
    if (-not (Test-Path -LiteralPath $applink)) { $applink = Get-ApplinkExe -ToolsDir $root }

    if (Test-Path -LiteralPath $alias) {
        $cur = Get-AliasTarget -ApplinkExe $applink -AliasPath $alias
        if ($cur -ieq $paths.Real) { exit 0 }          # already patched for this package version
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        $rawBak  = Join-Path $backupDir ($AliasFileName + '.reparse.bin')
        $fileBak = Join-Path $backupDir ($AliasFileName + '.orig')
        if (-not (Test-Path -LiteralPath $rawBak)) { & $applink backup $alias $rawBak | Out-Null }
        if (-not (Test-Path -LiteralPath $fileBak)) { Move-Item -LiteralPath $alias -Destination $fileBak }
        else { Remove-Item -LiteralPath $alias -Force }
    } else {
        New-Item -ItemType Directory -Path (Split-Path -Parent $alias) -Force | Out-Null
    }

    [IO.File]::WriteAllBytes($alias, [byte[]]@())
    $out = (& $applink rawset $alias $pfn "$pfn!$AppEntryId" $paths.Real 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { throw $out.Trim() }
    Log ("patched " + $alias + " -> " + $paths.Real)
} catch {
    Log ("ERROR " + $_.Exception.Message)
}
exit 0
