# NaxUI 生产级推进路线图

> 审计与推进基线：`main` / `6e97b55`，2026-12-12。
> 本文是源码级审计结论的落地版本：只把已有真实实现、测试或运行证据视为完成；计划项必须带验收标准，不以“接口存在”代替可用。

## 1. 当前定位与可用边界

NaxUI 是面向 Nax 语言的声明式、即时模式、值语义自绘 GUI 框架。`view()` 返回 `node_t` 树，事件更新 state/signal 后重建树，再执行 measure/arrange/paint；同一套核心可输出 Native、Web、WebView、headless 和 GPU 快照。

当前合理使用边界：

- **有条件可用**：Linux GTK3 多窗口内部工具、原型、受控环境桌面工具、Web/headless 辅助界面；X11/EGL 与 Cairo 回退仍是单窗口。
- **不应对外承诺**：通用生产级跨平台 GUI 框架、复杂多窗口桌面应用、完整无障碍生产环境、任意第三方主题/控件市场。
- **平台证据不均衡**：Linux 本机已有 GTK 双窗口、键盘 down/up、overlay/core 测试证据；macOS 有 Aqua/VoiceOver 证据；Windows 有 Windows 11 Console Session 1 的 counter/NVDA/UIA/WebView2 真实运行记录，但窗口状态、多窗口、monitor/DPI 和 transform 交互仍缺。本文没有在当前 Linux 主机重新执行 Windows 主机证据，只按仓库 bring-up 日志和截图引用。

## 2. 已落地能力

