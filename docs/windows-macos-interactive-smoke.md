# Windows/macOS 交互式 smoke 运行说明

> 状态：脚本已就绪，等待 Windows Session 1 与 macOS Aqua 真机执行。
> 本文只描述构建、运行与验收断言；没有在当前 Linux 主机上执行 Windows/macOS
> 运行时验证，因此不能把下面的命令视为已通过的真机证据。

## 1. 适用范围

这组 smoke 覆盖现有 Linux 基线之外的两个平台缺口：

- Windows Console Session 1：窗口状态/位置/全屏/边框、多窗口隔离、monitor/DPI
  枚举与 transformed button 真实点击。
- macOS Aqua：keydown/keyup、autorepeat、Command 修饰键、窗口状态与逐项截图。

脚本都会先检查所在平台的真实桌面环境；条件不满足时以退出码 `2` fail-closed，
断言失败以退出码 `1` 结束，全部通过时退出 `0`。

## 2. Windows：构建

在仓库根目录、已登录用户的 Session 1 或可用 SYSTEM 启动器中执行：

```powershell
$env:NAX_SRC = 'C:\path\to\nax-src'
$env:ZIG = 'C:\path\to\zig.exe'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-native.ps1
```

默认构建产物包括：

- `build-win\window_state_probe.exe`
- `build-win\keyboard_probe.exe`
- `build-win\monitor_probe.exe`
- `build-win\multiwindow.exe`
- `build-win\transform_probe.exe`

如果只需要单个目标，也可以使用现有 `-SingleTarget -Source ... -Output ...`
参数；smoke 脚本默认寻找上面的路径，可用参数覆盖。

## 3. Windows：运行

### 3.1 窗口状态 smoke

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\session1_exec.ps1 `
  -Script tests\smoke\window_state_windows_smoke.ps1 `
  -OutLog build-win\smoke\window_state\session1.log
```

也可以从 Session 1 的交互式 PowerShell 直接运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\window_state_windows_smoke.ps1
```

可选参数：`-Exe`、`-OutDir`、`-TimeoutSeconds`。默认产物目录为
`build-win\smoke\window_state\`。

### 3.2 多窗口、monitor/DPI、transform smoke

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\session1_exec.ps1 `
  -Script tests\smoke\desktop_windows_smoke.ps1 `
  -OutLog build-win\smoke\desktop\session1.log
```

可选参数：`-MultiwindowExe`、`-MonitorExe`、`-TransformExe`、`-OutDir`、
`-TimeoutSeconds`。默认产物目录为 `build-win\smoke\desktop\`，其中分为
`multiwindow\`、`monitor\`、`transform\` 三个子目录。

### 3.3 transform 后端矩阵

`desktop_windows_smoke.ps1` 覆盖默认后端的 transformed button 真实点击。
要分别验证 D3D11/DirectWrite-D2D 与 GDI/DIB/GDI-Text 的点击、命中、文本像素
和平稳退出，再从 Session 1 运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\session1_exec.ps1 `
  -Script tests\smoke\transform_windows_parity.ps1 `
  -OutLog build-win\smoke\transform-parity\session1.log
```

默认矩阵为 `Backends=d3d11,gdi` × `TextModes=d2d,gdi`，即四个组合：
`d3d11-d2d`、`d3d11-gdi`、`gdi-d2d`、`gdi-gdi`。脚本在每个组合中：

- 断言窗口标题的 `[windows-d3d11]`/`[windows-d3d11-warp]`/`[windows-win32-gdi]`
  标记与强制演示后端一致；
- 断言 stderr 出现 DirectWrite/D2D 或强制 GDI 文本诊断；
- 在 transformed button 区域统计 near-white label 像素（默认至少 40）；
- 用真实鼠标点击 purple centroid，断言 `click=1`，点击 original-only 区域不增加，
  第二次点击变为 `click=2` 且像素变化；
- `WM_CLOSE` 后断言进程退出 `0`。

