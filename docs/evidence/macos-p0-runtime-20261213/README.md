# macOS P0 Aqua 运行时证据（2026-12-13，Mac mini 本机）

本目录记录 NaxUI macOS 后端的真实 Aqua 运行时证据。所有窗口、输入、截图与
monitor 数据都来自本机已登录的 Aqua 会话，不是 headless、静态检查或
shared-core 单测。

## 环境与身份

- 宿主：macOS 26.3（build 25D125），arm64，Apple M4。
- 会话：`launchctl managername` = `Aqua`，`WindowServer` 正在运行，console
  用户已登录；主显示器 3840x2160（逻辑 1920x1080，scale=2）。
- 基线：`6e97b55844826de6f6401f7c76e5ff6a394fc73e`（`origin/main`，
  handoff 基线）。`https://github.com` 的 443 直连不可用，改用
  `github-ssh`（`ssh://ssh.github.com:443`）执行 `git fetch` / `git ls-remote`
  核实远端 `main` 仍是 `6e97b55`。
- 分支：`wzzc-dev/naxui-macos-p0-aqua`（从上述基线独立开出的证据分支）。
- 工具链：仓库 pinned 的 Nax `weekly.2026.50`，commit
  `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`，platform `darwin-arm64`，
  SHA-256 `ace4a973…01568`，应用仓库自带两个 patch
  （`nax-float-constant-key.patch`、`nax-windows-rename-replace.patch`）。
  `nax --version` = `nax v0.7.4 - release build 2026-12-13`。
- Xcode：`/Applications/Xcode.app/Contents/Developer`，Apple clang 17.0.0。
- 辅助权限：`macos_key_inject check` 返回
  `accessibility=1 screen_capture=1 trusted=1`，因此 HID 注入与
  `screencapture` 都是真实系统路径。

工具链与宿主机原始输出见 `identity/identity.txt`；二进制身份（arm64
Mach-O、`macos-cocoa-metal-coregraphics`、`RENDER backend=metal
first-frame=1`）见 `identity/binaries.txt`。

每次运行日志里都出现：

```
[NaxUI] render candidate=metal device=Apple M4
[NaxUI] macOS Cocoa present-candidates=metal,coregraphics candidate=metal reason=- window-id=0 window-count=1
RENDER backend=metal first-frame=1 frames=1 drawable=... device=Apple M4 ...
```

所以本文所有“通过”项都指 **真实 Aqua + Cocoa + Metal**，不是静态断言。

## 精确命令

```bash
# 工具链（本地复用已下载的 checksum-verified tarball）
cp /Volumes/Data/Code/NaxUI/.toolchain/nax-weekly.2026.50.tar.gz .toolchain/
./scripts/bootstrap-nax.sh

# 构建（pinned Nax，darwin_arm64）
NAXUI_BUILD_SHARED_BINARIES=0 NAXUI_COPY_RUN_BINARIES=0 \
  NAXUI_MACOS_SMOKE_OUTPUT=build-macos/window_state_probe_smoke \
  ./scripts/build-native-macos.sh \
    examples/window_state_probe/window_state_probe.n build-macos/window_state_probe

NAXUI_BUILD_SHARED_BINARIES=0 NAXUI_COPY_RUN_BINARIES=0 \
  NAXUI_MACOS_SMOKE_OUTPUT=build-macos/keyboard_probe_smoke \
  ./scripts/build-native-macos.sh \
    examples/keyboard_probe/keyboard_probe.n build-macos/keyboard_probe

NAXUI_BUILD_SHARED_BINARIES=0 NAXUI_COPY_RUN_BINARIES=0 \
  NAXUI_MACOS_SMOKE_OUTPUT=build-macos/multiwindow_smoke \
  ./scripts/build-native-macos.sh \
    examples/multiwindow/multiwindow.n build-macos/multiwindow

NAXUI_BUILD_SHARED_BINARIES=0 NAXUI_COPY_RUN_BINARIES=0 \
  NAXUI_MACOS_SMOKE_OUTPUT=build-macos/monitor_probe_smoke \
  ./scripts/build-native-macos.sh \
    examples/monitor_probe/monitor_probe.n build-macos/monitor_probe

# 真实 Aqua smoke（注意：脚本会 cd 到 OUTDIR，BIN 必须用绝对路径）
NAXUI_WINDOW_STATE_SMOKE_BIN="$PWD/build-macos/window_state_probe_smoke" \
  ./tests/smoke/window_state_macos_smoke.sh

NAXUI_KEYBOARD_SMOKE_BIN="$PWD/build-macos/keyboard_probe_smoke" \
  ./tests/smoke/keyboard_macos_smoke.sh

NAXUI_SMOKE_BIN="$PWD/build-macos/multiwindow_smoke" \
  NAXUI_SMOKE_OUTDIR="$PWD/build-macos/smoke/multiwindow" \
  ./tests/smoke/multiwindow_macos_smoke.sh

# monitor/DPI：真实窗口 + test-control 关闭
( cd build-macos/smoke/monitor && \\
  env NAXUI_MACOS_CONTROL_FILE="$PWD/controls.txt" \\
  "$PWD/../../monitor_probe_smoke" > "$PWD/app.log" 2>&1 ) &
# 等待 monitor-probe 行后写入 close
```

