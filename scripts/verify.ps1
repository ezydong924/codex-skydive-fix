# verify.ps1 - check whether the Skydive D: fix is active on this machine.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify.ps1
#
# Checks: alias target, EnableSecureUIAPaths, startup auto-repair, PEB image path of any
# running ChatGPT.exe process (C:\Program Files\WindowsApps\... = old/broken entry,
# D:\WindowsApps\... = fixed alias), and whether Skydive.exe is running.

param(
    [string]$PackageName = 'OpenAI.Codex',
    [string]$AliasFileName = 'chatgpt-desktop.exe',
    [string]$RelativeExe = 'app\ChatGPT.exe'
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not ('SkyFix.ProcProbe' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace SkyFix {
    public static class ProcProbe {
        [StructLayout(LayoutKind.Sequential)]
        struct PROCESS_BASIC_INFORMATION {
            public IntPtr ExitStatus;
            public IntPtr PebBaseAddress;
            public IntPtr AffinityMask;
            public IntPtr BasePriority;
            public IntPtr UniqueProcessId;
            public IntPtr InheritedFromUniqueProcessId;
        }
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr h, int cls, out PROCESS_BASIC_INFORMATION pbi, int len, out int retLen);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, int size, out IntPtr read);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder buf, ref int size);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern int GetPackageFullName(IntPtr h, ref int len, StringBuilder buf);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

        static string ReadUnicodeStr(IntPtr h, IntPtr usAddr) {
            byte[] b = new byte[16]; IntPtr rd;
            if (!ReadProcessMemory(h, usAddr, b, 16, out rd)) return "?";
            int len = BitConverter.ToUInt16(b, 0);
            IntPtr ptr = new IntPtr(BitConverter.ToInt64(b, 8));
            if (len == 0 || ptr == IntPtr.Zero) return "";
            byte[] sb = new byte[len];
            if (!ReadProcessMemory(h, ptr, sb, len, out rd)) return "?";
            return Encoding.Unicode.GetString(sb);
        }

        // returns "pebImagePath|queryFullProcessImageName|packageFullName"
        public static string Info(int pid) {
            IntPtr h = OpenProcess(0x0410, false, pid);
            if (h == IntPtr.Zero) h = OpenProcess(0x1000, false, pid);
            if (h == IntPtr.Zero) return "?|?|?";
            try {
                string peb = "?", query = "?", pkg = "(none)";
                var sb = new StringBuilder(1024); int sz = 1024;
                if (QueryFullProcessImageName(h, 0, sb, ref sz)) query = sb.ToString();
                int len = 512; var pb = new StringBuilder(len);
                if (GetPackageFullName(h, ref len, pb) == 0) pkg = pb.ToString();
                PROCESS_BASIC_INFORMATION pbi; int rl;
                if (NtQueryInformationProcess(h, 0, out pbi, Marshal.SizeOf(typeof(PROCESS_BASIC_INFORMATION)), out rl) == 0 && pbi.PebBaseAddress != IntPtr.Zero) {
                    byte[] p8 = new byte[8]; IntPtr rd;
                    if (ReadProcessMemory(h, new IntPtr(pbi.PebBaseAddress.ToInt64() + 0x20), p8, 8, out rd)) {
                        IntPtr pp = new IntPtr(BitConverter.ToInt64(p8, 0));
                        peb = ReadUnicodeStr(h, new IntPtr(pp.ToInt64() + 0x60));
                    }
                }
                return peb + "|" + query + "|" + pkg;
            } finally { CloseHandle(h); }
        }
    }
}
"@
}

$ok = $true
Write-Host '=== Skydive D: drive fix - verify ==='

$pkg = Get-CodexPackage -PackageName $PackageName
if (-not $pkg) { Write-Host "[!] Package '$PackageName' not found."; exit 1 }
Write-Host "package        : $($pkg.PackageFullName)"
$paths = Get-RealExePath -Package $pkg -RelativeExe $RelativeExe
if (-not $paths) { Write-Host '[!] Cannot resolve the package exe path.'; exit 1 }
Write-Host "real exe path  : $($paths.Real)"
if ($paths.Real -ieq $paths.Nominal) {
    Write-Host '[i] Package is on the system volume - this fix is not needed.'
    exit 0
}

