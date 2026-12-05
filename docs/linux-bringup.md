# Linux bring-up 记录

本文记录 2026-12-05 在 Linux x86_64 上实际执行的 NaxUI 验证。本轮把上一轮
WebKitGTK WebView 的“仅编译”结果、未复验的 Wayland 路径，以及 GTK IME/
`_NAXUI_A11Y` 路径补成可复现的运行时 smoke。结论只覆盖本文列出的主机和
命令；Windows、macOS、真实硬件 GPU、桌面 Wayland session 和真实输入法引擎
不能从这些结果推断。

## 1. 固定工具链与主机

| 项 | 值 |
| --- | --- |
| Nax tag | `weekly.2026.49` |
| Nax commit | `ec02d4607d78cb9099b9c92d40aa69c2ace251dc` |
| tarball | `https://codeload.github.com/naxlang/nax/tar.gz/refs/tags/weekly.2026.49` |
| tarball SHA-256 | `14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787` |
| 编译器位置 | `.toolchain/nax-src/build/nax` |
| 本地报告版本 | `nax v0.7.4 - release build 2026-12-05` |
| 仓库补丁 | `scripts/patches/nax-amd64-frame.patch` |
| 主机 | Linux x86_64，Ubuntu 24.04.3 LTS，kernel `6.8.0-147-generic` |
| 编译工具 | GCC 13.3.0，CMake 3.28.3 |
| 图形栈 | GTK 3.24.41，WebKitGTK 4.1 `2.52.6`，Weston 13.0.0，Xvfb 21.1.12 |
| Mesa | 25.2.8，软件渲染 llvmpipe |
| Node | 26.13.0（只用于本地浏览器额外验证） |

没有真实的 Wayland 桌面会话、DRM/GPU Wayland compositor、IBus/Fcitx 输入法
引擎或 AT-SPI/屏幕阅读器。本轮没有使用 `sudo` 构建仓库；显示相关测试都由
脚本自行启动 Xvfb，未复用用户已有的 `:99` 显示。

`scripts/bootstrap-nax.sh` 把 tarball 下载到 `.toolchain/`，先校验 SHA-256，
再解压、应用仓库内的 amd64 栈帧补丁、构建 runtime 和编译器。脚本不依赖
`master`，重复执行会复用已校验的缓存；设置 `NAX_TOOLCHAIN_DIR` 可以换位置，
设置 `NAX_BUILD_JOBS` 可以调整并行度。构建脚本默认使用
`.toolchain/nax-src`，也接受 `NAX_ROOT` 和 `NAX_BIN` 覆盖。

构建参数是脚本固定下来的：

```text
-DCMAKE_BUILD_TYPE=Release
-DNAX_BUILD_NLS=OFF
-DNAX_BUILD_NPKG=OFF
-DCMAKE_C_FLAGS="-U_FORTIFY_SOURCE"
```

`-U_FORTIFY_SOURCE` 是当前 Ubuntu 24.04 容器里让 Nax 自带链接器正常处理
`__fprintf_chk` 所需的参数；它写在 bootstrap 脚本里，不依赖调用者的 shell。

## 2. 前置条件

本轮只验证 Linux x86_64。Ubuntu 24.04 上实际使用的依赖可以用下面的命令安装：

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential cmake curl tar patch xvfb weston dbus-daemon \
  libpng-dev libwebkit2gtk-4.1-0 \
  libx11-dev libxcb1-dev libx11-xcb1 \
  libgtk-3-0t64 libcairo2 libgl1 libglx-mesa0 libgl1-mesa-dri \
  libegl1 libegl-mesa0 libgles2 \
  libpango-1.0-0 libpangocairo-1.0-0 fonts-noto-cjk
