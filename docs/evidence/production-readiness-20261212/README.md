# 2026-12-12 生产级回归证据

基线：`main` / `51cc266`；以下结果在 Linux x86_64 主机运行。Linux 结果不能替代 macOS/Windows 真机 GUI；Windows 11 Session 1 的 counter/NVDA/UIA/WebView2 证据另见 `docs/windows-bringup.md`，macOS Aqua 证据另见 `docs/macos-bringup.md`。

## 共享 core / 布局 / 模型

```bash
./scripts/test-nax.sh
./scripts/test-nax.sh tests/keyboard/keyboard.n
```

- `./scripts/test-nax.sh`：退出码 0，22/22 套件，**309/309** 断言通过；
  `tests/tests.n` 为 **62/62**（含 select popup 可访问菜单回归、文本测量
  缓存 4 项、layout/arrange/paint 整树缓存 15 项）。
- `tests/keyboard/keyboard.n`：退出码 0，**8/8**。
- 原始日志：`nax-full-309-20261212.log`（本轮 309/309）、
  `nax-full-layout-paint-cache-20261212.log`（整树缓存阶段 306/306）、
  `nax-full-text-cache-20261212.log`（文本缓存阶段 294/294）、
  `nax-full.log`、`nax-keyboard.log`、`nax-summary.txt`（后者是更早一轮
  的 279/279 摘要，测试数差异来自后续新增 events 和缓存用例）。
- 本轮摘要：`nax-summary-309-20261212.txt`；逐套件 PASS、
  `TOTAL PASS 309/309`、`FAILED_TEST_NAMES (none)`，与原始日志逐字节一致。
- 最终组合树复跑（文本测量缓存 + 增量 DOM patch + layout/paint 整树缓存 +
  对齐测试断言修正）：`nax-full-309-20261212.log`，22/22
  套件 **309/309**，退出码 0。此前首次组合复跑发现
  `tests/alignment/alignment.n` 仍断言旧的
  `restoreScrolling(scrolls)` 签名，已改为 DOM patch 后的
  `restoreScrolling(scrolls,patched)`。
- 边界：这是共享 Nax 逻辑测试，不是任何平台的 GUI 运行时证据。

### 布局/绘制整树缓存

2026-12-12 新增：

- `core/layout.n`：256 个 root 布局结果、256 个 root measurement、512 个
  arranged subtree 缓存；key 含子树 fingerprint、约束、viewport、clip、
  direction、主题/字体/hook revision。`layout_cache_stats()` 暴露
  root/measure/subtree 命中、miss、eviction、size、capacity 和实际
  measure/arrange 调用数。
- `core/paint.n`：64 槽根级有界 display-list 命令缓存；key 含整树/盒/
  上下文 fingerprint，动画树 bypass，图像/SVG/rich/flush 保留为延迟命令，
  重放时读取当前后端/资源状态。`paint_cache_stats()` 暴露 hits/misses/
  evictions/size/capacity/commands_recorded/commands_replayed。
- 缓存复核同时修复了 `core/core.n::reset_text_cache()`：显式清空文本测量
  缓存后现在递增布局 revision，避免布局缓存继续返回基于旧文本度量的结果；
  对应回归测试已并入上述 15 项。
- `tests/tests.n` 增加 15 项：root 复用、内容/宽度/主题/字体/measure hook
  失效、256/512 容量边界、继承方向 key、root 结果一致性、paint 文本/样式/
  box 失效、viewport/clip/transform 上下文、动画 bypass、图像延迟重放、
  64 槽容量边界、floating 层与兄弟 z 序、2 万节点重复基准，以及
  `reset_text_cache()` 后布局 revision 失效和文本缓存重置回归。
- 2 万节点基准（本机 `weekly.2026.50`，仅记录，不做严格 A/B）：
  layout `first_ms=890 repeat_layouts=20 repeat_ms=2332 root_hits=20
  root_misses=1 measure_calls=40001 arrange_calls=20001`；paint
  `first_ms=629 repeat_paints=20 repeat_ms=4753 hits=20 misses=1
  commands_recorded=20000 commands_replayed=420000`。
- 边界：每帧仍递归计算整树 fingerprint；尚无 signal 级路径脏标记，
  paint 缓存是根级而非子树级且只有 64 槽。不能把命中率当作选择性失效或
  稳定性能收益的证据。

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
NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR=docs/evidence/linux-wayland-atspi-20261212 \
  bash tests/smoke/wayland_atspi_smoke.sh