| 能力 | 状态 | 证据/边界 |
|---|---|---|
| 节点/样式/主题 | 已实现 | `core/core.n`；Astryx dark 为默认主题，已有 dark/light token、按钮 hover/pressed/focus ring |
| 布局 | 较完整 | column/row/grid/wrap、absolute/sticky、scroll、RTL、transform、min/max/basis/grow/shrink；共享核心测试覆盖较强 |
| 布局/绘制缓存 | 部分完成 | `core/layout.n` 有 256 个 root 布局结果、256 个 measurement 和 512 个 arranged subtree 缓存；key 含子树 fingerprint、约束、viewport、clip 和 direction。`core/paint.n` 有 128 槽根级有界 display-list 命令缓存，按整树/盒/上下文 fingerprint 命中，动画树 bypass；`layout_box_signature` 在 arrange 后固化子树签名，避免 paint 每帧重建同一几何哈希。主题/字体/hook revision 会整体失效；每帧仍需递归计算整树 fingerprint，尚无 signal 级路径脏标记 |
| 绘制 | 部分完成 | `core/paint.n` + `canvas_t`；Native/Web/GPU 多后端；阴影、渐变、离屏图层仍缺 |
| Linux 原生 transform | 已完成 | `native/transform.h` 与 `core/layout.n::node_transform_coeffs` 共用 1e6 定点 affine；GTK3+GtkGLArea、X11/EGL、Cairo 均对 shape/line/text/image 应用 CTM，hit 与 paint 使用同一坐标；`tests/smoke/transform_linux_smoke.sh` 真实验证 translate/rotate/scale/嵌套 transform 与 transformed button 点击。旋转 GL clip 是保守 AABB，不是精确旋转裁剪 |
| 基础控件 | 部分完成 | 约 30 余个构造器；无统一 Widget 基类；高级控件有限 |
| 富文本/Markdown/SVG | 部分完成 | 真实实现与测试；SVG 为受限子集；Linux/Windows 原生 SVG 仍显式 unsupported |
| Overlay/Toast/Tooltip | 部分完成 | 真实布局/命中/绘制/AX/Web；普通 scrolled 根的 viewport 泄漏已在本轮修复 |
| Native 窗口 | 部分完成 | GTK3/GtkGLArea 已真实支持 id `0..15` 多窗口与每窗口 GL/纹理/事件隔离，Xvfb 双窗口 smoke 通过；Linux GTK/X11 已真实支持 maximize/restore/minimize/fullscreen/position/borderless（Xvfb + openbox smoke）；X11/EGL 与 Cairo 仍仅 id 0；macOS/Windows 的窗口状态 API 已在源码实现，Windows 已交叉编译到对象；Windows 11 已有真实 counter 窗口/GUI 截图，但 maximize/minimize/restore/fullscreen/position/borderless、多窗口和 monitor/DPI 尚无专属 GUI smoke |
| Monitor/DPI 枚举 | 部分完成 | Linux GTK/Gdk 与 X11/XRandR 1.5 已接入 `monitor_count/primary/geometry/workarea/scale_milli` 和窗口所属 monitor；真实 Xvfb + `GDK_SCALE=2` smoke 通过，证据在 `docs/evidence/linux-monitor-20261212/`。Windows 已接 `EnumDisplayMonitors`/`GetMonitorInfoW`/lazy `GetDpiForMonitor`/`GetDpiForWindow` 并通过 Zig `-Wall -Wextra -Werror` COFF 编译；macOS 已接 `NSScreen`，但未编译/未运行。Windows 仍是 DPI-aware 物理坐标，per-monitor V2 与逻辑坐标转换未完成 |
| 键盘输入 | 部分完成 | core 已有 keydown/keyup、modifier/repeat、shortcut 与焦点目标派发；Linux GTK/X11 已接原生 keyup 并通过真实 smoke；macOS Aqua 与 Windows 11 Session 1 已有真实键盘/IME 输入与 framebuffer 截图证据；macOS 已接 `keyUp:`/`isARepeat`/Command，Win32 已接 `WM_KEYUP`/重复位/Win 键，但 keyup/repeat/Command/Win 键的逐项 parity 仍缺 |
| Web | 部分完成 | Nax HTTP + HTML；普通 session 已默认 `127.0.0.1`，非 loopback 需显式 opt-in，HTML/session 有 CSP/`no-store` 等安全头；Web smoke 通过。响应更新使用增量 DOM patch：兼容树原地同步；直接子节点带稳定 `data-key` 时按 key 复用、移动、插入和删除，只有无 key/重复 key/单侧完全无 key 的结构变化才回退 `outerHTML`；加入 keyed diff 后三引擎全量 **250 passed / 2 skipped / 0 failed**（Chromium 84/84、Firefox 83+1、WebKit 83+1），含事件 capture/target/bubble、keyed 列表重排/插入/删除/焦点/滚动、overlay、tooltip、rich editor、RTL/transform 与移动端用例；证据在 `docs/evidence/web-keyed-diff-20261212/` 和 `docs/evidence/web-dom-patch-20261212/`（基线 223 passed 在 `docs/evidence/web-e2e-full-20261212/`）；Playwright WebKit 不等于真实 Safari |
| 桌面服务/WebView | 部分完成 | macOS 证据较完整；Linux 多项 fail-closed；Windows WebView2 已有 Session 1 真实窗口/IPC 证据，但 Windows 菜单、托盘、deep-link、recent、start-at-login 等 shell 服务仍是编译/静态或精确 fail-closed，不能据此声称全部桌面服务可用 |
| Linux 无障碍 | 部分完成（多选区写侧已完成） | AT-SPI 语义树/action/焦点/读值已有真实 pyatspi smoke；caret/selection 读侧已接通（多字节、反向选区、clamp、信号）。角色映射覆盖 dialog/menu/menuitem/alert/status/tablist/tab/table/row/cell/list/listitem/img/navigation/link/spinbutton/heading，并解析 `liveRegion`。2026-12-12 真实 Orca 的 counter/form/overlay/widgets 均 `status=pass`：Space/多选、隐藏 dialog/Popover、toast live region、widgets role/focus 和 combobox value 通知已通过；`AtkText::setCaretOffset`/`setSelection`/`removeSelection`/`addSelection`/`getNSelections`/`getSelection` 已实现并由真实 pyatspi 验证（多选区、重叠合并、按索引删除、容量 fail-closed），证据在 `docs/evidence/linux-atspi-multiselect-20261212/`。X11/Xvfb 与 Weston 嵌套 Wayland 客户端均已验证 AT-SPI tree/action/grabFocus/AtkText，Wayland 证据在 `docs/evidence/linux-wayland-atspi-20261212/`；Fcitx5 本地解包环境已通过 preedit/commit 与 AT-SPI value，其他读屏器、系统级 Fcitx5 安装状态、物理 seat 和物理键盘注入未验证 |