```

- WebView 后端在编译时用 `dlopen` 加载 GTK3/WebKitGTK，不需要 GTK/WebKit
  开发头文件；运行窗口需要 `libwebkit2gtk-4.1-0`。
- `libpng-dev` 只用于 X11 截图 helper；WebView smoke 会把真实窗口写成 PNG。
- `weston` 提供真实 Wayland compositor。本机没有桌面会话，因此 smoke 使用
  Weston 的 X11 backend 做嵌套显示，客户端仍强制连接 Wayland socket。
- `dbus-daemon` 提供 `dbus-run-session`，用于隔离 WebKitGTK 的 a11y/D-Bus
  环境；它不等于完成了 AT-SPI 屏幕阅读器桥接。
- 浏览器 CDP smoke 需要 Chromium；CI 的 Playwright E2E 需要 Node 22 和
  pinned Chromium/Firefox/WebKit，由独立的 `.github/workflows/web.yml` 安装。

## 3. 从 checkout 根目录执行

```bash
./scripts/bootstrap-nax.sh
./scripts/test-nax.sh

./scripts/build-native.sh
./scripts/build-portable.sh
./scripts/build-gpu.sh
./scripts/build-web.sh
./scripts/build-webview.sh
./scripts/build-headless.sh

./headless_report
./gpu_snapshot
./tests/smoke/web_smoke.sh
./tests/smoke/native_smoke.sh

NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR=docs/screenshots/linux \
  ./tests/smoke/webview_smoke.sh
./tests/smoke/gtk_ime_a11y_smoke.sh
NAXUI_WAYLAND_SMOKE_ARTIFACT_DIR=docs/screenshots/linux \
  ./tests/smoke/wayland_smoke.sh

./scripts/package-native.sh
```

三个新 smoke 都自带显示隔离：

- `webview_smoke.sh` 在 `xvfb-run -a` 中启动真实 GTK3/WebKitGTK 窗口；
- `gtk_ime_a11y_smoke.sh` 在 Xvfb 中运行同一个 `native/shim.c` 的测试构建；
- `wayland_smoke.sh` 在 Xvfb 中启动 Weston 13（X11 backend + kiosk shell），
  客户端命令显式取消 `DISPLAY`、设置 `GDK_BACKEND=wayland` 和
  `WAYLAND_DISPLAY`，并检查日志中的 `wayland-*` display 名称。

原生窗口 smoke 也可以直接单独执行：

```bash
./tests/smoke/native_smoke.sh
```

本轮 Linux 阶段的浏览器 scroll smoke 需要 Chromium，属于本地额外验证；
当前仓库另有 `.github/workflows/web.yml` 在 Linux CI 上运行 Playwright
Chromium/Firefox/WebKit。完整矩阵见 [`docs/web-bringup.md`](web-bringup.md)。

```bash
./tests/smoke/web_browser_smoke.sh
```

## 4. 实际证据

“运行”表示进程真的启动并完成了检查；“仅编译”表示只验证构建/链接。

| 命令 | 环境 | 结果 | 类型 |
| --- | --- | --- | --- |
| `bash scripts/bootstrap-nax.sh` | Linux x86_64 | 从已校验 tarball 解压、打补丁并生成 `nax v0.7.4` | 运行 |
| `bash scripts/test-nax.sh` | 无显示，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 | 运行 |
| `bash scripts/build-native.sh` | Linux x86_64 | GTK3/Cairo/X11 shim 编译、链接成功 | 仅编译 |
| `bash scripts/build-portable.sh` | Linux x86_64 | portable ABI 构建成功 | 仅编译 |
| `./native_counter_portable` | 无窗口后端 | 打印 `portable-stub`，退出码 0 | 运行 |
| `bash scripts/build-gpu.sh` | Linux x86_64 | EGL/GLES2 shim 构建成功 | 仅编译 |
| `./gpu_snapshot` | 无显示 | 输出 `EGL/GLES2 available`，写出 520×380 `naxui-gpu.png` | 运行 |
| `bash scripts/build-web.sh` | Linux x86_64 | Web 二进制构建成功 | 仅编译 |
| `bash tests/smoke/web_smoke.sh` | HTTP/curl | 单一 `Content-Type: text/html; charset=utf-8`；`scroll-total 0→40→50`；scroll listener 存在 | 运行 |
| `bash tests/smoke/web_browser_smoke.sh` | Chromium headless + CDP | 页面滚动后触发服务端重渲染，`scrollTop=40` 被恢复 | 运行（本地额外验证） |
| `bash scripts/build-webview.sh` | Linux x86_64 | WebKitGTK 4.1 shim 构建成功 | 仅编译 |
| `bash tests/smoke/webview_smoke.sh` | Xvfb + WebKitGTK 4.1 | 真实窗口加载 HTML、JS eval、双向消息、非空 PNG | 运行（Xvfb） |
| `bash tests/smoke/wayland_smoke.sh` | Weston 13 + Wayland clients | native 和 WebView 均报告 `wayland-*` 后端；framebuffer 非空且与空 compositor 不同 | 运行（嵌套 Wayland） |
| `bash tests/smoke/gtk_ime_a11y_smoke.sh` | Xvfb + GTK3 | preedit/caret/commit marker 和 `_NAXUI_A11Y` JSON 均通过 | 运行（X11） |
| `bash scripts/build-headless.sh` | Linux x86_64 | headless 二进制构建成功 | 仅编译 |
| `./headless_report` | 无显示 | 输出 `column` 树和 `0 @ 0,0 178x134` 布局盒 | 运行 |
| `bash tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe | GTK3 + GtkGLArea；GL 4.5 Core / GLSL 4.50；480×620 → 560×360；resize 与 expose 后 framebuffer 均非空 | 运行（Xvfb） |
| `bash scripts/package-native.sh` | Linux x86_64 | 生成 tar.gz 和 SHA-256；`sha256sum -c` 通过 | 运行 |

