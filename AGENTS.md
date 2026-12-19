# AGENTS.md — AI 修复指南

> 你是读到本仓库的 AI 编程代理（Claude Code / Codex / Cursor / Qoder 等）。
> 当用户让你修复「Codex 桌面版点 Skydive 报 未能打开 Skydive」且 Codex 装在非系统 AppX 卷时，按本文件执行。
> 人类用户请看 [README.md](README.md)；逆向证据见 [docs/ROOT-CAUSE.md](docs/ROOT-CAUSE.md)。

## TL;DR

1. 按 §1 只读确认「适用」。不适用就停下来说明原因，别硬修。
2. 先向用户交代 §2 的红线和代价（尤其注册表 `EnableSecureUIAPaths=0`）。
3. 在仓库根目录运行 `scripts\install.ps1`（可能弹一次 UAC，请用户点「是」）。
4. 运行 `scripts\verify.ps1`，必须看到 `RESULT: fix looks ACTIVE.`（退出码 0）。
5. 按 §5 做端到端验证，按 §6 向用户汇报并强调：以后必须从桌面 `Codex (Skydive修复).lnk` 启动。
6. 任何一步与预期不符 → 查 §7 决策表。不要即兴改包文件或增加别的系统级改动。

## 1. 适用性判断（先只读检查）

```powershell
$pkg = Get-AppxPackage -Name OpenAI.Codex | Sort-Object Version -Descending | Select-Object -First 1
$pkg | Format-List PackageFullName, PackageFamilyName, InstallLocation, Status
(Get-Item -LiteralPath $pkg.InstallLocation).LinkType    # 期望：Junction
(Get-Item -LiteralPath $pkg.InstallLocation).Target      # 期望：D:\WindowsApps\OpenAI.Codex_...（非系统卷）
Get-AppxVolume | Format-Table PackageStorePath, IsSystemVolume
```

命中条件（全部满足才是本仓库要修的问题）：

| 检查项 | 命中值 |
|---|---|
| `(Get-Item $pkg.InstallLocation).Target` | 落在**非系统卷**，如 `D:\WindowsApps\OpenAI.Codex_<ver>_x64__<hash>` |
| 用户症状 | 界面「未能打开 Skydive」；详情 `Unexpected Skydive process.` 或 `Skydive did not receive UIAccess.` |
| 别名 `%LOCALAPPDATA%\Microsoft\WindowsApps\<PFN>\chatgpt-desktop.exe`（未修状态） | target 为 `C:\Program Files\WindowsApps\<full>\app\ChatGPT.exe` |

- `.Target` 为空或就在 C:（包本身装在系统卷）→ **不是本问题**，停止，按普通故障排查。
- `.Target` 已是 `D:\WindowsApps\...` 但用户仍报错 → 跳到 §7「已修过但仍失败」。
- 本仓库默认处理 `OpenAI.Codex` 包和 `chatgpt-desktop.exe` 别名；包名/别名不同时用 `install.ps1` 的参数 `-PackageName` `-AliasFileName` `-RelativeExe` `-AppEntryId`。

## 2. 动手前必须知道的红线

1. **不要迁回 / 重装到 C 盘**（那是本仓库要避免的）。不要把 `D:\WindowsApps\...` 里的包文件当补丁目标；不要 patch `app.asar`、`windows-account.node`、`Skydive.exe`。
2. **别名 exe 不是 symlink**。它必须是 AppExecLink reparse（tag `0x8000001B`），数据里带包身份（`<PFN>!App`），只是 target 字符串从 C: 名义路径换成 D: 真实路径。不要删除它而不重建，也不要用 `New-Item -ItemType SymbolicLink` 重建（缺包身份，也不会工作）。
   - 别名误删/丢失：`fix-alias.ps1` 会自动重建；兜底用 `Add-AppxPackage -Register "<InstallLocation>\AppxManifest.xml" -DisableDevelopmentMode` 让 Windows 重新生成（可能报 `0x80073CF6` / `windows.uiAccess` 访问被拒，只要别名文件回来了且 `Get-AppxPackage` 的 `Status` 是 `Ok` 就无害），之后仍需重跑 `fix-alias.ps1` 把 target 改回 D:。
