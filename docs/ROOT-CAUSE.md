# 根因分析：为什么 Codex 装在非系统 AppX 卷时「未能打开 Skydive」

> 本文是 [README](../README.md) 的技术依据：症状、逆向证据链、实验矩阵、被否决的方案。修复操作步骤见 README；给 AI 代理的操作手册见 [AGENTS.md](../AGENTS.md)。
> 所有文件偏移/地址均基于 **Codex `OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0`**（Windows 11 build 26300），仅对该版本负责。其它版本的偏移会变，但结构/逻辑应当一致。

## 0. 环境与对象

| 项 | 值 |
|---|---|
| OS | Windows 11 26300 |
| 包 | `OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0`（AppX 卷：`D:\WindowsApps`） |
| 包族名 (PFN) | `OpenAI.Codex_2p2nqsd0c76g0` |
| 系统卷入口 | `C:\Program Files\WindowsApps\OpenAI.Codex_...` → **Junction** → `D:\WindowsApps\OpenAI.Codex_...` |
| 宿主 exe | `<pkg>\app\ChatGPT.exe`（Electron） |
| Skydive exe | `<pkg>\app\resources\skydive\Skydive.exe`（`uiAccess`，AppExecutionAlias `openai-skydive-taskbar.exe`） |
| 宿主原生模块 | `<pkg>\app\resources\native\windows-account.node` |
| 宿主 JS | `<pkg>\app\resources\app.asar` |
| 启动别名 | `%LOCALAPPDATA%\Microsoft\WindowsApps\OpenAI.Codex_2p2nqsd0c76g0\chatgpt-desktop.exe`（AppExecLink → `...\app\ChatGPT.exe`） |

Manifest 相关：

```xml
<Application Id="App" Executable="app/ChatGPT.exe" ...>
  <uap5:AppExecutionAlias><uap5:ExecutionAlias Alias="chatgpt-desktop.exe"/></uap5:AppExecutionAlias>
  ...
</Application>
<Application Id="Skydive" Executable="app/ChatGPT.exe" uap10:Parameters="--open-skydive" ...>
  <uap5:AppExecutionAlias><uap5:ExecutionAlias Alias="openai-skydive-taskbar.exe"/></uap5:AppExecutionAlias>
  ...
</Application>
```

Capabilities 含 `uiAccess`、`runFullTrust` 等。

## 1. 症状与初步观察

1. 点 Codex 里 Skydive → 界面「未能打开 Skydive」。宿主日志/错误信息出现：
   - `Skydive did not receive UIAccess.`（阶段一）
   - `Unexpected Skydive process.`（阶段二，拿到 UIAccess 之后）
2. 进程监视（40ms 轮询）：`Skydive.exe` 被创建后 **130–170ms 内退出，退出码 1**；Codex 主日志里除启动外没有 skydive 相关报错。
3. 日志中宿主自己派生的 `codex.exe`、`cua_node`、`rg.exe` 全是 `C:\Program Files\WindowsApps\<pkg>\app\resources\...` 路径（说明 `process.resourcesPath` 是 C: 形式）。

## 2. 第 1 层：UIAccess 安全路径

- Skydive 的 manifest 带 `uiAccess`。Windows 要求 UIAccess 程序必须：签名有效、且位于「安全路径」（`C:\Program Files`、`C:\Windows` 等）。
- 包位于 AppX 卷 `D:\WindowsApps\<pkg>`；即便通过 C: Junction 访问，最终文件仍在 D:。`EnableSecureUIAPaths = 1`（默认）时系统拒绝给 Skydive 发放 UIAccess 令牌。
- 验证：`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\EnableSecureUIAPaths` 1 → 0 后，用 `ShellExecuteExW` 启动 `openai-skydive-taskbar.exe` 别名，测到子进程 `TokenUIAccess = 1`、完整性级别 `12288`（High）。
- 注：`openai-skydive-taskbar.exe` 别名不能用 `CreateProcess` 直接起（`ERROR_ELEVATION_REQUIRED = 740`），必须 `ShellExecuteExW`（宿主 addon 正是这么做的）。