原生 smoke 的关键输出：

```text
native: GTK3 + GtkGLArea window backend (<display>)
native: GL_VERSION=4.5 (Core Profile) Mesa 25.2.8-0ubuntu0.24.04.4 GLSL=4.50
native-smoke initial=480x620 colors=1705 samples=148800 width=480 height=620
native-smoke resized=560x360 colors=1749 samples=201600 width=560 height=360
native-smoke expose=colors=1749 samples=201600 width=560 height=360 (non-empty framebuffer)
```

`colors` 是 X11 截图采样后的近似颜色计数，不同 llvmpipe 运行之间会有小幅
波动；smoke 只要求它高于平坦背景阈值，并同时校验窗口尺寸。

### 4.1 WebKitGTK WebView 运行时（X11/Xvfb）

命令：

```bash
NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR=docs/screenshots/linux \
  ./tests/smoke/webview_smoke.sh
```

本轮实际输出（Xvfb display 编号每次不同）：

```text
webview: GTK3 + WebKitGTK 4.1 (:246)
[webview-smoke] message=page-ready
[webview-smoke] page->native=page-ready
[webview-smoke] message=eval:42
[webview-smoke] eval=eval:42
[webview-smoke] message=ack:native->page
[webview-smoke] native->page=ack:native->page
[webview-smoke] listener=naxui-message detail=native->page
[webview-smoke] ready
capture=800x600 distinct=246 bytes=14130 path=.../linux-webview-runtime.png
webview-smoke backend=x11 capture=capture=800x600 distinct=246 bytes=14130 path=.../linux-webview-runtime.png
```

这条 smoke 不是构建检查：`webview_runtime.n` 在真实 WebKitGTK 窗口中加载带
CSS 和脚本的 HTML，页面 load 事件先调用 `window.naxui.post('page-ready')`，
native 侧收到后执行 `webview.eval('window.naxui.post("eval:" + (6 * 7))')`，
再调用 `webview.post('native->page')`；页面的真实 `naxui-message` listener
把 detail 写入 DOM、打印 `ack:native->page` 并回传 native。脚本同时用
`x11_capture` 捕获窗口 PNG，要求文件非空且 `distinct=246 >= 20`。

