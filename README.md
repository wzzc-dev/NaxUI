# NaxUI

[![linux](https://github.com/wzzc-dev/NaxUI/actions/workflows/linux.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/linux.yml)
[![macos](https://github.com/wzzc-dev/NaxUI/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/macos.yml)
[![windows](https://github.com/wzzc-dev/NaxUI/actions/workflows/windows.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/windows.yml)
[![web](https://github.com/wzzc-dev/NaxUI/actions/workflows/web.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/web.yml)

[简体中文](README.md) · [English](README.en.md)

NaxUI 是面向 [Nax](https://github.com/naxlang/nax) 的声明式原生 UI 框架，同时提供 Web 与 WebView 目标。它的核心不是把某个外部 UI 工具包逐项翻译成 Nax 绑定，而是用 Nax 的值语义、类型前置语法、`struct`/`union`/`interface`/泛型和 C FFI 定义一棵可组合的节点树、两阶段布局、事件模型和绘制契约；平台 shim 负责窗口、输入法、GPU 呈现、无障碍和 WebView 载体。

当前 `package.toml` 版本为 **0.2.6**。仓库包含 Nax 核心库、Linux/Windows/macOS 原生窗口后端、Web 与 WebView 载体、headless/GPU/portable 目标、可运行示例、运行时 smoke 和四个平台的 CI workflow。

默认视觉基线是一套 Astryx-inspired dark tokens：canvas/surface/recess/popover 层级、text/border/overlay 状态、brand/success/warning/danger、control heights、radius、type scale 和 motion duration 都集中在 `core/core.n` 的 `astryx_tokens_t`。现有 `theme_t` 只是这些 token 的兼容投影，`ui.set_theme()`、`ui.astryx_light_theme()` 与 `ui.reset_theme()` 可以切换或恢复默认主题。

## 快速开始

5 分钟跑通一个原生窗口和一张离屏截图。仓库固定了 Nax 工具链版本，不需要全局安装 Nax。

前置条件：macOS arm64 需要 Xcode、CMake 和 `brew install cmake libuv`；Linux x86_64 需要 GTK3 开发包和 CMake；Windows x86_64 在 MSYS2 UCRT64 shell 中构建。

```bash
# 1. 拉取固定工具链并自检
./scripts/bootstrap-nax.sh
./scripts/test-nax-macos.sh          # Linux: ./scripts/test-nax.sh   Windows: .\scripts\test-nax.ps1

# 2. 构建并运行 showcase 原生窗口
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase

# 3. 不开窗口，直接渲染一张 PNG（CI / SSH 可用）
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png

# 4. 响应式自检：窄窗口下任何子盒越出父盒都会非零退出
./build-macos/showcase --layout-check
./build-macos/showcase --describe --width 620 --height 420   # 打印布局 JSON
```

Linux 用 `./scripts/build-native.sh`，Windows 用 `.\scripts\build-native.ps1`；Web 目标、WebView 与打包见 [构建与运行](#构建与运行)。

想直接开一个新项目，用开发者 CLI：

```bash
naxui-cli init hello-naxui
cd hello-naxui && naxui-cli dev
naxui-cli screenshot --out ui.png        # 不开窗口渲染一张 PNG
naxui-cli agent validate                  # 响应式布局检查
```

详见 [开发者 CLI](#开发者-clinaxui-cli)。

## 目录

- [快速开始](#快速开始)
- [概览](#概览)
- [截图](#截图)
- [核心概念](#核心概念)
- [核心能力](#核心能力)
- [平台支持](#平台支持)
- [构建与运行](#构建与运行)
- [开发者 CLI（naxui-cli）](#开发者-clinaxui-cli)
- [测试与 CI](#测试与-ci)
- [无障碍与已知限制](#无障碍与已知限制)
- [仓库结构](#仓库结构)
- [贡献与许可](#贡献与许可)

## 概览

NaxUI 的设计目标是让界面代码保持 Nax 的值语义：视图函数返回一棵完整的 `node_t` 树，所有链式修饰符都返回新值，而不是维护一棵长期存活的引用树。事件到达后，调用方更新 `signal` 或其他状态，重新执行视图函数，核心重新布局并通过 `canvas_t` 接口交给后端绘制。这个循环简单、可预测，便于测试和跨后端复用。

在 0.2.x 中，NaxUI 同时覆盖以下运行形态：

- **Native**：Linux 使用 GTK3 + `GtkGLArea`（X11 与 Wayland 共用窗口路径），并保留 X11 + EGL/GLES2 和 X11 + Cairo 回退；Windows 使用 Win32 + D3D11/DXGI flip-model，带 GDI/DIB 回退；文本优先走 DirectWrite/D2D color-glyph，初始化或绘制失败才回退 GDI。macOS arm64 使用 Cocoa + Metal present，普通文本走 CoreText 逐字形 R8 atlas + GPU textured quads，CoreText 标记为 color glyph 的 emoji run 走独立 RGBA premultiplied Metal texture cache；R8 atlas 保持 alpha-only。非文字图元仍由 CoreGraphics 软件帧缓冲生成，并保留 CoreGraphics/CoreText 强制或自动回退。SVG 在 macOS 走 CoreGraphics `CGPath` 光栅，Linux/Windows native 明确 fail-closed。Linux GTK3/Pango/Cairo 原生文本路径会在 fontconfig 找到真实彩色 emoji 字体时保留颜色，并通过 `native.color_emoji_state()` 暴露 `color`/`fallback`/`monochrome`/`unavailable`。
- **Overlay 原语**：同一棵值语义树提供 layer、modal/dialog、anchored popover 和 toast stack；共享绘制顺序、视口裁剪、最上层命中、焦点约束与 Escape/outside dismissal 语义。
- **桌面服务**：`naxui.desktop` 为 native 应用提供值语义菜单模型、右键菜单、文件/消息对话框、通知和全局快捷键；平台不支持或身份/权限不足时返回显式 blocker，不静默成功。
- **Web**：同一棵节点树序列化为 HTML，由 Nax `std/http` 服务端渲染，浏览器事件 `POST` 回服务端后重新执行视图；SVG 输出为由受限解析结果生成的真实 inline `<svg>`；支持会话、CSRF、认证、持久化和 TLS termination。
- **WebView**：仓库内的原生 WebView 适配器分别使用 GTK3/WebKitGTK 4.1、Win32/WebView2 和 Cocoa/WKWebView，并共享双向消息 API。
- **辅助目标**：`headless` 输出节点树和布局盒，`gpu` 提供 EGL/GLES2 离屏快照，`portable` 在缺少桌面运行时的情况下保留 `nu_*` ABI 脚手架。

## 截图

默认视觉基线是 `core/core.n` 中的 Astryx dark tokens；以下截图均来自仓库自身示例的真实构建与运行结果。

<table>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-showcase.png"><img src="docs/screenshots/readme/native-showcase.png" alt="NaxUI Showcase 原生截图" width="100%"></a><br>
      <sub><a href="examples/showcase/showcase.n"><code>examples/showcase/showcase.n</code></a>：Astryx dark 默认主题、按钮/表单、grid/wrap/scroll 与 token/代码卡片。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-counter.png"><img src="docs/screenshots/web/playwright-chromium-counter.png" alt="NaxUI Web Counter 截图" width="100%"></a><br>
      <sub><a href="examples/web_counter/web_counter.n"><code>examples/web_counter/web_counter.n</code></a>：服务端渲染的计数器与受控逐键输入。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-overlays-stack.png"><img src="docs/screenshots/readme/native-overlays-stack.png" alt="NaxUI Overlays 原生截图" width="100%"></a><br>
      <sub><a href="examples/overlays/overlays.n"><code>examples/overlays/overlays.n</code></a>：真实 macOS Aqua/Metal 窗口中的 pinned layer、collision popover 和 toast stack。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-widgets.png"><img src="docs/screenshots/web/playwright-chromium-widgets.png" alt="NaxUI Widgets Web 截图" width="100%"></a><br>
      <sub><a href="examples/widgets_web/widgets_web.n"><code>examples/widgets_web/widgets_web.n</code></a>：同一棵树的语义 tabs、真实 table 和滚动虚拟列表。</sub>
    </td>
  </tr>
</table>

完整图库（native/web 各平台、overlay、控件广度、SVG、rich text、markdown、emoji 等 32 张证据图）见 [`docs/screenshots/README.md`](docs/screenshots/README.md)。

重新生成 showcase 截图（统一写到 `docs/screenshots/readme/`，不要写到仓库根目录）：

```bash
# Linux x86_64
./scripts/build-native.sh examples/showcase/showcase.n ./build/showcase
./build/showcase --snapshot docs/screenshots/readme/native-showcase.png

# macOS arm64
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png
```

## 核心概念

### 值语义的节点树

`node_t` 是普通 Nax `struct`，子节点是 `[node_t]` 数组。`ui.column()`、`ui.button()`、`.pad()`、`.gap()` 等 API 都返回新的节点值；视图函数每次返回完整的树，旧树由 Nax 的 GC 回收。跨渲染共享的状态使用 `ref<signal_t<T>>`，signal 的订阅是同步闭包。

### 即时模式渲染循环

一次交互的基本流程是：

1. 事件（点击、输入、复选框/开关变化、select/range/toggle、滚动、pointer 生命周期、wheel、focus/blur）通过 `event_t` union 到达；
2. 事件闭包更新 signal 或普通值；
3. 重新执行视图函数，得到新的 `node_t` 树；
4. 核心执行 `measure`/`arrange`，生成 `box_t` 布局树；
5. 通过 `canvas_t` 接口按后端绘制。

核心没有保留树 diff；输入焦点、光标和选区依靠稳定的下标路径恢复。`node_t.path`、signal 订阅和 `canvas_t` 是后续局部重绘和后端扩展的插入点；动画 v1 把补间参数放在 `node_t` 上，由 native paint 或 Web CSS 按当前时钟解析。

### 事件模型

`event_t` 统一表示点击、输入、表单变化、滚动以及新增的 `pointer_down`/`pointer_up`/`pointer_cancel`、`wheel`、`focus`/`blur`。`dispatch` 按稳定路径执行 capture → target → bubble；pointer 生命周期由值语义 `pointer_capture_t` 保存 press target，`dispatch_pointer` 只把匹配 pointer id 的 move/up/cancel 重路由到该目标，空路径、竞争指针和失效路径都 fail closed。Native 鼠标按下建立 capture，拖拽/抬起回到 press target，窗口失焦发 `pointer_cancel`；wheel 在滚动链之前按命中路径派发，焦点变化按 blur(old) → focus(new) 顺序派发。Web 通过 `data-pointer-down/up/cancel`、`data-wheel`、`data-focus`/`data-blur` marker 映射真实 DOM 事件；HTTP 请求无跨请求状态，因此 Web 不做服务端 pointer capture，press-A/release-B 只在浏览器侧 best effort 重路由。触控复用 `PointerEvent`，但当前只跟踪最近一次 press target。

### 后端契约与布局

`core/paint.n` 中的 `canvas_t` 包含 `clear`、`rect`、`stroke`、`line`、`text`、`image`、`svg`、`push_clip`、`pop_clip`、`push_transform`、`pop_transform`、`push_affine` 和 `pop_affine` 十三个原语。Native、GPU、headless 和 Web 序列化层都围绕同一套布局结果工作。

布局是确定性的两阶段递归：`measure` 计算自然尺寸并按 min/max 夹紧，`arrange` 累加主轴尺寸和 `gap`，再分配 `grow`/`shrink` 权重。当前实现支持 column/row、`basis`、row wrap、固定列数 grid、aspect、absolute、sibling z-index、四边 sticky、纵向/横向/双轴滚动容器、按轴嵌套 wheel/键盘滚动链、裁剪和滚动命中测试；布局约束会同步翻译为 Web 内联 CSS。Native 路径在布局前注入真实文本 advance 和 ascent/descent，Web/headless 保留确定性的文本宽度估算；baseline 只在真实 metrics 可用时启用。

### 响应式布局与 resize

窗口 resize 时引擎只对**已有节点树重新执行 `measure`/`arrange`**（`native/native.n` 的 `relayout_window`），不会重新求值视图函数。因此响应式只能来自布局原语，不能在 `view()` 里读窗口宽度做断点：视图函数在 resize 期间不会再次运行。

可依赖的规则：

- 行/列内的"撑满宽度"用 `.stretch()`，不要用 `.fill()`。`fill` 让 `measure` 直接返回整段可用宽度，行内再叠加其它定宽子节点时会把整行推出窗口；`stretch` 只把最终盒子拉满，自然宽度仍是内容尺寸。
- 需要同排的行走 `.wrap()`；行内每一项同时给 `.shrink(1)` 和 `.min_w(...)`，窄窗口下先压缩、不够再换行。
- 定宽卡片（`.w(340)` 这类）同时给 `.shrink(1).min_w(...)`，否则窄窗口下直接溢出窗口右缘。
- 进度条这类自然宽度恒等于可用宽度的子节点，其容器需要一个基准宽度（`.w(520).grow(1).shrink(1).min_w(280)`），不能只靠内容自然宽度。
- 只有根节点用 `.fill()`，它负责占满整个窗口。

自检与证据：`native` 提供三个公共入口，任意应用在 `main` 里各加一行即可被 CI 和 agent 驱动，不需要打开窗口：

| 入口 | 命令行 | 作用 |
| --- | --- | --- |
| `native.layout_check_main(view, height, [int] widths)` | `--layout-check` | 在每个宽度下离屏布局，任一子盒越出父盒即打印路径并 exit 1 |
| `native.describe_main(view, default_w, default_h)` | `--describe [--width] [--height]` | 打印 `{"width","height","root":{kind,x,y,w,h,text,children}}` 布局 JSON |
| `native.snapshot_main(view, default_w, default_h)` | `--snapshot <path> [--width] [--height]` | 离屏渲染 PNG，不开窗口，SSH/CI 可用 |

`examples/showcase/showcase.n` 用 `layout_check_main(view, 700, [420,520,620,700,800,1000,1280])` 覆盖 7 个宽度；`.github/workflows/macos.yml` 在 CI 中执行 `--layout-check`、`--describe` 和 `--snapshot`，并断言 620×420 的 PNG 尺寸，以及在 960×1140（README 头图）下导航单行、两张卡片同排、根盒高度不超过视口。

### 典型调用层次

```text
view() -> node_t -> measure/arrange -> box_t -> canvas_t -> native / gpu / headless / web
                                                          \
                                                           web.html -> browser
```

## 核心能力

完整能力清单、API 细节与验证方式见 [`docs/capabilities.md`](docs/capabilities.md)。摘要：

| 领域 | 能力 |
| --- | --- |
| 节点树与布局 | 值语义 `node_t` 树、链式修饰符、`signal<T>`、两阶段布局、column/row、`grow`/`shrink`/`basis`、`min_*`/`max_*`、wrap、grid、裁剪与命中测试 |
| 方向与变换 | RTL 逻辑属性、受限 transform、transition、reduced-motion |
| 布局原语 | 兄弟 z-index、四边 sticky、横向与双轴滚动、baseline 对齐、自定义 scrollbar |
| 文本 | 富文本 runs、可编辑富文本（受控 caret/选区/样式切换）、安全 Markdown 显示子集、颜色 emoji 与缺字回退 |
| 控件 | 表单与交互控件（radio/switch/slider/select/tree/输入）、控件广度 wave 1（accordion/avatar/badge/breadcrumbs/segmented/stepper/rating/skeleton） |
| Overlay | layer、modal/dialog、anchored popover、toast stack；共享绘制顺序、视口裁剪、最上层命中、焦点约束与 Escape/outside dismissal |
| 桌面 | 多窗口原生窗口、菜单/对话框/通知/全局快捷键、shell 服务、应用生命周期（单实例、`.naxdoc` 文档、quit-cancel、relaunch、Dock menu） |
| 载体 | Native（Linux GTK3 / Windows Win32 / macOS Cocoa+Metal）、Web（服务端 HTML + ARIA）、WebView（WebKitGTK/WebView2/WKWebView）、headless、GPU、portable |
| 工具链 | 固定 Nax 工具链、开发者 CLI、Native 打包与签名、POSIX 运行时更新器 |

生产级缺口、P0/P1/P2/P3 任务验收标准和分阶段路线图见 [`docs/production-readiness.md`](docs/production-readiness.md)。

仓库内的可运行示例见 [`examples/`](examples/)，覆盖 counter、todo、showcase、widgets、form_widgets、rich_text、rich_editor、markdown、overlays、tooltip、svg、visuals 等。

## 平台支持

完整后端矩阵、输入法/无障碍能力与逐平台证据边界见 [`docs/platform-support.md`](docs/platform-support.md)。摘要：

| 平台 | 原生窗口 / 渲染 | 已验证范围 |
| --- | --- | --- |
| **Linux x86_64** | GTK3 + `GtkGLArea`（X11/Wayland），X11 + EGL/GLES2 与 Cairo 回退 | Xvfb/X11、嵌套 Wayland、真实 IBus、AT-SPI、Orca 语音；无硬件 GPU 与 native SVG 证据 |
| **Windows x86_64** | Win32 + D3D11/DXGI flip-model，DirectWrite/D2D 文本，GDI 回退 | Windows 11 真实窗口、IMM32、UIA；不声称 native SVG 与 D3D11 GUI 文本 |
| **macOS arm64** | Cocoa + Metal present，CoreText R8 glyph atlas，CoreGraphics 图元与 SVG | 真实 Aqua 窗口、IME、VoiceOver 控件级复测；Safari/Web VoiceOver 未覆盖 |
| **Web / mobile PWA** | Nax `std/http` 服务端 HTML、语义 ARIA、inline SVG | Playwright Chromium/Firefox/WebKit；WebKit 不等同真实 Safari |
| **iOS / Android 原生** | 无 | **blocked**：pinned Nax 无移动端 target、runtime 与平台后端 |

**证据说明**：Linux 验证发生在 Ubuntu 24.04 容器或主机，EGL renderer 为 `llvmpipe`，不能当作硬件 GPU 证据；Windows CI 运行在无桌面 service session；macOS 的 on-screen、截图与输入证据来自匹配的 macOS 26.3 arm64 主机，`macos.yml` 只覆盖构建、协议、showcase 离屏三入口与 headless 检查。

## 构建与运行

### 固定 Nax 工具链

所有命令默认在 checkout 根目录执行。Linux/macOS 使用：

```bash
./scripts/bootstrap-nax.sh
.toolchain/nax-src/build/nax --version
```

脚本固定 Nax 为 `weekly.2026.50`（commit `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`），校验 tarball SHA-256 后才解压和构建。除上游源码外额外应用两个 downstream patch：[`scripts/patches/nax-float-constant-key.patch`](scripts/patches/nax-float-constant-key.patch) 修复 Windows 宿主的 `long` 是 32 位、旧版常量去重键用 `%ld` 截断浮点位模式导致 `1.0`、`1000.0` 等常量共用符号的问题，改成完整的 64 位十六进制键；[`scripts/patches/nax-windows-rename-replace.patch`](scripts/patches/nax-windows-rename-replace.patch) 让 Windows 原子保存使用 `MoveFileExW` + `MOVEFILE_REPLACE_EXISTING`，替换已存在文件并映射 Win32 错误到 errno。Linux x86_64 和 macOS arm64 使用同一套 bootstrap 脚本的不同工具链分支；其他宿主会明确报错。`NAX_TOOLCHAIN_DIR` 可以改变缓存位置，`NAX_ROOT`/`NAX_BIN` 可以指向已有编译器。

Windows 使用 `scripts/bootstrap-nax.ps1`，可以自动下载匹配的 Zig：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap-nax.ps1 -InstallZig
```

### Linux x86_64

Ubuntu 24.04 的 CI 依赖可以用以下命令安装：

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential cmake curl tar patch xvfb weston dbus-daemon \
  libpng-dev libwebkit2gtk-4.1-0 \
  libx11-dev libxcb1-dev libx11-xcb1 \
  libgtk-3-0t64 libcairo2 libgl1 libglx-mesa0 libgl1-mesa-dri \
  libegl1 libegl-mesa0 libgles2 \
  libpango-1.0-0 libpangocairo-1.0-0 fonts-noto-cjk \
  libgtk-3-dev libatk1.0-dev libatk-bridge2.0-0t64 \
  at-spi2-core libatspi2.0-0t64 python3-pyatspi python3-gi \
  gir1.2-atspi-2.0 ibus ibus-libpinyin ibus-gtk3 xdotool jq iso-codes
```

核心测试和原生计数器：

```bash
./scripts/bootstrap-nax.sh
./scripts/test-nax.sh
./scripts/build-native.sh
./native_counter

./scripts/build-native.sh examples/widgets/widgets.n ./widgets
./widgets

./scripts/build-native.sh examples/form_widgets/form_widgets.n ./form_widgets
./form_widgets
```

主题、动画与图片示例：

```bash
./scripts/build-native.sh examples/visuals/visuals.n ./visuals
./visuals
./visuals --snapshot docs/screenshots/visuals/native-light.png --theme light --time 1350
./visuals --snapshot docs/screenshots/visuals/native-dark.png --theme dark --time 1350
```

Showcase 原生窗口与离屏截图：

```bash
./scripts/build-native.sh examples/showcase/showcase.n ./showcase
./showcase
./showcase --snapshot docs/screenshots/readme/native-showcase.png
```

Todo 原生入口复用 `examples/todo/todo_core.n`：

```bash
./scripts/build-native.sh examples/todo/native.n todo_native
./todo_native
```

没有物理显示器时，使用 Xvfb 原生 smoke 验证窗口 resize、expose 和非空 framebuffer，而不是用“编译通过”代替窗口验证：

```bash
./tests/smoke/native_smoke.sh
```

强制 native 后端可以用 `NAXUI_NATIVE`：

```bash
NAXUI_NATIVE=gtk ./native_counter
NAXUI_NATIVE=gl ./native_counter
NAXUI_NATIVE=cairo ./native_counter
```

### macOS arm64

macOS 目标只支持 Apple Silicon（`Darwin arm64`）；pinned Nax 的内部 Darwin linker 不接受非 arm64 输出。需要 Xcode、CMake 和 Homebrew libuv：

```bash
brew install cmake libuv
./scripts/bootstrap-nax.sh
./scripts/test-nax-macos.sh
./scripts/build-native-macos.sh
./build-macos/run/native_counter

./scripts/build-native-macos.sh examples/widgets/widgets.n build-macos/widgets
./build-macos/widgets

./scripts/build-native-macos.sh examples/form_widgets/form_widgets.n build-macos/form_widgets
./build-macos/form_widgets
```

主题、动画与图片示例：

```bash
./scripts/build-native-macos.sh examples/visuals/visuals.n build-macos/visuals
./build-macos/visuals
./build-macos/visuals --snapshot docs/screenshots/visuals/native-light.png --theme light --time 1350
./build-macos/visuals --snapshot docs/screenshots/visuals/native-dark.png --theme dark --time 1350
```

Showcase 原生窗口与离屏截图：

```bash
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png
```

布局原语示例在真实 Aqua/Metal 窗口中运行，并打印布局盒和 metrics 证据：

```bash
./scripts/build-native-macos.sh examples/layout_primitives/layout_primitives.n build-macos/layout_maturity
./build-macos/layout_maturity
```

受限 SVG 示例同时提供窗口、canonical 几何 dump 和离屏快照；真实 Aqua 光栅证据由独立 smoke 捕获：

```bash
./scripts/build-native-macos.sh examples/svg/svg.n build-macos/svg
./build-macos/svg
./build-macos/svg --dump > build-macos/native-svg-geometry.log
./build-macos/svg --snapshot build-macos/native-svg-snapshot.png

NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/svg_smoke" \
  ./scripts/build-native-macos.sh \
  examples/svg/svg.n build-macos/svg
NAXUI_SMOKE_BIN="$PWD/build-macos/svg_smoke" \
  ./tests/smoke/svg_macos_smoke.sh
```

smoke 会写入 `docs/screenshots/readme/native-svg.png`、`build-macos/native-svg-aqua.png`、`build-macos/native-svg-geometry.log` 和 `build-macos/native-svg-raster.log`，并验证三个 `role=img` SVG 节点的正尺寸与 24+ 色彩的非平坦 Aqua raster。`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 会在 form widgets smoke 之后运行同一 SVG smoke；默认关闭，避免 hosted CI 在没有 Aqua/screen-recording 权限时失败。

Todo 原生入口复用 `examples/todo/todo_core.n`：

```bash
./scripts/build-native-macos.sh examples/todo/native.n build-macos/todo_native
./build-macos/todo_native
```

![NaxUI Todo 原生窗口](docs/screenshots/readme/native-todo.png)

无头快照、确定性协议和真实 Aqua smoke：

```bash
mkdir -p build-macos/snapshot-run
(cd build-macos/snapshot-run && ../macos_snapshot)

mkdir -p build-macos/protocol-run
(cd build-macos/protocol-run && ../macos_protocols)

./tests/smoke/macos_smoke.sh
```

`macos_smoke.sh` 需要当前登录用户的 Aqua 会话、Screen Recording 和 Automation/Accessibility 权限；它验证 Metal first-frame、真实窗口截图、点击、IME、键盘、resize、forced CoreGraphics fallback 和关闭。CI 不运行这条 GUI 路径。

第二波表单控件的真实窗口证据由独立 smoke 驱动，覆盖 radio roving focus、switch、slider 连续拖动/键盘、普通/可搜索/多选 select 和 tree 键盘/展开：

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/form_widgets_smoke" \
  ./scripts/build-native-macos.sh \
  examples/form_widgets/form_widgets.n build-macos/form_widgets

NAXUI_SMOKE_BIN="$PWD/build-macos/form_widgets_smoke" \
  ./tests/smoke/form_widgets_macos_smoke.sh
```

截图、BMP 统计、窗口控制和 app log 写入 `build-macos/smoke/form_widgets/`（`initial.png`、`after-radio.png`、`after-radio-keys.png`、`after-switch.png`、`after-slider-drag.png`、`after-slider-keys.png`、`after-select-open.png`、`after-select.png`、`after-search-open.png`、`after-search-filter.png`、`after-search-select.png`、`after-search-no-match.png`、`after-search-backspace.png`、`after-multi-open.png`、`after-multi-toggle.png`、`after-multi-reopen.png`、`after-tree-select.png`、`after-tree-collapse.png`、`after-tree-expanded.png`）。`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 会在跑完 Nax 测试后自动构建并执行这条 smoke；默认关闭，避免 hosted CI 在没有 Aqua 权限时失败。

富文本 runs 的 native 证据使用同一个真实 Cocoa/Metal 路径：

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/rich_text_smoke" \
  ./scripts/build-native-macos.sh \
  examples/rich_text/native.n build-macos/rich_text

NAXUI_SMOKE_BIN="$PWD/build-macos/rich_text_smoke" \
  ./tests/smoke/rich_text_macos_smoke.sh

./scripts/build-web.sh examples/rich_text/rich_text.n build-web/rich_text
./build-web/rich_text 8098
```

真实窗口截图保存为 [`docs/screenshots/readme/native-rich-text.png`](docs/screenshots/readme/native-rich-text.png)，PNG/BMP stats、controls 和 app log 写入 `build-macos/smoke/rich_text/`。Web 入口在 `http://127.0.0.1:8098/`，对应 fixture 由 `tests/web/e2e/rich-text.spec.js` 在 Chromium/Firefox/WebKit 中检查。

可编辑 rich editor 使用同一套真实 Cocoa/Metal 和 Web 路径：

```bash
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/rich_editor_smoke" \
  ./scripts/build-native-macos.sh \
  examples/rich_editor/native.n build-macos/rich_editor

NAXUI_SMOKE_BIN="$PWD/build-macos/rich_editor_smoke" \
  ./tests/smoke/rich_editor_macos_smoke.sh

./scripts/build-web.sh examples/rich_editor/rich_editor.n build-web/rich_editor
./build-web/rich_editor 8099
```

真实窗口截图保存为 [`docs/screenshots/readme/native-rich-editor.png`](docs/screenshots/readme/native-rich-editor.png)，PNG/BMP stats、controls 和 app log 写入 `build-macos/smoke/rich_editor/`。`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 会额外构建并执行这条 smoke；默认关闭，避免 hosted CI 在没有 Aqua 权限时失败。Web 入口在 `http://127.0.0.1:8099/`，对应 fixture 由 `tests/web/e2e/rich-editor.spec.js` 在 Chromium/Firefox/WebKit 中检查。

### Windows x86_64

本机需要 MSYS2 UCRT64、Zig 0.14.1 和 PowerShell。MSYS2 安装示例：

```powershell
winget install --id MSYS2.MSYS2 -e
# 在 MSYS2 UCRT64 shell 中：
pacman -S --needed `
  mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-binutils `
  mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-ninja git tar curl
```

然后从 checkout 根目录执行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap-nax.ps1 -InstallZig
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\test-nax.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-native.ps1
build-win\native_counter.exe
```

无桌面快照 smoke（CI 路径）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\native_smoke.ps1
```

真实桌面窗口、D3D11、IME、MSAA 和 UIA 验证需要 Console Session 1：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\native_smoke.ps1 `
  -Interactive -RequireD3D -RequireUIA
```

### Web 目标

Linux/macOS 使用 `scripts/build-web.sh`，Windows 使用 `scripts/build-web.ps1`。默认源文件是 `examples/web_counter/web_counter.n`，默认输出 `web_counter`（Windows 为 `build-win\web\web_counter.exe`）：

```bash
./scripts/build-web.sh
./web_counter
# 打开 http://127.0.0.1:8080
```

构建其他示例并指定端口：

```bash
./scripts/build-web.sh examples/todo/todo.n todo
./todo 8081

./scripts/build-web.sh examples/widgets_web/widgets_web.n widgets_web
./widgets_web 8096

./scripts/build-web.sh examples/visuals/web/web.n visuals_web
./visuals_web 8097
# 打开 http://127.0.0.1:8097
```

`examples/todo/todo.n` 是 Web 入口，和 [`examples/todo/native.n`](examples/todo/native.n) 共用 [`examples/todo/todo_core.n`](examples/todo/todo_core.n) 的状态、视图与事件处理。

Windows 示例：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-web.ps1 `
  -Source examples/web_counter/web_counter.n `
  -Output build-win/web/web_counter.exe
build-win\web\web_counter.exe
```

浏览器 E2E 需要 Node 20+（CI 使用 Node 22）和 pinned Playwright 1.65.2：

```bash
npm ci
npx playwright install chromium firefox webkit
# Linux WebKit also needs host media/event libraries:
sudo npx playwright install-deps webkit
./scripts/test-web-e2e.sh
```

#### Mobile Web / PWA

Web 目标是当前唯一的 mobile/PWA 载体；它不是原生 iOS/Android 后端。移动端
外壳直接复用同一棵 Nax 节点树和服务端 HTML，桌面尺寸仍保持原有布局：

- viewport 固定为 `width=device-width, initial-scale=1, viewport-fit=cover`；
  body padding 使用 `env(safe-area-inset-*)` 与 `max(16px, ...)`/`max(32px, ...)`，
  `min-height` 同时保留 `100vh` 与 `100dvh` 回退；
- 在 `max-width:480px` 或 `pointer:coarse` 下，按钮、tab、输入、复选框、switch、
  radio、slider、tree row 和登录按钮的命中高度至少 44 px；按钮/tab 最小宽度
  也是 44 px。`390×844` 窄视口断言 `scrollWidth <= innerWidth + 1`，根节点和
  输入框都不超出视口；
- Playwright 三引擎使用 `hasTouch: true` 执行真实 `page.touchscreen.tap()`；
  Chromium 另用 CDP touch 序列拖动滚动容器，并断言 `scroll-total` 随触控滚动
  更新。Chromium 还通过 `Emulation.setSafeAreaInsetsOverride` 注入
  `47/0/34/0` 的 safe-area inset，验证 computed padding 为 `47px/16px/34px/16px`；
- HTML head 输出 manifest、`theme-color`、Apple standalone/status-bar/title meta、
  192 px favicon 和 180 px Apple touch icon。`/manifest.webmanifest` 返回 192/512
  PNG 图标、`display: standalone`、`start_url`/`scope: /` 和与 theme-color 一致的
  `#101828`；
- `/service-worker.js` 返回 `application/javascript`、`Cache-Control: no-cache` 和
  `Service-Worker-Allowed: /`。worker **不拦截响应、不缓存任何请求**（没有
  `respondWith`、`caches` 或 `cache.put`），因此 `GET /` 的会话 Cookie、CSRF meta、
  `POST /event`、登录/登出和 reset 仍由真实服务器逐次处理；在 worker 注册并刷新
  后，触控 `+1` 仍得到 `count 1`，会话 Cookie 不变。当前没有 offline 模式；断网时
  浏览器按网络失败处理，而不是返回可能过期的旧会话页面；
- 认证 fixture 的登录页也声明同一套 PWA 元数据并完成 worker 注册，Playwright
  随后执行真实登录、`+1`、登出，证明 worker 不会绕过认证或 CSRF。

移动/PWA 证据截图（Playwright Chromium，390×844，触控后 `count 1`）：

![NaxUI mobile/PWA 390x844](docs/screenshots/web/naxui-mobile-pwa-390x844.png)

复跑命令：

```bash
./scripts/test-web-e2e.sh --grep 'mobile viewport'
./tests/smoke/web_smoke.sh
./tests/smoke/mobile_native_blocker.sh
```

**原生 iOS/Android 的精确 blocker**：仓库 pin 的 Nax `v0.7.4`
(`weekly.2026.50`) 只注册 `linux_amd64`、`linux_arm64`、`linux_riscv64`、
`darwin_amd64`、`darwin_arm64`、`windows_amd64` 六个 target。
`nax build --target ios_arm64 ...` 和 `--target android_arm64` 都以 exit 1 失败，
输出 `Invalid target: ios_arm64` / `Invalid target: android_arm64` 和上述六项
`Available targets`；`BUILD_OS=ios BUILD_ARCH=arm64` 以
`only support compiles to os linux/darwin/windows` 中止；pinned Nax 下也没有
`lib/ios_*` 或 `lib/android_*` runtime/sysroot。因而当前没有 UIKit/Android UI
后端、原生触摸/IME、mobile GPU、App Store/Play 打包或原生 App；不能把本节的
Web/PWA 结果扩展成原生移动支持。`tests/smoke/mobile_native_blocker.sh` 会真实
调用 pinned 编译器验证这些诊断和目标注册表。

认证会话示例使用磁盘用户库和 PBKDF2-HMAC-SHA256（120000 次迭代、16 字节 salt、32 字节 hash）。先构建 `tests/web_auth` fixture：

```bash
mkdir -p build
./scripts/build-web.sh tests/web_auth/web_auth.n build/web_auth
mkdir -p build/web-auth-data
chmod 700 build/web-auth-data
NAXUI_WEB_AUTH_DIR="$PWD/build/web-auth-data" \
NAXUI_WEB_BOOTSTRAP_USER=admin \
NAXUI_WEB_BOOTSTRAP_PASSWORD='replace-with-a-long-password' \
./build/web_auth 8080 1800 secure &
```

普通 session 和认证 session 都默认只监听 `127.0.0.1`。只有显式设置 `NAXUI_WEB_BIND_ADDR` 才改变地址；非 loopback 地址会在启动日志中标注 `remote bind explicitly enabled`。生产应用应调用 `web.serve_auth_sessions_secure(make_view, 8080, "App", data_dir)`，保持默认 loopback，再在前端终止 TLS；只有明确需要直连远程网卡时才设置该环境变量：

```bash
node scripts/web-tls-terminate.mjs \
  --cert /etc/naxui/fullchain.pem --key /etc/naxui/privkey.pem \
  --listen-host 0.0.0.0 --listen-port 8443 \
  --upstream-host 127.0.0.1 --upstream-port 8080 \
  --hsts-max-age 15552000
```

`./scripts/test-web-https.sh` 会用 `127.0.0.1` 自签名证书同时验证 curl 和 Chromium；这条命令只用于测试，不代表公共信任或生产证书配置。

### headless、GPU 与 portable

```bash
./scripts/build-headless.sh
./headless_report

./scripts/build-gpu.sh
./gpu_snapshot

./scripts/build-portable.sh
./native_counter_portable
```

`headless_report` 输出节点树和布局盒；`gpu_snapshot` 使用 EGL/GLES2 pbuffer 并写出 `naxui-gpu.png`。portable 目标只保留 `nu_*` ABI，不链接 X11/Cairo/GTK/EGL，也不是窗口后端。macOS 对应脚本为 `build-headless-macos.sh` 和 `build-portable-macos.sh`；GPU 快照是 Linux 路径，macOS 使用 Cocoa/Metal 窗口后端和 `macos_snapshot`。

### WebView

Linux 需要 GTK3/WebKitGTK 4.1；无头环境使用 Xvfb：

```bash
./scripts/build-webview.sh
xvfb-run -a ./webview_demo
```

macOS 使用系统 WebKit framework 和当前 Aqua 会话：

```bash
./scripts/bootstrap-nax.sh
./scripts/build-webview.sh
./webview_demo
```

双向消息示例：

```bash
./scripts/build-webview.sh examples/webview_bridge/webview_bridge.n ./webview_bridge
xvfb-run -a ./webview_bridge
```

macOS 窗口 smoke 需要 GUI 和截图权限，`-Require` 会拒绝静默跳过：

```bash
./tests/smoke/webview_smoke_macos.sh -Require
```

#### Typed IPC 与受控 host boundary

`webview/schema.json` 是 method/event 的唯一 schema。`node
webview/tools/generate.mjs` 可重复生成 `webview/generated/` 下的 C method
表、浏览器 client JS 和 TypeScript 声明；生成结果已提交，CI 会重新生成并
比较工作树。Client 只使用
`{naxui:1,kind:"request",id,method,payload}`、
`{naxui:1,kind:"response",id,ok,result|error}` 和
`{naxui:1,kind:"event",event,payload}` 这些 JSON envelope，不做方法名拼接或
`eval`/`Function` dispatch；未知 method/event、非法 id、超限消息和重复 id
都会返回显式错误。

```js
const echo = await window.naxui.request(
  "host.echo", { text: "hello" }, { id: "demo-echo" }
);
const unsubscribe = window.naxui.on("host.event", (payload) => {
  console.log(payload);
});
unsubscribe();
```

Nax 宿主侧用 `webview.create_with_policy(title, w, h, policy)` 在构造
WebView 前安装 policy；`configure` 可在运行中替换 policy，但候选 policy
校验失败时保留旧 policy，不会把旧限制清空。`poll_request` /
`respond` / `respond_error` 处理 `handler:"host"` 方法，`subscribe` /
`unsubscribe` / `poll_event` 处理 native 事件，`emit` 只向已订阅的页面
发送事件。`create` 保持旧 API；需要自定义 protocol 的 macOS 路径必须使用
`create_with_policy`，因为 WKWebView 的 scheme handler 在 construction
阶段注册。

Policy 的根目录必须是绝对路径。Navigation 使用 scheme/origin allowlist；
external 默认关闭；download/print 使用 approved root 和 safe filename；
drop/protocol 路径会 realpath 并拒绝 `..`、超出 root 和 symlink escape；
permission 未出现在 policy 时默认 deny；未知或 malformed URL 返回显式
`NAVIGATION_DENIED`，不会回退到 unrestricted navigation。消息上限固定为
65536 bytes；native/page 事件队列各 64 项，pending request 记录最多 256 项，
每侧订阅最多 32 项，队列溢出按 oldest-first 丢弃并计数。

Legacy 兼容路径仍保留：`window.naxui.post`、`naxui-message`、
`webview.eval`、`poll`、`pump`、旧 smoke/example 不需要迁移。现有页面可以
逐步增加 `window.naxui.request/on/emit`；host 未订阅的 native event 和未知
typed method 仍是显式拒绝。生成的 client 和声明位于
[`webview/generated/`](webview/generated/)。

macOS arm64 的真实 Aqua/WKWebView smoke 覆盖 typed request/response、host
callback、双向 events、navigation allow/deny、download allow/deny/cancel、
permission allow/deny/absent-deny、`print.pdf`、custom protocol、dropped
files、截图和 clean exit；证据、复现命令和精确限制见
[`docs/evidence/webview-ipc/macos/README.md`](docs/evidence/webview-ipc/macos/README.md)。
`print.dialog` 是交互式路径，自动 smoke 未调用。Linux 共享 typed IPC 和
navigation validation 已接通，但没有新增的真实 GUI parity 声明；
Windows WebView2 backend 已交叉编译/链接，`download.start` 在该平台返回
`UNSUPPORTED_PLATFORM`，也没有 GUI runtime parity 声明。

Windows 上使用 `scripts\build-webview.ps1`；真实 WebView2 窗口需要 Session 1，CI 只运行 unverified-runtime probe：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-webview.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\webview_smoke.ps1 -AllowUnverifiedRuntime
```

### Native 打包

原有 tar.gz/zip 归档：

```bash
./scripts/package-native.sh
find dist -maxdepth 1 -type f -print
```

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\package-native.ps1
```

安装器交付：

```bash
# macOS arm64
NAXUI_PACKAGE_SKIP_BUILD=1 ./scripts/package-macos-app.sh

# Linux x86_64
./scripts/package-linux-packages.sh
```

```powershell
# Windows x86_64
pwsh -NoProfile -File scripts\package-windows-installer.ps1
```

| 产物 | 内容 | 签名状态（默认） |
| --- | --- | --- |
| Linux/macOS tar.gz、Windows zip | `naxui-native`、README、DESIGN、`package.toml`、`BUILD_INFO`、`.sha256` | Linux `not-applicable`；macOS `ad-hoc (not notarized)`；Windows `skipped` |
| `dist/NaxUI.app` + DMG | `Contents/MacOS/naxui-native`、真实 `Info.plist`、图标、文档；DMG 带 `/Applications` symlink | ad-hoc；配置 Developer ID/公证后才记录真实 Developer ID/notarization |
| deb/rpm | `/opt/naxui/naxui-native`、`/usr/bin/naxui`、desktop entry、项目自有图标、文档 | unsigned，只有 SHA-256 |
| NSIS `setup.exe` | per-user 安装到 `%LOCALAPPDATA%\Programs\NaxUI`，Start menu/uninstaller，文档，支持 `/S` 和 `/D=` | unsigned；配置证书后 signtool + RFC 3161 |

更新清单示例：

```bash
./scripts/make-update-manifest.sh \
  --file dist/naxui_0.2.6_amd64.deb \
  --platform linux --arch x86_64 --kind deb \
  --path naxui_0.2.6_amd64.deb \
  --out dist/update-naxui_0.2.6_amd64.deb.json

./scripts/verify-update-manifest.sh \
  --manifest dist/update-naxui_0.2.6_amd64.deb.json \
  --file dist/naxui_0.2.6_amd64.deb \
  --platform linux --arch x86_64 --kind deb
```

详细签名开关、fail-closed 规则、安装器和更新清单边界见 [`docs/packaging.md`](docs/packaging.md)；运行时 `check/stage/apply/rollback/status`、keyring 和两阶段 apply 见 [`docs/updater.md`](docs/updater.md)。当前构建 Mac 没有 Developer ID 身份，ad-hoc 不会被称为 Developer ID 或公证产物。

## 开发者 CLI（`naxui-cli`）

仓库根目录的 `bin/naxui-cli` 是新项目的开发者入口，提供 `init`、`dev`、
`screenshot`、`agent`、`doctor`、`test`、`version` 和 `help`。CLI 不替代
Nax 编译器，也不修改 `nax build` / `nax test` 的语义；它负责在项目根发现
配置、准备 local dependency、调用现有平台构建脚本，并给出稳定、可断言的结果。

### 为什么叫 `naxui-cli`，以及如何放进 `PATH`

已安装的原生应用仍使用 `/usr/bin/naxui`（Linux 包）或 `naxui.app`（macOS），
这是打包后的应用二进制。开发者 CLI 命名为 **`naxui-cli`**，避免在 `PATH`
中与已安装应用同名冲突，也不是该应用二进制的别名。现有 `packaging/` 布局和
四个平台的打包产物不变。

在 checkout 中临时使用：

```bash
export PATH="$PWD/bin:$PATH"
naxui-cli version
naxui-cli help
```

如需长期使用，把 checkout 的 `bin/naxui-cli` 链接到已有的用户级 `PATH` 目录：

```bash
mkdir -p "$HOME/.local/bin"
ln -sf "$PWD/bin/naxui-cli" "$HOME/.local/bin/naxui-cli"
```

Windows 使用 PowerShell 入口，不依赖 WSL/MSYS：

```powershell
pwsh -NoProfile -File scripts\naxui-cli.ps1 version
pwsh -NoProfile -File scripts\naxui-cli.ps1 init .\hello-naxui --template counter --naxui-root C:\path\to\NaxUI
```

注意：`scripts/naxui-cli.ps1` 目前只实现 `init`、`dev`、`doctor`、`test`、`version` 和 `help`；
`screenshot` 与 `agent` 只存在于 POSIX 入口 `bin/naxui-cli`。Windows 上的 agent 暂时无法通过
PowerShell 驱动这两个命令，Windows CI smoke 也不对它们做任何声明。

### 命令与默认值

| 命令 | 用途 | 默认行为 |
| --- | --- | --- |
| `naxui-cli init <dir>` | 从模板创建可构建项目 | `counter`；包名取目录名；写入指向 NaxUI checkout 的 local dependency |
| `naxui-cli dev` | 构建并运行原生应用 | **只构建并运行一次（`--once`）**；`--watch` 必须显式指定 |
| `naxui-cli doctor` | 检查宿主、编译器、NaxUI dependency、构建目录和平台依赖 | 文本逐项 PASS/WARN/FAIL；`--json` 输出稳定字段 |
| `naxui-cli test` | 发现并运行项目测试 | 发现 `tests.n` 和 `tests/**/*.n`；在 NaxUI checkout 根默认跑现有全套平台测试 |
| `naxui-cli screenshot [project]` | 用应用自己的离屏渲染器写一张 PNG，可与基线做像素比对 | `--out naxui-screenshot.png`；尺寸默认取应用自己的窗口尺寸 |
| `naxui-cli agent <command>` | 面向 agent 的稳定 JSON 命令（`capabilities`/`inspect`/`describe`/`validate`/`screenshot`/`test`） | 每个命令打印一个信封；构建产物复用 `.naxui/build/` |
| `naxui-cli version` | 打印 CLI 版本 | 输出 `naxui-cli 0.1.0` |
| `naxui-cli help` | 打印全局帮助 | 未知子命令非零退出并列出可用命令 |

所有命令都支持 `--help`。错误写 stderr 并非零退出，成功输出不依赖交互式提示。

### `init` 与模板

```bash
naxui-cli init hello-naxui
naxui-cli init hello-todo --template todo --name hello_todo
naxui-cli init hello-desktop --template desktop --naxui-root /path/to/NaxUI
```

模板位于 `templates/naxui-cli/{counter,todo,desktop}/`，由 CLI 复制并替换
`__PACKAGE_NAME__`、`__NAXUI_ROOT__` 和 `__NAXUI_VERSION__` 等占位符：

| 模板 | 内容 |
| --- | --- |
| `counter` | 真实 NaxUI 视图：标题、计数按钮、文本输入、native 快照入口，附带 Web 入口 |
| `todo` | 复用仓库 todo 示例形态的共享 model、native/Web 入口和可运行测试 |
| `desktop` | native desktop 入口：菜单栏、通知、文件对话框和显式 unsupported blocker；Web 入口只提供共享视图 |

生成的文件包括 `package.toml`、`main.n`（`desktop` 还包含 desktop API）、
`tests/main_test.n`、`.gitignore`、`README.md`、`naxui.toml` 和 `web.n`。
非空目录默认拒绝；`--force` 只覆盖头部带 `generated by naxui-cli` 标记的
文件，未知用户文件保留；`--dry-run` 只打印计划。

pinned Nax 对 local dependency 的解析仍通过
`$HOME/.nax/package/sources/naxui@<version>`。在 checkout 外构建时，CLI 在
项目内创建 `.naxui/home` 和该路径的 symlink（Windows 为 junction），并只在
子进程环境中覆盖 `HOME`/`USERPROFILE`；不会改写用户的全局 Nax 缓存。

### `dev`：构建、运行、监听和 Web

```bash
cd hello-naxui
naxui-cli doctor
naxui-cli dev                              # 构建并运行一次
naxui-cli dev --build-only
naxui-cli dev --snapshot snapshots/app.png # native only
naxui-cli dev --web                        # 构建并启动 Web 目标
naxui-cli dev --watch --interval-ms 1000
```

CLI 调用现有 `build-native.sh`、`build-native-macos.sh` 或
`build-native.ps1`，不复制 linker/flags。构建失败会保留 Nax 原始诊断并
非零退出。产物在 `.naxui/build/`；Web 目标使用模板的 `web.n`，默认 URL 为
`http://127.0.0.1:8080/`，可在 `--` 后传入端口参数。

`--watch` 是**轮询重建**，不是 hot reload 或增量编译：它检查项目中的
`*.n`、`package.toml`、`naxui.toml`，以及 NaxUI checkout 的
`core/native/desktop/web` 源文件和根 `naxui.n`/`package.toml`。检测到变化后
先停止旧应用、完整重建、再启动新进程；SIGINT/SIGTERM 会清理子进程树。默认
间隔 1000 ms（`--interval-ms` 或 `NAXUI_CLI_POLL_MS` 可改），不会忙等。

### `screenshot`：离屏渲染与基线比对

```bash
naxui-cli screenshot hello-naxui --out ui.png --width 480 --height 620
naxui-cli screenshot hello-naxui --json
naxui-cli screenshot hello-naxui --out ui.png \
  --baseline snapshots/ui.png --max-diff-pixels 40
```

`screenshot` 走应用自己的 `--snapshot` 路径（`native.snapshot_main`），因此
渲染结果与窗口内容同源，而且不打开窗口：SSH、CI 和无显示器的主机都能用。
它先在临时目录渲染、校验 PNG 签名后再落到 `--out`，旧文件不会被误当成新
渲染；应用没有接 `--snapshot` 时会超时失败（`--timeout` 或
`NAXUI_APP_TIMEOUT`，默认 30 秒），而不是挂住。

`--baseline` 在 Python 3 + Pillow 可用时做逐像素统计，否则退化为 `cmp`
字节比对，并在 `baseline.method` 里写明实际用的是 `pixels` 还是 `bytes`；
`--max-diff-pixels` 只在像素比对下生效。退出码：`0` 成功、`1` 渲染或基线
失败、`2` 构建失败。相对 `--out`/`--baseline` 按当前目录解析，不按项目目录。

报告的尺寸始终取自 PNG 本身（IHDR），而不是请求的 `--width`/`--height`，
因此尺寸不符会体现在产物里，而不是请求与文件之间的静默不一致。

### `agent`：稳定 JSON 接口

每个 `agent` 命令都打印同一个信封形状，成功与失败都只有一个 JSON 对象：

```json
{"schemaVersion":1,"ok":true,"tool":"agent describe","report":{"width":480,...},"diagnostics":[]}
{"schemaVersion":1,"ok":false,"tool":"agent screenshot","diagnostics":[],"error":{"code":"baseline-mismatch","message":"...","hint":"..."}}
```

| 命令 | 作用 | 主要选项 |
| --- | --- | --- |
| `agent capabilities` | 列出命令、选项、应用契约和 `report` 字段 | — |
| `agent inspect` | 项目、依赖、宿主和工具链事实，不构建 | `--project` |
| `agent describe` | 构建后打印布局盒树 JSON | `--project --width --height --no-build --entry` |
| `agent validate` | 构建后运行响应式布局检查 | `--project --no-build --entry` |
| `agent screenshot` | 构建后离屏渲染 PNG，可带基线 | `--project --out --width --height --baseline --max-diff-pixels --no-build` |
| `agent test` | 运行项目测试并汇总通过数 | `--project` |

`--no-build` 复用 `.naxui/build/` 下已有产物；不加时按源文件时间戳决定是否
重建。应用侧契约是 `main` 里调用前面列出的 `native.layout_check_main`、
`native.describe_main` 和 `native.snapshot_main` 三行（三个 CLI 模板已包含）。

退出码为 `0` 成功、`1` 校验失败（布局检查、基线不符、渲染失败）、`2` 构建
或参数失败；失败信封带 `error.code`、`error.message` 和 `error.hint`，
agent 不需要解析人类可读文本。

### `doctor`：fail-closed 检查

```bash
naxui-cli doctor
naxui-cli doctor --project /path/to/project
naxui-cli doctor --json
```

doctor 检查宿主 OS/arch 是否属于 macOS arm64、Linux x86_64、Windows x86_64；
`nax`/`NAX_BIN` 是否存在、可执行且 `--version` 成功；`NAX_ROOT` 或项目
`[dependencies.naxui].path` 是否指向完整 checkout；构建目录可写；macOS
Xcode/CLI/SDK、Linux GTK3/Pango/Cairo/X11/XCB、Windows Zig/SDK import
library 是否可用。Web/WebView 依赖只产生 WARN，不影响 native dev。

`--json` 的稳定顶层字段为 `ok`、`target`、`project`、`nax_bin`、
`naxui_root`、`checks[]`、`blockers[]`。不支持或无法验证的宿主会 FAIL 并给出
设置建议，不会假装 PASS。

### `test`：发现、汇总和 checkout 全套测试

```bash
naxui-cli test
naxui-cli test --list
naxui-cli test --filter core --json
```

项目中发现 `tests.n` 和 `tests/**/*.n`，逐个运行并输出
`files/passed/failed/tests_passed/tests_skipped/tests_failed`；没有匹配测试
时明确报错并非零退出，而不是静默成功。`--list` 只列文件不执行；`--json`
包含 `schemaVersion`、`ok`、`mode`、`summary`、`tests[]`、`blockers[]`。

在 NaxUI checkout 根运行且未使用 `--filter` 时，CLI 调用现有
`scripts/test-nax.sh`（Linux）、`scripts/test-nax-macos.sh`（macOS）或
`scripts/test-nax.ps1`（Windows），不会另起一套漏测的 runner。

### 证据与平台边界

新增 smoke 在临时 mktemp 工作区运行 init 三个模板、doctor、test、负例、
native `dev --build-only`、`--snapshot`、`--watch`，以及 `screenshot` 与
`agent`：`--quick` 覆盖 `screenshot --help`、`agent capabilities`、未知
子命令/未知选项、缺 `package.toml` 和无 `tests.n` 的负例；`--full` 覆盖
`agent inspect`、`agent validate`、`agent describe`、`screenshot` 写出
PNG、`agent screenshot --baseline` 命中，以及尺寸不一致时的失败信封。

```bash
./tests/cli/naxui_cli_smoke.sh --quick
./tests/cli/naxui_cli_smoke.sh --full
```

日志和截图证据写入 `test-results/cli/<run-id>/`，CI 上传为
`linux-cli-evidence`、`macos-cli-evidence`、`windows-cli-evidence`。
Linux CI 在 Xvfb 可达时运行 full smoke；macOS CI 运行 quick smoke，本分支
开发者主机另外执行 full smoke，并在真实 Aqua/Metal 窗口中打开应用、验证渲染与 watch
重建（基于 `screencapture` 的窗口截图路径在本机拿不到窗口，未计入证据）。

Windows 的 PowerShell smoke 在真实 `windows-latest` 主机构建 PE 并覆盖
`init`、`doctor`、`test --list`、真实 `nax test` 和 native
`dev --build-only`；hosted service session 不能证明交互式 GUI 窗口、
snapshot 或 watch 重启。因此 Windows 的 GUI/snapshot/watch 仍需真实桌面
Session 或 Win Bot 主机验证，文档不会把 PowerShell 语法检查或 CI 编译说成
Windows GUI 已通过。macOS/Linux 的 watch 语义只覆盖当前 smoke 的轮询重建，
不声称热重载。

## 测试与 CI

### 本地测试

macOS arm64 上的三框架 UI 性能基准、每轮原始测量、profile 和复跑脚本见
[`benchmarks/ui/README.md`](benchmarks/ui/README.md)。基准固定使用 Nax
`weekly.2026.50`。[Mach-O `strip -x` 兼容问题](benchmarks/ui/issues/nax-weekly-2026-50-darwin-strip.md) ·
[测试失败时的退出码问题](benchmarks/ui/issues/nax-weekly-2026-50-test-exit-status.md)

原生窗口按需更新。界面信号的变化会请求新一帧，外部的普通状态变化可通过
`native.request_frame()` 触发同一流程。`ui.virtual_list_cached()` 可复用滚动范围重叠的
行节点，行数据变化后调用该列表缓存的 `clear()`。

| 检查 | 命令 | 当前结果 |
| --- | --- | --- |
| Nax 核心测试 | `./scripts/test-nax.sh`（macOS 用 `test-nax-macos.sh`，Windows 用 `test-nax.ps1`） | 本轮 Linux pinned 全量：`tests/tests.n` **62/62**（含文本测量缓存 4 项、layout/arrange/paint 整树缓存 15 项）；`tests/keyboard/keyboard.n` **8/8**；`tests/events/events.n` **15/15**；`tests/rich_text/rich_text.n` **15/15**；`tests/markdown/markdown.n` **14/14**；`tests/rich_editor/rich_editor.n` **18/18**；`tests/alignment/alignment.n` **9/9**；`tests/layout_primitives/layout_primitives.n` **21/21**；`tests/web_layout_primitives/serializer/serializer.n` **2/2**；`tests/rtl_transform/rtl_transform.n` **13/13**；`tests/float_constants/float_constants.n` **2/2**；`tests/widgets/widgets.n` **26/26**；`tests/controls_wave1/controls_wave1.n` **13/13**；`tests/web_widgets/controls_wave1/controls_wave1.n` **8/8**；`tests/overlays/overlays.n` **20/20**；`tests/tooltip/tooltip.n` **10/10**；`tests/visuals/visuals.n` **12/12**；`tests/accessibility_labels/accessibility_labels.n` **1/1**；`tests/desktop/desktop.n` **4/4**；`tests/multiwindow/multiwindow.n` **7/7**；`tests/desktop_shell/desktop_shell.n` **7/7**；`tests/desktop_lifecycle/desktop_lifecycle.n` **14/14**；`tests/svg/svg.n` **17/17**；`tests/fuzz/fuzz.n` **5/5**（共 323/323） |
| 开发者 CLI smoke | `./tests/cli/naxui_cli_smoke.sh --quick` 或 `--full` | quick：三个模板 init/doctor/test 发现与 fail-closed 负例，含 `screenshot --help` 与 `agent capabilities`（本轮 152 项全通过）；full：本轮 **210 项全通过**，含真实 native 构建、三模板 PNG snapshot、`screenshot` 按 PNG IHDR 的尺寸断言、`agent` 信封、失败测试和 watch 重建/清理；evidence 在 `test-results/cli/` |
| macOS desktop services smoke | `./tests/smoke/macos_desktop_smoke.sh` | Aqua 真实 NSMenu/右键 popup、NSOpenPanel/NSSavePanel/NSAlert、Carbon hotkey 注册/注销、callback/repaint、截图与关闭 |
| Web HTTP/滚动 smoke | `./tests/smoke/web_smoke.sh` | 真实 Nax HTTP server；同一 Cookie jar 的滚动状态 |
| Web 浏览器 E2E | `./scripts/test-web-e2e.sh` | Playwright Chromium/Firefox/WebKit；加入 keyed 增量 DOM diff 后最近一次完整运行 **252 个 engine-case：250 通过、2 个 Chromium-only 用例按引擎跳过**（Chromium 84/84，Firefox 83+1 skipped，WebKit 83+1 skipped），其中 `tests/web/e2e/markdown.spec.js` **12/12**、`tests/web/e2e/overlays.spec.js` **24/24**、`tests/web/e2e/layout-primitives.spec.js` **39/39**、`tests/web/e2e/rtl-transform.spec.js` **15/15**、`tests/web/e2e/svg.spec.js` **6/6**、`tests/web/e2e/rich-text.spec.js` **6/6**、`tests/web/e2e/rich-editor.spec.js` **15/15**、`tests/web/e2e/emoji.spec.js` **9/9**、`tests/web/e2e/events.spec.js` **3/3**，`tests/web/e2e/web.spec.js` 新增 root/style identity、形状变化回退、无服务端控制的滚动保持以及 keyed reorder/insert/delete 的节点身份、焦点和滚动保持断言；安全、会话、移动视口、事件 capture/target/bubble+stop、Markdown semantic HTML/escaped XSS/危险 scheme fail-closed、普通/可搜索/多选表单控件、radio roving focus、RTL 主轴/start-end 逻辑边/文本方向/transform 命中/transition 终态和 reduced-motion、popover 键盘首项焦点/边缘 flip/clamp、页面/容器滚动跟随、toast queue/hover pause、overlay、z-index/四边 sticky/横向与双轴滚动、SVG、rich-text semantic spans/visual wrapping、rich-editor typed text/跨 run 选择和样式、emoji 和 tooltip hover/focus/clamp/dismissal；keyed diff 证据在 [`docs/evidence/web-keyed-diff-20261212/`](docs/evidence/web-keyed-diff-20261212/README.md)，DOM patch 证据在 [`docs/evidence/web-dom-patch-20261212/`](docs/evidence/web-dom-patch-20261212/README.md)，基线证据在 [`docs/evidence/web-e2e-full-20261212/`](docs/evidence/web-e2e-full-20261212/README.md) |
| macOS layout maturity smoke | `NAXUI_SMOKE_BIN=build-macos/layout_maturity_smoke ./tests/smoke/layout_maturity_macos_smoke.sh` | Aqua/Metal 真实窗口中的 z 重叠命中、四边 sticky、横纵 scrollbar 颜色/hover/拖动/页进、横纵 wheel 和键盘路由；生成 README 截图与 `docs/evidence/layout-maturity/` |
| HTTPS E2E | `./scripts/test-web-https.sh` | 自签名证书 + curl + Chromium |
| Native Linux smoke | `./tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe；resize/expose 非空 framebuffer |
| Linux 事件传播 smoke | `./tests/smoke/event_linux_smoke.sh` | Xvfb 中分别用 GTK3/GtkGLArea 与 X11/EGL 运行 `examples/event_probe`，真实 `xdotool` 点击验证 capture → target → bubble 顺序、capture `stop()` 阻断 target/bubble，以及普通按钮本地动作不回退；证据在 [`docs/evidence/linux-event-propagation-20261212/`](docs/evidence/linux-event-propagation-20261212/README.md) |
| Native Linux color emoji | `./tests/smoke/color_emoji_linux_smoke.sh` | Xvfb + Mesa llvmpipe + 本地解包 Noto Color Emoji：`state=color`、GTK3/GL 760×600、`saturated=9050`、`yellow=1294`、3 个黄色大组件；空 fontconfig 对照 `state=monochrome` |
| Native Linux IME/a11y | `./tests/smoke/real_ime_smoke.sh`、`./tests/smoke/fcitx5_ime_smoke.sh`、`./tests/smoke/atspi_smoke.sh`、`./tests/smoke/wayland_atspi_smoke.sh`、`./scripts/audit-linux-orca-a11y.sh` | 真实 IBus/libpinyin 与 Fcitx5 5.1.7 + libpinyin；AT-SPI tree/value/action 与 caret/selection 多选区写侧 smoke；Weston 嵌套 Wayland 客户端下 AT-SPI tree/action/grabFocus/AtkText 写侧 smoke；真实 Orca 46.1 语音、speech-dispatcher 音频与截图。2026-12-12 在 Xvfb/Openbox 中 counter **29/29**、form **63/63**（含 2 条 notification 事件断言）、overlay 和 widgets 均 `status=pass`：Space/多选 toggle、隐藏 dialog/Popover、toast live region 和 widgets role/focus 已修复，combobox value 变化会发 ATK notification；`addSelection`/`getNSelections`/`getSelection` 已由真实 pyatspi 验证两选区追加、重叠合并、按索引删除、空范围拒绝和 16 选区容量 fail-closed；Wayland smoke 在取消 `DISPLAY`、`GDK_BACKEND=wayland` 下通过同一组树/action/focus/AtkText 检查，退出码 0；Fcitx5 真实 preedit/候选/commit 与 AT-SPI value `你好` 由本地解包引擎验证，CI 已接入系统包路径，并在 layout/paint 整树缓存落地后复验通过。证据在 [`docs/evidence/linux-orca-counter-form-20261212/`](docs/evidence/linux-orca-counter-form-20261212/)、[`docs/evidence/linux-overlay-ax/`](docs/evidence/linux-overlay-ax/)、[`docs/evidence/linux-atspi-write-20261212/`](docs/evidence/linux-atspi-write-20261212/)、[`docs/evidence/linux-atspi-multiselect-20261212/`](docs/evidence/linux-atspi-multiselect-20261212/)、[`docs/evidence/linux-wayland-atspi-20261212/`](docs/evidence/linux-wayland-atspi-20261212/README.md)、[`docs/evidence/linux-fcitx5-ime-20261212/`](docs/evidence/linux-fcitx5-ime-20261212/README.md) 和 [`docs/evidence/linux-fcitx5-ime-post-cache-20261212/`](docs/evidence/linux-fcitx5-ime-post-cache-20261212/README.md)。限制：Orca/X11 证据仍是 Xvfb 模拟 seat；Wayland AT-SPI 是 Weston 嵌套 X11 backend；其他读屏器、系统级 Fcitx5 安装状态、物理 Wayland seat 和物理键盘注入仍未验证 |
| Wayland smoke | `./tests/smoke/wayland_smoke.sh` | Weston 13 嵌套 compositor；native 和 WebView client |
| Windows native smoke | `tests\smoke\native_smoke.ps1` | 无桌面快照；`-Interactive -RequireD3D -RequireUIA` 覆盖真实桌面 |
| Windows color emoji smoke | `tests\smoke\color_emoji_windows_smoke.ps1` | DirectWrite/D2D 760×600 离屏 DIB：诊断行、完整 PNG、简单 emoji 黄色、VS16 红色、ZWJ family 彩色、surrounding/wrapped 颜色像素和 missing-glyph 无伪彩色；另验 GDI 回退但不计为 color evidence |
| macOS native smoke | `./tests/smoke/macos_smoke.sh` | Aqua 会话中的 Metal first-frame、窗口、IME、输入、resize |
| macOS VoiceOver AX fix audit | `./tests/smoke/voiceover_macos_ax_fix.sh`、`./tests/smoke/voiceover_macos_overlay_ax.sh` | 2026-12-09 Aqua/VoiceOver 10：counter/form widgets/widgets/overlays 四场景均从外部 `AXUIElement` API 递归到控件，真实 last phrase 含控件 name/role/value/state；Space 激活 +1、checkbox、switch，Enter 同样生效，文本框 Space 保持输入语义；radio/tab roving focus 只有一个 public focused element。overlay 独立复测验证关闭 modal/popover/toast 剪枝、dialog/popover role/state/focus、键盘首项焦点回焦和两个 toast episode 各一次 `Draft saved` 朗读；2026-12-08 FAIL 基线与 2026-12-09 复测证据见 [`docs/evidence/macos-voiceover/2026-12-08/`](docs/evidence/macos-voiceover/2026-12-08/) 和 [`docs/evidence/macos-voiceover/2026-12-09/overlays/`](docs/evidence/macos-voiceover/2026-12-09/overlays/)；Safari/Web VoiceOver 和其他版本仍未覆盖 |
| macOS form widgets smoke | `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 或 `./tests/smoke/form_widgets_macos_smoke.sh` | Aqua 会话中的 radio 方向键/disabled skip、switch、slider drag+keys、普通/搜索/多选 select、tree 键盘、语义角色和 19 张截图 |
| macOS controls wave 1 smoke | `NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 或 `NAXUI_SMOKE_BIN="$PWD/build-macos/controls_wave1_smoke" ./tests/smoke/controls_wave1_macos_smoke.sh` | 真实 Aqua/Metal 窗口：accordion click/Up/Down/Home/End/Enter/Space、breadcrumb current non-clickable、segmented roving/disabled skip、stepper 28×28 边界与键盘、rating hover/restore 与键盘、avatar/badge/skeleton 不可聚焦、Cocoa a11y 角色/值、11 张截图和 `SUMMARY PASS`；产物在 `build-macos/smoke/controls_wave1/` |
| macOS SVG smoke | `NAXUI_SMOKE_BIN=build-macos/svg_smoke ./tests/smoke/svg_macos_smoke.sh` | Aqua/Metal 真实窗口中的 CoreGraphics SVG 光栅、`viewBox` meet、裁剪、三个 `role=img` 正尺寸、geometry/raster log 和非平坦截图 |
| macOS scroll interaction smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/scroll_interaction_smoke" ./tests/smoke/scroll_interaction_macos_smoke.sh` | Aqua/Metal 真实窗口中的自定义 track/thumb、hover 像素差、thumb 拖动夹紧、track 页进、scrollbar 点击阻断、嵌套键盘 inner→outer→root 实际 delta、Page/Home/End、输入/tree/select 非劫持和 select popup；输出 `initial.png`、`hover.png`、`after-drag.png`、`select-popup.png`、`keyboard.png`、controls 与 app log |
| macOS rich-text smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/rich_text_smoke" ./tests/smoke/rich_text_macos_smoke.sh` | Aqua/Metal 真实窗口中的 styled runs、mixed-size wrapping、plain projection 和 PNG/BMP evidence；输出 `initial.png`、stats、controls 与 app log |
| macOS rich-editor smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/rich_editor_smoke" ./tests/smoke/rich_editor_macos_smoke.sh` | Aqua/Metal 真实窗口中的输入、CJK/emoji、跨样式选择、bold/italic/color/size、Enter、Backspace/Delete、copy/cut/paste plain text、IME commit、空文本、focus/blur、a11y value/selection 和截图；输出 `initial.png`、`styled.png`、`empty.png`、stats、controls 与 app log |
| macOS Markdown smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/markdown_smoke" ./tests/smoke/markdown_macos_smoke.sh` | Aqua/Metal 真实窗口中的标题、嵌套列表/引用、fenced code、escaped raw HTML/XSS、危险 link 仅保留 label、a11y heading 和截图；输出 `initial.png`、BMP stats、controls、app log 与 `SUMMARY PASS`，提交证据写入 `docs/evidence/markdown/`（临时 BMP 留在 build 目录，不提交） |
| macOS color emoji smoke | `NAXUI_SMOKE_BIN=build-macos/color_emoji_smoke ./tests/smoke/color_emoji_macos_smoke.sh` | Aqua/Metal 真实窗口中的普通 emoji 与 ZWJ family：`text=glyph-atlas+color-textures`、6 个 color glyph/quads、简单 emoji 黄色和 family 蓝色像素、surrounding/wrapped 布局裁切、missing-glyph fallback 无饱和色和非平坦 1520×1264 截图 |
| macOS overlays smoke | `NAXUI_SMOKE_BIN=build-macos/overlays_smoke ./tests/smoke/overlays_macos_smoke.sh` | Aqua/Metal 真实窗口中的 layer paint、modal/popover 公开 AX role/state/剪枝、键盘 Enter 打开首项焦点与 Escape 回焦、toast live-region 单次公告、focus trap/restoration、Escape/backdrop、popover edge flip/clamp 与滚动跟随、clipped trigger、toast action/dismiss/queue/replace-oldest/hover pause/deterministic expiry 和 11 张截图；干净输出在 `build-macos/smoke/overlay_ax/`，真实 VoiceOver 证据见 [`docs/evidence/macos-voiceover/2026-12-09/overlays/`](docs/evidence/macos-voiceover/2026-12-09/overlays/) |
| macOS tooltip smoke | `NAXUI_SMOKE_BIN=build-macos/tooltip_smoke ./tests/smoke/tooltip_macos_smoke.sh` | Aqua/Metal 真实窗口：hover 延时显示、leave/scroll/blur/pointer-down 隐藏、clipped trigger 不显示、edge flip/clamp、键盘焦点显示和真实截图 |
| macOS multi-window smoke | `NAXUI_SMOKE_BIN="$PWD/build-macos/multiwindow_smoke" ./tests/smoke/multiwindow_macos_smoke.sh` | Aqua 两个真实 Cocoa/Metal 窗口：独立计数/输入/焦点/滚动/modal、两窗口截图、关闭一个后另一个仍响应、最后关闭退出 0 |
| macOS desktop-shell smoke | `./tests/smoke/desktop_shell_macos_smoke.sh` | 真实 `NSStatusItem`/菜单、LaunchServices cold/running URL、recent-document round-trip、`SMAppService` toggle/cleanup、隐藏窗口重开和 tray Quit；截图/日志在 `build-macos/smoke/desktop_shell/` |
| macOS desktop lifecycle smoke | `./tests/smoke/desktop_lifecycle_macos_smoke.sh` | 真实打包 `.app` 的 document/UTI/URL scheme、cold/running open-file/open-url、`open -n` 同 PID、raw 锁、`.naxdoc` 原子往返、Documents/Close/recent、dirty quit-cancel、relaunch 新 PID/新窗口、Dock menu 和截图；日志在 `build-macos/smoke/desktop_lifecycle/` |
| macOS WKWebView smoke | `./tests/smoke/webview_smoke_macos.sh -Require` | 真实 WKWebView 窗口、eval、双向 legacy 消息、typed IPC/events、navigation/download/permission/print/protocol/drop、截图；证据见 `docs/evidence/webview-ipc/macos/` |
| macOS app/DMG packaging | `./scripts/test-macos-app-bundle.sh` | ad-hoc app/DMG 构建、挂载、Applications symlink、卷名、strict codesign、fail-closed |
| Update manifest verifier | `./scripts/test-update-manifest.sh` | 临时 Ed25519 key、签名成功、size/SHA tamper、错误 platform/arch、unsigned-when-required |
| Runtime updater (POSIX) | `./tests/updater/test-naxui-update.sh` | macOS arm64 本地真实执行；临时 Ed25519 key、目录/单文件 apply/backup/rollback、file/local HTTP、多 key、size/SHA/signature/version 和 archive 安全负例；证据写入 `test-results/updater/` |
| Linux deb/rpm install smoke | `./scripts/test-linux-packages.sh` | 包内容、安装、`/usr/bin/naxui`、Xvfb native smoke、卸载 |
| Windows NSIS install smoke | `pwsh -NoProfile -File scripts/test-windows-installer.ps1` | `/S` 静默安装、hash/version/docs/shortcut、native smoke、静默卸载 |

测试拆成多个 Nax 文件，是因为 pinned Nax 对单个测试闭包有 255 个 SSA 变量上限。

arm64 构建还会对 native 产物运行 `scripts/check-function-size.py`：任一对 text 符号的函数体达到或超过 1,048,576 字节即失败，因为过大的函数会让 `b.cond`/`cbz` 的 ±1 MB 分支射程被静默环绕到别的函数里。该检查是 `macos.yml` 的一部分。

### CI workflow

| Workflow | Runner | 覆盖内容 |
| --- | --- | --- |
| [`linux.yml`](.github/workflows/linux.yml) | `ubuntu-24.04` | C shim 语法检查、Nax 测试（含 SVG 17/17、rich text 15/15、markdown 14/14、rich editor 18/18、core emoji cluster 用例）、开发者 CLI full smoke（含 Xvfb 下的 init/doctor/test/build/snapshot/watch）并上传 `test-results/cli/`、POSIX updater 测试并上传 `test-results/updater/`、native/portable/GPU/Web/WebView/headless 和 desktop/desktop_shell/multiwindow/rich-editor/markdown example 构建、SVG unsupported placeholder marker、desktop ELF/blocker marker、desktop_shell 精确 fail-closed marker、multiwindow GTK 正向多窗口 marker 与 Xvfb 双窗口 smoke（X11/EGL 和 Cairo 仍单窗口）、window-state GTK/X11 Xvfb smoke（maximize/restore/minimize/fullscreen/position/borderless 与 `xprop`/`xwininfo` 断言）、rich-editor ELF 与 textbox/multiline 共享语义 marker、Markdown ELF 与 shared safe-subset/`linux-gtk3` marker、headless 与 GPU 快照、Web HTTP、Xvfb native、Linux native color emoji（Noto Color Emoji + 像素/连通域检查，并上传截图/session）、WebView、GTK IME/a11y、真实 IBus/libpinyin、AT-SPI、Wayland AT-SPI、Weston Wayland、tar.gz 打包、deb/rpm 内容校验与安装/Xvfb smoke |
| [`macos.yml`](.github/workflows/macos.yml) | `macos-latest`（arm64） | Nax 测试（含 SVG 17/17、rich text 15/15、markdown 14/14、rich editor 18/18、core emoji cluster 用例）、开发者 CLI quick smoke 并上传 `test-results/cli/`、POSIX updater 测试并上传 `test-results/updater/`、Objective-C 语法、macOS native/portable/headless/Web/WebView/desktop/desktop_shell/multiwindow/SVG/rich-text/rich-editor/markdown/color emoji example 构建、SVG Mach-O/`NAXSVG`/CoreGraphics `CGPath`/clip/fill/stroke 符号、desktop 与 desktop_shell Mach-O 和 NSMenu/NSOpenPanel/NSAlert/Carbon/UserNotifications/NSStatusItem/`application:openURLs:`/NSDocumentController/SMAppService/ServiceManagement marker、multiwindow Mach-O/test-control marker、rich-editor Mach-O 与 textbox/multiline/a11y marker、Markdown Mach-O 与 shared safe-subset/control-driver marker、arm64 条件分支射程检查（`scripts/check-function-size.py`）、showcase 7 个宽度的 `--layout-check` 加 `--describe` 根盒断言和 620×420 `--snapshot` 的 PNG 尺寸断言、ad-hoc tar.gz 打包测试、app/DMG 构建与挂载/URL scheme/strict codesign/fail-closed 测试、WKWebView Mach-O 与 WebKit 链接、确定性 IME/a11y/Metal/color emoji 协议和 800×160 PNG、headless 快照、Web HTTP；不运行 Aqua SVG/rich-text/rich-editor/markdown/color-emoji/desktop-shell smoke |
| [`windows.yml`](.github/workflows/windows.yml) | `windows-latest` | MSYS2 UCRT64 + Zig + Node、开发者 CLI PowerShell smoke（init/doctor/test/native PE 构建，上传 `test-results/cli/`；不声称交互式 GUI/snapshot/watch）、Nax 测试（含 SVG 17/17、rich text 15/15、markdown 14/14、rich editor 18/18、core emoji cluster 用例）、native/desktop/desktop_shell/multiwindow/rich-editor/markdown/color-emoji 构建、SVG unsupported placeholder marker、desktop PE/菜单/对话框/hotkey marker、desktop_shell `Shell_NotifyIconW` 与精确 deep-link/recent/login blocker marker、multiwindow PE/D3D11/GDI marker、rich_editor.exe PE 与共享 textbox/multiline marker、markdown.exe PE 与 shared safe-subset/`windows-win32-gdi` marker、DirectWrite/D2D color-emoji 像素 smoke 与 PE marker、signtool 自签测试、NSIS 安装器构建、静默安装/hash/版本/native smoke/卸载、无桌面快照、Web HTTP、已安装 Edge E2E（含 `web_svg.exe`、`rich_text.exe`、`rich_editor.exe`、`markdown.exe` 与 `web_color_emoji.exe` spec）、WebView2 构建与 unverified-runtime probe、PE/后端/静态 marker 校验 |
| [`web.yml`](.github/workflows/web.yml) | `ubuntu-24.04` | Node 22、pinned Playwright、Web HTTP smoke、Chromium/Firefox/WebKit E2E（含 Markdown 12/12 semantic HTML/escaped XSS/危险 scheme fail-closed、SVG 6/6、rich-text 6/6、rich-editor 15/15、emoji 9/9、overlay 焦点/ARIA/dismissal 和 tooltip hover/focus/clamp/dismissal）、HTTPS 终止与 curl/Chromium E2E、artifact 上传 |

`.github/workflows/release.yml` 由 `workflow_dispatch` 或 `v*` tag 触发，在 Ubuntu/macOS/Windows 上构建原有 tar.gz/zip，并新增 DMG、deb/rpm 和 NSIS 安装器；汇总 job 重新下载全部 artifacts，校验 native 归档、deb/rpm 元数据、DMG trailer、app/PE 布局，生成并验证 unsigned 或可选 Ed25519 签名的更新清单。它不是普通 PR 的阻断项；推 `v*` tag 时汇总 job 会在校验通过后创建或更新 GitHub Release 并上传全部产物，`workflow_dispatch` 只上传 Actions artifacts。

**CI 不等于 GUI 运行时证据。** macOS CI 不打开 Aqua 窗口、不执行 LaunchServices URL delivery、tray 菜单选择、recent-document store 或 start-at-login toggle，也不执行 WKWebView JS 或 VoiceOver；Windows CI 不运行交互式 D3D11/UIA/NVDA、Win32 菜单/对话框/hotkey 或 `Shell_NotifyIconW` 托盘；Linux CI 不打开 GTK desktop dialog/tray，也不写 XDG autostart/recent store，且没有硬件 Wayland/GPU；Web CI 的 WebKit 是 Playwright WebKit，不是 Safari。上述运行时证据来自对应 bring-up 文档记录的真实主机。

**当前状态：** `main` HEAD 为 `6e97b55`（`6e97b55844826de6f6401f7c76e5ff6a394fc73e`，Windows atomic save）；上方徽章和 [Actions](https://github.com/wzzc-dev/NaxUI/actions) 显示实时结果。

## 无障碍与已知限制

### 无障碍能力

| 平台 | 已实现 | 已验证边界 |
| --- | --- | --- |
| **Linux** | Native 将 role/label/hint/checked/expanded/selected/range/focused 语义树 JSON 发布到 X11 `_NAXUI_A11Y`；`native/atspi.c` 桥接 GTK/ATK，并发布 `ATK_STATE_FOCUSED`、焦点变化和 combobox value 的 `ATK_LIVE_POLITE` notification；实现 `AtkText::setCaretOffset`/`setSelection`/`addSelection`/`removeSelection`/`getNSelections`/`getSelection` | AT-SPI 读取 frame/panel/status/entry/button 的 name、value、role，并解析表单控件的 checked/expanded/selected/range/focused 字段、调用 `click` action；2026-12-12 真实 pyatspi 写侧 smoke 验证多字节/emoji 偏移、反向选区、clamp、空/全选、信号、两选区追加/重叠合并/按索引删除和 16 选区容量 fail-closed；真实 Orca 46.1 + speech-dispatcher 在 Xvfb/Openbox 中 counter/form/overlay/widgets 均 `status=pass`，包括 Space/多选、隐藏 dialog/Popover、toast `Draft saved` 一次朗读、`3 selected` 和 widgets 语义 role/focus；GTK/X11 真实 `xdotool` 点击验证事件 capture → target → bubble 与 capture stop；Weston 13 + `GDK_BACKEND=wayland` 下真实 pyatspi 验证 tree/action/grabFocus/AtkText 写侧，证据在 [`docs/evidence/linux-wayland-atspi-20261212/`](docs/evidence/linux-wayland-atspi-20261212/README.md)。Wayland 路径是嵌套 X11 backend，物理 seat/系统级 Fcitx5/其他读屏器仍未验证 |
| **Windows** | MSAA `IAccessible`，以及真实 UIAutomationCore fragment provider：ControlType/Name/Value/BoundingRectangle、InvokePattern、ValuePattern、TextPattern/ITextRangeProvider、TogglePattern、RangeValuePattern、表单控件 role/state 和 Invoke/Text/Selection/Structure/Name/Value/Toggle/Range 事件 | 真实 UIA probe 和事件客户端在 Session 1 通过；TextPattern 只有 document/character/line 和单选区，没有 word/paragraph、多选区或完整 AutomationPeer |
| **macOS** | Cocoa public AX 桥接：`NaxA11yElement` + 真实 Nax bounds/frame、label 优先 Nax label、缺失时回退可见文本；button/textbox/textarea/checkbox/radio/radiogroup/switch/slider/combobox/menu/menuitem/tablist/tab/table/row/cell/list/listitem/tree/treeitem/heading/alert/status/img 等角色，checked/selected/expanded/enabled/min/max/value 状态，以及 layout/focus/value 通知和 Space 激活非编辑控件 | 2026-12-09 真实 Aqua + VoiceOver 10 对 `native_counter`、`form_widgets`、`widgets` 完成控件级复测：public AX 从 `AXWindow` 可递归到控件，真实语音读到 `−1 button`、`你的名字 text field`、`Alpha 已选择 radio button...`、`45% Volume slider`、`Banana Fruit combo box`、`Root ... row`、`Overview/Details radio button` 等；public focused element、roving focus 和 Space/Enter 状态断言通过，不再只有 container group。同日独立 overlay 复测通过：关闭 modal/popover/toast 从公开 AX 剪枝，popover 面板暴露 dialog role/label 与 expanded state、键盘首项焦点和 Escape 回焦，toast live-region 两个 episode 各朗读一次 `Draft saved`。2026-12-08 的 public AX/VoiceOver FAIL 作为修复前基线保留；segmented、Safari+VoiceOver、其他 macOS/VoiceOver 版本仍未覆盖，见 [`docs/a11y-audit.md`](docs/a11y-audit.md) 与 [`docs/evidence/macos-voiceover/2026-12-09/`](docs/evidence/macos-voiceover/2026-12-09/) |
| **Web** | `aria-label`、`aria-description`、`role`、`aria-checked`、`aria-expanded`、`aria-selected`、`aria-valuemin/max/now`、modal `role=dialog`/`aria-modal`、popover trigger `aria-haspopup=dialog`/`aria-expanded`/`aria-controls`、panel `role=dialog`、toast `role=status`/`aria-live=polite`/`aria-atomic`、`:focus-visible` 焦点样式 | Playwright 检查 DOM 属性、角色、select/radio/switch/slider/tree 键盘行为、popover Enter/Space 打开后首项焦点和 Escape 回焦；没有 NVDA/VoiceOver 实机读屏审计，Playwright WebKit 不等同真实 Safari |

### 已知限制（必须明确）

| 限制 | 当前事实 |
| --- | --- |
| **NVDA 验证范围有限（Windows 11 Session 1）** | NVDA 2026.3 在 Windows 11 Console Session 1 无人值守测试通过 9/9：窗口标题、文本框 name/blank/value、三个按钮名、复选框 `已选中` 和进度条 role/value；`tests/smoke/nvda_sr_e2e.ps1` 退出 0。仅此 Windows 11 Session 1/NVDA 2026.3 组合已验证；macOS 26.3 + VoiceOver 10 的 2026-12-09 复测在 counter/form widgets/widgets/overlays 上通过控件级 name/role/value/state、Space/focus、关闭剪枝、dialog/popover role/expanded 和两次独立 toast episode 各一次 `Draft saved` 朗读；segmented、Safari/Web 和其他版本仍未覆盖。Orca/Linux 的 Xvfb 模拟 seat 端到端审计在 2026-12-12 已通过 counter/form/overlay/widgets，Space/多选、隐藏 dialog/Popover、toast、widgets role/focus 和多选区 AT-SPI 写侧不再失败；Weston 嵌套 Wayland 的 AT-SPI tree/action/grabFocus/AtkText 也已通过；剩余限制是系统级 Fcitx5 安装状态、其他 locale/读屏器、物理 Wayland seat 和物理键盘注入。Web 仍只有 DOM/ARIA 级检查，没有 NVDA/VoiceOver 实机审计。Windows runbook 见 [`docs/windows-bringup.md`](docs/windows-bringup.md) §6.4；macOS VoiceOver 审计见 [`docs/a11y-audit.md`](docs/a11y-audit.md) 与 [`docs/macos-bringup.md`](docs/macos-bringup.md)；Linux Orca 审计见 [`docs/a11y-audit.md`](docs/a11y-audit.md)，Linux bring-up 见 [`docs/linux-bringup.md`](docs/linux-bringup.md)。 |
| **CI 主机没有可靠的硬件 Wayland/GPU** | 主机 `/dev/dri/card0` 是 `bochs-drm`，没有 `renderD*`、没有 seat，EGL renderer 为 `llvmpipe`；Wayland smoke 使用 Weston 13 的 X11 backend 和 pixman 软件渲染。硬件 DRM/GPU compositor、桌面 Wayland session 和多显示器/输入设备没有证据。 |
| **构建 Mac 没有 Developer ID 签名/公证，只有 ad-hoc** | 当前 macOS 打包默认执行 ad-hoc `codesign`，`BUILD_INFO` 明确写 `ad-hoc (not notarized)`；没有可用的 Developer ID 和公证凭据，ad-hoc 签名不证明发布者身份，也不是 Apple 公证。配置对应 secrets 后 release workflow 才能执行真实签名/公证。 |
| **Web TLS 测试使用自签名证书** | `scripts/test-web-https.sh` 用 `openssl` 生成 `127.0.0.1` 自签名证书，只验证 TLS termination 接线、Secure Cookie 和浏览器行为；不能证明公共 CA 信任、证书透明度、主域名部署或生产证书轮换。生产必须使用 CA 签发的证书。 |
| **Web 持久化是单进程** | 认证入口把用户和会话原子写入 `users.tsv`、`sessions.tsv`，目录 `0700`、文件 `0600`（POSIX）；没有跨进程文件锁、共享存储协议或分布式会话协调，不能把同一数据目录同时给多个进程。Windows 没有等价的 ACL 实现。默认 `serve_sessions` 仍是单进程内存会话表。 |
| **Fcitx5 只在本地解包环境验证** | Linux 的真实输入法证据已覆盖 IBus/libpinyin 与 Fcitx5 5.1.7 + libpinyin；Fcitx5 本机通过 Ubuntu noble 包解包到 `/tmp/fcitx5-local/root` 运行，CI 改为安装系统 `fcitx5 fcitx5-frontend-gtk3 fcitx5-chinese-addons`。证据在 [`docs/evidence/linux-fcitx5-ime-20261212/`](docs/evidence/linux-fcitx5-ime-20261212/README.md)；物理 seat、桌面 Wayland session、系统级 Fcitx5 包安装状态和无人值守 IME 矩阵仍未验证。 |
| **只有 macOS Metal 窗口文本是真实 glyph atlas；Windows DirectWrite/D2D color glyph 写入 DIB 后整帧上传** | macOS Cocoa + Metal 路径把普通 CoreText 字形光栅到 alpha-only R8 atlas，再以 textured quads 绘制；CoreText color glyph run 单独光栅化为 premultiplied RGBA `MTLTexture` 并用 color pipeline/scissor batches 绘制。R8 atlas 不存颜色，也不应被描述为 color-capable。Linux GTK/GL 仍是 Pango per-string RGBA 纹理，但已接入 fontconfig 彩色字体探测/选择，并由真实 Xvfb + Noto Color Emoji 证明简单 emoji 保留颜色；无彩色字体或 probe 失败时分别显式 `monochrome`/`fallback`。Windows 文本走 DirectWrite/D2D color-glyph 写入 32bpp DIB，GDI 是失败回退，D3D11 仍上传整帧 DIB，不是 GPU glyph atlas；离屏 GPU 仍由 Cairo 合成文字，macOS CoreGraphics/headless 回退仍是 CoreText 软件绘制。Windows DirectWrite 颜色证据只覆盖本机 smoke 场景，仍可能有字体/tofu/未来版本差异；Web 由浏览器字体决定。 |
| **表单控件的 native 交互不是 OS 原生控件** | radio/switch/slider/select/tree 都由 NaxUI 自己布局、绘制和命中；Native select 是紧凑按钮/搜索输入 + 绘制选项弹层，多选是绘制 checkbox 行，不是 macOS `NSPopUpButton`、Windows combo box 或 GTK `GtkComboBox`。macOS 和 Windows 支持 slider 连续拖动；Linux shim 只接点击和键盘 range 事件，不发送 drag 事件，因此不声称 Linux 连续拖动 parity。Tree 没有虚拟化、多选、typeahead 或拖放重排。 |
| **控件广度 wave 1 的 native 交互证据只在 macOS arm64** | `tests/smoke/controls_wave1_macos_smoke.sh` 在真实 Aqua/Metal 窗口验证 accordion 点击/键盘、breadcrumb 当前项、segmented roving/disabled skip、stepper 边界和 28×28 命中、rating hover/restore/键盘、avatar/badge/skeleton 不可聚焦、Cocoa a11y 角色/值和关闭生命周期；截图 `initial.png`、`after-accordion-click.png`、`after-accordion-keys.png`、`after-breadcrumb.png`、`after-segment.png`、`after-stepper.png`、`rating-before-hover.png`、`rating-hover.png`、`rating-restore.png`、`after-rating.png`、`after-skeleton-tab.png` 与 app log 在 `build-macos/smoke/controls_wave1/`。Windows/Linux 只运行共享 core、Web ARIA/HTML 和 CI 编译，不声称 GUI parity。 |
| **wave 1 展示控件是受限值语义** | avatar 只有 initials + 状态点，没有 bitmap/image/裁剪图片路径；breadcrumb Native 在窄宽度保留最后 N 项并显示 `...`，Web 用 flex + `text-overflow:ellipsis`，没有点击 `…` 的 overflow menu，分隔符固定为 ` / ` 主题化文本；skeleton 只有 line/circle/rect + 1.6 s pulse，无 shimmer 方向/渐变，reduced-motion 下静态；rating 只有整数星，无半星或拖动选择；badge count 只显示 `max_count+`。 |
| **富文本 runs 是 paragraph primitive，不是 editor** | 仅支持 bold、italic、foreground color、theme token 和 size 的 flat runs；没有 selection/caret、编辑，也不解析 Markdown/HTML（安全 Markdown 显示是独立的 `ui.markdown` 节点工厂）；没有 bidi overhaul、remote fonts、underline/link/background、per-run alignment 或 grapheme-cluster shaping。换行按 UTF-8 codepoint 贪心切分，combining mark/emoji ZWJ 可能被拆开。macOS arm64 有真实 Aqua/Metal 截图；Linux/Windows styled backend 代码已接通并由 CI 编译覆盖，但没有独立 rich GUI 截图；portable/无 styled hook 回退保留 bold/size/fg 但丢失 italic，并累计 `rich_text_style_loss_count()`。 |
| **安全 Markdown 是封闭显示子集，Native 链接不可激活** | 只支持 ATX 标题 1–6（0–3 前导空格、有内容时 `#` 后空格、可选闭合 `#`）、段落、`-`/`*`/`+` 无序列表、数字 `.`/`)` 有序列表与缩进嵌套、嵌套 `>` 引用、三反引号或 `~~~` fenced code、单反引号 inline code、`**`/`__` bold、`*`/`_` italic、`[label](dest)` 链接和 ASCII 标点反斜杠转义。只允许 `https://`、`http://`、非空 `mailto:`、`/`、`./`、`../`、`#`；`javascript:`/`data:`/`vbscript:`/`file:`/`//`/控制字符/未知或畸形 scheme fail-closed，unsafe 链接只保留 label。明确不支持 raw HTML、HTML entity 解码、tables、images、autolinks、reference links、task lists、setext headings、horizontal rules、CommonMark soft/hard line-break 语义（段落内换行按字面换行保留）、syntax highlighting、footnotes、math、arbitrary CSS/scripts、native 链接激活/导航和 grapheme-cluster 重构。macOS arm64 有真实 Aqua/Metal 截图（`docs/screenshots/readme/native-markdown.png`、`docs/evidence/markdown/`）；Linux/Windows 只有共享 core + CI 编译/static marker 证据，不声称 GUI parity 或链接运行；Web 三引擎 E2E 验证 semantic HTML/escaped XSS/URL 白名单，但 Playwright WebKit 不等同真实 Safari。 |
| **Overlay 的交互式 native 证据覆盖 macOS arm64 与 Linux GTK/Xvfb** | `tests/smoke/overlays_macos_smoke.sh` 在真实 Aqua/Metal 窗口验证 layer paint、modal/popover 公开 AX role/state/关闭剪枝、键盘 Enter/Space 打开首项焦点与 Escape 回焦、toast live-region 单次公告、modal focus trap/restoration、Escape/backdrop、popover edge flip/clamp、滚动跟随、clipped trigger、toast queue/replace-oldest/hover pause/expiry 和 11 张截图；`tests/smoke/voiceover_macos_overlay_ax.sh` 另以真实 VoiceOver 语音日志验证两个独立 toast episode 各朗读一次 `Draft saved`。Linux `scripts/audit-linux-orca-a11y.sh` 在 Xvfb/Openbox + 真实 Orca 46.1 下通过 dialog open/focus/Escape、隐藏 dialog/toast、popover/menu role、toast `Draft saved` 和 widgets 语义 role/focus，证据在 [`docs/evidence/linux-overlay-ax/`](docs/evidence/linux-overlay-ax/)；该证据是模拟 seat 的 AT-SPI/Orca 行为，不声称 Metal 画笔或物理桌面 parity。Windows 仍只运行共享核心测试和构建。 |
| **Tooltip 的交互式 native 证据只在 macOS arm64** | `tests/smoke/tooltip_macos_smoke.sh` 在真实 Aqua/Metal 窗口验证 hover 延时、leave/scroll/blur/pointer-down dismissal、clipped trigger、edge flip/clamp、键盘焦点和截图；Web 由 Playwright 三引擎验证；Windows/Linux 实现真实 mouse-move 事件路径但当前只提供编译/static 和共享 core 证据，不声称交互式 GUI parity。 |
| **SVG 是受限子集，native 光栅只在 macOS arm64** | 仅支持 `svg/g/rect/circle/line/polyline/polygon/path M/L/C/Q/Z`、viewBox、translate/positive-uniform-scale、fill/stroke/stroke-width/opacity；group opacity 是逐 shape alpha 近似，不是隔离组合成。Linux/Windows native、GPU 和 portable 明确返回 unsupported 并绘制 placeholder。没有 text、rounded rect、CSS、gradients/filters/masks/clipPath/patterns、images/`use`、animation、fonts、external fetch、nested svg 或 `preserveAspectRatio` 变体，也不能声称与浏览器 SVG 视觉等价。Web 由 Playwright 三引擎验证受限子集；native Aqua 证据是 `tests/smoke/svg_macos_smoke.sh` 和 `docs/screenshots/readme/native-svg.png`。 |
| **多窗口运行时证据覆盖 macOS arm64 与 Linux GTK** | macOS 的 `tests/smoke/multiwindow_macos_smoke.sh` 打开两个真实 Cocoa 窗口并验证独立状态、事件路由、截图和 close-one/last-close；Linux GTK3 + `GtkGLArea` 的 `tests/smoke/multiwindow_linux_smoke.sh` 在 Xvfb 下打开两个真实窗口，验证每窗口独立 GL surface/context、纹理缓存、事件路由、关闭 A 后 B 像素分布不变、关闭 B 后退出 0，CI 同时断言正向多窗口 marker。Windows 已实现每窗口 HWND/D3D11/GDI 且 CI 编译/static marker 通过，但当前没有交互式 Windows 运行证据；X11/EGL 与 Cairo 回退仅 id 0，id > 0 精确 fail-closed；portable 全部 fail-closed。 |
| **窗口状态/位置/边框的运行时证据只在 Linux** | `tests/smoke/window_state_linux_smoke.sh` 在 Xvfb + openbox 下分别跑 GTK 与 X11，真实断言 maximize/restore/minimize/fullscreen/position/borderless。macOS 的 `native/macos.m` 已接 `NSWindow` 的 `zoom:`/`miniaturize:`/`toggleFullScreen:`/`setFrameOrigin:`/style-mask 切换，Windows 的 `native/win32.c` 已接 `ShowWindow`/`SetWindowPos`/`WS_POPUP`/`WINDOWPLACEMENT`；Windows 源码已交叉编译到对象（0 警告），但两平台都还没有真实 GUI smoke，不能声称跨平台 parity；Wayland 下的位置/边框语义未验证。 |
| **Monitor/DPI 运行时证据仍是 Linux 单屏** | `tests/smoke/monitor_linux_smoke.sh` 在 Xvfb 中真实通过 GTK 1x、GTK `GDK_SCALE=2` 和 X11/XRandR 三条路径：monitor 数、primary、窗口所属 monitor、geometry、work area、`scale_milli` 与 1280×1024 物理尺寸换算全部断言；证据在 [`docs/evidence/linux-monitor-20261212/`](docs/evidence/linux-monitor-20261212/README.md)。Xvfb 只有一块虚拟屏幕，因此真实多屏 hotplug/mixed-DPI 未验证；Windows 源码已通过 `-Wall -Wextra -Werror` COFF 编译但无 GUI runtime 证据，且仍是物理坐标、per-monitor V2 未完成；macOS `NSScreen` 源码未编译/未运行。 |
| **桌面 shell 运行时证据只在 macOS arm64** | macOS 的 `tests/smoke/desktop_shell_macos_smoke.sh` 在真实 Aqua 会话验证 `NSStatusItem`/菜单、LaunchServices cold/running URL、`NSDocumentController` recent-document round-trip、`SMAppService` login-item toggle/cleanup、隐藏窗口重开和 tray Quit。Windows 托盘实现 `Shell_NotifyIconW` 但 CI 只有编译/PE/marker 证据；Windows 的 deep-link/recent/start-at-login 和 Linux/portable 的四个服务均明确 fail-closed。 |
| **`naxui-cli` 的 `screenshot` 与 `agent` 只有 POSIX 实现** | `bin/naxui-cli` 实现了 `screenshot`（离屏 PNG，可带像素/字节基线）和 `agent`（`capabilities`/`inspect`/`describe`/`validate`/`screenshot`/`test`，统一 JSON 信封）。`scripts/naxui-cli.ps1` 仍只有 `init`/`dev`/`doctor`/`test`/`version`/`help`；Windows 上的 agent 暂时无法通过 PowerShell 驱动这两个命令，Windows CI smoke 也不对它们做声明。 |

### 其他未完成或范围外

- 事件传播是 NaxUI 自己的命中路径语义，不是完整 DOM 事件系统：click 在 Native 指针、`tap_at` 和 Web `data-click` 上都走 capture → target → bubble，通用 `event_captures`/`event_bubbles` 由 `dispatch`/`dispatch_focused` 驱动；Web 已把 pointer 生命周期/wheel/focus/blur 映射到通用传播事件，但 key 仍未全量映射，且 HTTP 无跨请求状态，Web pointer capture 只做浏览器侧 best effort，不提供多指/触控捕获或跨请求状态。没有 once/passive/AbortSignal、事件优先级队列或跨窗口传播。禁用节点自身不执行回调，但其子节点仍可收到事件。
- 布局已支持 aspect、absolute、sibling z-index、四边 sticky、横向/双轴滚动、按轴 wheel/键盘嵌套滚动链、Native 横纵自定义 scrollbar 和 row baseline，但还不是完整 CSS flex/grid：`z()` 只排序同一父节点的兄弟，不是完整 CSS stacking context（不处理祖先 context、3D/transform 或跨祖先层级）；sticky 只作用于直接滚动子节点，嵌套 sticky 和任意 overflow 祖先的 CSS sticky 未实现；baseline 只覆盖 row/row wrap，column/grid 不高仿 CSS baseline；Web 仍使用浏览器原生 overflow scrollbar，没有通用 CSS scrollbar、惯性/回弹或原生主题；Native scrollbar 的真实交互证据只在 macOS arm64 Aqua，Linux/Windows 仅覆盖共享代码/CI 编译，不声明 GUI parity；嵌套滚动不改变 `scroll_to`、滚动恢复和虚拟列表物化契约；虚拟列表按可见窗口物化，不是惰性节点树。
- 方向感知布局覆盖 LTR/RTL 最近祖先继承、start/end 逻辑边、row/row wrap/grid 主轴镜像、文本 start/end 对齐和同一几何上的命中/裁剪/焦点；它不是完整 Unicode BiDi 引擎，没有 bidi reordering、混合方向 run 的复杂 shaping 或完整 CSS `direction`/`unicode-bidi` 规则。受限 transform 只有 translate/centered scale/centered rotate，固定顺序且不改变布局占位；没有任意矩阵、skew、3D、独立 transform-origin、透视、祖先 transform context 或完整 stacking context。Transitions 只插值已存在的数值/颜色/token 和 transform，不动画布局尺寸；只有显式 `.transition()` 的节点参与。真实 RTL/transform/transition GUI 交互证据在 macOS arm64 Aqua/Metal、Playwright 三引擎和 Linux GTK3+GtkGLArea/X11-EGL/Cairo 上已捕获；Windows Win32/DIB 已接入同一 1e6 定点 affine、局部 clip 和 transformed 图元/文本，并有纯 C 数值测试与 DIB 离屏快照 smoke，但仍缺交互式 GUI 点击/窗口截图证据；portable 仍是 fail-closed identity，不声称 GUI parity。
- 表单控件只实现常用单值/单选/受控多选语义：radio group 的 roving focus、select 搜索和多选已接通，但搜索只做大小写不敏感 substring、不提供异步/远程 options/fuzzy ranking 或逐 option disabled 多选；slider 只有整数步长，tree 只展开可见项且没有虚拟化/多选/拖放；这些控件也不提供平台原生主题渲染。
- 控件广度 wave 1 只实现上述常用值语义：avatar 没有图片路径，breadcrumbs 没有 overflow menu，skeleton 没有 shimmer/渐变 API，rating 没有半星/拖动；交互式 native 证据只在 macOS arm64 Aqua/Metal 捕获，Windows/Linux 仅共享 core/CI 编译和 Web ARIA 证据。
- 动画/主题/图片是 v1：动画只支持数值和颜色补间，可做 opacity、offset、背景/前景/边框颜色，不能动画布局尺寸，也没有完整 CSS timeline/keyframes 作者 API；主题是进程全局 `theme_t`，不会按 Web 会话保存；图片 fixture/测试只验证 PNG，JPEG 解码和资源 MIME 路径已接通但没有独立 fixture，也没有远程认证图片、图标系统或纹理图集。SVG 是独立受限渲染节点，不能当作通用 SVG DOM/CSS 或跨平台光栅；富文本是 paragraph runs，不是通用文本布局。Web 动画由浏览器 CSS keyframes 执行，Native 由现有 16 ms 事件/呈现循环重绘，两者不共享逐帧时钟。
- glyph atlas 目前只在 macOS Metal 窗口普通文本路径落地；color emoji 走独立 RGBA texture cache，不进入 R8 atlas。Linux native 仍走 Pango/Cairo per-string RGBA 纹理，并已加入 fontconfig 彩色字体探测/选择和 Xvfb 像素证据；Windows DirectWrite/D2D color-glyph 直接写入 DIB，不是 glyph atlas；离屏 GPU、macOS CoreGraphics/headless 回退和浏览器文本仍走各自的软件/平台路径。
- macOS Metal 的非文字图元（矩形、圆角、描边、线段）仍由 CoreGraphics 生成 RGBA 软件帧缓冲，Metal 只上传变化的背景纹理；文本本身已由 atlas glyph quads 绘制。Windows D3D11 路径是 DirectWrite/D2D 或 GDI 文本写入 DIB → 整帧 GPU 纹理上传 → flip-model present，尚无 GPU 文本或 glyph atlas。
- 桌面服务按 key/focused 窗口工作：macOS 的 `NSMenu`/右键菜单、`NSOpenPanel`/`NSSavePanel`/`NSAlert`、Carbon 全局快捷键和上述桌面 shell 服务，Windows 的 Win32 菜单/文件对话框/`RegisterHotKey` 与 `Shell_NotifyIconW` 托盘，以及 Linux GTK 文件/消息对话框和 X11 `XGrabKey` 已提供。macOS desktop shell 有真实 Aqua 运行时证据；Windows 托盘只有编译/PE/marker 证据；Windows 的 deep-link/recent/start-at-login 与 Linux 的四个 shell 服务明确 blocked，Linux GTK 菜单/通知 unsupported，Wayland 全局快捷键 blocked；Windows 通知 unsupported；macOS raw 非 bundle 二进制通知与 deep-link/recent/start-at-login fail-closed。热重载仍未实现；POSIX updater 已实现显式 check/stage/apply/rollback/status，但没有后台调度、Windows updater、delta、key 轮换/吊销或自动重启。已交付原生 tar.gz/zip、macOS `.app`/DMG、Linux deb/rpm 和 Windows per-user NSIS，未提供 MSI/MSIX/AppImage。
- Overlay 仍是 NaxUI 自绘层，不是 OS modal/panel：Native modal 没有 `NSModalPanel`/GTK dialog 窗口级 modality，Web 也没有使用原生 `<dialog>.showModal()`。Popover 已实现 viewport collision、flip、8 px clamp、显式 placement 和滚动跟随；toast stack 已实现默认上限 3、`REPLACE_OLDEST`/`QUEUE` 溢出策略、共享时钟和 hover 暂停。尚未实现按 key/level 的 toast 分组/合并，也没有跨窗口/跨会话队列协调；交互式 native 证据覆盖 macOS arm64 Aqua（2026-12-09 公开 AX、键盘和真实 VoiceOver 的 modal/popover/toast 边界）与 Linux GTK/Xvfb（2026-12-12 真实 Orca 的 dialog/toast/popover/menu/焦点语义），Windows 仍只证明编译/static 和共享 core，不声称 GUI parity。
- Web 没有外部 IdP/OIDC/SAML、MFA、密码重置、登录限速、审计日志或多租户；CSRF 不是认证。真实 Safari 只在当前 macOS Aqua 会话验证，Playwright WebKit 不能替代 Safari。mobile/PWA 在 390×844 有三引擎真实触控 tap 和 Chromium 触控拖动/safe-area 证据，但仍不是真实移动设备矩阵，也没有软键盘、IME、横竖屏/缩放覆盖和 offline 缓存；原生 iOS/Android 仍被 pinned Nax target/toolchain 阻断。
- Linux/Windows 只支持 x86_64，macOS 只支持 arm64；`naxui-native` 不保证字节级可复现，校验应使用同目录的 `.sha256`。
- Native 多窗口事件循环仍为单线程；每窗口状态隔离，但没有跨窗口同步/批处理；`signal_t` 订阅是同步调用，保留树 diff 和按路径局部重绘仍未实现。

## 仓库结构

| 路径 | 用途 |
| --- | --- |
| `naxui.n`、`package.toml` | Nax 包入口、版本和包元数据 |
| `core/` | 核心值类型、节点树、事件、两阶段布局和 `canvas_t` 绘制契约 |
| `native/` | Linux/Windows/macOS 原生窗口、输入法、文本、无障碍和 portable ABI shim |
| `gpu/` | EGL/GLES2 离屏渲染和 PNG 快照 |
| `headless/` | 无窗口节点树/布局盒输出 |
| `web/` | Nax `std/http` 服务端 HTML、会话、认证、持久化和事件协议 |
| `webview/` | GTK3/WebKitGTK、Win32/WebView2、Cocoa/WKWebView 适配器 |
| `examples/` | counter、todo、showcase、Astryx 组件目录、widgets、widgets_web、form_widgets、rich_text、rich_editor、markdown、WebView 和 bridge 示例 |
| `bin/naxui-cli` | 开发者 CLI 的 POSIX 入口；命令名刻意与打包应用 `/usr/bin/naxui` 区分 |
| `templates/naxui-cli/` | `counter`、`todo`、`desktop` 项目脚手架模板 |
| `tests/` | Nax 测试文件、Web/HTTP/HTTPS 测试和运行时 smoke |
| `scripts/` | Nax bootstrap、构建、测试、打包、TLS termination、浏览器测试，以及 `naxui-cli.ps1` 与共享 `naxui_cli/` 实现 |
| `packaging/` | 项目自有图标、Linux desktop entry 和 Windows NSIS 模板 |
| `docs/` | 各平台 bring-up 记录、打包说明、Web 安全边界、证据日志和截图 |
| `docs/capabilities.md` | 核心能力详述（由 README 下沉） |
| `docs/platform-support.md` | 平台后端矩阵与逐平台证据边界（由 README 下沉） |
| `docs/screenshots/README.md` | 完整截图与证据图库（由 README 下沉） |
| `.github/workflows/` | Linux、macOS、Windows、Web CI 和 release workflow |
| `DESIGN.md` | 节点树、即时模式、后端和版本策略的设计札记 |
| `package.json`、`playwright.config.js` | pinned Playwright Web E2E 测试配置 |
| `LICENSE` | MIT 许可证 |

## 贡献与许可

### 贡献

仓库当前没有 `CONTRIBUTING.md`、`CODE_OF_CONDUCT.md` 或 issue/PR 模板，因此本文不描述不存在的贡献流程；当前可用的协作入口是 GitHub Issues 和 Pull Requests。提交改动前，至少运行 `./scripts/test-nax.sh`（Windows 用 `scripts/test-nax.ps1`，macOS 用 `scripts/test-nax-macos.sh`）以及与改动相关的 smoke；完整验证由四个 CI workflow 执行。公共 API 兼容性政策见 [`docs/api-stability.md`](docs/api-stability.md)，版本变化见 [`CHANGELOG.md`](CHANGELOG.md)。

### 许可证

NaxUI 使用 **MIT** 许可证，完整文本见 [LICENSE](LICENSE)。Copyright (c) 2026 ZC Wang。示例和文档中出现的第三方项目名称仅用于比较与致谢。