但拿到 UIAccess 后问题仍在 → 进入第 2 层。

## 3. 第 2 层：路径字符串不一致

### 3.1 宿主 JS（app.asar）

- `ezj()`（asar 偏移 ≈ 12603068）：`path.join(process.resourcesPath, "skydive/Skydive.exe")` → 这就是传给原生模块的 `expectedImage`。
- `windows-account.node` 加载处（≈ 17010441）：`join(<resources>, "native", "windows-account.node")`。
- `launchSkydive` 流程（≈ 12950354 / 12961234）：

```js
let o = l.launchSkydive({ alias: e, pipeId: c, expectedImage: r });
// 等 5s：命名管道 \\.\pipe\codex-skydive-<random hex> 的 peer pid == 刚启动的进程 pid
// 收到连接后 attach({home, token})；若 socket destroyed 或 !a.isRunning()：
//   throw Error("Skydive exited during launch.")
```

  - `alias`：`codexSkydiveExecutionAlias` 配置候选（`La.C("codexSkydiveExecutionAlias", ...)`），默认是 `openai-skydive-taskbar.exe` 的执行别名路径。
  - `expectedImage`：`r`，即 `ezj()` 的产物（`process.resourcesPath` 为 C: 时 = `C:\...\Skydive.exe`）。

### 3.2 原生 addon（windows-account.node，x64）

核心校验函数 `0x180024680`（`launchSkydive`），顺序大致为：

1. `ShellExecuteExW(alias)` → 成功，拿到进程句柄/pid；
2. `GetProcessId` → `GetPackageFullName` 与当前进程的包全名比较（`0x180003102` 附近辅助函数）；
3. `QueryFullProcessImageNameW(pid)` 取 `actual`；
4. `CompareStringOrdinal(actual, -1, expectedImage, -1, TRUE)`（调用点 ≈ `0x1800250fb`–`0x18002518e`，随后 `test sil; jne <throw>`）；
5. `OpenProcessToken` → `TokenUIAccess`；
6. 失败分别抛 `0x1800f4680` **"Unexpected Skydive process."** / `0x1800f45e8` **"Skydive did not receive UIAccess."**。

### 3.3 Skydive.exe 自身校验（对宿主/自己的路径检查）

- `0x14024cfa0`：命名管道服务端校验（连进来的 peer 必须属于 Codex 包族等）。
- `0x14024ed80`：镜像路径校验：
  - `ownImagePath`（`0x1403205b0` → `GetCurrentProcessId` → `OpenProcess(0x101000)` → `0x1408bd590` 取镜像路径，存全局 `0x140bb90f0`）；
  - `serverPath` 取自 server 进程的句柄（同用 `0x1408bd590`）；
  - 校验：`serverPFN ∈ Codex PFN`；`basename(serverPath) == "ChatGPT.exe"`；`selfPath == dirname(serverPath) + "\resources\skydive\Skydive.exe"`；返回 `dirname(serverPath) + "\resources\codex.exe"`；
  - 全部基于 `QueryFullProcessImageNameW` 的 **D:** 路径 —— 只要宿主也是 D:，Skydive 侧自洽。

### 3.4 关键差异：PEB 路径 vs QueryFullProcessImageNameW 路径

用一个 `CREATE_SUSPENDED` 探针（`NtQueryInformationProcess(ProcessBasicInformation)` + 读 PEB `ProcessParameters+0x60` 的 ImagePathName / `+0x70` CommandLine + `QueryFullProcessImageNameW` + `GetPackageFullName`）对不同启动方式实测：

