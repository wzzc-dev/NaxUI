# 2026-12-12 生产级回归证据

基线：`main` / `0fa6e7e`；以下结果在本轮提交前的工作树上执行。全部在 Linux x86_64 主机运行；不代表 macOS/Windows 真机 GUI 通过。

## 共享 core / 布局 / 模型

```bash
./scripts/test-nax.sh
./scripts/test-nax.sh tests/keyboard/keyboard.n
```

- `./scripts/test-nax.sh`：退出码 0，22/22 套件，**290/290** 断言通过；
  `tests/tests.n` 为 **43/43**（含 select popup 可访问菜单回归）。
- `tests/keyboard/keyboard.n`：退出码 0，**8/8**。
- 原始日志：`nax-full.log`、`nax-keyboard.log`、`nax-summary.txt`。
- 边界：这是共享 Nax 逻辑测试，不是任何平台的 GUI 运行时证据。

## Linux GUI 运行时

```bash
bash tests/smoke/keyboard_linux_smoke.sh
bash tests/smoke/monitor_linux_smoke.sh
bash tests/smoke/window_state_linux_smoke.sh
NAXUI_SMOKE_BACKEND=x11 bash tests/smoke/window_state_linux_smoke.sh
bash tests/smoke/multiwindow_linux_smoke.sh
bash tests/smoke/gpu_capacity_smoke.sh
bash tests/smoke/transform_linux_smoke.sh
bash tests/smoke/atspi_smoke.sh
NAXUI_ORCA_SCENARIOS=overlay,widgets bash scripts/audit-linux-orca-a11y.sh
```

- keyboard：GTK/X11 两个真实窗口均 `keyboard-linux-smoke PASS`。
- monitor/DPI：GTK 1x、GTK `GDK_SCALE=2`、X11/XRandR 三条路径全部 `PASS`；单屏 1280×1024，2x 报告 `640×512` 逻辑几何和 `scale_milli=2000`，证据在 `docs/evidence/linux-monitor-20261212/`。
- window state：GTK 与 X11 均 `window-state-linux-smoke PASS`；覆盖 maximize/restore/minimize/fullscreen/position/borderless。
- multiwindow：Xvfb 下两个真实 GTK 窗口，关闭 A 后 B 像素不变，`multiwindow-linux-smoke PASS`。
- GL/GPU capacity：四个队列超限均累计 dropped count、首次各打印一次诊断、退出时汇总，`PASS`。
- transform：GTK3+GtkGLArea、X11/EGL、Cairo 三后端均 `PASS`；translate/rotate/scale/嵌套 transform 像素检查通过，transformed button 真实点击 `click=1`/`click=2`。证据在 `docs/evidence/linux-transform/`；旋转 GL clip 是保守 AABB，GL 文本走纹理仿射。
- AT-SPI：真实 GTK3 + AT-SPI 语义树、textbox value、button action；caret/selection 读写侧均覆盖多字节 `你好🙂B`、反向选区、越界 clamp、空/全选、inactive、`text-caret-moved`/`text-selection-changed`，`PASS`；多选区 `addSelection`/`getNSelections`/`getSelection` 的重叠合并、按索引删除和 16 选区容量 fail-closed 由 `docs/evidence/linux-atspi-multiselect-20261212/` 单独验证。
- Orca overlay/widgets：真实 Orca + speech-dispatcher，两个场景均 `status=pass`：modal 关闭无残留、popover/menu 角色正确、toast `Draft saved` 一次朗读、Cancel 朗读、tablist/table/list 无 `unknown` 角色。证据在 `docs/evidence/linux-overlay-ax/`。
- Orca counter/form：真实 Orca + speech-dispatcher，counter **29/29**、form **63/63**（61 条功能/语音 + 2 条 `object:announcement` 事件断言）全部通过；Space/多选、select Banana、`3 selected` 和 combobox notification 已覆盖。证据在 `docs/evidence/linux-orca-counter-form-20261212/`。
- 原始日志：`linux-*.log`、`gpu-capacity-smoke.log`。
- AT-SPI 原始日志：`atspi-tree.log`、`atspi-selection.log`、`atspi-selection-native.log`、`atspi-native.log`。

## Web 三引擎

```bash
NAXUI_WEB_BIN_DIR=/tmp/naxui-web-e2e-full/bin \
NAXUI_WEB_E2E_SKIP_BUILD=1 \
LD_LIBRARY_PATH=/tmp/pw-deps/root/usr/lib/x86_64-linux-gnu \
./scripts/test-web-e2e.sh --project=webkit
```

- 全量 222 例：**220 passed / 2 skipped / 0 failed**。
- Chromium 74/74；Firefox 73 passed + 1 Chromium-only skipped；WebKit 73 passed + 1 Chromium-only skipped。
- 第一次 WebKit 运行 69 个 launch 失败是宿主缺库，不是页面断言失败；补齐 `libevent-2.1-7t64`、`libgstreamer-plugins-bad1.0-0`、`libavif16` 后重跑全绿。
- 2026-12-12 本轮独立复核再次得到 WebKit `73 passed / 1 skipped / 0 failed`，exit 0；确认 audit 中 69 个失败是未设置 `LD_LIBRARY_PATH` 的宿主依赖问题。
- Playwright WebKit `webkit-2388` 不等于真实 Safari。
- 原始日志：`webkit-rerun.log`、`web-smoke.log`。

## Windows 源码编译门禁

```bash
zig cc -target x86_64-windows-gnu -c -std=c11 -Wall -Wextra -Werror \
  native/win32.c -o /tmp/win32-clean.o
```

- Zig 0.14.1 交叉编译，退出码 0，无警告。
- 同一严格门禁也覆盖 `EnumDisplayMonitors`/`GetMonitorInfoW`/lazy DPI monitor 代码；原始日志在 `docs/evidence/linux-monitor-20261212/win32-strict-compile.log`。
- 已在 `.github/workflows/windows.yml` 增加同一严格编译步骤。
- 边界：仅证明源码可编译，不是 Windows 真机 GUI/窗口状态 smoke。

## macOS

- `native/macos.m` 的窗口状态/位置/边框已接入 Cocoa `NSWindow`；当前主机无 macOS 工具链和 Aqua 会话，未在本轮编译或运行。
- macOS CI 已有 Objective-C 语法检查；真实 Aqua 窗口状态 smoke 仍是待补证据。