3. **`EnableSecureUIAPaths=0` 是全机安全策略放宽**（关闭「UIAccess 程序必须位于安全路径」检查，Skydive 才能从 D: 拿到 UIAccess）。改之前**必须**向用户说明这个代价并取得同意；`install.ps1` 会通过 UAC 让用户确认。**只动这一个值**，不要动其它 HKLM/策略项。
4. **只做本仓库脚本已覆盖的改动**。不要「顺便」重启电脑、杀用户进程、改代理/全局 git 配置等。需要用户完全退出 Codex 时，提示用户自己退出（`install.ps1` 不杀进程）。
5. 变更前备份由脚本自动完成：别名 raw 备份在 `%LOCALAPPDATA%\SkydiveFix\backup\`；注册表原值记录在 `%ProgramData%\SkydiveFix\EnableSecureUIAPaths.original.txt`。

## 3. 标准修复（推荐：直接跑脚本）

离线即可，Windows PowerShell 5.1+，在仓库根目录执行：

```powershell
# 1) 安装（幂等，可重复运行）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1
```

`install.ps1` 做的事：

1. 找 `OpenAI.Codex` 包并解析真实 exe 路径；若包在系统卷（C:）直接退出。
2. 编译 `tools\applink.cs` → `%LOCALAPPDATA%\SkydiveFix\applink.exe`。
3. 若别名 target ≠ D: 真实路径：备份原 reparse → 把原文件改名移走 → 新建空文件 → `FSCTL_SET_REPARSE_POINT` 写入 target 为 D: 的 AppExecLink；失败自动回滚。
4. 若 `EnableSecureUIAPaths` ≠ 0：弹一次 **UAC** 运行 `scripts\allow-uiaaccess.ps1` 设为 0 并记录原值。**提醒用户点「是」**。
   - 用户拒绝 UAC 或加了 `-NoElevate`：别名已改好但第 1 层未解决；让用户之后以管理员运行 `scripts\allow-uiaaccess.ps1`。
5. 装持久化：`%LOCALAPPDATA%\SkydiveFix\`（修复脚本 + 工具）、启动文件夹 `SkydiveAliasFix.vbs`（登录自修复）、桌面快捷方式 `Codex (Skydive修复).lnk`。

```powershell
# 2) 验收
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify.ps1
```

通过标准：退出码 0，最后一行 `RESULT: fix looks ACTIVE.`，并且能看到：

- `[OK] alias target -> D:\WindowsApps\...\app\ChatGPT.exe`
- `[OK] EnableSecureUIAPaths = 0`
- 若 Codex 正在运行：每个 `ChatGPT.exe` 进程 PEB 为 D:，且出现 `[OK] Running Codex instance has a D: PEB image path.`

## 4. 手动修复（脚本被执行策略/安全软件拦住时）

完整版见 README §6；AI 需要的核心命令（仓库根目录，普通 PowerShell）：

```powershell
# 编译工具（系统自带 .NET Framework 编译器）
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /out:tools\applink.exe tools\applink.cs

. .\scripts\common.ps1
$pkg     = Get-CodexPackage
$paths   = Get-RealExePath -Package $pkg -RelativeExe 'app\ChatGPT.exe'   # Nominal=C:...  Real=D:\WindowsApps\...
$alias   = Get-AliasPath  -Package $pkg -AliasFileName 'chatgpt-desktop.exe'
$applink = Join-Path (Get-Location) 'tools\applink.exe'

& $applink dump   $alias
& $applink backup $alias "$env:TEMP\chatgpt-desktop.reparse.bin"
Move-Item -LiteralPath $alias -Destination "$env:TEMP\chatgpt-desktop.exe.orig" -Force
[IO.File]::WriteAllBytes($alias, [byte[]]@())                              # 新建空文件
& $applink rawset $alias $pkg.PackageFamilyName "$($pkg.PackageFamilyName)!App" $paths.Real
& $applink dump   $alias                                                    # 确认 target 已是 D:
```

管理员 PowerShell（UAC，用户确认后）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\allow-uiaaccess.ps1
# 等价：New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name EnableSecureUIAPaths -Value 0 -PropertyType DWord -Force
```

持久化：别名已改好时跑 `install.ps1 -SkipRegistry` 补齐登录自修复与快捷方式，或照 README §6.7。

## 5. 端到端验证（必须做）

前提：正在运行的 Codex 宿主必须是通过**被改过的别名**启动的（PEB 为 D:）。

1. 如果用户已有 Codex 在运行且来自旧入口（开始菜单 / 任务栏固定图标）：新快捷方式只会把参数转发给旧实例（仍是 C: 路径）。让用户**完全退出** Codex（托盘退出；任务管理器里无 `ChatGPT.exe`），再双击桌面 **`Codex (Skydive修复).lnk`** 重开，或由用户手动重开。
2. 触发 Skydive（与 UI 按钮走同一条 `openNativeCompanion → launchSkydive` 路径）：

```powershell
& "$env:LOCALAPPDATA\Microsoft\WindowsApps\$($pkg.PackageFamilyName)\chatgpt-desktop.exe" --open-skydive
```

3. 等 ≥10 秒后检查：

```powershell
Get-Process Skydive -ErrorAction SilentlyContinue | Select-Object Id, StartTime, Path
```

   期望：有 `Skydive.exe` 存活（修复前它会在 130–170ms 内以退出码 1 退出）；`Path` 为 `D:\WindowsApps\...\app\resources\skydive\Skydive.exe`。