| 启动方式 | PEB ImagePath | QueryFullProcessImageNameW | 包身份 |
|---|---|---|---|
| 直接 `C:\Program Files\WindowsApps\<pkg>\app\ChatGPT.exe` | `C:\...\ChatGPT.exe` | `D:\...\ChatGPT.exe` | 无（`GetPackageFullName` rc=15700） |
| 直接 `D:\WindowsApps\<pkg>\app\ChatGPT.exe` | `D:\...\ChatGPT.exe` | `D:\...\ChatGPT.exe` | 无（rc=15700）；且应用数据分叉到非打包目录 —— 死路 |
| 原版别名 `chatgpt-desktop.exe`（target 写 C:） | `C:\Program Files\WindowsApps\...\app\ChatGPT.exe` | `D:\...\ChatGPT.exe` | ✓ `OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0` |
| **改写 target 后的 `chatgpt-desktop.exe`（target 写 D:）** | **`D:\WindowsApps\...\app\ChatGPT.exe`** | `D:\...\ChatGPT.exe` | ✓ 同上 |
| `openai-skydive-taskbar.exe` 别名（ShellExecuteExW，`EnableSecureUIAPaths=0`） | — | `D:\...\resources\skydive\Skydive.exe` | ✓，UIAccess=1 |

结论：

- 通过 AppExecLink 别名启动时，**PEB 镜像路径 = 别名 target 的字面字符串**；而 `QueryFullProcessImageNameW` 会解析 Junction，永远返回 **D:** 真实路径。
- Electron 的 `process.resourcesPath` 跟随 PEB/可执行文件路径 → 原版别名下为 `C:\Program Files\WindowsApps\<pkg>\app\resources`。
- 于是 addon 的 `CompareStringOrdinal(C:\...\Skydive.exe, D:\...\Skydive.exe)` 必不相等 → throw `Unexpected Skydive process.` → JS 侧 5s 超时/进程被杀 → 「未能打开 Skydive」。
- 任何装在非系统 AppX 卷的机器都会踩到（`Get-AppxVolume` 里 D: / F: 卷的包 InstallLocation 都报告为 `C:\Program Files\WindowsApps\<pkg>`，而实际目录经 Junction 落到各卷）。

## 4. 方案选择

### 4.1 被否决的路

| 方案 | 否决原因 |
|---|---|
| 直接把包迁回 C: | 用户空间不足/不迁；也是本 workaround 要避免的 |
| 直接用 `D:\...\ChatGPT.exe` 启动宿主 | 实测丢失包身份（rc=15700），应用数据分叉到 `%LOCALAPPDATA%\Codex`、`%APPDATA%\Codex`（出现两套状态）；死路 |
| Patch `windows-account.node` 的比较分支 | 需改 `D:\WindowsApps` 下受保护包文件（ACL/TrustedInstaller 级），侵入性大、每次更新要重来，留作后备 |
| 等 OpenAI 修复 | 不可控 |
| 只改 `openai-skydive-taskbar.exe` 别名的 target | 不解决宿主 `expectedImage` 的 C:；无意义 |

### 4.2 采用：改写 `chatgpt-desktop.exe` 别名的 AppExecLink target

让宿主也拥有 D: 的 PEB 路径：`process.resourcesPath` → D: → `expectedImage` = `D:\...\resources\skydive\Skydive.exe` = `QueryFullProcessImageNameW(Skydive)` ✓；且 Skydive 自身的 `ownImagePath`/`serverPath` 检查（同为 D:）自洽 ✓。

## 5. AppExecLink reparse 结构与操作

`fsutil reparsepoint query` / `FSCTL_GET_REPARSE_POINT` 实测：

```
REPARSE_DATA_BUFFER:
  DWORD ReparseTag = 0x8000001B   (IO_REPARSE_TAG_APPEXECLINK)
  WORD  ReparseDataLength         (原版 308；D: target 版 280)
  WORD  Reserved = 0
  data:
    DWORD   version = 3
    WCHAR[] pkgFamilyName   "OpenAI.Codex_2p2nqsd0c76g0"
    WCHAR[] entryId         "OpenAI.Codex_2p2nqsd0c76g0!App"
    WCHAR[] targetPath      "C:\Program Files\WindowsApps\<pkg>\app\ChatGPT.exe"   ← 改成 D:\WindowsApps\...\app\ChatGPT.exe
    WCHAR[] tail            "0"
```

操作坑（`tools/applink.cs` 已处理）：