## Pass / Fail 矩阵

| 用例 | 证据 | 退出码 | 结果 |
| --- | --- | --- | --- |
| window-state：初始 / restore / position move | `window-state/actions.log` | 1（脚本整体） | PASS：初始 `120,90 420x360`，move 到 `40,60`，mode=restored |
| window-state：maximize | 同上 | 1（脚本整体） | PASS：mode=maximized，bounds `0,30 1920x986`（工作区） |
| window-state：fullscreen | 同上 | 1（脚本整体） | PASS：mode=fullscreen，bounds `0,0 1920x1080`（屏幕） |
| window-state：fullscreen 下 move / borderless | 同上 | 1（脚本整体） | PASS：显式 `unsupported`，detail `fullscreen-move-conflict` / `fullscreen-borderless-conflict`，保持 fullscreen |
| window-state：borderless-on | `window-state/smoke.stdout.log` | 1 | **FAIL**：窗口确实变 borderless、bounds `420x360`（标题栏消失），但 probe 报 `mode=1 maximized`，脚本期望 `mode=0` |
| window-state：borderless 下 maximize / fullscreen | `window-state-ext/` | 1 | PASS（动作层）：显式 `borderless-maximize-conflict` / `borderless-fullscreen-conflict`，bounds 未变；仍带 borderless mode=1 偏差 |
| window-state：borderless-off | `window-state-ext/` | 1 | PASS：`borderless=0` 且 mode 回到 restored，标题栏恢复 |
| window-state：minimize | `window-state-ext/` | 1 | **FAIL（仅状态读取）**：CGWindowList `onscreen=0`、桌面截图有效，probe 立即报 `mode=0 restored`，脚本期望 `mode=2 minimized` |
| keyboard：keydown/keyup | `keyboard/app.log` | 1 | PASS：Right `down=1 ups=1 last=1002 clicks=0` |
| keyboard：autorepeat | 同上 | 1 | PASS：出现 `repeat=1` 的 down，最终 `repeat=0` 的 up，`clicks=0` |
| keyboard：Command modifier | 同上 | 1 | **部分 PASS**：Command+A down 出现 `last=1010 meta=1`，但 keyup 未到达；脚本等待 `direction=up meta=1` 超时 |
| multiwindow | `multiwindow/` | 0 | PASS：两窗 A/B 均为真实 Cocoa 窗口，per-window Metal framebuffer 不同，状态/输入/滚动/模态/关闭隔离全部通过 |
| monitor / DPI | `monitor/app.log` | 0 | PASS：`count=1 primary=0 window_monitor=0 window_scale_milli=2000`，monitor `0,0 1920x1080`，work area `0,30 1920x986`，`valid=1` |

说明：`window-state` 与 `keyboard` 退出码 1 是因为脚本在对应断言处主动
`fail` 退出；前面的 PASS 项是脚本自己打印的逐项断言，不是推断。

## 关键失败与根因（file/line）

### 1. borderless 窗口被报告为 maximized

- 现象：`borderless-on` 后窗口是 `420x360`、`borderless=1`、标题栏消失，
  但 `window_mode` 返回 `MAXIMIZED`。
- 根因：`native/macos.m:8122` 的 `nu_window_mode` 用
  `window.isZoomed`（`native/macos.m:8129`）判断最大化。AppKit 对
  borderless `NSWindow` 直接返回 `isZoomed=1`，即使几何是 restored。
- 独立复现（`probes/zoom-titled-borderless-titled.txt`）：

  ```
  titled isZoomed=0 style=15 h=392
  borderless isZoomed=1 style=0 h=360
  titled-again isZoomed=0 style=15 h=392
  ```

- 影响：`borderless` 状态期间 `window_mode` 不可信；本任务按
  “不修改 macOS 实现” 约束只记录，不修 `native/macos.m`。

### 2. minimize 后 probe 立即读到 restored

- 现象：minimize 返回 `ok`，CGWindowList 已 `onscreen=0`，桌面截图有效，
  但同一行 probe 输出 `mode=0 restored`。
- 根因：`native/macos.m:8092` 的 `nu_window_set_mode(MINIMIZED)` 只调用
  异步 `[window miniaturize:nil]`，probe 紧接着同步读
  `window.isMiniaturized`（`native/macos.m:8128`）时尚未生效。
- 独立复现（`probes/minimize-async.txt`）：立即读仍 `isMini=0`，
  800ms 后变为 `isMini=1 onscreen=0`。
