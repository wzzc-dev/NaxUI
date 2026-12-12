# Linux bring-up 记录

本文记录 2026-12-05 在 Linux x86_64 上实际执行的 NaxUI 验证。本阶段在上一轮
WebKitGTK WebView、Wayland、GTK IME/`_NAXUI_A11Y` 运行时 smoke 之上，补齐了
真实 IBus/libpinyin 中文输入法、AT-SPI/ATK 无障碍树与 action 调用，以及
GPU/Wayland 主机探针。结论只覆盖本文列出的主机、容器和命令；Windows、
macOS、硬件 GPU/DRM Wayland、桌面 Wayland session、系统级 Fcitx5 安装和
屏幕阅读器端到端不能从这些结果推断。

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
| 证据容器 | Ubuntu 24.04，`--ipc=host`，挂载 checkout 和 pinned toolchain；Xvfb + `dbus-run-session` |
| DRM/GPU | `/dev/dri/card0` 是 `bochs-drm`（PCI `1234:1111`）；无 `renderD*`；无 seat；EGL renderer 为 llvmpipe |

本机没有硬件 GPU/DRM seat，也没有可用的 `sudo`，因此 IME/AT-SPI 证据在
Ubuntu 24.04 一次性容器中运行：容器内 apt 可用，显示使用 Xvfb，输入法使用
真实 `ibus-daemon` + `libpinyin` 引擎，无障碍使用 `at-spi-bus-launcher`。
Wayland smoke 仍在主机上用 Weston 13 嵌套 X11 backend 完成，客户端是真实
Wayland client。显示相关测试都由脚本自行启动 Xvfb，未复用用户已有的 `:99`
显示；硬件 Wayland/GPU 没有在本机取得证据。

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
  libpango-1.0-0 libpangocairo-1.0-0 fonts-noto-cjk \
  libgtk-3-dev libatk1.0-dev libatk-bridge2.0-0t64 \
  at-spi2-core libatspi2.0-0t64 python3-pyatspi python3-gi \
  gir1.2-atspi-2.0 ibus ibus-libpinyin ibus-gtk3 xdotool jq iso-codes
```

- WebView 后端在编译时用 `dlopen` 加载 GTK3/WebKitGTK，不需要 GTK/WebKit
  开发头文件；运行窗口需要 `libwebkit2gtk-4.1-0`。
- `libpng-dev` 只用于 X11 截图 helper；WebView smoke 会把真实窗口写成 PNG。
- `weston` 提供真实 Wayland compositor。本机没有桌面会话，因此 smoke 使用
  Weston 的 X11 backend 做嵌套显示，客户端仍强制连接 Wayland socket。
- `dbus-daemon` 提供 `dbus-run-session`，用于隔离 WebKitGTK 的 a11y/D-Bus
  环境；AT-SPI smoke 还会启动 `at-spi-bus-launcher` 并读取真实 AT-SPI tree。
- `libgtk-3-dev`/`libatk1.0-dev` 让 `native/atspi.c` 编译成真实 ATK bridge；
  缺少开发头文件时 `scripts/build-native.sh` 仍可回退到 `dlopen` GTK 路径。
- `ibus`、`ibus-libpinyin`、`ibus-gtk3` 是真实中文输入法引擎；`xdotool` 驱动
  键盘/鼠标，`jq` 校验 native 发布的语义 JSON。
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
NAXUI_REAL_IME_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 \
  ./tests/smoke/real_ime_smoke.sh
NAXUI_ATSPI_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 \
  ./tests/smoke/atspi_smoke.sh
NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR=docs/evidence/linux-wayland-atspi-20261212 \
  ./tests/smoke/wayland_atspi_smoke.sh
NAXUI_GPU_WAYLAND_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 \
  ./tests/smoke/gpu_wayland_harness.sh
NAXUI_WAYLAND_SMOKE_ARTIFACT_DIR=docs/screenshots/linux \
  ./tests/smoke/wayland_smoke.sh

./scripts/package-native.sh
```

新增 smoke 都自带显示隔离：

- `webview_smoke.sh` 在 `xvfb-run -a` 中启动真实 GTK3/WebKitGTK 窗口；
- `gtk_ime_a11y_smoke.sh` 在 Xvfb 中运行同一个 `native/shim.c` 的测试构建；
- `real_ime_smoke.sh` 在 Xvfb + `dbus-run-session` 中启动真实
  `ibus-daemon`/libpinyin，并用 `xdotool` 输入 `nihao`、空格提交；
- `atspi_smoke.sh` 在 Xvfb + D-Bus + `at-spi-bus-launcher` 中启动 native
  guest，用 `python3-pyatspi` 读取树并调用按钮 action；
- `wayland_atspi_smoke.sh` 在 Xvfb 中启动 Weston 13，并用
  `GDK_BACKEND=wayland`、`WAYLAND_DISPLAY` 和取消 `DISPLAY` 的 native guest
  读取真实 AT-SPI 树，验证 `click`、`grabFocus` 和 `AtkText` 写侧；
- `gpu_wayland_harness.sh` 先探测 `/dev/dri`、seat 和 EGL renderer；没有硬件
  时记录 blocker 并验证软件渲染仍可用，有 render node 时才运行 Weston
  `--renderer=gl` 并拒绝 llvmpipe/softpipe；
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
| `bash tests/smoke/real_ime_smoke.sh` | Ubuntu 24.04 容器 + Xvfb + D-Bus + IBus/libpinyin | 真实 engine 产生 preedit `年`→`你好`，空格 commit `你好` bytes=6；textbox value=`你好`；Left+ShiftRight+CtrlX 后 value=`你` | 运行（真实 IBus 引擎） |
| `bash tests/smoke/atspi_smoke.sh` | Ubuntu 24.04 容器 + Xvfb + D-Bus + AT-SPI | AT-SPI tree 含 frame/panel/status/entry/button；entry name=`名字` value=`你好 42`；`click` action 使 status `你好 41`→`你好 42`；`AtkText::setCaretOffset`/`setSelection` 写侧、反向选区、clamp 和信号均 PASS | 运行（AT-SPI） |
| `bash tests/smoke/wayland_atspi_smoke.sh` | Weston 13 + Wayland + D-Bus + AT-SPI | 客户端确认为 `wayland-*`；AT-SPI tree/action/`grabFocus`/`AtkText` 写侧和 compositor framebuffer 均 PASS | 运行（嵌套 Wayland + AT-SPI） |
| `bash tests/smoke/gpu_wayland_harness.sh` | 主机 `/dev/dri` + Xvfb + EGL probe | `card0=bochs-drm`、无 `renderD*`、无 seat、EGL/native renderer=llvmpipe；`mode=blocked status=software` | 运行（硬件受阻，已记录） |
| `bash scripts/build-headless.sh` | Linux x86_64 | headless 二进制构建成功 | 仅编译 |
| `./headless_report` | 无显示 | 输出 `column` 树和 `0 @ 0,0 178x134` 布局盒 | 运行 |
| `bash tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe | GTK3 + GtkGLArea；GL 4.5 Core / GLSL 4.50；480×620 → 560×360；resize 与 expose 后 framebuffer 均非空 | 运行（Xvfb） |
| `bash tests/smoke/color_emoji_linux_smoke.sh` | Xvfb + 本地解包 Noto Color Emoji | `state=color`、760×600、`saturated=9050`、3 个黄色大组件；空 fontconfig 对照 `state=monochrome` | 运行（Xvfb） |
| `bash scripts/package-native.sh` | Linux x86_64 | 生成 tar.gz 和 SHA-256；`sha256sum -c` 通过 | 运行 |

原生 smoke 的关键输出：

```text
native: GTK3 + GtkGLArea window backend (<display>)
native: GL_VERSION=4.5 (Core Profile) Mesa 25.2.8-0ubuntu0.24.04.4 GLSL=4.50
native-smoke initial=480x620 colors=1705 samples=148800 width=480 height=620
native-smoke resized=560x360 colors=1718 samples=201600 width=560 height=360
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