## 3. 当前最严重的缺口

| 优先级 | 缺口 | 证据 | 影响 |
|---|---|---|---|
| P0 | Windows 窗口管理/多窗口/DPI/transform 交互证据缺失 | `docs/windows-bringup.md` 已有 Windows 11 Session 1 的真实 counter、NVDA 2026.3、UIA probe/event、WebView2 与键盘/IME 截图记录；但 `window_state_probe`、多窗口、monitor/DPI、transformed GUI click 仍是编译/静态或无桌面 DIB 证据 | 不能对外承诺 Windows 的窗口管理、多显示器、多窗口和 transform 交互生产可用；只能承诺已记录的 counter/UIA/WebView2 路径 |
| P1 | macOS/Windows 窗口状态缺少专属运行时证据 | `native/macos.m` 已接 `NSWindow` 状态/位置/边框，`native/win32.c` 已接 `ShowWindow`/`SetWindowPos`/`WS_POPUP`/`WINDOWPLACEMENT` 并通过 Zig 交叉编译；Windows counter GUI 已真实运行，但没有 window-state probe 的 Aqua/Windows 逐项日志 | 既有 counter GUI 不能替代 maximize/minimize/restore/fullscreen/position/borderless 的验收，两平台窗口管理仍不可完整对外承诺 |
| P1 | macOS/Windows keyup/repeat/shortcut parity 未验证 | macOS Aqua 与 Windows 11 Session 1 已有真实键盘/IME 输入与 framebuffer 截图；`native/macos.m` 已接 `keyUp:`/`isARepeat`/Command，`native/win32.c` 已接 `WM_KEYUP`/重复位/Win 键，但 keyup/repeat/修饰键的逐项运行时断言仍缺 | 不能证明同一控件在两平台与 Linux 的 down/up/repeat/shortcut 行为一致 |
| P1 | 多显示器/DPI 契约仍不完整 | Linux 已完成枚举与 scale 运行时验证；Windows 仅严格编译，坐标仍为 DPI-aware 物理像素；macOS 未编译/未运行；真实多屏和 mixed-DPI 均未验证 | 高分屏/多屏布局与坐标仍不可对外承诺 |
| P1 | Windows transform 缺交互验证，portable 仍降级 | `native/win32.c` 已实现固定点 CTM、局部 clip、逐像素逆变换和 transformed 文本 mask；`tests/smoke/win_transform_smoke.c` 与 `tests/smoke/transform_windows_smoke.ps1` 覆盖数值与 DIB 快照；`native/portable.c` 仍返回 0；没有 Windows GUI click 证据 | Windows 的 DIB 离屏路径已可验证，但交互式视觉/命中一致性和 portable 降级仍不能对外承诺 |
| P2 | Linux AT-SPI 其他读屏器/物理 seat 覆盖 | 多选区 `addSelection`/`getNSelections`/`getSelection` 已实现并通过 X11/Xvfb 真实 pyatspi smoke；Weston 13 + `GDK_BACKEND=wayland` 下 tree/action/grabFocus/AtkText 已真实 PASS，证据在 `docs/evidence/linux-wayland-atspi-20261212/`；Fcitx5 本地解包环境已通过 preedit/commit/AT-SPI value，但系统级 Fcitx5 安装状态、其他读屏器、物理 seat 和物理键盘注入仍未验证 | Wayland 客户端的 AT-SPI 路径和本地 Fcitx5 引擎已证明；读屏器矩阵、系统安装状态和物理 seat 仍未覆盖 |
| P2 | 整树缓存仍需每帧遍历指纹，缺少 signal 级路径失效 | `signal.notify` 仍全量 invalidate；`core/layout.n` 已缓存 root/measure/subtree 结果，`core/paint.n` 已缓存 128 槽命令列表，且 `layout_box_signature` 复用 arrange 期固化的签名；但每次布局仍递归计算整棵子树的 fingerprint，且没有按 signal 只失效关联路径 | 大型界面减少了重复 measure/arrange/paint，但 fingerprint 遍历和全量 rebuild 仍是主成本；深树/大量动画场景收益有限 |
| P1 | 无统一 Widget 抽象 | 50 个 `kind_t` 分支散落 measure/arrange/paint/tap/Web | 新控件扩展成本高、行为易漂移 |
| P2 | 测试/文档漂移 | README 本轮已接近真实数字，但仍需每次 CI 后同步 | 使用者误判能力 |
| P2 | Web 无 key 的形状变化仍整树回退 | 兼容树已原地 patch；带稳定 `data-key` 的直接子树已按 key 复用并支持重排/插入/删除，未 key、重复 key 或单侧完全无 key 的节点数量/结构变化仍回退 `outerHTML` | keyed 列表已保持节点身份、焦点和滚动；未 key 的大列表重建仍有 DOM 成本与瞬时布局抖动 |