NAXUI_ORCA_SCENARIOS=overlay,widgets bash scripts/audit-linux-orca-a11y.sh
```

- keyboard：GTK/X11 两个真实窗口均 `keyboard-linux-smoke PASS`。
- monitor/DPI：GTK 1x、GTK `GDK_SCALE=2`、X11/XRandR 三条路径全部 `PASS`；单屏 1280×1024，2x 报告 `640×512` 逻辑几何和 `scale_milli=2000`，证据在 `docs/evidence/linux-monitor-20261212/`。
- window state：GTK 与 X11 均 `window-state-linux-smoke PASS`；覆盖 maximize/restore/minimize/fullscreen/position/borderless。
- multiwindow：Xvfb 下两个真实 GTK 窗口，关闭 A 后 B 像素不变，`multiwindow-linux-smoke PASS`。
- GL/GPU capacity：四个队列超限均累计 dropped count、首次各打印一次诊断、退出时汇总，`PASS`。
- transform：GTK3+GtkGLArea、X11/EGL、Cairo 三后端均 `PASS`；translate/rotate/scale/嵌套 transform 像素检查通过，transformed button 真实点击 `click=1`/`click=2`。证据在 `docs/evidence/linux-transform/`；旋转 GL clip 是保守 AABB，GL 文本走纹理仿射。
- AT-SPI：真实 GTK3 + AT-SPI 语义树、textbox value、button action；caret/selection 读写侧均覆盖多字节 `你好🙂B`、反向选区、越界 clamp、空/全选、inactive、`text-caret-moved`/`text-selection-changed`，`PASS`；多选区 `addSelection`/`getNSelections`/`getSelection` 的重叠合并、按索引删除和 16 选区容量 fail-closed 由 `docs/evidence/linux-atspi-multiselect-20261212/` 单独验证。
- Wayland AT-SPI：Weston 13（X11 backend + pixman + kiosk）中取消客户端 `DISPLAY`，以 `GDK_BACKEND=wayland`/`WAYLAND_DISPLAY` 启动真实 GTK guest；pyatspi 读到 `panel/status bar/entry/push button`，`click` 将 status 从 `你好 41` 改为 `你好 42`，`AtkComponent.grabFocus()` 使 entry 进入 `FOCUSED`，`AtkText` caret/反向选区/多选区写侧均 `PASS`；compositor 截图非空且不同于空 compositor。退出码 0，证据在 `docs/evidence/linux-wayland-atspi-20261212/`。边界：嵌套 X11 backend，不是物理 Wayland seat 或物理键盘注入。
- Wayland AT-SPI 独立重建复验：使用独立 `NAXUI_LINUX_NATIVE_DIR`、`NAXUI_FORCE_REBUILD=1`，并清除 `PKG_CONFIG_SYSROOT_DIR`/`LD_LIBRARY_PATH` 后再次全量编译 guest；AT-SPI 树、`click`、`grabFocus`、`AtkText` 全部 PASS，exit 0、stderr 0 字节。该复验排除了先前复核中语义节点缺失的构建缓存/前缀混用噪声，证据在 `docs/evidence/linux-wayland-atspi-clean-20261212/`。
- Fcitx5 IME：真实 Fcitx5 5.1.7 + libpinyin 驱动 GTK3 `textbox`，preedit `n→ni→ni h→ni ha→ni hao`，commit `你好`（`bytes=6`），AT-SPI value 读回 `你好`，commit 后进程存活、退出码 0。`native/shim.c` 删除 commit 回调内同步 `gtk_im_context_reset()` 的修复避免了真实 Fcitx5 重入段错误。边界：本机没有系统 Fcitx5，使用 Ubuntu noble 包解包到 `/tmp/fcitx5-local/root`；CI 安装系统包。证据在 `docs/evidence/linux-fcitx5-ime-20261212/`。
- Fcitx5 在 layout/paint 整树缓存落地后再次复验：同一本地解包 Fcitx5 5.1.7 + libpinyin，exit 0、stderr 0 字节，preedit 序列、commit `你好`（`bytes=6`）和 AT-SPI value 全部一致；证据在 `docs/evidence/linux-fcitx5-ime-post-cache-20261212/`。
- 物理 Wayland/DRM：Weston 13 `--backend=drm` 在 `failed to create compositor backend` 退出；libseat 无 seatd.sock/logind active seat，`/dev/input/event1` 与 `/dev/dri/card0` 均 permission denied。这是 blocker，不是 PASS；记录在 `docs/evidence/linux-physical-wayland-20261212/`。
- 第二读屏器：本机只有 Orca 46.1，`accerciser`/`fenrir`/`brltty`/`emacspeak` 缺失且无 root；不把 Orca/pyatspi 结果外推。记录在 `docs/evidence/linux-screen-readers-20261212/`。
- Orca overlay/widgets：真实 Orca + speech-dispatcher，两个场景均 `status=pass`：modal 关闭无残留、popover/menu 角色正确、toast `Draft saved` 一次朗读、Cancel 朗读、tablist/table/list 无 `unknown` 角色。证据在 `docs/evidence/linux-overlay-ax/`。
- Orca counter/form：真实 Orca + speech-dispatcher，counter **29/29**、form **63/63**（61 条功能/语音 + 2 条 `object:announcement` 事件断言）全部通过；Space/多选、select Banana、`3 selected` 和 combobox notification 已覆盖。证据在 `docs/evidence/linux-orca-counter-form-20261212/`。
- 原始日志：`linux-*.log`、`gpu-capacity-smoke.log`。
- AT-SPI 原始日志：`atspi-tree.log`、`atspi-selection.log`、`atspi-selection-native.log`、`atspi-native.log`。

## Web 三引擎

```bash
export LD_LIBRARY_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu:/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
export GST_PLUGIN_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
export NAXUI_WEB_BUILD_POOL=4
export NAXUI_WEB_BIN_DIR=/tmp/naxui-web-e2e-current
./scripts/test-web-e2e.sh
```

- 增量 DOM patch 后全量 234 例：**232 passed / 2 skipped / 0 failed**（Chromium 78/78、Firefox 77 passed + 1 Chromium-only skipped、WebKit 77 passed + 1 skipped），证据在 `docs/evidence/web-dom-patch-20261212/`。
- 同日 keyed diff 后全量 243 例：**241 passed / 2 skipped / 0 failed**（Chromium 81/81、Firefox 80 passed + 1 Chromium-only skipped、WebKit 80 passed + 1 skipped），证据在 `docs/evidence/web-keyed-diff-20261212/`。
- layout/paint 整树缓存完成后，重新构建全部 17 个 Web target 并再次运行
  三引擎，结果仍为 **241 passed / 2 skipped / 0 failed**（Chromium 81/81、
  Firefox 80+1、WebKit 80+1），原始日志为
  `docs/evidence/web-keyed-diff-20261212/full-all-engines-post-cache.log`。
- keyed diff 阶段（layout/paint 缓存之前）的单次三引擎组合日志为
  `docs/evidence/web-dom-patch-20261212/full-all-engines-combined.log`。
- 该改动前的基线为 225 例：**223 passed / 2 skipped / 0 failed**（Chromium 75/75、Firefox 74+1、WebKit 74+1），证据在 `docs/evidence/web-e2e-full-20261212/`。
- 新增 `tests/web/e2e/events.spec.js` 在三个引擎均通过。
- 原始日志、汇总和事件截图在 `docs/evidence/web-e2e-full-20261212/`。
- 第一次 WebKit 运行 69 个 launch 失败是宿主缺库，不是页面断言失败；补齐 `libevent-2.1-7t64`、`libgstreamer-plugins-bad1.0-0`、`libavif16` 后重跑全绿。
- 2026-12-12 本轮独立复核确认此前 69 个失败是未设置 `LD_LIBRARY_PATH` 的宿主依赖问题。
- Playwright WebKit `webkit-2388` 不等于真实 Safari。
- 历史 WebKit 日志仍保留在本目录：`webkit-rerun.log`、`web-smoke.log`。

## Windows 源码编译门禁

```bash
zig cc -target x86_64-windows-gnu -c -std=c11 -Wall -Wextra -Werror \
  native/win32.c -o /tmp/win32-clean.o