4. 查宿主日志出现 `[native-app] Native app started mode=open name=Skydive pid=<pid>`。
   日志目录：`%LOCALAPPDATA%\Packages\OpenAI.Codex_<PFN>\LocalCache\Local\Codex\Logs\<年>\<月>\<日>\`；数据被重定向时也可能在 `<盘>:\WpSystem\<SID>\AppData\Local\Packages\OpenAI.Codex_<PFN>\LocalCache\Local\Codex\Logs\<年>\<月>\<日>\`。
5. `Get-AppxPackage -Name OpenAI.Codex` 的 `Status` 应为 `Ok`。
6. 验证都过但用户说 UI 还报错 → 大概率是运行中的宿主来自旧入口（单实例转发），回到第 1 步。

## 6. 给用户的汇报清单

- **改了什么**：别名 AppExecLink target `C:\Program Files\WindowsApps\...` → `D:\WindowsApps\...`（用户级，可逆）；`EnableSecureUIAPaths` 1 → 0（HKLM，全机生效，已记录原值）；登录自修复 + 桌面快捷方式。
- **怎么用**：完全退出旧 Codex → 双击桌面 `Codex (Skydive修复).lnk` → 点 Skydive。开始菜单/任务栏旧图标不可用（走 AppsFolder 激活，PEB 仍是 C:）。
- **代价与回滚**：`EnableSecureUIAPaths=0` 是全机放宽；`scripts\uninstall.ps1`（可先 `-WhatIf` 预演；`-KeepRegistry` 保留注册表）完整回滚。
- **更新后**：登录自修复每次登录检查并重打补丁；登录中途更新后失效时跑 `%LOCALAPPDATA%\SkydiveFix\fix-alias.ps1`。
- **证据**：verify.ps1 结果、Skydive 存活 pid、日志 `[native-app] ... name=Skydive ...` 行。

## 7. 故障排查决策表

| 观察到的现象 | 原因 | 动作 |
|---|---|---|
| verify: `[!!] alias target ...` 仍是 C: | 包更新 / 重新注册把别名重置回了 C: | 跑 `%LOCALAPPDATA%\SkydiveFix\fix-alias.ps1`（或 `scripts\install.ps1`，或 §4 rawset） |
| 别名文件不存在 | 被删 / 被重置 | `fix-alias.ps1` 会自动重建；不行就 `Add-AppxPackage -Register ...` 重注册后再跑 `fix-alias.ps1`（`0x80073CF6` 可能无害） |
| verify: 运行中实例是 `OLD entry`；或改完仍报 `Unexpected Skydive process.` | 正在跑的宿主来自旧入口，或新快捷方式把参数转发给了旧实例 | 让用户完全退出 Codex（无 `ChatGPT.exe`）→ 只用桌面快捷方式启动 → 再试 |
| 仍报 `Skydive did not receive UIAccess.` | 注册表不是 0 / 未生效 | 管理员运行 `scripts\allow-uiaaccess.ps1`；核对 `EnableSecureUIAPaths` == 0 |
| `Skydive exited during launch.` / `Skydive.exe` 秒退 | 别名或 UIAccess 未就位；或新版本校验变了 | 重跑 verify + §5；看最新宿主日志 native-app 相关行 |
| `install.ps1`: `Package 'OpenAI.Codex' not found` | 包名 / 渠道不同 | `Get-AppxPackage | Where-Object Name -like '*Codex*'` 找真实 Name，用 `-PackageName` 传入 |
| `install.ps1`: package is on the system volume | 包在 C: | 不是本问题，停止 |
| 别名/PEB/注册表全对，仍报 `Unexpected Skydive process.` | Codex 新版本改了 addon 校验或路径布局 | 不要乱改包文件；收集 `applink dump`、verify 输出、宿主日志、版本号，告知用户可能是新版本不兼容，按 [docs/ROOT-CAUSE.md](docs/ROOT-CAUSE.md) §3 重新分析 |
| 日志 `...\bundled-marketplaces` `copyfile UNKNOWN` | 插件市场目录问题（修复前就存在） | 与本修复无关，忽略 |

## 8. 回滚

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1 -WhatIf   # 预演，不改任何东西
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1           # 实际执行（注册表恢复会弹 UAC）
```

`-KeepRegistry` 只还原别名并清理持久化，不碰注册表。手动回滚：`applink.exe rawset $alias $pfn "$pfn!App" <Nominal C: 路径>`，管理员把 `EnableSecureUIAPaths` 设回 1（或原值），再删掉启动 VBS / 桌面快捷方式 / `%LOCALAPPDATA%\SkydiveFix`。

## 9. 参考

- 根因、逆向偏移、探测矩阵、被否决方案：[docs/ROOT-CAUSE.md](docs/ROOT-CAUSE.md)
- 测试环境：Windows 11 build 26300，Codex `OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0`（包族名 `OpenAI.Codex_2p2nqsd0c76g0`）。其它版本的二进制偏移会变，但机制（PEB 镜像路径 vs `QueryFullProcessImageNameW` 真实路径）应一致。