若桌面没有 D3D11，脚本以退出码 `2` 明确阻塞，不把 GDI 回退伪装成 D3D11 通过。
可用 `-Backends gdi -TextModes d2d,gdi` 只跑 GDI 演示路径，但不能替代 D3D11 行。
产物按组合写入 `build-win\smoke\transform-parity\<backend>-<text>\`。

## 4. macOS：构建

在已登录的 Aqua 会话中，从仓库根目录执行：

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/keyboard_probe_smoke" \
  ./scripts/build-native-macos.sh \
  examples/keyboard_probe/keyboard_probe.n build-macos/keyboard_probe

NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/window_state_probe_smoke" \
  ./scripts/build-native-macos.sh \
  examples/window_state_probe/window_state_probe.n build-macos/window_state_probe
```

smoke 使用的 helper 会在运行时由脚本自行编译：

- `tests/smoke/macos_key_inject.m`
- `tests/smoke/macos_window_ctl.m`

脚本会拒绝在没有 Aqua、WindowServer、辅助功能权限或屏幕录制权限时继续。

## 5. macOS：运行

### 5.1 键盘 smoke

```bash
./tests/smoke/keyboard_macos_smoke.sh
```

可选环境变量：`NAXUI_KEYBOARD_SMOKE_BIN`、`NAXUI_KEYBOARD_SMOKE_OUTDIR`、
`NAXUI_KEYBOARD_SMOKE_TITLE`。默认产物目录为
`build-macos/smoke/keyboard/`，包含 `initial.png`、`after-right.png`、
`after-repeat.png`、`after-command.png`、应用日志与 key-inject 日志。

### 5.2 窗口状态 smoke

```bash
./tests/smoke/window_state_macos_smoke.sh
```

可选环境变量：`NAXUI_WINDOW_STATE_SMOKE_BIN`、
`NAXUI_WINDOW_STATE_SMOKE_OUTDIR`、`NAXUI_WINDOW_STATE_SMOKE_TITLE`。
默认产物目录为 `build-macos/smoke/window_state/`，包含逐动作截图、
`actions.log`、`app.log`、`keyinject.log` 和 helper 编译产物。

## 6. 验收断言

### Windows 窗口状态

- 初始窗口位置为 `120,90`，客户区包含可截图的非平坦 PNG；Tab 聚焦后
  `report-left` 返回 `mode=restored`、`borderless=0`、`known=1`。
- Right 最大化：probe `mode=maximized`，`IsZoomed` 为真，窗口几何匹配当前
  monitor 工作区。
- Home 恢复：probe `mode=restored`，位置回到 `120,90`，客户区为 `420x360`。
- End 全屏：probe `mode=fullscreen`，窗口几何匹配 monitor bounds。
- 全屏下 Down 移动和 PageUp 边框切换显式返回 `unsupported` 与
  `fullscreen-move-conflict` / `fullscreen-borderless-conflict`，状态不变。
- 还原后 Down 移动到 `40,60`；PageUp 边框模式设置 `WS_POPUP` 并去掉
  `WS_CAPTION`；PageDown 恢复标准边框。
- 边框模式下 Right 最大化与 End 全屏分别返回
  `borderless-maximize-conflict` / `borderless-fullscreen-conflict`。
- Up 最小化后 `IsIconic` 为真、完整桌面截图有效；Home 恢复后不再 iconic。
- `WM_CLOSE` 使进程退出且退出码为 `0`。

### Windows 多窗口 / monitor / transform

- 同一进程创建精确标题的 A/B 两窗，移动到并排位置后 A 在 B 左侧且不重叠。
- 两个客户区截图均为 `420x520` 且非平坦；UIA 暴露 `A counter: 0`、
  `B counter: 10`、`A increment` 和 `B increment`。
- 真实鼠标点击 A：只产生一条 `window=A ... count=1`，B 仍为 `10` 且像素哈希
  不变；点击 B：只产生 `count=11`，A 仍为 `1`。