## 4. 生产级任务清单

### P0：先让框架“可用且不误导”

| 任务 | 状态 | 解决方案 | 验收标准 | 工作量 | 风险 |
|---|---|---|---|---|---|
| 普通根 viewport 泄漏 | 已完成 | `layout_scrolled_in_viewport` 保留 viewport，调用内部 arrange 而不是清空 viewport 的 `layout_scrolled` | `tests/overlays/overlays.n` 20/20，新增 scrolled-root viewport 用例通过；真实 native scrolled popover 不再越界 | S | 全局 layout 状态仍可能被其他入口污染 |
| Linux 多窗口 GL/texture 隔离 | 已完成 | `native/shim.c` 每窗口独立 GTK window/GL area/IM context，`native/gl.c` 每窗口独立 surface/context/queue/texture/VBO/program | `tests/smoke/multiwindow_linux_smoke.sh` 在 Xvfb 下打开两窗口、截图、关闭 A 后 B 像素不变、关闭 B 后退出 0；CI 正向 marker + smoke | L | X11/EGL 与 Cairo 仍单窗口，GTK 才有多窗口 |
| Web 默认 loopback + 安全头 | 已完成 | 普通 session 默认 `127.0.0.1`，`NAXUI_WEB_BIND_ADDR` 显式覆盖；非 loopback 需 opt-in；HTML/session 统一 CSP/`no-store`/XFO/Referrer-Policy/Permissions-Policy | `tests/smoke/web_smoke.sh` 通过；加入增量 DOM patch 与 keyed diff 后全量三引擎 E2E 复跑 **250 passed / 2 Chromium-only skipped / 0 failed**（Chromium 84、Firefox 83+1、WebKit 83+1） | S | 未加 COOP/COEP；Playwright WebKit 不等同真实 Safari |
| 核心 keydown/keyup/shortcut | 部分完成 | core 增加 `key_ev_t`、焦点派发、modifier/repeat、shortcut；`keyUp` 只在目标有 up handler 时派发，up-only 焦点也保留 keydown token；Linux GTK/X11 已通过真实 smoke；macOS/Win32 已接线，且两平台 bring-up 有真实键盘/IME 输入截图 | `tests/keyboard/keyboard.n` 8/8；`tests/smoke/keyboard_linux_smoke.sh` 在 GTK 与 X11 下均 down/up、`clicks=0`；Windows/macOS 仍需补 keyup/repeat/修饰键逐项断言 | M | macOS/Windows 的 down/up/repeat/Command/Win 键 parity 仍缺 |
| 窗口状态/位置/全屏/边框 API | Linux 已完成，macOS/Windows 源码完成 | `window_spec_t` 增加 `x/y/mode/borderless`；新增 `set_window_mode/window_mode/set_window_position/window_position_known/window_x/window_y/set_window_borderless/window_borderless`；Linux GTK 走 `gtk_window_*`，Linux X11 走 `_NET_WM_STATE`/`XIconifyWindow`/`XMoveWindow`/`override_redirect`；macOS 走 `NSWindow` `zoom:`/`miniaturize:`/`toggleFullScreen:`/`setFrameOrigin:`/style mask；Windows 走 `ShowWindow`/`SetWindowPos`/`WS_POPUP`/`WINDOWPLACEMENT`/`WM_GETMINMAXINFO` | Linux smoke 已在 Xvfb + openbox 下分别跑 GTK 与 X11：maximize 写入 `_NET_WM_STATE_MAXIMIZED_*`、restore 清空、fullscreen 写入 `_NET_WM_STATE_FULLSCREEN`、minimize 写入 `_NET_WM_STATE_HIDDEN`、position 几何正确、borderless 在 GTK 写 `_MOTIF_WM_HINTS` /X11 置 override_redirect；Windows 源码已交叉编译到对象（0 警告） | L | macOS/Windows 仍需真机 smoke；Wayland 下 position/borderless 语义不同 |
| macOS/Windows 窗口状态真机 smoke | 源码完成，待验证 | 复用 `examples/window_state_probe`，在 macOS Aqua 与 Windows Console Session 分别验证 maximize/minimize/restore/fullscreen/position/borderless，并断言冲突组合显式失败 | 两平台各有一个可复现实验日志/截图，逐项验证位置、模式、边框与错误返回 | M | 需要 macOS/Windows 真机或 CI runner；平台窗口状态与多显示器坐标差异 |
| 多显示器/DPI 契约 | Linux 已完成运行时验证，Windows/macOS 源码完成待验证 | 新增 `monitor_count/primary/monitor_info/window_monitor/window_scale_milli` 与 `nu_monitor_*` ABI；Linux 优先 Gdk，X11/EGL 走 lazy XRandR 1.5，无法枚举时明确返回 0；Windows 枚举 `HMONITOR`/work area/DPI 并对 DPI API 做 lazy 加载；macOS 用 `NSScreen`/`visibleFrame`/`backingScaleFactor`。工作区在 XRandR 下不伪造 dock inset | Linux `tests/smoke/monitor_linux_smoke.sh` 的 GTK 1x、GTK 2x、X11 1x 全部 PASS；Windows `zig cc -target x86_64-windows-gnu -std=c11 -Wall -Wextra -Werror` COFF 编译通过；macOS 需补 Objective-C 编译与 Aqua smoke | L | 真实多屏 hotplug/mixed-DPI 未覆盖；Windows 物理/逻辑坐标转换和 per-monitor V2 仍需单独完成 |

