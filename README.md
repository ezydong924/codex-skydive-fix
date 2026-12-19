# Codex Skydive Fix

**让装在非系统盘（D: / F: 等 AppX 卷）的 Codex 桌面版重新打开 Skydive。**

不改 Codex 包内任何文件，不迁回 C 盘：只改一个用户级 AppExecLink 别名的 target + 一条策略值，一键安装、一键校验、一键回滚。

| 适用 | 测试环境 | 回滚 |
|---|---|---|
| Windows 10 / 11；Codex 桌面版（MSIX，包名 `OpenAI.Codex`）装在**非系统 AppX 卷**（`D:\WindowsApps` 等） | Windows 11 build 26300，`OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0`（包族名 `OpenAI.Codex_2p2nqsd0c76g0`） | `scripts\uninstall.ps1` 完整还原 |

> 本方案基于上述版本逆向分析（见 [docs/ROOT-CAUSE.md](docs/ROOT-CAUSE.md)）；后续版本二进制结构可能变化，未来 OpenAI 若自行修复则不再需要本方案。

## 修复前后

| 修复前：点 Skydive 报错 | 修复后：Skydive 正常启动 |
|---|---|
| ![修复前：未能打开 Skydive — Unexpected Skydive process.](docs/images/before-unexpected-skydive-process.jpg) | ![修复后：Skydive 正常运行](docs/images/after-skydive-running.jpg) |

## 让 AI 帮你修

根目录的 **[AGENTS.md](AGENTS.md)** 是写给 AI 代理的修复指南（适用判断 → 红线 → 标准流程 → 端到端验证 → 故障决策表 → 汇报清单）。把本仓库交给 Claude Code / Codex / Cursor / Qoder 等 coding agent，并说「按 AGENTS.md 修我的 Skydive 打不开」，它就能照做。

---

## 目录