#### 4.1.1 Typed IPC shared bridge（2026-12-09）

Linux GTK3/WebKitGTK backend 现在也编译并接入共享
`webview/bridge.c`。`webview/schema.json` 生成的 C method/event 表与页面
client 提供 stable-id 的 typed request/response、events、显式错误、64 KiB
上限和 bounded queue；旧 `window.naxui.post`、`naxui-message`、`eval`、
`poll`、`pump` 和既有 smoke 路径保持不变。共享 policy 对 navigation URL
做 scheme/origin allowlist、拒绝 `javascript:`/`data:`/`file:`/backslash
和 malformed URL；unknown method/event、非法 id、重复/迟到 response、
permission 缺失时 deny、drop/protocol traversal/symlink escape 都有显式
negative test。

本轮 Linux 证据是共享代码编译和 `tests/webview_ipc` 测试，不是新增的真实
GUI parity 运行。当前 `webview/shim.c` 只实现 typed navigation；native
download、print、custom protocol 和 permission UI 方法仍返回明确的
`UNSUPPORTED_PLATFORM`，不会静默允许。旧 WebKitGTK window smoke 仍覆盖
真实页面、eval、双向 legacy 消息和截图；新的 typed GUI smoke 没有在
Linux 主机上执行，因此不能声称 typed GUI parity。CI 会编译 strict C
bridge/shim 并运行 client、generator 和 bridge security tests。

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
ime-a11y: guest _NAXUI_A11Y={"path":"0","role":"group","label":"NaxUI Linux a11y","hint":"runtime smoke","value":"","actionable":false,"enabled":true,"x":24,"y":24,"w":432,"h":182,"children":[{"path":"0.0","role":"status","label":"你好 41","value":"","actionable":false,"enabled":true,"x":48,"y":48,"w":54,"h":22,"children":[]},{"path":"0.1","role":"textbox","label":"名字","hint":"支持中文输入","value":"你好 42","actionable":true,"enabled":true,"x":48,"y":82,"w":260,"h":44,"children":[]},{"path":"0.2","role":"button","label":"提交","value":"","actionable":true,"enabled":true,"x":48,"y":138,"w":54,"h":44,"children":[]}]}
ime-a11y: gtk-signal commit/preedit=verified caret=3 commit-bytes=6
ime-a11y: x11-property _NAXUI_A11Y=verified real-input-method=not-exercised
```

测试把 `native/shim.c` 与 `-DNAXUI_TEST_HOOKS` 编译成独立 probe，强制 marked
text 为 `你`、caret 为 1 个字符，并通过真实 `GtkIMContext` 对象发出
`preedit-changed`；随后清空 marked text，再发出真实 `commit` 信号
`你好`。因此验证的是 GtkIMContext signal 连接、preedit/caret 状态、UTF-8
字节数和 native event 4 的提交路径。第二个 guest 链接真实 Nax 布局/绘制
代码，发布 group/status/textbox/button 的语义 JSON。

限制必须明确：这条 smoke 使用 forced preedit hook，只能证明
`GtkIMContext` signal 连接和 Nax 事件处理，不能当作真实输入法引擎。真实
IBus/libpinyin 证据见 4.4，Fcitx5 本地解包证据见 4.4.1。`_NAXUI_A11Y` 是 GTK3 X11 窗口上
的语义 JSON property；真实 AT-SPI/ATK bridge 见 4.5，Wayland 无障碍树由
4.5.3 单独验证。

### 4.4 真实 IBus/libpinyin 中文输入法

命令（本机没有 sudo，因此在 Ubuntu 24.04 容器内执行；容器内先安装第 2 节
依赖）：

```bash
docker run --rm --ipc=host \
  -v "$PWD:$PWD" \
  -w "$PWD" ubuntu:24.04 bash -lc '
    apt-get update && apt-get install -y --no-install-recommends \
      build-essential libpng-dev xvfb dbus-daemon ibus ibus-libpinyin \
      ibus-gtk3 xdotool jq libgtk-3-dev libatk1.0-dev libx11-dev \
      libxcb1-dev libx11-xcb1 libcairo2 libgl1 libegl1 libgles2 \
      fonts-noto-cjk iso-codes
    NAXUI_REAL_IME_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 \
      ./tests/smoke/real_ime_smoke.sh
  '
```

本工作区的 `.toolchain` 是指向另一个 workspace 的 symlink，因此证据运行还
把该 symlink 目标单独挂进容器；普通 checkout 执行过
`scripts/bootstrap-nax.sh` 后 `.toolchain` 就在仓库内，只需 `-v "$PWD:$PWD"`。

`real_ime_smoke.sh` 在 Xvfb 1024×800×24 中启动 `dbus-run-session`，再启动
`ibus-daemon -r -x --verbose`，选中真实 `libpinyin` 引擎，设置
`GTK_IM_MODULE=ibus`、`XMODIFIERS=@im=ibus`，并用 `xdotool` 点击 native
textbox、输入 `nihao`、按空格提交。native 侧打开 `NAXUI_IME_TRACE`，记录真实
`GtkIMContext` 的 preedit/commit 回调；提交后再从 `_NAXUI_A11Y` JSON 读取
textbox value，最后发送 Left、Shift+Right、Ctrl+X，验证 caret/选区编辑。

本轮实际输出：

```text
  libpinyin - Intelligent Pinyin
naxui-ime: preedit active=1 text=年 caret=3
naxui-ime: preedit active=1 text=你 caret=3
naxui-ime: preedit active=1 text=你和 caret=6
naxui-ime: preedit active=1 text=你哈 caret=6
naxui-ime: preedit active=1 text=你好 caret=6
naxui-ime: commit text=你好 bytes=6
real-ime: engine=libpinyin ... value=你好
real-ime: caret-selection=verified Left+ShiftRight+CtrlX value=你
```

证据：preedit 与提交后的窗口截图
[`linux-ibus-libpinyin-preedit.png`](screenshots/linux/linux-ibus-libpinyin-preedit.png)、
[`linux-ibus-libpinyin-commit.png`](screenshots/linux/linux-ibus-libpinyin-commit.png)、
[`linux-ibus-libpinyin-selection.png`](screenshots/linux/linux-ibus-libpinyin-selection.png)；
日志在
[`real-ime-native.log`](evidence/linux-runtime-p3/real-ime-native.log)、
[`real-ime-ibus.log`](evidence/linux-runtime-p3/real-ime-ibus.log)、
[`real-ime-engine.txt`](evidence/linux-runtime-p3/real-ime-engine.txt)。

限制：这是真实 IBus/libpinyin engine，但仍在 Xvfb 的模拟 seat 上，不等于物理
键盘/桌面 session；系统级 Fcitx5 安装状态未验证，本地解包环境见 4.4.1。截图只证明窗口和 preedit 的像素
状态，不证明物理 seat 或屏幕阅读器语义。

### 4.4.1 真实 Fcitx5/libpinyin 中文输入法

命令：

```bash
NAXUI_FCITX5_PREFIX=/tmp/fcitx5-local/root \
NAXUI_FCITX5_PATCHED_LIB_DIR=/tmp/fcitx5-local/patched-libime:/tmp/fcitx5-local/patched \
NAXUI_FCITX5_ARTIFACT_DIR=docs/evidence/linux-fcitx5-ime-20261212 \
  ./tests/smoke/fcitx5_ime_smoke.sh