- 以 `GENERIC_READ` 但不带 `FILE_FLAG_OPEN_REPARSE_POINT` 打开 → `ERROR_CANT_ACCESS_FILE` (1920)；
- 对 **Windows 原生创建**的别名（ACL 受保护）以 `GENERIC_WRITE` + `OPEN_REPARSE_POINT` 打开 → 失败（Win32 error 5）；
- 可行做法：把原别名改名移走 → 在**新建的空文件**上 `FSCTL_SET_REPARSE_POINT` 写入同结构数据（`applink.exe rawset`）；新建文件继承用户 ACL，之后可被 `applink.exe rawfile <alias> <backup.reparse.bin>` 直接写回；
- 回滚：`applink.exe rawfile <alias> <backup.reparse.bin>` 或直接用名义 C: 路径重建（`uninstall.ps1` 用后者，避免版本升级后备份目标的包全名过期）。

## 6. 端到端验证（修复后）

1. 挂起探针：别名启动 → PEB `D:\WindowsApps\...\app\ChatGPT.exe`，包身份 `OpenAI.Codex_26.1215.4371.0_x64__2p2nqsd0c76g0` ✓。
2. 通过别名真实启动宿主：主进程 pid 32080，`GetPackageFullName`/`QueryFullProcessImageNameW` 正常；新日志里 `codex.exe` / `cua_node\...` / `rg.exe` 全部 D: 路径（0 条 C: WindowsApps 路径）✓。
3. 触发 Skydive（`chatgpt-desktop.exe --open-skydive` 二次实例 → win32 解析为 `{kind:"openNativeCompanion"}` → `openNativeCompanion()` → `nightlyCompanion.controller.open("deep-link")` → 与 UI 按钮相同的 `launchSkydive`）：
   - 40ms 轮询：`Skydive.exe` pid 36204 启动后 **16 秒仍存活**（修复前 130–170ms 退出码 1）；
   - 宿主日志：`2026-12-19T04:11:34.445Z info [native-app] Native app started mode=open name=Skydive pid=36204`；
   - 截图确认 Skydive 界面正常出现（见 [修复后对比图](images/after-skydive-running.jpg)；修复前报错界面见 [修复前截图](images/before-unexpected-skydive-process.jpg)）。
4. 包状态 `Get-AppxPackage OpenAI.Codex` → `Status: Ok`。

## 7. 已知边界与注意事项

- **旧入口不行**：开始菜单/任务栏固定图标、文件关联、`explorer.exe shell:AppsFolder\...!App` 走 AppsFolder 激活 → PEB 仍是 C:。只有被改过的 `chatgpt-desktop.exe` 别名（及其快捷方式、Win+R `chatgpt-desktop`）是 D: PEB。
- **单实例转发**：旧入口已启动的实例在跑时，新快捷方式只会把参数转发给旧实例 → 必须先完全退出。
- **包更新 / 重新注册** 会重建 `WindowsApps` 别名目录下的别名文件（target 回 C:）→ 需要重打补丁（登录自修复脚本或手动 `fix-alias.ps1`）。
- **`EnableSecureUIAPaths=0`** 是全机策略放宽；Skydive 镜像在 D:，不改 0 则 UIAccess 拿不到。回滚脚本 `allow-uiaaccess.ps1 -Revert`。
- 别名文件不是普通 symlink，误删后别用 `New-Item -ItemType SymbolicLink`（权限不足）；用 `applink.exe rawset` 或重新注册包（`Add-AppxPackage -Register <InstallLocation>\AppxManifest.xml -DisableDevelopmentMode`；期间可能报 `0x80073CF6` / `windows.uiAccess` 访问被拒，只要别名文件重新出现、`Get-AppxPackage` 的 `Status` 为 `Ok` 即可，此现象在本修复过程中被实际遇到并确认无害）。
- 与本次修复无关的既有日志警告：`F:\CodexState\.codex\.tmp\bundled-marketplaces` `copyfile UNKNOWN`（修复前旧日志同样存在）。
