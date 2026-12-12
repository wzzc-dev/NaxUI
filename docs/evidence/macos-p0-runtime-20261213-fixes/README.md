# macOS P0 运行时修复证据（2026-12-13，Mac mini 本机 Aqua）

本目录记录 NaxUI macOS P0 三个运行时缺陷的修复证据：borderless 被误报
maximized、minimize 后立即读状态不稳定、Command+A keyup 丢失。所有窗口、
HID 键盘输入、截图和 monitor 数据都来自本机已登录的 Aqua 会话，不是
headless、静态断言或 shared-core 单测。

## 基线与身份

- 基线：`e4438f06771ce61f14bedaa17f5d1637110eef87`（`origin/main`，
  PR #66 已合并；本任务指定 SHA）。
- 修复分支：`wzzc-dev/macos-p0-runtime-fixes`。
- 宿主：macOS 26.3（build 25D125），arm64 Apple M4。
- 会话：`launchctl managername` = `Aqua`，`WindowServer` 正在运行。
- 主显示器：1920x1080 逻辑 / 3840x2160 物理，scale=2（2000 milli）。
- 工具链：仓库 pinned Nax `weekly.2026.50`，commit
  `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`，
  `nax v0.7.4 - release build 2026-12-10`，tarball SHA-256
  `ace4a973c21c4da4aa7fb7936f172cc9c17a7dd61217d46ba24436683aa01568`。
- Xcode：`/Applications/Xcode.app/Contents/Developer`，Apple clang 17.0.0。

身份原始输出见 `identity/identity.txt`；二进制 SHA-256 与 Mach-O 身份见
`identity/binaries.txt`。

## 修复内容（只改 macOS 实现/测试/证据）

1. **borderless 误报 maximized**
   - `nu_window_mode` 先处理 fullscreen、pending mode、真实 minimized；
     borderless 且非 fullscreen/minimized 时直接返回 `RESTORED`，不再依赖
     对 borderless 不可信的 `isZoomed`。
   - `nu_window_set_mode(MAXIMIZED/FULLSCREEN)` 对 borderless 仍保持显式
     fail-closed（`unsupported` + conflict detail）。
   - `nu_window_set_mode(RESTORED)` 在 borderless 时不再调用 `zoom:`。
2. **minimize 后状态读不稳定**
   - 每个窗口增加原子 `pending_mode`。`set_mode(MINIMIZED)` 发布
     `MINIMIZED` 后调用 `miniaturize:`；`set_mode(RESTORED)` 从
     miniaturized 恢复时发布 `RESTORED` 后调用 `deminiaturize:`。
   - `windowDidMiniaturize:` / `windowDidDeminiaturize:` 清除 pending；
     `nu_window_mode` 在 pending 期间返回请求的 mode。没有 sleep 掩盖竞态，
     setter 也没有改成“返回 0 但已执行”。
3. **Command+A keyup 丢失**
   - 增加 AppKit local key monitor：仅当 key window 的 content view 是
     `NaxUIView` 时，对 Command+A/C/V/X 的 keyDown 直接走
     `nui_handle_key_event` 并消费菜单 key equivalent；对应 keyUp 走
     `nui_handle_key_up_event`。已有 key token 表保证 down/up 对称且不会
     重复上报；repeat 标记来自真实 NSEvent。
   - 非 NaxUI 窗口（例如 NSOpenPanel/NSSavePanel/WKWebView 窗口）不拦截，
     Ctrl 组合、IME 和文本输入路径保持原行为。
4. **borderless 无法成为 key window**
   - 引入 `NaxUIWindow : NSWindow`，覆盖 `canBecomeKeyWindow` 和
     `canBecomeMainWindow` 返回 `YES`；borderless 切换后重新
     `makeKeyAndOrderFront:` 和 `makeFirstResponder:`。
   - 真实 Aqua 断言 `can-key=1 key=1 can-main=1 responder=1`，且
     borderless 期间真实 HID `report-left` 仍到达 core；不再依赖
     test-control `focus-window` workaround。