- 影响：动作本身成功，状态读取存在时序窗口；需要 probe 延迟复查或
  后端在 miniaturize 完成后同步状态。

### 3. Command+A 的 keyup 未到达 view

- 现象：`keyboard-probe ... last=1010 direction=down ... meta=1` 出现，
  但始终没有 `direction=up`；脚本等待超时。
- 关联代码：`native/macos.m:4559` 的 `keyDown:` 会把 Command/Control+A
  走 `nui_handle_key_event`（`native/macos.m:7674`），
  keyup 路径在 `native/macos.m:4605`。Command+A 是 AppKit 标准
  “Select All” key equivalent，macOS 可能在 keyDown 后消费 keyUp。
- 影响：快捷键 keydown/modifier 路径已验证；keyup 语义需后续确认是否
  应显式绕过菜单 key equivalent。

### 4. 证据脚本自身的两个 macOS bash 3.2 缺陷（已修）

`tests/smoke/window_state_macos_smoke.sh` 和
`tests/smoke/keyboard_macos_smoke.sh` 原本无法跑过启动阶段：

- `native/macos.m:7944` 打印的是 `macOS window id=%d`（空格），脚本却用
  `s/.*window-id=...` 提取，`WINDOW_ID` 永远为空。已改为
  `s/.*window[ -]id=.../`。
- `wait_bounds` 在 macOS bash 3.2 下用
  `IFS=',' read ... <<<"$(info_field bounds)"`，`IFS=,` 会泄漏进命令替换，
  导致 helper 不再按空白分词、bounds 永远解析为空。已改为先取
  `bounds="$(info_field bounds)"` 再 `IFS=',' read`。

这两个修复只在 `tests/smoke/`，没有改 macOS 实现。

### 5. borderless 后需要显式恢复 key window

canonical 脚本在 `borderless-on` 后继续注入 `report-left` 时会卡住：
borderless `NSWindow` 的 `canBecomeKey=0`
（`probes/keywindow-titled-borderless.txt`），一旦失去 key 状态，
`WCTL activate` 不足以恢复键盘投递。test-control 的
`focus-window 0` 可以显式恢复（`probes/borderless-key-focus.txt`：
`focused=1 key=1`，随后 key 123 正常产生 report-left）。

本任务的 `window-state-ext/` 是**辅助运行**，在每次注入前显式
`focus-window 0`，并只放宽“borderless 期间 mode 必须为 0”这一条已知偏差；
其余断言（borderless flag、bounds、conflict detail、borderless-off、
minimize 的 onscreen 等）保持原样。它不是 canonical 脚本的替代。

## 真实 Aqua vs compile/static

| 结论 | 类型 |
| --- | --- |
| maximize/restore/fullscreen/position/fullscreen 冲突 | 真实 Aqua runtime（CGWindowList + HID key + 截图） |
| borderless on/off、borderless 冲突 | 真实 Aqua runtime（窗口 bounds/截图/flag 均为真） |
| borderless 期间 `mode`、minimize 立即 `mode` | 真实 Aqua runtime 中观察到的状态偏差 |
| keydown/keyup/repeat/Command modifier | 真实 HID 事件注入 + 真实 Cocoa view 回调 |
| Command+A keyup | 真实运行时未观察到；结论只到 keydown |
| multiwindow 隔离 | 真实 Aqua，两个 Cocoa 窗口、两套 Metal framebuffer |
| monitor/DPI/work area/scale | 真实 Aqua `NSScreen` 几何，scale=2（2000 milli） |
| Mach-O/backend 字符串、`file`/`strings` | 编译/静态身份检查，不是运行时 |

## 截图索引

- `screenshots/initial.png`：初始 420x360 内容 + titlebar。
- `screenshots/02-maximize.png`：最大化到工作区。
- `screenshots/04-fullscreen.png`：全屏到屏幕 bounds。
- `screenshots/09-borderless-on.png`：borderless，无 titlebar，高 720px。
- `screenshots/12-borderless-off.png`：titlebar 恢复，高 784px。
- `screenshots/13-minimize.png`：minimize 后桌面截图，窗口 `onscreen=0`。
- `screenshots/keyboard-*.png`：键盘 probe 的初始 / Right / repeat 画面。
- `screenshots/multiwindow-*.png`：A、B、双窗截图。

## 复现与证据完整性

- 原始 stdout/stderr、app.log、keyinject.log、actions.log 均在对应子目录。
- `window-state/exit.txt` = 1，`window-state-ext/exit.txt` = 1，
  `keyboard/exit.txt` = 1，`multiwindow/exit.txt` = 0，
  `monitor/exit.txt` = 0。
- 所有截图都由 `screencapture -x -o -l <cocoa-window>`（或 minimize 的
  全桌面 `screencapture -x`）生成，非离屏 PNG。
- 失败项已如实保留为 FAIL；没有把 `unsupported` 伪造成 `ok`，也没有
  用 shared-core 断言替代 Aqua 运行。