### P1：核心能力补齐

| 任务 | 状态 | 解决方案 | 验收标准 | 工作量 | 风险 |
|---|---|---|---|---|---|
| 事件冒泡/捕获/拦截 | 已完成 | `core/core.n` 增加 `propagation_t`、`on_click_capture`/`on_click_bubble`、通用 `on_event_capture`/`on_event_bubble`、`capture_at`/`bubble_at`/`dispatch_path` 和 `tap_at`；命中、原生指针和 Web `data-click` 都走同一路径，`stop()` 可在任意阶段拦截，无效路径 fail-closed。新增值语义 `pointer_capture_t`、pointer down/up/cancel、wheel、focus/blur；Native 按下建立 capture，拖拽/抬起回到 press target，窗口失焦发 pointer_cancel | `tests/events/events.n` 15/15 覆盖顺序、target/ancestor 拦截、无效路径、禁用祖先、原生 tap、pointer capature、wheel 与 focus transition；`tests/web/e2e/event-model.spec.js` 在 Chromium/Firefox 8/8 覆盖 pointer/wheel/focus；Linux GTK/X11 Xvfb 真实 `xdotool` 点击 PASS，证据在 `docs/evidence/linux-event-propagation-20261212/` | M | Web 仍无跨请求 pointer capture，key 未全量映射；多指只跟踪最近一次 press target |
| Windows/portable transform | Windows 已实现，portable 未实现 | Linux GTK/X11/Cairo 与 Windows Win32/DIB 都已接 1e6 定点 affine；Windows 对 rect/stroke/line/image/text 做逆变换采样并保存局部 clip+CTM；portable 保持 identity 契约。Windows 仍需补交互式点击/窗口截图，D2D/D3D 与 GDI 文本路径要分别验证 | Windows numeric smoke 全过；Windows DIB 640×560 快照的 translate/rotate/scale/嵌套/按钮像素断言通过；portable `nu_transform_supported()==0` 有 CI 契约；交互式 fixture 与 hit 一致 | L | DIB 逆变换逐像素成本、文本 mask 上限、D2D/D3D 与 GDI 路径差异 |
| GL/GPU 容量诊断 | 已完成 | 四类队列累计 dropped count、首次 stderr 报告、退出汇总；容量仍固定 | `tests/smoke/gpu_capacity_smoke.sh` 覆盖 SHAPES/TEXTS/IMAGES/CLIPS，CI 运行；仍为进程级、非 per-window、单线程假设 | S/M | 超限仍会少画，后续可改为可配置容量/分批 |
| Linux AT-SPI caret/selection | 已完成（多选区） | 读侧 caret/anchor/selection 已接入 AT-SPI，UTF-8 字节转 Unicode 字符偏移，越界 clamp，发 `text-caret-moved`/`text-selection-changed`；写侧 `setCaretOffset`/`setSelection`/`addSelection`/`removeSelection`/`getNSelections`/`getSelection` 已实现，支持最多 16 个选区、重叠合并、按索引替换/删除和容量 fail-closed | `bash tests/smoke/atspi_smoke.sh` 在真实 GTK+AT-SPI 下 PASS：多字节 `你好🙂B`、反向选区、空/全选、inactive、信号、两选区追加/重叠/删除/空范围；Orca counter/form/overlay/widgets 均 `status=pass`；`tests/smoke/wayland_atspi_smoke.sh` 在 Weston 13 + `GDK_BACKEND=wayland` 下验证同一组写侧。证据在 `docs/evidence/linux-atspi-multiselect-20261212/`、`docs/evidence/linux-atspi-write-20261212/`、`docs/evidence/linux-orca-counter-form-20261212/`、`docs/evidence/linux-overlay-ax/` 和 `docs/evidence/linux-wayland-atspi-20261212/` | M | X11/Xvfb 与嵌套 Wayland 已覆盖；系统级 Fcitx5、其他读屏器、物理 seat 和物理键盘注入未验证；选区上限 16 |
| 布局/绘制增量或缓存 | 部分完成（整树缓存已实现，路径级失效未实现） | plain/metric/rich 文本测量使用 512 槽有界缓存；`core/layout.n` 新增 256 root/256 measurement/512 arranged subtree 缓存，`core/paint.n` 新增 128 槽根级命令缓存；动画树 bypass，主题/字体/hook revision 整体失效，`reset_text_cache()` 也会递增布局 revision；floating 与 z-index 已进入对应缓存键；新增 subtree/style/signal/theme 失效与有界 eviction 用例 | `tests/tests.n` 67/67，含 24 项文本/布局/绘制缓存用例（文本 4 项 + layout/paint 20 项）；layout 2 万节点重复基准 `root_hits=20/root_misses=1`，paint 2 万命令基准 `hits=20/misses=1`；现有 24 套件 **328/328** 全过；仍需把每帧整树 fingerprint 改为 signal 级路径脏标记 | XL | 直接映射冲突会覆盖；值结构树与整树缓存的失效正确性；paint 缓存需要防止动画/资源状态被冻结；路径表 32768 项满后静默 miss |
| 统一 Widget 描述符 | 未实现 | 把 measure/arrange/paint/tap/serialize 收敛为控件描述符，逐步迁移现有 kind | 至少 3 个控件通过同一描述符注册；新增控件不需要改 5 处分支 | XL | 大重构，需分阶段 |
| Web SSR 状态保持 + 增量 DOM patch + keyed diff | 已完成 | `send()` 先快照 activeElement/caret/selection/scroll；`applyRenderedHtml()` 在结构兼容时原地同步文本/属性/表单状态并保留运行时绑定；直接子节点都有稳定 key 时 `patchKeyedChildren()` 按 key 复用/移动/插入/删除，未 key 或重复 key 才回退，patch 成功时保留真实滚动位置 | `web.spec.js` 覆盖 root/style identity 不变、`__naxuiPatchStats` 无 fallback、形状变化回退、无服务端控制时 scrollTop 保持、input 焦点/光标、rich editor 选区，以及 keyed reorder/insert/delete 的节点身份、焦点和滚动保持；Chromium 22/22、Firefox 21+1、WebKit 21+1，全量 250 passed / 2 skipped；证据在 `docs/evidence/web-keyed-diff-20261212/` 和 `docs/evidence/web-dom-patch-20261212/` | L | 无 key、重复 key 或单侧完全无 key 的形状变化仍回退；Playwright WebKit 不等于真实 Safari |
| 资源管理/异步图片 | 部分完成 | 资源缓存、引用计数、异步加载回调、失败诊断 | 图片/字体加载失败可见；缓存无泄漏；异步测试通过 | M | 生命周期与线程模型 |