5. **测试控制日志（仅 test-control）**
   - 修复 `key <name>` 控制命令缺少 `SMOKE action=key name=` 输出的基线
     缺陷，使现有 IME/焦点 smoke 能跑到 IME 断言；同时修正 `key-up`
     日志名称。

## 精确构建命令

```bash
cd /Volumes/Data/Code/NaxUI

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

NAXUI_BUILD_SHARED_BINARIES=0 NAXUI_COPY_RUN_BINARIES=0 \
  NAXUI_MACOS_SMOKE_OUTPUT=build-macos/rich_editor_smoke \
  ./scripts/build-native-macos.sh \
    examples/rich_editor/native.n build-macos/rich_editor
```

## 精确运行命令

```bash
EV="$PWD/docs/evidence/macos-p0-runtime-20261213-fixes"

NAXUI_WINDOW_STATE_SMOKE_BIN="$PWD/build-macos/window_state_probe_smoke" \
  NAXUI_WINDOW_STATE_SMOKE_OUTDIR="$EV/window-state" \
  ./tests/smoke/window_state_macos_smoke.sh \
    >"$EV/window-state/smoke.stdout.log" \
    2>"$EV/window-state/smoke.stderr.log"
echo $? >"$EV/window-state/exit.txt"

NAXUI_KEYBOARD_SMOKE_BIN="$PWD/build-macos/keyboard_probe_smoke" \
  NAXUI_KEYBOARD_SMOKE_OUTDIR="$EV/keyboard" \
  ./tests/smoke/keyboard_macos_smoke.sh \
    >"$EV/keyboard/smoke.stdout.log" \
    2>"$EV/keyboard/smoke.stderr.log"
echo $? >"$EV/keyboard/exit.txt"

NAXUI_SMOKE_BIN="$PWD/build-macos/multiwindow_smoke" \
  NAXUI_SMOKE_OUTDIR="$EV/multiwindow" \
  ./tests/smoke/multiwindow_macos_smoke.sh \
    >"$EV/multiwindow/smoke.stdout.log" \
    2>"$EV/multiwindow/smoke.stderr.log"
echo $? >"$EV/multiwindow/exit.txt"

NAXUI_SMOKE_BIN="$PWD/build-macos/rich_editor_smoke" \
  NAXUI_SMOKE_OUTDIR="$EV/ime-focus" \
  NAXUI_RICH_EDITOR_SCREENSHOT="$EV/ime-focus/native-rich-editor.png" \
  ./tests/smoke/rich_editor_macos_smoke.sh \
    >"$EV/ime-focus/smoke.stdout.log" \
    2>"$EV/ime-focus/smoke.stderr.log"
echo $? >"$EV/ime-focus/exit.txt"

# monitor/DPI：真实窗口 + test-control 关闭
ROOT="$PWD"
OUT="$EV/monitor"
( cd "$OUT" && exec env NAXUI_MACOS_CONTROL_FILE="$OUT/controls.txt" \
    "$ROOT/build-macos/monitor_probe_smoke" > "$OUT/app.log" 2>&1 ) &
APP=$!
for i in {1..100}; do grep -Fq 'monitor-probe: count=' "$OUT/app.log" && break; sleep 0.1; done
echo close >>"$OUT/controls.txt"
wait $APP
echo $? >"$OUT/exit.txt"
```

## Pass / Fail 矩阵