```

在 `main` / `51cc266` 上，真实 Fcitx5 5.1.7 + libpinyin 驱动 GTK3
`textbox`：preedit 依次为 `n` → `ni` → `ni h` → `ni ha` → `ni hao`，
选择候选后 commit `你好`（UTF-8 `bytes=6`），AT-SPI value 读回 `你好`，
进程在 commit 后继续存活，退出码 0。此前 `native/shim.c::gtk_commit_cb()`
在 GTK commit 回调内同步 `gtk_im_context_reset()`，真实 Fcitx5 重入会导致
重复提交和段错误；修复后不在回调内 reset。

边界：本机没有系统 Fcitx5，本轮使用 Ubuntu noble 包解包到
`/tmp/fcitx5-local/root`，并对 libime dictionary 绝对路径做本地修正；CI
改为直接安装 `fcitx5 fcitx5-frontend-gtk3 fcitx5-chinese-addons`。因此这是
真实引擎、真实 GTK 提交路径，但不是系统安装或物理 seat 证据。原始日志和
截图见 [`linux-fcitx5-ime-20261212/`](evidence/linux-fcitx5-ime-20261212/README.md)。

### 4.5 AT-SPI/ATK 无障碍树与 action

命令：

```bash
NAXUI_ATSPI_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 \
  ./tests/smoke/atspi_smoke.sh
```

实现：`native/atspi.c` 解析 `_NAXUI_A11Y` JSON，构造
`GtkWidgetAccessible` 子类，并实现 `AtkAction`（`click`）、`AtkText`、
`AtkValue`、`AtkComponent`。`native/shim.c` 在 GTK 路径把普通 `GtkGLArea`
换成带 accessible 的 `NaxGLArea`；`nax_gtk_a11y_activate()` 在目标节点中心
注入一次 click。`scripts/build-native.sh` 在 `pkg-config` 找到
`gtk+-3.0`/`atk` 时自动启用这个 bridge。

`atspi_smoke_inner.sh` 在 Xvfb + `dbus-run-session` 中启动
`at-spi-bus-launcher`，运行 native guest，再用 `python3-pyatspi` 连接真实
AT-SPI D-Bus，读取 frame/panel/status/entry/button 的 role、name、value 和
action，并调用 `click`。

本轮实际输出：

```text
atspi: app='native_a11y_guest' frame='NaxUI A11y Runtime Probe'
atspi-tree: frame name='NaxUI A11y Runtime Probe'
atspi-tree:   panel name='NaxUI Linux a11y' text='NaxUI Linux a11y' value=0.0
atspi-tree:     status bar name='你好 41' text='你好 41' value=0.0
atspi-tree:     entry name='名字' text='你好 42' actions=['click'] value=0.0
atspi-tree:     push button name='提交' text='提交' actions=['click'] value=0.0
atspi: textbox role='entry' name='名字' value='你好 42'
atspi: button role='push button' name='提交' actions=['click']
atspi: invoke name='提交' returned=True
atspi: action-result before='你好 41' after='你好 42'
atspi: PASS
```

`click` action 后 status 从 `你好 41` 变成 `你好 42`，证明 AT-SPI 调用真的
进入 native 事件循环并触发 Nax `on_click`，不是只读取静态 JSON。截图
[`linux-atspi-native.png`](screenshots/linux/linux-atspi-native.png)；完整树和
日志在
[`atspi-tree.log`](evidence/linux-runtime-p3/atspi-tree.log)、
[`atspi-native.log`](evidence/linux-runtime-p3/atspi-native.log)。

限制：这一节本身验证的是 AT-SPI client 读取树和调用 action。真实 Orca
读屏器的端到端流程在 4.5.1/4.5.2 单独运行；Wayland 会话下的 AT-SPI
见 4.5.3。

### 4.5.1 真实 Orca 屏幕阅读器端到端审计

2026-12-08 在 Ubuntu 24.04.3 LTS / Xvfb + Openbox 中用 rootless 前缀运行
Orca 46.1、speech-dispatcher 0.12.0~rc2 和 espeak-ng 1.51，真实捕获
`SPEECH OUTPUT`、speech-dispatcher 音频写入和非静音 WAV，并保存 native
窗口截图。Orca、pyatspi 和 speech-dispatcher 不安装到系统 `/usr`，包解包
清单和完整结果见 [`a11y-audit.md`](a11y-audit.md)。

复现命令：

```bash
NAXUI_ORCA_PREFIX=/tmp/naxui-orca-prefix.6EvQRj \
NAXUI_ORCA_SYSROOT=/tmp/naxui-orca-rt/root \
NAXUI_ORCA_SCENARIOS=counter,form,overlay \
NAXUI_ORCA_ARTIFACT_DIR=/tmp/naxui-audit-rebased-final \
./scripts/audit-linux-orca-a11y.sh
```

widgets 场景单独补齐（Orca 46.1 不允许同一用户并发运行多个 Orca）：

```bash
NAXUI_ORCA_PREFIX=/tmp/naxui-orca-prefix.6EvQRj \
NAXUI_ORCA_SYSROOT=/tmp/naxui-orca-rt/root \
NAXUI_ORCA_SCENARIOS=overlay,widgets \
NAXUI_ORCA_ARTIFACT_DIR=/tmp/naxui-audit-rebased-final \
./scripts/audit-linux-orca-a11y.sh
```

实际通过的关键路径：counter 的 Tab/Enter、checkbox 和 entry；form 的
radio roving arrow、switch Enter、slider 标签+值、普通/可搜索 select
和 tree，tree Root→Leaf A；overlay 的 dialog open/focus/Tab/Escape
恢复 opener 和全部按钮朗读。真实语音包含
`NaxUI Native Counter frame.`、`−1 push button.`、`Alpha.`、
`selected radio button`、`Volume slider 40.`、`45`、
`Volume slider 45.`、`Fruit combo box.`、`Banana.`、`Files tree`、
`Save dialog push button.`。Orca focus-manager 记录
`Locus of focus is [tree item: 'Leaf A']` 和
`Locus of focus is [push button: 'Save dialog']`，不再只有 `None`。

仍然失败的真实项：`Space` 不激活 focused Reset、checkbox 或 switch，
`Fruit picks` 多选也没有把 `0,2` toggle 成 `0,1,2`；已关闭的 overlay
dialog 仍留在 AT-SPI 树，`Popover`/弹出面板映射为
`ATK_ROLE_UNKNOWN`；toast 打开后没有 `Draft saved.`；widgets 的 Tab
没有 focused 控件，tablist/table/list 映射到 `ATK_ROLE_UNKNOWN`，
Orca 把大树拼成一段朗读。因此 counter/form/overlay 是 partial，widgets
是明确的边界失败，不能把本轮叫作完整屏幕阅读器通过。

### 4.5.2 2026-12-12 复测：输入、select 崩溃与 AT-SPI 写侧

本轮在同一 Ubuntu 24.04 x86_64、pinned Nax `weekly.2026.49` /
`ec02d4607d78cb9099b9c92d40aa69c2ace251dc` 环境复跑真实 GTK/AT-SPI/Orca
路径，没有用共享 core 测试代替平台证据。

- `Space` 现在会激活非编辑焦点的 button/checkbox/switch；编辑焦点仍保留
  空格输入语义。多选 `Fruit picks` 的 Space 会把 `0,2` toggle 成
  `0,1,2`，普通单选 Space 选择并关闭。
- select popup 的 SIGSEGV 根因是 pinned Nax 对大结构体返回值的隐藏返回
  缓冲区 ABI 缺陷；`core/core.n::a11y_node_t.with_select_popup` 已改为直接
  构造 menuitem，删除 `a11y_popup_item`，真实 Down+Enter 选择 Banana 不再
  崩溃，`tests/tests.n` 新增可访问菜单回归。
- `native/atspi.c` 已实现 `AtkText::setCaretOffset`、`setSelection`、
  `addSelection`、`removeSelection`、`getNSelections` 和 `getSelection`：
  UTF-8 字节偏移转为 ATK Unicode 字符偏移，反向选区保留方向，越界 clamp，
  空/全选/inactive 和 `text-caret-moved`/`text-selection-changed` 信号均由
  真实 pyatspi 验证；多选区支持最多 16 个范围、重叠合并、按索引替换/删除，
  空范围和容量耗尽 fail-closed。证据见
  `docs/evidence/linux-atspi-multiselect-20261212/`。
- combobox 值变化新增 `ATK_LIVE_POLITE` `notification`，Orca 会朗读
  `Banana` 和 `3 selected`；审计脚本同时断言真实 `object:announcement`
  事件，避免只用语音前缀造成假阳性。

真实结果：counter **29/29 PASS**，form **63/63 PASS**（61 条功能/语音
断言 + 2 条 select Banana / multi value change notification 事件断言）；
overlay 和 widgets 在 2026-12-12 同一 Xvfb/Openbox 审计中均为
`status=pass`，包括隐藏 dialog/toast 剪枝、popover/menu role、dialog
open/focus/Escape、toast `Draft saved` 一次朗读和 widgets semantic
role/focus。证据见
[`docs/evidence/linux-atspi-write-20261212/`](evidence/linux-atspi-write-20261212/)、
[`docs/evidence/linux-atspi-multiselect-20261212/`](evidence/linux-atspi-multiselect-20261212/)、
[`docs/evidence/linux-select-popup-20261212/`](evidence/linux-select-popup-20261212/)、
[`docs/evidence/linux-orca-counter-form-20261212/`](evidence/linux-orca-counter-form-20261212/)
和 [`docs/evidence/linux-overlay-ax/`](evidence/linux-overlay-ax/)。

边界：本节仍是 Xvfb 模拟 seat，不是物理桌面；多选区写侧只在 X11/Xvfb
验证，系统级 Fcitx5 安装状态和其他读屏器未验证（本地解包 Fcitx5 见 4.4.1），选区上限 16。Wayland AT-SPI 由 4.5.3
单独验证。

### 4.5.3 2026-12-12 Wayland AT-SPI 树、action、焦点和 AtkText

命令：

```bash
NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR=docs/evidence/linux-wayland-atspi-20261212 \
  ./tests/smoke/wayland_atspi_smoke.sh