- 关闭 A 后 B 仍存活并可再次 UIA 查值；关闭 B 后进程退出 `0`。
- monitor probe 输出 `count/primary/window_monitor/window_scale_milli` 与逐
  monitor 的 bounds/work area/scale；`count>=1`、唯一 primary、几何为正，
  并与 `[System.Windows.Forms.Screen]::AllScreens` 及 primary screen 容差匹配。
- transform fixture 的物理客户区按 `640x560` 等比缩放；紫色 region 像素数
  大于阈值并得到 centroid；真实点击 hit 区域产生且仅产生一条
  `[NaxUI] transform-probe click=1`，原始区域 miss 不增加，第二次 hit 后总数
  为两条且像素发生变化。
- transform 后端矩阵额外断言窗口标题与强制演示后端一致、文本路径诊断存在、
  transformed button 的 near-white label 像素数达到阈值；四个组合各自完成
  hit/miss/hit 并退出 `0`。D3D11 不可用时矩阵显式返回阻塞，不接受 GDI 伪装。
- `WM_CLOSE` 后 monitor 与 transform 进程均退出 `0`。

### macOS 键盘

- 构建并启动真实 Cocoa/Metal 键盘 probe；CGWindowList 报告同一 on-screen
  Cocoa window。
- Tab 聚焦后 Right down/up 顺序产生 `last=1002`、`repeat=0`、`clicks=0`，
  并保存非平坦 `after-right.png`。
- Right autorepeat 产生至少一条 `repeat=1` 的 down，最终以 `repeat=0` 的 up
  结束，`last=1002` 且 `clicks=0`。
- Command+A 产生 `last=1010`、`meta=1` 的 down/up，`clicks=0`，并保存
  `after-command.png`。
- 四个阶段截图均为完整 PNG、尺寸可读、颜色数达标；control `close` 后进程
  退出 `0`。

### macOS 窗口状态

- 初始 probe 窗口在 `120,90`，内容 `420x360`，CGWindow 可见且截图包含
  titlebar；`screen` 返回 primary frame/visible/work-area 与 scale。
- Tab 聚焦后 Left 报告初始 `mode=restored`、`borderless=0`、`known=1`。
- Right 最大化：probe `mode=maximized`，窗口 bounds 收敛到 primary visible
  frame；Home 恢复 `mode=restored` 和初始位置。
- End 全屏：`mode=fullscreen`，bounds 收敛到 primary screen frame。
- 全屏下 Down 移动、PageUp 边框切换分别返回 `fullscreen-move-conflict` /
  `fullscreen-borderless-conflict`，保持 fullscreen。
- 全屏后 Home 恢复，Down 移动到 `40,60`；PageUp strip titlebar，截图高度约
  等于内容高度；边框模式下 Right/End 返回对应 conflict。
- PageDown 恢复 titlebar 与标准边框；Up 最小化后 `mode=minimized`、
  CGWindow `onscreen=0`，桌面截图有效。
- 最后通过 control `close` 关闭，进程退出 `0`；每个动作都有
  `actions.log` 记录、probe 行与截图。

## 7. 当前验证状态

已做静态检查：

- `bash -n tests/smoke/keyboard_macos_smoke.sh`
- `bash -n tests/smoke/window_state_macos_smoke.sh`
- PowerShell AST parse：`tests/smoke/windows_gui_helpers.ps1`、
  `tests/smoke/window_state_windows_smoke.ps1`、
  `tests/smoke/desktop_windows_smoke.ps1`、
  `tests/smoke/transform_windows_parity.ps1`、`scripts/build-native.ps1`
- 在 Linux 上编译三个 probe（`window_state_probe`、`keyboard_probe`、
  `multiwindow`）做 Nax 语法检查
- `git diff --check` 检查已修改/新增文件

未执行：

- Windows Session 1 的 PowerShell GUI smoke
- macOS Aqua 的 shell/Objective-C GUI smoke
- Windows/macOS 真机截图、输入注入与窗口管理运行时证据
- Windows transform 后端矩阵（D3D11/D2D 与 GDI 文本）的真机执行

当前主机是 Linux；上面两项真机验证需要在对应平台执行后才能把状态从
“脚本就绪，等待执行”改为“已验证”。