证据图：[`docs/screenshots/linux/linux-webview-runtime.png`](screenshots/linux/linux-webview-runtime.png)。

### 4.2 Wayland：Weston 嵌套 compositor

命令：

```bash
NAXUI_WAYLAND_SMOKE_ARTIFACT_DIR=docs/screenshots/linux \
  ./tests/smoke/wayland_smoke.sh
```

本轮实际输出（socket 后缀每次不同）：

```text
native: GTK3 + GtkGLArea window backend (wayland-naxui-smoke-2286402)
webview: GTK3 + WebKitGTK 4.1 (wayland-naxui-smoke-2286402)
[webview-smoke] native->page=ack:native->page
wayland-smoke compositor=weston backend=x11-renderer=pixman shell=kiosk client-backend=wayland
wayland-smoke native=capture=1000x800 distinct=3256 bytes=32959 path=.../linux-wayland-native.png
wayland-smoke webview=capture=1000x800 distinct=331 bytes=18611 path=.../linux-wayland-kiosk.png
```

路由是真实 Wayland client 连接，不是从 X11 推断出来的：Weston 只把 compositor
的显示输出嵌套在 Xvfb/X11 transport 上；native 和 WebView 子进程都清除
`DISPLAY`、设置 `GDK_BACKEND=wayland`，并连接到脚本创建的
`WAYLAND_DISPLAY` socket。脚本拒绝 X11/Cairo/EGL fallback 日志，要求 native
和 WebView 都报告 `wayland-*` display；随后分别检查 framebuffer 颜色数
（本例 native `3256`、WebView `331`）和非空 PNG，且要求截图与空 compositor
不同。

本机没有硬件 Wayland/DRM 会话，Weston 使用 `--renderer=pixman`，客户端
GTK3/EGL 走 llvmpipe 软件渲染；因此这证明 Wayland 协议与 GTK/WebView 窗口
路径可用，不证明 Wayland 硬件 GPU 路径可用。

证据图：
[`linux-wayland-native.png`](screenshots/linux/linux-wayland-native.png)、
[`linux-wayland-kiosk.png`](screenshots/linux/linux-wayland-kiosk.png)。

### 4.3 GTK IME 与 `_NAXUI_A11Y`

命令：

```bash
./tests/smoke/gtk_ime_a11y_smoke.sh
```

本轮实际输出：

```text
ime-a11y: property _NAXUI_A11Y={"path":"","role":"group","label":"NaxUI Linux runtime","hint":"IME and a11y smoke","actionable":false,"children":[{"path":"0","role":"status","label":"你好 42","actionable":false,"children":[]}]}
ime-probe: preedit active=1 text=你 caret=3 bytes=3
ime-probe: preedit cleared active=0
ime-probe: commit event=4 text=你好 bytes=6
ime-probe: a11y published role=group child=status
ime-a11y: guest _NAXUI_A11Y={"path":"0","role":"group","label":"NaxUI Linux a11y","hint":"runtime smoke","actionable":false,"children":[{"path":"0.0","role":"status","label":"你好 42","actionable":false,"children":[]},{"path":"0.1","role":"textbox","label":"名字","hint":"支持中文输入","actionable":true,"children":[]},{"path":"0.2","role":"button","label":"提交","actionable":false,"children":[]}]}
ime-a11y: gtk-signal commit/preedit=verified caret=3 commit-bytes=6
ime-a11y: x11-property _NAXUI_A11Y=verified real-input-method=not-exercised
```

测试把 `native/shim.c` 与 `-DNAXUI_TEST_HOOKS` 编译成独立 probe，强制 marked
text 为 `你`、caret 为 1 个字符，并通过真实 `GtkIMContext` 对象发出
`preedit-changed`；随后清空 marked text，再发出真实 `commit` 信号
`你好`。因此验证的是 GtkIMContext signal 连接、preedit/caret 状态、UTF-8
字节数和 native event 4 的提交路径。第二个 guest 链接真实 Nax 布局/绘制
代码，发布 group/status/textbox/button 的语义 JSON。