```

脚本在 Xvfb 内启动 Weston 13（X11 backend + pixman + kiosk shell），然后
取消客户端的 `DISPLAY`，设置 `WAYLAND_DISPLAY` 和 `GDK_BACKEND=wayland`，
运行链接真实 ATK bridge 的 `native_a11y_guest`。因此这轮不是共享 core
测试或 X11 property 检查，而是真实 Wayland 客户端的 AT-SPI D-Bus 路径。

本轮在 main `51cc266a3aef78d3c4105c3e1038e9b5d390c14b`、pinned Nax
`weekly.2026.50` / `f19737caacc3a7aa270a74ae79ff0cd67fe79bce` 上实际输出：

```text
atspi: app='native_a11y_guest' frame='NaxUI A11y Runtime Probe'
atspi-tree:   panel name='NaxUI Linux a11y' text='NaxUI Linux a11y' value=0.0
atspi-tree:     status bar name='你好 41' text='你好 41' value=0.0
atspi-tree:     entry name='名字' text='你好 42' actions=['click'] value=0.0
atspi-tree:     push button name='提交' text='提交' actions=['click'] value=0.0
atspi: action-result before='你好 41' after='你好 42'
atspi: PASS
atspi-focus-action: PASS
atspi-write: PASS
native: GTK3 + GtkGLArea window backend (wayland-...)
wayland-atspi-smoke compositor=weston backend=x11-renderer=pixman shell=kiosk client-backend=wayland
```

顶层 frame 下的 `Close` 等节点是 GTK 标准窗口装饰，不是 Nax 控件；Nax
语义子树以 `panel name='NaxUI Linux a11y'` 为根。`click` 后 status 从
`你好 41` 变成 `你好 42`，`AtkComponent.grabFocus()` 让 entry 进入
`FOCUSED`，`setCaretOffset`/`setSelection`/`addSelection`/`removeSelection`
都在真实 Wayland 客户端中返回并读回一致。截图
[`wayland-atspi.png`](evidence/linux-wayland-atspi-20261212/wayland-atspi.png)
是 Xvfb 根 drawable 中的 Weston compositor 输出（1000×800，distinct=864），
不是直接读取 Wayland surface。

限制：这一轮验证的是 AT-SPI action/Component/Text 路径，不是物理 Wayland
seat 的键盘事件；Weston 的 X11 backend 也不提供可用于 `xdotool` 的客户端
窗口，因此未声称真实键盘注入。`A connection to the bus can't be made`
出现在进程 teardown、所有 PASS 之后，是 ATK bridge 在 D-Bus 会话结束时
的清理噪声，不是断言失败。Fcitx5 仅本地解包环境通过；其他读屏器和物理
seat 仍未验证。完整
日志见 [`linux-wayland-atspi-20261212/README.md`](evidence/linux-wayland-atspi-20261212/README.md)。

### 4.6 硬件 GPU / Wayland 主机探针

命令：

```bash
NAXUI_GPU_WAYLAND_ARTIFACT_DIR=docs/evidence/linux-runtime-p3 \
  ./tests/smoke/gpu_wayland_harness.sh
```

探针检查 `/dev/dri/card*` 与 `renderD*`、sysfs driver/PCI ID、`/sys/class/seat`
和 EGL/GLES renderer，然后在 Xvfb 下启动 native + `NAXUI_GL_DEBUG`，从
`glGetString(GL_VENDOR/GL_RENDERER)` 读取实际渲染器。若发现硬件 render node，
才启动 Weston `--backend=x11 --renderer=gl`，清除 `DISPLAY` 运行
Wayland client，并要求 renderer 不含 `llvmpipe`/`softpipe`/`swrast`；
加 `--require-hardware` 时没有硬件证据会以退出码 3 失败。

本机实际输出（无硬件证据，已记录 blocker）：

```text
gpu-host: card=card0 driver=bochs-drm pci_id=1234:1111 pci_slot=0000:00:01.0
gpu-host: seat=absent
egl-probe: EGL_VENDOR=Mesa Project
egl-probe: GL_RENDERER=llvmpipe (LLVM 20.1.2, 256 bits)
gpu-wayland: mode=blocked
gpu-wayland: native-renderer=llvmpipe (LLVM 20.1.2, 256 bits)
gpu-wayland: status=software
gpu-wayland: blocker=no /dev/dri/renderD* render node
gpu-wayland: blocker=card0 uses virtual DRM driver bochs-drm
gpu-wayland: blocker=EGL/glGetString renderer is software (llvmpipe ...)
```