### P2：完整度与工程化

| 任务 | 状态 | 解决方案 | 验收标准 | 工作量 | 风险 |
|---|---|---|---|---|---|
| 主题/状态样式补齐 | 部分完成 | 把 hover/focus/disabled/pressed 统一到 token；补阴影/outline/渐变 | 所有基础控件状态截图/测试一致；主题切换无硬编码色 | M | 视觉回归基线维护 |
| 动画时间线/取消 | 部分完成 | 轨道、组合、暂停/恢复/取消；与帧循环统一 | 动画测试覆盖取消与暂停；无泄漏 | M | 时钟/帧同步 |
| 文档/测试数字同步 | 部分完成 | CI 生成测试矩阵并在 README 校验 | 文档数字与 CI 一致；脚本可自动更新 | S | 多平台计数差异 |
| 浏览器/平台真机回归 | 部分完成 | Playwright Chromium/Firefox/WebKit 已全量复跑 **250 passed / 2 skipped / 0 failed**（Chromium 84/84、Firefox 83+1、WebKit 83+1）并留存 `docs/evidence/web-keyed-diff-20261212/` 与 `docs/evidence/web-dom-patch-20261212/`；基线 223 passed 在 `docs/evidence/web-e2e-full-20261212/`；真实 Safari、Windows 窗口状态/多窗口/transform 交互式 GUI、macOS/Windows 窗口状态 smoke 仍缺；Windows counter/NVDA/UIA/WebView2 已有 bring-up 记录 | 每个浏览器/平台有可复现命令、原始日志和证据目录 | L | 环境/凭据/硬件 |
| 崩溃/日志/性能工具 | 部分完成 | 统一错误边界、日志等级、帧时间/内存采样 | 故障可诊断；基准可重复 | M | 跨平台后端差异 |

