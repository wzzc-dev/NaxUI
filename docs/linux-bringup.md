# Linux bring-up 记录

本文记录 2026-12-04 在 Linux x86_64 上实际执行过的 NaxUI 验证。Windows、macOS、
Wayland、WebKitGTK 运行时和旧 X11 回退是否可用，不能从本文的 Linux 结果推断。

## 1. 固定工具链

| 项 | 值 |
| --- | --- |
| Nax tag | `weekly.2026.49` |
| Nax commit | `ec02d4607d78cb9099b9c92d40aa69c2ace251dc` |
| tarball | `https://codeload.github.com/naxlang/nax/tar.gz/refs/tags/weekly.2026.49` |
| tarball SHA-256 | `14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787` |
| 编译器位置 | `.toolchain/nax-src/build/nax` |
| 本地报告版本 | `nax v0.7.4 - release build 2026-12-04` |
| 仓库补丁 | `scripts/patches/nax-amd64-frame.patch` |

`scripts/bootstrap-nax.sh` 把 tarball 下载到 `.toolchain/`，先校验 SHA-256，
再解压、应用仓库内的 amd64 栈帧补丁、构建 runtime 和编译器。脚本不依赖
`master`，重复执行会复用已校验的缓存；设置 `NAX_TOOLCHAIN_DIR` 可以换位置，
设置 `NAX_BUILD_JOBS` 可以调整并行度。构建脚本默认使用
`.toolchain/nax-src`，也接受 `NAX_ROOT` 和 `NAX_BIN` 覆盖。

本轮在两个独立目录中各执行了一次完整 bootstrap：一次用于当前工作树，
一次用于 `repro_tmp/` 下的临时目录。两次都从已校验的 `weekly.2026.49`
tarball 解压、应用补丁并成功构建出 `nax v0.7.4`。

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
  build-essential cmake curl tar patch xvfb \
  libx11-dev libxcb1-dev libx11-xcb1 \
  libgtk-3-0t64 libcairo2 libgl1 libglx-mesa0 libgl1-mesa-dri \
  libegl1 libegl-mesa0 libgles2 \
  libpango-1.0-0 libpangocairo-1.0-0 fonts-noto-cjk
```

WebView 后端能在不安装 WebKit 开发头文件的情况下编译；要实际运行还需要
`libwebkit2gtk-4.1-0`。本地浏览器 CDP smoke 需要 Chromium；CI 的 Playwright
E2E 需要 Node 22 和 pinned Chromium/Firefox/WebKit，由独立的
`.github/workflows/web.yml` 安装。

本轮环境：Ubuntu 24.04、GCC 13.3.0、CMake 3.28.3、GTK 3.24.41、Mesa
25.2.8（llvmpipe）、Node 26.13.0。没有使用 `sudo` 构建仓库；显示相关测试
由 `xvfb-run -a` 创建临时 X server，未复用用户已有的 `:99` 显示。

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
./scripts/package-native.sh
```

原生窗口 smoke 必须在有显示的环境中运行；脚本内部用 `xvfb-run -a` 创建临时
显示，因此直接用下面的命令即可：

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
| `bash scripts/bootstrap-nax.sh` | Linux x86_64 | 重复 bootstrap 成功，生成 `nax v0.7.4` | 运行 |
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
| `bash scripts/build-headless.sh` | Linux x86_64 | headless 二进制构建成功 | 仅编译 |
| `./headless_report` | 无显示 | 输出 `column` 树和 `0 @ 0,0 178x134` 布局盒 | 运行 |
| `bash tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe | GTK3 + GtkGLArea；GL 4.5 Core / GLSL 4.50；480×620 → 560×360；resize 与 expose 后 framebuffer 均非空 | 运行（Xvfb） |
| `bash scripts/package-native.sh` | Linux x86_64 | 生成 tar.gz 和 SHA-256；`sha256sum -c` 通过 | 运行 |

原生 smoke 的关键输出：

```text
native: GTK3 + GtkGLArea window backend (<display>)
native: GL_VERSION=4.5 (Core Profile) Mesa 25.2.8-0ubuntu0.24.04.4 GLSL=4.50
native-smoke initial=480x620 colors=1826 samples=148800 width=480 height=620
native-smoke resized=560x360 colors=1718 samples=201600 width=560 height=360
native-smoke expose=colors=1943 samples=201600 width=560 height=360 (non-empty framebuffer)
```

`colors` 是 X11 截图采样后的近似颜色计数，不同 llvmpipe 运行之间会有小幅
波动；smoke 只要求它高于平坦背景阈值，并同时校验窗口尺寸。

## 5. 后端状态

| 后端 | 本轮构建 | 本轮运行时 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（GTK3 + GtkGLArea） | 是 | Xvfb/X11 通过 | 已验证窗口 resize 与 expose 重绘；Wayland 未在本轮复验 |
| `naxui.headless` | 是 | 通过 | 输出节点树和布局盒 |
| `naxui.gpu` | 是 | 通过 | EGL/GLES2 pbuffer + PNG |
| `naxui.web` | 是 | HTTP + Chromium smoke 通过 | 本地 CDP smoke；Playwright 三引擎 E2E 在 `.github/workflows/web.yml` |
| `naxui.webview` | 是 | 未运行 | 编译通过；WebKitGTK 运行时未在本轮做窗口 smoke |
| portable ABI | 是 | 启动输出 scaffold | 不是窗口后端 |
| macOS（独立验证） | 见 `docs/macos-bringup.md` | 已在 macOS 26.3 arm64 验证 Cocoa + CoreGraphics 窗口、截图、点击/键盘和 resize | 非本轮 Linux 结果 |
| Windows（独立验证） | 见 `docs/windows-bringup.md` | 已在 Windows 11 主机验证 Win32 + GDI 窗口、截图和输入 | 非本轮 Linux 结果 |

## 6. 已知限制与交接

- Wayland 仍未验证；macOS/Windows 的证据来自各自目标机的独立验证，不能从本机
  Linux 结果推断。
- WebView 本轮只验证了构建；Linux WebKitGTK 运行时需要单独 smoke。
- UI 测试依赖固定 Nax 工具链和无显示路径；本地浏览器 CDP smoke 需要
  Chromium，CI 使用 pinned Playwright 浏览器。
- Nax 编译器对单个测试闭包有 255 个 SSA 变量上限，因此测试拆成
  `tests/tests.n` 和 `tests/alignment/alignment.n` 两个文件运行。
- Linux CI 工作流定义在 `.github/workflows/linux.yml`，覆盖 pinned bootstrap、
  C shim 语法检查、测试、所有 Linux 构建、headless/GPU/Web HTTP smoke、
  Xvfb native smoke 和打包校验；Playwright Chromium/Firefox/WebKit 浏览器
  E2E 由独立的 `.github/workflows/web.yml` 运行。PR 上的实际运行状态以
  PR check 为准。