因此本机只证明了软件渲染路径在 Xvfb 下可用，不能声称硬件 GPU 或硬件
Wayland。完整探测记录见
[`gpu-host-probe.txt`](evidence/linux-runtime-p3/gpu-host-probe.txt) 和
[`gpu-wayland-inner.log`](evidence/linux-runtime-p3/gpu-wayland-inner.log)；
软件渲染窗口截图
[`linux-gpu-probe-x11-native.png`](screenshots/linux/linux-gpu-probe-x11-native.png) 也一并保留；
在带 `/dev/dri/renderD*` 和真实 seat 的 GPU 主机上安装 `weston`/Mesa GPU
驱动后运行同一脚本即可得到 `status=hardware` 证据，CI 无 GPU 时记录
`status=software`。

### 4.7 Linux native transform（2026-12-12）

命令：

```bash
NAXUI_SMOKE_OUTDIR=build-linux/smoke/transform \
  ./tests/smoke/transform_linux_smoke.sh
```

`examples/transform_probe/transform_probe.n` 在 640×560 窗口中绘制 translate、
90° rotate、0.5× scale、父/子嵌套 scale 和 translate 后的真实按钮；脚本在
同一个 Xvfb 中依次强制 `NAXUI_NATIVE=gtk`、`x11`、`cairo`，用
`x11_capture --sample` 校验变换后/原位置/变换外区域的像素，并用 `xdotool`
在按钮变换后的屏幕坐标真实点击两次，要求 stdout 依次出现 `click=1` 和
`click=2`。本地 2026-12-12 的关键输出：

```text
== backend gtk ==
PASS: gtk backend marker: native: GTK3 + GtkGLArea window backend
PASS: gtk translate target at 184,94 rgb=#ff4040 (expected #ff4040)
PASS: gtk rotate target at 374,94 rgb=#4080ff (expected #4080ff)
PASS: gtk translate original position at 94,94 rgb=#141820 (expected #141820)
PASS: gtk rotate original orientation at 334,64 rgb=#141820 (expected #141820)
PASS: gtk scale target at 114,264 rgb=#40dc60 (expected #40dc60)
PASS: gtk scale original outside fill at 64,234 rgb=#141820 (expected #141820)
PASS: gtk scale outside transformed bounds at 134,294 rgb=#141820 (expected #141820)
PASS: gtk nested child transform center at 144,384 rgb=#ffa020 (expected #ffa020)
PASS: gtk nested child outside bounds at 84,364 rgb=#141820 (expected #141820)
PASS: gtk translated button fill at 440,410 rgb=#c040e0 (expected #c040e0)
PASS: gtk transformed button click=1
PASS: gtk transformed button click=2
== backend x11 ==
PASS: x11 backend marker: native: EGL/GLES2 window backend
PASS: x11 transformed button click=1
PASS: x11 transformed button click=2
== backend cairo ==
PASS: cairo backend marker: native: Cairo window backend
PASS: cairo transformed button click=1
PASS: cairo transformed button click=2
gtk=PASS
x11=PASS
cairo=PASS
transform-linux-smoke PASS
```

像素坐标包含布局根默认的 `(24,24)` 内边距；脚本用颜色容差而不是逐字节
相等来吸收 Cairo/GL 的抗锯齿差异。原始 stdout/stderr、采样和窗口 PNG
保存在 `build-linux/smoke/transform/{gtk,x11,cairo}/`；CI 对应证据在
`test-results/linux-runtime/transform/`。

实现上，`native/transform.h` 复用 core hit 测试的 1e6 定点 affine 和同一
cosine 表；`native/gl.c` 为每个窗口维护 CTM 栈，在入队时记录 shape/text/image
的 affine，绘制实心图元与文字/图片 quad 时统一变换；`native/shim.c` 的
Cairo 路径使用 `cairo_save` + `cairo_transform`，并让 snapshot 始终走
Cairo。`nu_transform_supported()` 在 Linux 返回 1，因此 native 事件路径
会把真实点击转换到节点局部坐标后命中变换后的按钮。

限制：GL 的旋转 clip 当前是变换后保守 AABB，不是精确的旋转矩形；
GL 文本仍按原始字号生成 Pango 纹理，再由变换后的 quad 缩放/旋转采样，
放大时可能模糊且不会重新 shaping/hinting。Cairo 文本直接走 CTM，hinting
与未变换文本可能不同。这里验证的是 translate/rotate/uniform scale 的组合，
不是任意矩阵、skew、3D 或跨后端逐像素 parity。

### 4.8 物理 Wayland seat 与第二读屏器探针（2026-12-12）

这一节记录的是真实 blocker，不是 PASS：

- **物理 Wayland/DRM**：Weston 13 的 `--backend=drm` 在
  `fatal: failed to create compositor backend` 处退出；libseat 同时报告
  `seatd.sock` 缺失、logind 无 active session，`/dev/input/event1` 和
  `/dev/dri/card0` 均 `Permission denied`。当前 uid=1000 不在
  `video`/`input` 组，登录 session 为 `tty1` 且 `Active=no`，没有可转交的
  active DRM/seat。原始日志、环境与复现命令见
  [`linux-physical-wayland-20261212/`](evidence/linux-physical-wayland-20261212/README.md)。
  因此物理 Wayland seat、物理键盘注入、真实桌面 Wayland session 和多显示器
  仍未验证；Weston 嵌套 X11 backend 与 `xdotool` 只覆盖 Wayland 客户端
  AT-SPI 路径和 X11/XTest，不是物理 seat 证据。
- **第二读屏器**：本机只有 Orca 46.1；`accerciser`、`fenrir`、`brltty`、
  `emacspeak` 均未安装，且当前 uid 没有 `sudo` 权限安装。Orca 的真实
  counter/form/overlay/widgets 语音证据仍然有效，但不能外推到其他读屏器。
  availability/blocker 和补齐条件见
  [`linux-screen-readers-20261212/`](evidence/linux-screen-readers-20261212/README.md)。

这两项都需要在具备 active logind seat、`video`/`input` 权限或 root/seatd、
以及可安装第二个 GUI AT-SPI 消费者的物理桌面或 CI 镜像中重跑，才能转为
运行时证据。

## 5. 后端状态