### P3：高级能力

- Touch/gesture、原生文件拖放、Linux 菜单/tray/通知/deep link、Windows GPU glyph atlas、WASM/browser runtime、主题包与组件市场。
- 这些能力不应在 P0/P1 前抢占资源；WASM 已有独立可行性报告，但不能作为近期生产阻塞项。

## 5. 分阶段路线图

### 阶段 0：基线与 P0 修复（已完成本轮基础项）

- 目标：让已承诺的能力不再 fail-closed，先消除安全与正确性风险。
- 任务：普通根 viewport、Linux 多窗口、Web loopback/安全头、核心 key 事件；补齐对应测试。
- 交付：可重复的 Linux 基线测试、Web smoke、多窗口真实运行日志、key 事件测试。
- 完成判断：本轮五项基础项（viewport、Linux GTK 多窗口、Web 默认安全、Linux key 桥接、Linux GTK/X11 窗口状态）已有真实测试/运行证据；剩余 P0 是 Windows 窗口状态/多窗口/DPI/transform 的交互证据，而不是“Windows 完全没有 GUI 证据”。

### 阶段 1：窗口与输入核心（当前）

- 目标：补齐窗口状态/位置/DPI/多显示器 API；统一 keyboard/IME/focus/shortcut。Linux 的 monitor/scale 契约已完成单屏与模拟 2x 验证，Windows/macOS 需补编译/真机证据，真实多屏仍是后续项。
- 依赖：阶段 0 的多窗口与 key 事件契约。
- 交付：三平台窗口 API、Linux 真实验证、Windows/macOS 编译与静态验证、输入法回归。
- 并行：窗口 API 与 DPI 枚举可分平台并行；事件迁移需在 key 契约稳定后做。

### 阶段 2：渲染与布局一致性

