# common.ps1 - shared helpers for the Skydive D: drive fix scripts.
# Dot-source this file: . (Join-Path $PSScriptRoot 'common.ps1')

if (-not ('SkyFix.Native' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace SkyFix {
    public static class Native {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern uint GetFinalPathNameByHandleW(IntPtr h, StringBuilder sb, uint len, uint flags);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

        // Returns the fully resolved path (junctions / symlinks resolved), without the \\?\ prefix.
        public static string FinalPath(string path) {
            IntPtr h = CreateFileW(path, 0, 7, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (h == new IntPtr(-1)) return null;
            try {
                var sb = new StringBuilder(1024);
                uint r = GetFinalPathNameByHandleW(h, sb, 1024, 0);
                if (r == 0) return null;
                string s = sb.ToString();
                if (s.StartsWith(@"\\?\UNC\")) s = @"\\" + s.Substring(8);
                else if (s.StartsWith(@"\\?\")) s = s.Substring(4);
                return s;
            } finally { CloseHandle(h); }
        }
    }
}
"@
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-CodexPackage {
    param([string]$PackageName = 'OpenAI.Codex')
    Get-AppxPackage -Name $PackageName | Where-Object { $_.InstallLocation } | Sort-Object Version -Descending | Select-Object -First 1
}

function Get-AliasPath {
    param($Package, [string]$AliasFileName = 'chatgpt-desktop.exe')
    Join-Path (Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\$($Package.PackageFamilyName)") $AliasFileName
}

function Get-RealExePath {
    param($Package, [string]$RelativeExe = 'app\ChatGPT.exe')
    $nominal = Join-Path $Package.InstallLocation $RelativeExe
    if (-not (Test-Path -LiteralPath $nominal)) { return $null }
    $real = [SkyFix.Native]::FinalPath($nominal)
    if (-not $real) { return $null }
    [pscustomobject]@{ Nominal = $nominal; Real = $real }
}

function Get-ApplinkExe {
    param([string]$ToolsDir)
    $exe = Join-Path $ToolsDir 'applink.exe'
    if (Test-Path -LiteralPath $exe) { return $exe }
    $src = Join-Path $ToolsDir 'applink.cs'
    if (-not (Test-Path -LiteralPath $src)) { throw "applink.cs not found in $ToolsDir" }
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not (Test-Path -LiteralPath $csc)) { throw 'csc.exe (.NET Framework 4.x) not found' }
    & $csc /nologo "/out:$exe" $src | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exe)) { throw "failed to compile $src" }
    return $exe
}

# Runs "applink dump <alias>" and returns the "target" line (or $null).
function Get-AliasTarget {
    param([string]$ApplinkExe, [string]$AliasPath)
    $dump = (& $ApplinkExe dump $AliasPath 2>&1 | Out-String)
    if ($dump -match '(?m)^target\s*:\s*(.+?)\s*$') { return $Matches[1] }
    return $null
}