| 后端 | 本轮构建 | 本轮运行时 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（GTK3 + GtkGLArea） | 是 | Xvfb/X11 通过；Weston Wayland 通过 | 已验证窗口 resize、expose 重绘、Wayland display 路由和 framebuffer |
| `naxui.headless` | 是 | 通过 | 输出节点树和布局盒 |
| `naxui.gpu` | 是 | 通过 | EGL/GLES2 pbuffer + PNG |
| `naxui.web` | 是 | HTTP + Chromium smoke 通过 | 本地 CDP smoke；Playwright 三引擎 E2E 在 `.github/workflows/web.yml` |
| `naxui.webview` | 是 | Xvfb/X11 与 Weston Wayland 均通过旧 carrier；typed IPC/navigation 仅共享编译 | 真实 WebKitGTK 页面、JS eval、双向消息、非空截图；新增 typed GUI smoke 未在 Linux 主机运行 |
| Native IME commit/preedit | 是 | GTK signal + 真实 IBus/libpinyin 与 Fcitx5/libpinyin 通过 | forced signal smoke 与真实 engine smoke 分开记录；Fcitx5 本地解包通过，系统安装未验证 |
| Native a11y / AT-SPI | 是 | X11 property + AT-SPI tree/action 与 caret/selection 多选区写侧通过；Weston Wayland AT-SPI tree/action/focus/AtkText 通过；Xvfb/Openbox 中真实 Orca 语音捕获 | 真实 ATK bridge + Orca 46.1/speech-dispatcher；2026-12-12 counter/form/overlay/widgets 均 `status=pass`，Space/多选、隐藏 dialog/Popover、toast、widgets role/focus 和 combobox notification 已通过；`addSelection` 多选区、重叠合并和按索引删除已由真实 pyatspi 验证；Wayland AT-SPI 见 4.5.3，Fcitx5 仅本地解包环境通过，详见 [`a11y-audit.md`](a11y-audit.md) |
| Native 事件传播 | 是 | GTK3+GtkGLArea 与 X11/EGL 真实点击通过 | `tests/smoke/event_linux_smoke.sh` 使用 `xdotool` 验证 capture → target → bubble、capture `stop()` 阻断 target/bubble；证据在 [`docs/evidence/linux-event-propagation-20261212/`](evidence/linux-event-propagation-20261212/README.md) |
| Native color emoji | 是 | Xvfb + 本地解包 Noto Color Emoji 像素检查通过 | `state=color`、简单 😀 黄色连通域；空 fontconfig 对照 `state=monochrome`；ZWJ family 受该字体灰度占位限制 |
| Native transform | 是 | Xvfb 中 GTK3+GL、X11/EGL、Cairo 均通过 | `tests/smoke/transform_linux_smoke.sh` 校验像素和两次真实点击；旋转 clip 为保守 AABB，GL 文本为纹理仿射 |
| 硬件 GPU / DRM Wayland | 探针可用 | 本机受阻 | `card0=bochs-drm`、无 `renderD*`、无 seat、renderer=llvmpipe；不声称硬件证据 |
| portable ABI | 是 | 启动输出 scaffold | 不是窗口后端 |
| macOS（独立验证） | 见 `docs/macos-bringup.md` | 已在 macOS 26.3 arm64 验证 Cocoa + CoreGraphics 窗口、截图、点击/键盘、resize 和 WKWebView 载体 | 非本轮 Linux 结果 |
| Windows（独立验证） | 见 `docs/windows-bringup.md` | 已在 Windows 11 主机验证 Win32 + GDI 窗口、截图和输入 | 非本轮 Linux 结果 |

## 6. 已知限制与交接

- Wayland 只验证了 Weston 13 的嵌套 X11 backend + pixman 软件渲染；GPU 探针
  记录到 `bochs-drm` 虚拟 DRM、无 render node、无 seat 和 llvmpipe，因此没有
  硬件 DRM/GPU compositor、桌面 Wayland session 或多显示器/输入设备证据。
- 本文只验证 Linux GTK3 + WebKitGTK 4.1 的 WebView 运行时；Windows
  WebView2 见 `docs/windows-bringup.md`，macOS WKWebView 见
  `docs/macos-bringup.md` 第 8 节。
- `gtk_ime_a11y_smoke.sh` 的 marked text 由 test hook 强制；真实
  IBus/libpinyin 证据在 4.4，但仍跑在 Xvfb 模拟 seat 上，系统级 Fcitx5 和物理键盘/
  桌面 session 未验证。
- AT-SPI 已能读取 frame/panel/status/entry/button、value 并调用 `click`
  action；4.5.1 记录 2026-12-08 的历史 partial 结果，4.5.2 的 2026-12-12
  复测已让 counter/form/overlay/widgets 全部 `status=pass`，包括
  Space/多选、隐藏 dialog/Popover、toast live region、widgets
  role/focus 和 combobox notification；`AtkText` 多选区写侧也已通过真实
  pyatspi。Wayland AT-SPI 树/action/focus/AtkText 已在 4.5.3 验证，剩余
  边界是系统级 Fcitx5、其他读屏器、物理 Wayland seat 和真实键盘注入；仍不能用
  共享 core、静态检查或 macOS public AX 冒充 Linux 证据。
- 硬件 Wayland/GPU 没有本机证据；4.6 的 harness 是给 GPU 主机的可复现入口，
  只有 renderer 不含 llvmpipe/softpipe 且来自真实 render node 时才报告
  `status=hardware`。
- UI 测试依赖固定 Nax 工具链和无显示路径；本地浏览器 CDP smoke 需要
  Chromium，CI 使用 pinned Playwright 浏览器。
- Nax 编译器对单个测试闭包有 255 个 SSA 变量上限，因此测试拆成
  `tests/tests.n` 和 `tests/alignment/alignment.n` 两个文件运行。
- Linux CI 工作流定义在 `.github/workflows/linux.yml`，已加入 WebView、
  GTK IME/a11y、真实 IBus/libpinyin、AT-SPI、Wayland AT-SPI、GPU 主机探针
  和 Weston Wayland smoke，并上传 `test-results/linux-runtime` 证据；CI 的
  最终状态以对应 PR check 为准。
- Playwright Chromium/Firefox/WebKit 浏览器 E2E 由独立的
  `.github/workflows/web.yml` 运行，不能与本文的 GTK/WebKitGTK 结果混为一谈。

## 7. Linux desktop services (2026-12-07)

This addendum records the Linux disposition for `naxui.desktop`. The Linux CI
compiles the GTK/X11 shim and checks the resulting desktop ELF and blocker
strings, but does not run the new interactive dialogs or a physical global
shortcut. The existing Linux runtime evidence above remains the source for GTK
window, IME, WebView and AT-SPI behavior; it does not become desktop-services
evidence by association.

### 7.1 Implementation boundary

`native/shim.c` implements the same `nu_desktop_*` ABI with the following
dispositions:

- Menus are explicitly unsupported. `nu_desktop_supported(MENU)` returns `0`,
  `nu_desktop_set_menu` and `nu_desktop_popup_context_menu` return `0`, and
  the blocker says that this GTK shim does not implement a native menu bar or
  context menu. There is no fake GTK menu or console fallback.
- `open_file` and `save_file` use GTK3
  `GtkFileChooserDialog` (`GTK_FILE_CHOOSER_ACTION_OPEN/SAVE`) when the GTK
  window path is active. They are single-selection dialogs, set an extension
  filter, and treat `GTK_RESPONSE_CANCEL` (`-6`) as no selection and
  `GTK_RESPONSE_ACCEPT` (`-3`) as the chosen path.
- `message` uses `GtkMessageDialog` with the caller's button labels and
  returns the 0-based button index. If the GTK3 window backend is not active,
  `dialog_supported` is false and the API returns an explicit blocker.
- Notifications are explicitly unsupported. The blocker names the missing
  `org.freedesktop.Notifications` D-Bus client and portal/permission
  integration; no `notify-send` or console substitute is used.
- Global shortcuts use X11 `XGrabKey`/`XUngrabKey` on the root window when an
  X11 display is available, including NumLock/CapsLock variants. On Wayland
  `hotkey_supported` is false and the blocker requires an XDG Desktop Portal
  GlobalShortcuts implementation because `XGrabKey` is X11-only.

### 7.2 Build and CI evidence

Reproduction command:

```bash
./scripts/build-native.sh examples/desktop/desktop.n desktop
```