# alias target
$toolsDir = Join-Path $env:LOCALAPPDATA 'SkydiveFix'
if (-not (Test-Path -LiteralPath (Join-Path $toolsDir 'applink.exe'))) { $toolsDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'tools' }
$applink = Get-ApplinkExe -ToolsDir $toolsDir
$alias = Get-AliasPath -Package $pkg -AliasFileName $AliasFileName
if (Test-Path -LiteralPath $alias) {
    $cur = Get-AliasTarget -ApplinkExe $applink -AliasPath $alias
    if ($cur -ieq $paths.Real) { Write-Host "[OK] alias target -> $cur" }
    else { Write-Host "[!!] alias target = $cur (expected $($paths.Real))"; $ok = $false }
} else {
    Write-Host "[!!] alias missing: $alias"
    $ok = $false
}

# registry
$regPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$rp = Get-ItemProperty -Path $regPath -Name 'EnableSecureUIAPaths' -ErrorAction SilentlyContinue
$regVal = if ($rp) { $rp.EnableSecureUIAPaths } else { $null }
if ($regVal -eq 0) { Write-Host '[OK] EnableSecureUIAPaths = 0' }
else { Write-Host "[!!] EnableSecureUIAPaths = '$regVal' (expected 0)"; $ok = $false }

# startup auto-repair
$vbs = Join-Path ([Environment]::GetFolderPath('Startup')) 'SkydiveAliasFix.vbs'
if (Test-Path -LiteralPath $vbs) { Write-Host "[OK] startup auto-repair: $vbs" }
else { Write-Host "[--] startup auto-repair not installed ($vbs)" }

# running processes
$oldLaunch = $false; $goodLaunch = $false
$procs = @(Get-Process -Name 'ChatGPT' -ErrorAction SilentlyContinue)
Write-Host ''
Write-Host "running ChatGPT processes: $($procs.Count)"
foreach ($p in $procs) {
    $parts = ([SkyFix.ProcProbe]::Info($p.Id)) -split '\|', 3
    $peb = $parts[0]; $query = $parts[1]; $pkgName = $parts[2]
    if ($p.MainWindowTitle) { Write-Host ("  [{0}] title='{1}'" -f $p.Id, $p.MainWindowTitle) }
    else { Write-Host ("  [{0}]" -f $p.Id) }
    Write-Host ("      PEB   : {0}" -f $peb)
    Write-Host ("      Query : {0}" -f $query)
    Write-Host ("      Pkg   : {0}" -f $pkgName)
    if ($peb -match '^[A-Za-z]:\\Program Files\\WindowsApps\\') { $oldLaunch = $true }
    if ($peb -and ($peb -ieq $paths.Real)) { $goodLaunch = $true }
}
if ($procs.Count -gt 0) {
    if ($oldLaunch) {
        Write-Host '[!!] A running Codex instance was started through the OLD entry (C: PEB path).'
        Write-Host '     Fully quit Codex (including tray) and start it from the desktop shortcut.'
        $ok = $false
    } elseif ($goodLaunch) {
        Write-Host '[OK] Running Codex instance has a D: PEB image path.'
    } else {
        Write-Host '[??] Could not read the PEB image path of the running instance(s).'
    }
}

$sky = @(Get-Process -Name 'Skydive' -ErrorAction SilentlyContinue)
if ($sky.Count -gt 0) { Write-Host ("[OK] Skydive.exe is running: pid " + (($sky | ForEach-Object { $_.Id }) -join ', ')) }
else { Write-Host '[i] Skydive.exe is not running right now (click Skydive in Codex after starting it from the shortcut).' }

Write-Host ''
if ($ok) { Write-Host 'RESULT: fix looks ACTIVE.'; exit 0 }
else { Write-Host 'RESULT: something is NOT right - see [!!] lines above.'; exit 1 }