- [1. 症状](#1-症状)
- [2. 根因（两层）](#2-根因两层)
- [3. 修复原理](#3-修复原理)
- [4. 风险与代价（先看）](#4-风险与代价先看)
- [5. 快速开始](#5-快速开始)
- [6. 手动复现（不用脚本）](#6-手动复现不用脚本)
- [7. 安装后本机文件](#7-安装后本机文件)
- [8. 回滚 / 卸载](#8-回滚--卸载)
- [9. FAQ / 故障排查](#9-faq--故障排查)
- [10. 仓库结构](#10-仓库结构)

---

## 1. 症状

- Codex 界面点 Skydive（或启动时）报：**未能打开 Skydive**，详情为 `Unexpected Skydive process.` 或 `Skydive did not receive UIAccess.`（见上图左）。
- 任务管理器里 `Skydive.exe` 只闪现一下：约 130–170ms 内退出，**退出码 1**；Codex 日志里基本没有报错。
- 只有 Codex 包被装在非系统 AppX 卷（`D:\WindowsApps` 等）时出现；装 C 盘的机器正常。

## 2. 根因（两层）

### 第 1 层：UIAccess 的「安全路径」检查

Skydive 是 **UIAccess** 程序（屏幕悬浮层/悬浮键盘）。Windows 要求 UIAccess 程序必须位于安全路径（`C:\Program Files`、`C:\Windows` 等）；包在 D 盘时，Skydive 的真实镜像在 `D:\WindowsApps\...`，被拒绝发放 UIAccess 令牌（`EnableSecureUIAPaths = 1` 时）。

### 第 2 层（真正根因）：C: / D: 两条路径字符串不一致

`C:\Program Files\WindowsApps\<包>` 其实是指向 `D:\WindowsApps\<包>` 的 **Junction（联接）**。Codex 的宿主是 Electron，它的 `process.resourcesPath` 取自 PEB 镜像路径——而 PEB 路径来自启动别名里存的**字面字符串**：

| 谁 | 看到的路径 |
|---|---|
| 宿主 `process.resourcesPath`（PEB 镜像路径，系统别名里写的是 C:） | `C:\Program Files\WindowsApps\<pkg>\app\resources` |
| 系统 `QueryFullProcessImageNameW(Skydive 进程)` | `D:\WindowsApps\<pkg>\app\resources\skydive\Skydive.exe` |
| 宿主 `expectedImage = path.join(resourcesPath, "skydive/Skydive.exe")` | `C:\...\Skydive.exe` ❌ |
| `native/windows-account.node` 的 `CompareStringOrdinal(actual, expectedImage)` | 不相等 → 抛 **"Unexpected Skydive process."** |

于是：宿主算出的期望路径是 C:，Skydive 实际路径是 D:，二进制里严格字符串比较失败 → 宿主拒绝/杀掉刚启动的 Skydive，前端显示「未能打开 Skydive」。这是 OpenAI 对非系统卷 AppX 安装包的 bug（完整逆向证据见 [docs/ROOT-CAUSE.md](docs/ROOT-CAUSE.md)）。

## 3. 修复原理

三件事，缺一不可：

1. **改写 AppExecLink 别名的 target（无需管理员）**  
   用户级别名 `%LOCALAPPDATA%\Microsoft\WindowsApps\OpenAI.Codex_2p2nqsd0c76g0\chatgpt-desktop.exe` 是一种叫 **AppExecLink**（reparse tag `0x8000001B`）的 reparse point，里面存着 *包族名 / 入口 ID / 目标 exe / "0"*。原 target 是 C: 名义路径；改成 `D:\WindowsApps\<包全名>\app\ChatGPT.exe` 后：
   - 通过该别名启动时，进程 **PEB 镜像路径 = D: 路径** → `process.resourcesPath` 变 D: → `expectedImage` 变 `D:\...\Skydive.exe` → 与 Skydive 实际路径一致，校验全过；
   - 包身份（PackageFullName / 包族名）**保持不变**；Skydive 自身对宿主/自身的路径校验（都基于 `QueryFullProcessImageNameW` 的 D: 路径）也自洽。
2. **`EnableSecureUIAPaths = 0`（需要一次 UAC）**  
   Skydive 真实镜像仍在 D:，不改这个值就仍拿不到 UIAccess。
3. **启动方式 + 持久化**  
   桌面快捷方式指向被改过的别名；登录自修复脚本（包更新/重新注册会把别名重置回 C:）。开始菜单/任务栏旧入口走 AppsFolder 激活，PEB 仍是 C:，不能用。

## 4. 风险与代价（先看）

- **第 2 步是对全机生效的安全策略放宽**：`EnableSecureUIAPaths=0` 关闭了「UIAccess 程序必须位于安全路径」的检查。个人机器可接受，但你需要知情。`uninstall.ps1` 会恢复原值（默认 1）；改回 1 后本方案失效。
- **必须从桌面新快捷方式（或被改过的别名 exe）启动 Codex**。开始菜单 / 任务栏固定的旧图标、文件关联打开仍走 C: 路径。
- 如果**旧入口启动的 Codex 正在运行**，再点新快捷方式只会把请求转发给旧实例（仍是 C: 路径）→ 先完全退出（含托盘、任务管理器里无 `ChatGPT.exe`）再从新快捷方式启动。
- **Codex 更新 / 重新注册包会把别名重置回 C:**。已安装登录自修复（启动文件夹 `SkydiveAliasFix.vbs`，每次登录静默检查）；若在登录中途更新后失效，手动跑一次 `%LOCALAPPDATA%\SkydiveFix\fix-alias.ps1` 或重新登录即可。
- 非官方方案：不改 Codex 包内文件，只改用户级别名和一条系统策略；OpenAI 未来修复后可随时卸载。

## 5. 快速开始

### 5.1 一键安装

```powershell
# 在仓库根目录
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1
```

脚本会：

1. 找到 `OpenAI.Codex` 包并解析真实 exe 路径（`GetFinalPathNameByHandle` 解析 Junction）；若包在系统卷（C:）则直接退出，无需修复。
2. 备份原始别名 reparse 数据，重写 `chatgpt-desktop.exe` 别名 target 为 D: 真实路径（改名原文件 → 新建空文件 → `FSCTL_SET_REPARSE_POINT`）。
3. 若 `EnableSecureUIAPaths` 不是 0：弹一次 **UAC**，设为 0 并记录原值（用于回滚）。
4. 安装持久化：`%LOCALAPPDATA%\SkydiveFix\`（工具 + 修复脚本 + 备份）、启动文件夹 `SkydiveAliasFix.vbs`、桌面快捷方式 `Codex (Skydive修复).lnk`。

常用开关：

| 开关 | 作用 |
|---|---|
| `-SkipRegistry` | 不动注册表（你自己手动改） |
| `-SkipPersistence` | 不装登录自修复 |
| `-NoShortcut` | 不建桌面快捷方式 |
| `-NoElevate` | 不自动弹 UAC（提示你手动运行 `scripts\allow-uiaaccess.ps1`） |
| `-ShortcutName 'xxx.lnk'` | 自定义快捷方式名 |

### 5.2 使用

1. **完全退出 Codex**（托盘图标 → 退出；确认任务管理器里没有 `ChatGPT.exe`）。
2. 双击桌面新快捷方式 **`Codex (Skydive修复).lnk`**（或直接运行 `%LOCALAPPDATA%\Microsoft\WindowsApps\OpenAI.Codex_2p2nqsd0c76g0\chatgpt-desktop.exe`；Win+R 运行 `chatgpt-desktop` 也是同一个别名，同样可用）。
3. 点 Codex 里的 **Skydive**。

### 5.3 验证

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify.ps1
```

期望：别名 target = `D:\WindowsApps\...\app\ChatGPT.exe`；`EnableSecureUIAPaths = 0`；正在运行的 `ChatGPT.exe` 的 PEB 镜像路径是 D:（脚本会打印每个进程的 PEB / Query / 包身份）；`Skydive.exe` 存活，且 `RESULT: fix looks ACTIVE.`。日志里能看到：

```
[native-app] Native app started mode=open name=Skydive pid=<pid>
```

（日志目录：`<AppData>\Packages\OpenAI.Codex_2p2nqsd0c76g0\LocalCache\Local\Codex\Logs\<年>\<月>\<日>\`，若数据被重定向也可能在 `<盘>:\WpSystem\<SID>\AppData\Local\Packages\...\LocalCache\Local\Codex\Logs\`。）

## 6. 手动复现（不用脚本）

以下每一步都可以独立执行（普通 PowerShell 即可，标注了需要管理员的除外）。

### 6.1 编译工具

```powershell
cd tools
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /out:applink.exe applink.cs
```

### 6.2 找到包、别名和真实路径

```powershell
$pkg  = Get-AppxPackage -Name OpenAI.Codex | Sort-Object Version -Descending | Select-Object -First 1
$pfn  = $pkg.PackageFamilyName                     # OpenAI.Codex_2p2nqsd0c76g0
$full = $pkg.PackageFullName                       # OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0
$nominal = Join-Path $pkg.InstallLocation 'app\ChatGPT.exe'   # C:\Program Files\WindowsApps\<full>\app\ChatGPT.exe（Junction 名义路径）

# InstallLocation 本身是 Junction，.Target 就是 D: 真实目录；或用 GetFinalPathNameByHandleW 解析
(Get-Item -LiteralPath $pkg.InstallLocation).LinkType          # Junction
$realDir = (Get-Item -LiteralPath $pkg.InstallLocation).Target # D:\WindowsApps\<full>
$real = Join-Path $realDir 'app\ChatGPT.exe'                   # D:\WindowsApps\<full>\app\ChatGPT.exe
# 若 $real 与 $nominal 等价（包在 C:），不需要修复
$alias = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\$pfn\chatgpt-desktop.exe"
```

（仓库里等价的辅助函数：`. .\scripts\common.ps1; $p = Get-CodexPackage; Get-RealExePath -Package $p`。）

### 6.3 查看 / 备份原别名

```powershell
.\applink.exe dump   $alias
.\applink.exe backup $alias .\chatgpt-desktop.orig.reparse.bin
```

`dump` 输出示例（未修状态）：

```
tag    : 0x8000001B dlen=308
version: 3
pkgid  : OpenAI.Codex_2p2nqsd0c76g0
entry  : OpenAI.Codex_2p2nqsd0c76g0!App
target : C:\Program Files\WindowsApps\OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe
tail   : '0'
```

### 6.4 替换别名 target

> Windows 原生生成的别名受 ACL 保护：带写权限打开会失败（Win32 错误 5），不带 `OPEN_REPARSE_POINT` 打开会报 1920。所以必须先改名原文件、新建空文件，再写 reparse 数据（新建文件继承你的用户 ACL，之后可直接用 `applink.exe rawfile` 写回备份）。

```powershell
Move-Item -LiteralPath $alias -Destination "$alias.orig"      # 备份原文件（若要改回可移回来）
[IO.File]::WriteAllBytes($alias, [byte[]]@())                 # 新建空文件
.\applink.exe rawset $alias $pfn "$pfn!App" $real
.\applink.exe dump   $alias                                   # 确认 target 已变 D:
```

### 6.5 放行 D 盘的 UIAccess（管理员 PowerShell）

```powershell
New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
  -Name EnableSecureUIAPaths -Value 0 -PropertyType DWord -Force
```

改回原值（默认 1）：

```powershell
New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
  -Name EnableSecureUIAPaths -Value 1 -PropertyType DWord -Force
```

### 6.6 启动并验证

完全退出 Codex，然后运行被改过的别名（或指向它的快捷方式），点 Skydive。
命令行快速触发（与点 UI 按钮走同一条 `openNativeCompanion → controller.open → launchSkydive` 路径）：

```powershell
& $alias --open-skydive      # 二次实例；参数会转交给已运行的宿主
```

成功标志：`Skydive.exe` 一直存活（不是 130–170ms 就退出）、界面出现 Skydive 悬浮层（见上图右）、日志有 `[native-app] Native app started mode=open name=Skydive pid=...`。

### 6.7 持久化（可选，等同 install.ps1 第 4 步）

- 把 `applink.exe`、`common.ps1`、`fix-alias.ps1` 放进 `%LOCALAPPDATA%\SkydiveFix\`；
- 启动文件夹放 `SkydiveAliasFix.vbs`：`sh.Run "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""%LOCALAPPDATA%\SkydiveFix\fix-alias.ps1""", 0, False`；
- 桌面快捷方式 → target 指向 `$alias`。

## 7. 安装后本机文件

| 路径 | 内容 |
|---|---|
| `%LOCALAPPDATA%\SkydiveFix\` | `applink.cs` / `applink.exe`、`common.ps1`、`fix-alias.ps1`（登录自修复）、`fix-alias.log`、`backup\chatgpt-desktop.exe.orig`、`backup\chatgpt-desktop.exe.reparse.bin` |
| 启动文件夹 `SkydiveAliasFix.vbs` | 登录时静默运行 `fix-alias.ps1` |
| 桌面 `Codex (Skydive修复).lnk` | 指向被改过的别名 exe |
| `%ProgramData%\SkydiveFix\EnableSecureUIAPaths.original.txt` | 注册表原值记录（仅当 install 改过注册表时存在） |
| 注册表 `HKLM\...\Policies\System\EnableSecureUIAPaths` | `0` |

## 8. 回滚 / 卸载

```powershell
# 预演（不改任何东西）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1 -WhatIf
# 实际卸载
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1
```

- 保留注册表：加 `-KeepRegistry`
- 步骤：别名 target 恢复为 `InstallLocation\app\ChatGPT.exe`（等价原版 C: 目标）→ 删除启动 VBS / 桌面快捷方式 / `%LOCALAPPDATA%\SkydiveFix` → `EnableSecureUIAPaths` 恢复原值（弹 UAC；没记录则恢复 1）。

手动回滚注册表：

```powershell
New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
  -Name EnableSecureUIAPaths -Value 1 -PropertyType DWord -Force
```

手动重建别名（例如误删了别名文件）：关闭 Codex 后重新注册包即可让 Windows 重新生成全部别名（可能报 `0x80073CF6` / `windows.uiAccess` 访问被拒——只要别名文件重新出现、`Get-AppxPackage` 的 `Status` 为 `Ok` 即无事）：

```powershell
Add-AppxPackage -Register "$((Get-AppxPackage OpenAI.Codex).InstallLocation)\AppxManifest.xml" -DisableDevelopmentMode
```

> 注意：别名 exe **不是普通 symlink**，不要直接删了想用 `New-Item -ItemType SymbolicLink` 重建（会因权限/缺包身份失败）。要么用本仓库的 `applink.exe rawset`，要么用上面的重新注册法（之后还要重跑 `fix-alias.ps1` 把 target 改回 D:）。

## 9. FAQ / 故障排查

**Q：为什么不能直接把包迁回 C 盘？**
本方案就是为「不能/不想迁回」准备的。如果 C 盘空间够、愿意重装，迁回 C 盘天然没这个问题（也就不用改注册表）。

**Q：点 Skydive 还是报错？**
按顺序查：
1. 运行 `scripts\verify.ps1`，看有没有 `[!!]`：
   - `alias target` 不是 D: → 重跑 `install.ps1`（或 `%LOCALAPPDATA%\SkydiveFix\fix-alias.ps1`）。
   - `EnableSecureUIAPaths` 不是 0 → 管理员运行 `scripts\allow-uiaaccess.ps1`。
   - `running Codex instance ... OLD entry` → 你是用旧入口（开始菜单/任务栏）启动的。完全退出 Codex，从桌面快捷方式重开。
2. 确认是从 `Codex (Skydive修复).lnk` 或 `chatgpt-desktop.exe` 别名启动的（旧实例在跑时新快捷方式只会转发参数给旧实例，必须先彻底退出）。
3. 包刚更新过？重跑 `fix-alias.ps1` 或重新登录，再重启 Codex。

**Q：Codex 更新后又要手动修吗？**
不用，登录自修复脚本会在每次登录时检查（别名被重置回 C: 就重打补丁）。若在登录中途更新，手动跑一次 `%LOCALAPPDATA%\SkydiveFix\fix-alias.ps1` 即可。

**Q：我可以继续用开始菜单/任务栏的旧图标吗？**
不行（除非 OpenAI 修复）。旧图标走 AppsFolder 激活，宿主 PEB 仍是 C:。请用桌面新快捷方式，可把它固定到任务栏/开始屏幕替代旧图标。

**Q：`EnableSecureUIAPaths=0` 的安全影响？**
它关闭了全机的「UIAccess 程序必须位于安全路径」检查。UIAccess 程序可越过 UIPI 读取/操作系统界面（悬浮层按键等）。在个人机器上风险可控；企业环境或有顾虑时请勿使用或咨询管理员。`uninstall.ps1` / `allow-uiaaccess.ps1 -Revert` 可随时恢复。

**Q：其它装在 D 盘的（Electron）MSIX 应用也需要这样做吗？**
原理上，凡是「Electron 用 PEB 路径算 `resourcesPath`，又与 `QueryFullProcessImageNameW` 路径做字符串比较」的 MSIX 应用在非系统卷都会有同类问题。本仓库只针对 Codex/Skydive；脚本对包名/别名做了参数化（`-PackageName` 等），理论上可移用，但需要你自己验证。

**Q：`Unexpected Skydive process.` 和 `Skydive did not receive UIAccess.` 的区别？**
前者是第 2 层（路径字符串不一致），后者是第 1 层（UIAccess 安全路径）。两层的详细逆向证据见 [docs/ROOT-CAUSE.md](docs/ROOT-CAUSE.md)。

**Q：让 AI 来修靠谱吗？**
根目录 [AGENTS.md](AGENTS.md) 是写给 AI 代理的完整操作手册（判定、红线、命令、验证、排错），本仓库的脚本本身也是幂等、带备份和校验的。当然，是否执行 UAC / 注册表变更仍由你确认。

**Q：日志里 `F:\CodexState\.codex\.tmp\bundled-marketplaces` copyfile UNKNOWN 警告？**
与 Skydive / 本修复无关（修复前旧日志里就有），是 Codex 插件市场目录的问题，不在本仓库范围。

## 10. 仓库结构

```
codex-skydive-fix/
├── README.md                  # 本文档（人类）
├── AGENTS.md                  # AI 修复指南（给 AI 代理的操作手册）
├── LICENSE                    # MIT
├── docs/
│   ├── ROOT-CAUSE.md          # 逆向分析：根因证据链、实验矩阵、失败方案
│   └── images/                # 修复前后对比截图
├── scripts/
│   ├── common.ps1             # 共享函数（Junction 解析、别名路径、applink 编译）
│   ├── install.ps1            # 一键安装（别名 + 注册表 + 持久化 + 快捷方式）
│   ├── allow-uiaaccess.ps1    # 管理员：EnableSecureUIAPaths 置 0 / -Revert 恢复
│   ├── fix-alias.ps1          # 幂等修复别名（安装到 %LOCALAPPDATA%\SkydiveFix，登录自修复）
│   ├── verify.ps1             # 状态检查（别名/注册表/运行进程 PEB/Skydive）
│   └── uninstall.ps1          # 卸载回滚（支持 -WhatIf）
└── tools/
    └── applink.cs             # AppExecLink reparse 读写工具源码（由系统自带 csc 编译）
```

## 免责声明

- 本项目为社区非官方 workaround，与 OpenAI 无关；已尽最大努力在测试环境（见文首）验证，但**不提供任何担保**，使用风险自负。
- 修改前请确认你理解两处系统级改动：用户级 AppExecLink 别名、`EnableSecureUIAPaths` 策略值；`uninstall.ps1` 可完整回滚。
- License：[MIT](LICENSE) © 2026 ezydong924