| 用例 | 证据 | 退出码 | 结果 |
| --- | --- | --- | --- |
| borderless-on 后 mode=restored | `window-state/actions.log`、`window-state/smoke.stdout.log` | 0 | PASS：`mode=0 mode_name=restored borderless=1`，bounds `40,60 420x360` |
| borderless 真实键盘焦点 | `window-state/app.log` | 0 | PASS：`SMOKE action=key-state id=0 can-key=1 key=1 can-main=1 main=1 responder=1`；随后 HID `report-left` 到达 core |
| borderless 下 maximize/fullscreen fail-closed | 同上 | 0 | PASS：`unsupported` + `borderless-maximize-conflict` / `borderless-fullscreen-conflict`，mode 仍 restored |
| borderless-off 后 maximize/restore | `window-state/actions.log` | 0 | PASS：先 maximize 到工作区 `0,30 1920x986`，再 restore 到 `120,122 420x392` |
| minimize 立即 mode=minimized | `window-state/actions.log` | 0 | PASS：probe 同一行 `mode=2 mode_name=minimized`，CGWindowList `onscreen=0` |
| minimize 后 restore | `window-state/app.log`、`actions.log` | 0 | PASS：`SMOKE action=set-mode id=0 requested=0 result=1 observed=0`，`onscreen=1`，后续 report `mode=0 restored` |
| keyboard Right down/up | `keyboard/app.log` | 0 | PASS：`last=1002 direction=up ... repeat=0`，`clicks=0` |
| keyboard autorepeat | 同上 | 0 | PASS：出现 `repeat=1` down，最终 up `repeat=0` |
| Command+A down/up | `keyboard/app.log`、`keyboard/keyinject.log` | 0 | PASS：`last=1010 direction=down/up ... meta=1 repeat=0`，`clicks=0` |
| Command+A repeat 不误报 | 同上 | 0 | PASS：repeat down 后以 `direction=up ... meta=1 repeat=0` 结束 |
| multiwindow | `multiwindow/` | 0 | PASS：两窗 A/B、per-window Metal、输入/滚动/模态/关闭隔离 |
| monitor / DPI | `monitor/app.log` | 0 | PASS：`count=1 primary=0 window_monitor=0 window_scale_milli=2000`，frame `0,0 1920x1080`，work area `0,30 1920x986`，`valid=1` |
| 焦点/键盘/IME 回归 | `ime-focus/` | 0 | PASS：rich editor IME preedit/commit、focused a11y、Cmd+A/C/X/V 往返、选中/退格均通过 |
| 额外 native_counter macos smoke | `additional/native-counter-smoke/app.log` | 1 | **FAIL（未修复，超出本任务范围）**：脚本在 `wheel scroll did not move the tall window content` 提前失败；滚动路径未在本 PR 修改 |

核心 Nax 套件（非 Aqua）也复跑通过：`tests/keyboard/keyboard.n` 8/8、
`tests/events/events.n` 10/10、`tests/multiwindow/multiwindow.n` 7/7。

## 原始日志与截图

- `window-state/smoke.stdout.log`、`window-state/smoke.stderr.log`、
  `window-state/app.log`、`window-state/keyinject.log`、
  `window-state/actions.log`、`window-state/exit.txt`。
- `window-state/09-borderless-on.png`：borderless，高 720px；
  `window-state/13-maximize.png`：borderless-off 后最大化；
  `window-state/15-minimize.png`：minimize 后桌面截图。
- `keyboard/smoke.stdout.log`、`keyboard/smoke.stderr.log`、
  `keyboard/app.log`、`keyboard/keyinject.log`、`keyboard/exit.txt`。
- `keyboard/after-command.png`、`keyboard/after-command-repeat.png`：真实
  Command+A 截图。
- `multiwindow/smoke.stdout.log`、`multiwindow/app.log`、
  `multiwindow/initial-*.png`、`multiwindow/exit.txt`。
- `monitor/app.log`、`monitor/smoke.stdout.log`、`monitor/exit.txt`。
- `ime-focus/smoke.stdout.log`、`ime-focus/smoke.stderr.log`、
  `ime-focus/app.log`、`ime-focus/controls.txt`、`ime-focus/exit.txt`。

所有截图均由真实 `screencapture -x -o -l <cocoa-window>`（minimize 为全桌面
`screencapture -x`）生成，不是离屏 PNG。日志中保留原始 `RENDER backend=metal
first-frame=1 ... device=Apple M4`，表明本轮证据来自真实 Cocoa + Metal 运行时。

## 说明

- 本 PR 只包含 `native/macos.m`、两个 macOS smoke 脚本和本证据目录；没有
  修改 Linux/Windows 代码，没有合并其他分支或 PR。
- `additional/native-counter-smoke` 的 wheel-scroll 失败是额外尝试的旧 smoke
  在既有滚动断言处退出，与本 PR 的 borderless/minimize/Command keyup 修改
  无关；按要求没有在本任务里修它。