限制必须明确：本机没有 IBus/Fcitx 引擎，forced preedit hook 只能在测试构建
中使用，不能声称“真实输入法引擎已完成输入”。`_NAXUI_A11Y` 现在会在 GTK3
X11 窗口上发布；Wayland 没有 X11 property，JSON 仍留在进程内。没有执行
AT-SPI/D-Bus 屏幕阅读器桥接。

## 5. 后端状态

| 后端 | 本轮构建 | 本轮运行时 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（GTK3 + GtkGLArea） | 是 | Xvfb/X11 通过；Weston Wayland 通过 | 已验证窗口 resize、expose 重绘、Wayland display 路由和 framebuffer |
| `naxui.headless` | 是 | 通过 | 输出节点树和布局盒 |
| `naxui.gpu` | 是 | 通过 | EGL/GLES2 pbuffer + PNG |
| `naxui.web` | 是 | HTTP + Chromium smoke 通过 | 本地 CDP smoke；Playwright 三引擎 E2E 在 `.github/workflows/web.yml` |
| `naxui.webview` | 是 | Xvfb/X11 与 Weston Wayland 均通过 | 真实 WebKitGTK 页面、JS eval、双向消息、非空截图 |
| Native IME commit/preedit | 是 | GTK signal 路径通过 | forced preedit；真实 IBus/Fcitx engine 未验证 |
| Native a11y property | 是 | X11 property 通过 | 真实 Nax 语义 JSON；AT-SPI 未实现/未验证 |
| portable ABI | 是 | 启动输出 scaffold | 不是窗口后端 |
| macOS（独立验证） | 见 `docs/macos-bringup.md` | 已在 macOS 26.3 arm64 验证 Cocoa + CoreGraphics 窗口、截图、点击/键盘、resize 和 WKWebView 载体 | 非本轮 Linux 结果 |
| Windows（独立验证） | 见 `docs/windows-bringup.md` | 已在 Windows 11 主机验证 Win32 + GDI 窗口、截图和输入 | 非本轮 Linux 结果 |

## 6. 已知限制与交接

- Wayland 只验证了 Weston 13 的嵌套 X11 backend + pixman 软件渲染；没有真实
  桌面 Wayland session、DRM/GPU compositor 或多显示器/输入设备验证。
- 本文只验证 Linux GTK3 + WebKitGTK 4.1 的 WebView 运行时；Windows
  WebView2 见 `docs/windows-bringup.md`，macOS WKWebView 见
  `docs/macos-bringup.md` 第 8 节。
- GTK IME 验证的是真实 `GtkIMContext` 信号和 Nax 事件处理，marked text 由
  test hook 强制；没有 IBus/Fcitx 候选词、真实按键到输入法的端到端证据。
- `_NAXUI_A11Y` 是 X11 property 上的语义 JSON；没有 AT-SPI/D-Bus 屏幕
  阅读器桥接，也没有在 Wayland 上提供等价无障碍协议。
- UI 测试依赖固定 Nax 工具链和无显示路径；本地浏览器 CDP smoke 需要
  Chromium，CI 使用 pinned Playwright 浏览器。
- Nax 编译器对单个测试闭包有 255 个 SSA 变量上限，因此测试拆成
  `tests/tests.n` 和 `tests/alignment/alignment.n` 两个文件运行。
- Linux CI 工作流定义在 `.github/workflows/linux.yml`，已加入 WebView、
  GTK IME/a11y 和 Weston Wayland smoke、PNG artifact 上传；CI 的最终状态以
  对应 PR check 为准。
- Playwright Chromium/Firefox/WebKit 浏览器 E2E 由独立的
  `.github/workflows/web.yml` 运行，不能与本文的 GTK/WebKitGTK 结果混为一谈。