The Linux workflow builds `desktop`, requires it to be an ELF 64-bit
executable, and asserts the explicit GTK menu blocker and Wayland
`XDG Desktop Portal` shortcut blocker in the binary. It does not launch a
window, open a GTK file chooser, show a message dialog, call
`XGrabKey`, or inject a global key event. Those remain implementation/build
status, not Linux runtime proof.

### 7.3 Honest limits

- Linux menus and notifications are unsupported by design; the APIs fail
  closed with the blockers above.
- GTK file/message dialogs and X11 global shortcuts are implemented but have
  no new interactive runtime evidence in this PR. The desktop model tests and
  CI marker checks cannot prove a visible GTK dialog or a physical hotkey.
- Wayland global shortcuts remain blocked until an XDG Desktop Portal
  GlobalShortcuts client is implemented; X11 `XGrabKey` must not be presented
  as a Wayland solution.
- The GTK3 + `GtkGLArea` runtime creates real windows `0..15` with independent
  GL surfaces, command queues, texture caches, VBO/program state and event
  routing. The X11/EGL and Cairo fallbacks remain single-window at id 0 and
  fail closed for id > 0 with an explicit backend diagnostic. Tray, deep
  links, recent documents and start-at-login remain fail-closed in this
  backend; see sections 8 and 9 for the runtime evidence and exact blockers.

## 8. Linux multi-window status (2026-12-12)

This addendum records the Linux disposition for `naxui.native` multi-window.
The working tree is based on `main` at `0fa6e7e`. The public Nax API is
`window_spec_t` + `run_windows`/`run_all`, `close_window(id)`,
`focus_window(id)`, `window_count()`, `window_exists/title/width/height(id)` and
`quit()`; ids are input indices in `[0,15]`, and `native.run` remains the id-0
compatibility wrapper.

### 8.1 Implementation boundary

`native/shim.c` owns `g_windows[16]`, one GTK window/`GtkGLArea`/IM context per
id. GTK signal `user_data` encodes `id + 1`, so a NULL user_data never
implicitly selects window 0. `native/gl.c` mirrors that with per-window GLES
surfaces, contexts, command queues, texture caches, VBOs and programs behind
`ng_select_window(id)`. Context-not-ready draws retain their queue and retry
on the next frame instead of poisoning the GL state.

`nu_window_open` accepts ids `0..15` on GTK + GL. `nu_window_close` destroys
only the selected window and the process exits after the last window closes.
The X11/EGL and Cairo fallbacks remain single-window and print an exact
backend diagnostic for id > 0; `native/portable.c` mirrors the ABI with a
no-window-backend diagnostic.

### 8.2 Build, tests, and CI evidence

`scripts/build-native.sh` now links
`examples/multiwindow/multiwindow.n` into `build-linux/multiwindow` (override
with `NAXUI_LINUX_MULTIWINDOW_OUTPUT`) in addition to the selected primary
source. The Linux workflow requires that output to be an ELF 64-bit executable
and checks the positive `Linux GTK multi-window enabled for window id` marker.
The Nax suite `tests/multiwindow/multiwindow.n` is wired into
`scripts/test-nax.sh` and `scripts/test-nax-macos.sh`; its pure model passes
**7/7**.

`tests/smoke/multiwindow_linux_smoke.sh` adds real Xvfb evidence without
Openbox or xdotool. It creates two 420x520 GTK windows, moves them to separate
positions, captures both framebuffers, sends `WM_DELETE_WINDOW` to A,
re-captures B with identical pixel distribution, closes B and requires process
exit 0 with no GL/GTK/`BadWindow` error. The Linux workflow runs this smoke in
`test-results/linux-runtime/multiwindow/`.

## 9. Linux desktop shell services (2026-12-08)

### 9.1 API and fail-closed contract

The Nax API is shared with macOS/Windows: `tray_supported()`/`tray_blocker()`,
`set_tray([menu_item_t])`/`clear_tray()`/`tray_active()`,
`tray_show_window(id)`/`tray_hide_window(id)`/`tray_focus_window(id)`/
`tray_quit()`, `deep_link_supported()`/`deep_link_blocker()`/
`take_deep_link()`/`on_deep_link(...)`, `recent_documents_supported()`/
`recent_documents_blocker()`/`note_recent_document(path)`/
`recent_documents()`/`clear_recent_documents()`, and
`start_at_login_supported()`/`start_at_login_blocker()`/
`start_at_login_enabled()`/`set_start_at_login(bool)`.

`native/shim.c` returns `supported = 0` for all four services. Every mutation
returns failure and every support query exposes one exact blocker:

- Tray: `Linux tray requires a GTK/AppIndicator bridge
  (libayatana-appindicator3); this GTK/X11 shim has no status-icon
  implementation, so tray requests fail closed`
- Deep links: `Linux URL deep links require a desktop entry with
  MimeType=x-scheme-handler/naxui, a registered default handler, and a
  running-instance handoff; this shim has no such packaging or IPC path`
- Recent documents: `Linux recent documents require a GtkRecentManager bridge
  to the real GTK recent-files store; this shim does not expose or persist
  that store`
- Start-at-login: `Linux start-at-login requires a tested XDG autostart
  entry with a verified disable and cleanup path; this shim does not
  implement one`

The shim does not draw a fake status icon, does not keep a private Nax-only
recent list, does not parse a URL without an OS handler/handoff, and does not
write an autostart file. `native/portable.c` mirrors the same no-service
contract with portable-scaffold-specific blockers.

### 9.2 Build, tests, and CI evidence

The example is built with:

```bash
./scripts/build-native.sh examples/desktop_shell/desktop_shell.n \
  build-linux/desktop_shell
```

The Linux workflow requires `build-linux/desktop_shell` to be an ELF 64-bit
executable and checks the four exact blocker strings above with `strings`.
It also builds `examples/desktop/desktop.n` and checks the existing GTK menu
and Wayland shortcut blockers. The shared desktop-shell model suite
`tests/desktop_shell/desktop_shell.n` passes **7/7** through
`scripts/test-nax.sh`; it validates pure URL/tray/recent/start-at-login
semantics, not a Linux OS integration.

These checks prove compilation and fail-closed diagnostics only. CI does not
launch a GTK/AppIndicator tray, register or deliver a `naxui:` URL, write the
GTK recent-files store, or create/remove an XDG autostart entry. There is no
Linux interactive runtime evidence for these four services in this PR.

## 10. Linux native color emoji (2026-12-08)

This addendum records the Linux disposition for `naxui.native` color emoji.
The branch is based on `main` at `1154db70` and keeps the PR open. The check
runs a real GTK3 + `GtkGLArea` window under Xvfb with a locally unpacked Noto
Color Emoji font; it does not install a system font or synthesize a colored
box.

### 10.1 Implementation boundary

`native/text.c` loads `libfontconfig.so.1` with `dlopen` and enumerates fonts
with `FcPatternAddBool("color", 1)` plus `FcFontList`. It does not use
`fc-list :color`; on fontconfig 2.15 that bare expression returns every font,
so the reproduction command uses `fc-list ':color=true' family file style`.

When a color font is found, the first family (preferring a name containing
`Emoji`) is appended to the existing Pango family list:
`Noto Sans CJK SC,<detected family>`. Pango keeps the normal layout/metrics,
and the GTK/GL window path still rasterizes each text run through Cairo into an
RGBA texture. There is no R8 atlas on this path, so no new color pipeline was
required. The public state is:

| State | Meaning |
| --- | --- |
| `color` | A fontconfig color font was selected and the 64 px 😀 offscreen Pango/Cairo probe found saturated pixels. |
| `fallback` | A color font was selected but the probe did not confirm saturated pixels; callers must not treat this as color. |
| `monochrome` | fontconfig found no color font; the platform may draw monochrome glyphs or tofu. |
| `unavailable` | Pango could not be loaded. |

`native.color_emoji_state()`, `native.color_emoji_font()` and
`native.color_emoji_font_path()` expose the state and the selected
family/fontconfig file. `examples/color_emoji/color_emoji.n` prints these
values before opening the window, and `native/text.c` logs the same state once
to stderr. Detection runs before the first text layout, so a later probe
failure cannot silently be reported as `color`.

### 10.2 Reproduction

From the checkout root:

```bash
./scripts/bootstrap-nax.sh
./tests/smoke/color_emoji_linux_smoke.sh
```

The smoke script builds `examples/color_emoji/color_emoji.n` into
`build-linux/color_emoji` (unless `NAXUI_SMOKE_SKIP_BUILD=1`), compiles the X11
helpers, and starts its own Xvfb (`900x700x24`). If fontconfig sees no color
font, it runs `apt-get download fonts-noto-color-emoji`, extracts the `.deb`
with `dpkg-deb -x` into a temporary directory, and writes a temporary
`fonts.conf` whose `<dir>` points only at the extracted font. It never installs
the package system-wide and removes the temporary download directory on exit.
If `FONTCONFIG_FILE` is set it is reused; a local
`/tmp/naxui-emoji-font/fonts.conf` left by an earlier run is also reused.

The script then:

1. starts the color-font app, waits for `native: color-emoji state=color`,
   `GTK3 + GtkGLArea`, `GL_VERSION=` and a non-empty framebuffer;
2. checks the window is `760x600`, captures it as PNG, and requires the
   dependency-free checker to find saturated/yellow pixels and at least three
   large yellow connected components;
3. starts a second app with an empty fontconfig (no fonts, private cache) and
   requires `native: color-emoji state=monochrome`.

The pixel check can also be run directly:

```bash
python3 tests/smoke/linux_color_emoji_pixels.py \
  build-linux/color-emoji-run/color-emoji.png
```

### 10.3 Actual output and evidence

Successful local run (Ubuntu 24.04, kernel `6.8.0-147-generic`, Xvfb `:262`,
Mesa llvmpipe, GL 4.5 Core / GLSL 4.50):

```text
PASS png=.../build-linux/color-emoji-run/color-emoji.png width=760 height=600 saturated=9050 yellow=1294 yellow_components=33 yellow_large=3 largest_yellow=713 largest_yellow_bbox=300,174,333,206
PASS screenshot=.../docs/screenshots/linux/linux-color-emoji.png
PASS session=.../docs/evidence/linux-color-emoji/session.txt
native: color-emoji state=color font="Noto Color Emoji" file="/tmp/naxui-emoji-font/root/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf"
native: color-emoji state=monochrome font="" file=""
```

The session file records `window=0x200003`, `geometry=760x600`,
`colors=1649 samples=114000`, `capture=... distinct=4468 bytes=51882`,
`GL_VERSION=4.5 (Core Profile) Mesa 25.2.8-0ubuntu0.24.04.4 GLSL=4.50`, and a
`font_list` containing Noto Color Emoji 2.047. The pixel checker found three
large yellow components (largest bbox `300,174,333,206`), which are the three
simple 😀 occurrences in the visible window. `saturated=9050` includes the
normal colored UI, so the yellow/component assertions are the
emoji-specific proof. Evidence paths:

- [`docs/screenshots/linux/linux-color-emoji.png`](screenshots/linux/linux-color-emoji.png)
- [`docs/evidence/linux-color-emoji/session.txt`](evidence/linux-color-emoji/session.txt)

### 10.4 Font-level limit and exact boundary

The proof uses simple 😀, not the ZWJ family. Noto Color Emoji 2.047 maps
U+1F468 ZWJ U+1F469 ZWJ U+1F467 ZWJ U+1F466 to `glyph02113`; that glyph's
CBDT bitmap is entirely grayscale (all opaque pixels have `r=g=b`, 27 unique
colors, 0 saturated pixels). The capture has no saturated pixels on the family
line while the simple emoji lines are yellow. This is a font-level placeholder,
not a Pango/Cairo/RGBA path failure; the `color` state only asserts that the
selected font and Pango/Cairo path produce color for the probe. The smoke does
not claim ZWJ family color parity for this font version.

The Linux CI runs the same smoke and uploads `test-results/linux-color-emoji/`.
The Ubuntu 24.04 runner image already provides
`/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf`, so the recorded CI session
uses the system font (`fontconfig_file=<system default>`) and the same
color/monochrome checks. On a host without a system color font, the script
exercises the `apt-get download` plus local extraction path; that path was
verified separately on this host. The monochrome control also proves an
environment without a color font is reported explicitly instead of being
silently claimed as color.

## 11. Desktop application lifecycle disposition (2026-12-09)

This branch adds the shared Nax `.naxdoc` model, single-instance handoff ABI,
quit-cancel/relaunch ABI, and Dock/launcher-action ABI. `native/shim.c` exports
the full new `nu_desktop_*` surface so the Linux target links; lifecycle
services that require desktop integration remain fail-closed.

### 11.1 Build and static checks

`scripts/build-native.sh` now links
`build-linux/desktop_lifecycle` from
`examples/desktop_lifecycle/desktop_lifecycle.n` in addition to the native,
multiwindow, desktop, and desktop-shell examples. Linux CI checks that:

- the output is an ELF 64-bit executable;
- it contains the exact single-instance, relaunch, and launcher-action
  blockers;
- the shared document/handoff model tests pass through `scripts/test-nax.sh`.

This is compile/static evidence only. The Linux job does not launch a
file-associated GUI, register a default `.naxdoc` handler, create a desktop
entry `%f`/`%u` handoff, write a `GtkRecentManager` entry, or claim a
single-instance/relaunch runtime PASS.

### 11.2 Exact blockers

The new `nu_desktop_*` functions return `0` with these blockers:

- single instance: Linux handoff requires a packaged desktop entry with
  `%f`/`%u` file and URL arguments plus a running-instance XDG IPC path; this
  shim has neither packaging nor a handoff channel.
- relaunch: Linux relaunch requires a packaged desktop entry or stable
  executable identity and a verified detached wait-then-exec helper; this shim
  does not implement one.
- launcher actions: Linux launcher actions require a real desktop entry
  `Actions=` section and an XDG launcher backend; this shim does not install or
  verify one.

Recent documents remain blocked on a `GtkRecentManager` bridge; the shared
`documents_recent` API can be exercised with a configured backend in model
tests, but that is not a Linux system-store claim. The same applies to the
document format and dirty/quit state machine: they are real Nax code and are
covered by pure/model tests, while the GTK GUI lifecycle remains unverified.

### 11.3 Reproduction

```bash
./scripts/test-nax.sh
./scripts/build-native.sh
```

Expected CI accounting: the shared Nax suites include
`tests/desktop_lifecycle/desktop_lifecycle.n` **14/14**; Linux adds only the
ELF build and static blocker checks above. A real Linux GUI lifecycle run
remains future work and requires a desktop entry with file/URL associations,
default handler registration, a running-instance IPC/handoff path,
GtkRecentManager integration, and a verified relaunch helper.