- 目标：transform 跨平台一致、容量诊断、增量布局/绘制缓存（容量诊断已完成；文本测量、整树 layout 和 paint 命令缓存已实现，但仍是整树 fingerprint 失效，尚未做到 signal 级路径脏标记；Linux native transform 已有三种后端的像素/点击证据；Windows Win32/DIB 已实现数值与离屏快照覆盖，交互式点击仍待补；portable 保持 fail-closed identity）。
- 依赖：阶段 1 的窗口/DPI 坐标契约。
- 交付：跨平台 fixture、性能基准、容量诊断、缓存失效测试。

### 阶段 3：控件与开发体验

- 目标：统一 Widget 描述符、补高级控件、资源/动画/主题能力。
- 依赖：阶段 2 的渲染/布局契约。
- 交付：控件注册 API、组件目录真实交互 demo、文档与示例。

### 阶段 4：生产验证与发布

- 目标：三平台真机、浏览器矩阵、读屏、压力/内存、安装包、版本发布。
- 交付：CI/证据目录、发布清单、回滚/升级路径。
- 完成判断：MVP/生产级标准全部满足，且有可复现证据。

## 6. MVP 与生产级判断

### MVP 还需要什么

- Linux GTK 窗口真实可用：稳定窗口生命周期（含多窗口）、文本输入/IME、基础控件、滚动/overlay、崩溃边界。
- Windows/macOS 至少一个平台达到同等真实 GUI 证据；当前 Windows 已有 counter/NVDA/UIA/WebView2，但还需窗口状态、多窗口、DPI 和 transform 的完整覆盖。Web 作为辅助目标有真实浏览器回归。
- 一套可复现的 smoke + 核心测试 + 文档，不依赖手工口头验证。

### 生产级还需要什么

- 窗口状态/位置/DPI/多显示器、跨平台 transform 一致、资源生命周期、错误诊断。
- 无障碍（读屏/键盘/焦点/选区）真实证据，不只是 DOM/ARIA 静态检查。
- 性能基准与回归阈值、长时间压力、安装/升级/签名/发布流程。
- 清晰的兼容性承诺与平台支持矩阵；不支持的能力必须显式 fail-closed。

## 7. 验证约定

- Nax 测试进程即使断言失败也可能 exit 0；必须检查 `All N tests passed` 或逐条断言文本。
- 每个平台结论必须注明“真实运行 / 仅编译 / 仅共享核心测试 / 未验证”，不得混用。
- 真实 GUI 证据至少包含：可复现命令、stdout/stderr、截图或日志、退出码、失败测试名。
- 共享 core 测试不能冒充 Linux/macOS/Windows GUI 证据；Web DOM/ARIA 检查不能冒充真实读屏。

## 8. 下一步立即执行

1. 在已有 Windows Session 1 counter/NVDA/UIA smoke 基础上，补窗口生命周期、多窗口、键盘 down/up + 焦点、monitor/DPI 和 transform 点击/截图逐项断言。
2. 用 macOS Aqua 键盘 smoke 验证 `keyUp`/repeat/Command 修饰键。
3. 在 macOS Aqua 与 Windows Console Session 真机验证窗口状态/位置/fullscreen/borderless，并保留冲突组合的显式失败。
4. 处理 Linux AT-SPI 剩余边界：Weston 嵌套 Wayland 的 tree/action/grabFocus/AtkText 已完成；Fcitx5 本地解包环境已通过，继续覆盖系统级 Fcitx5 安装状态、其他读屏器、物理 Wayland seat 和物理键盘注入，不再把 Wayland AT-SPI 本身列为阻塞项。
5. 在 Windows 交互式桌面复跑 transform probe 的点击/窗口截图，并分别验证 D2D/D3D 与 GDI 文本路径；Windows DIB 的数值与离屏快照覆盖已接入 CI，Linux GTK/X11/Cairo 已完成并有 `docs/evidence/linux-transform/` 证据。
6. 在多屏真机验证 monitor/DPI 契约，并完成 Windows per-monitor V2 与逻辑坐标转换；当前 Linux 单屏 + `GDK_SCALE=2` 已通过，macOS/Windows 仍不能对外承诺。