```

- Zig 0.14.1 交叉编译，退出码 0，无警告。
- 同一严格门禁也覆盖 `EnumDisplayMonitors`/`GetMonitorInfoW`/lazy DPI monitor 代码；原始日志在 `docs/evidence/linux-monitor-20261212/win32-strict-compile.log`。
- 已在 `.github/workflows/windows.yml` 增加同一严格编译步骤。
- 交互式 smoke 脚本已就绪但**未在本轮真机执行**：
  `tests/smoke/window_state_windows_smoke.ps1`（window state）、
  `tests/smoke/desktop_windows_smoke.ps1`（multiwindow/monitor-DPI/transform）、
  `tests/smoke/transform_windows_parity.ps1`（D3D11/GDI × D2D/GDI 文本矩阵、
  transformed button 像素/点击/WM_CLOSE）；PowerShell AST parse 通过。
  说明见 `docs/windows-macos-interactive-smoke.md`。
- 边界：仅证明源码可编译和脚本可解析，不是 Windows 真机 GUI/窗口状态 smoke。`docs/windows-bringup.md` 另有 Windows 11 Session 1 的 counter、NVDA 2026.3、UIA probe/event 和 WebView2 真实运行记录；本目录没有重新执行那些 Windows 主机证据。

## macOS

- `native/macos.m` 的窗口状态/位置/边框已接入 Cocoa `NSWindow`；当前主机无 macOS 工具链和 Aqua 会话，未在本轮编译或运行。
- `tests/smoke/keyboard_macos_smoke.sh`（keydown/keyup/autorepeat/Command）和
  `tests/smoke/window_state_macos_smoke.sh`（maximize/restore/fullscreen/
  move/borderless/minimize）已就绪，`bash -n` 通过，但**未在本轮 Aqua 真机执行**。
- macOS CI 已有 Objective-C 语法检查；真实 Aqua 窗口状态/键盘 smoke 仍是待补证据。
