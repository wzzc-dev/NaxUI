# NaxUI

NaxUI 是面向 [Nax](https://github.com/naxlang/nax) 的 GUI 框架。它不是一个把别的 UI 体系翻译成 Nax 的绑定层，而是从 Nax 的值语义、类型前置语法、`struct`/`union`/`interface`/泛型、`mod` 包结构和 C FFI 出发，重新设计一套写起来像 Nax 的界面 API。

当前版本 **0.2.6** 提供五种后端/适配器，另带一个不依赖 X11/Cairo 的 portable ABI 脚手架：

- `naxui.web`：把同一棵节点树序列化为 HTML，用 `std/http` 接收事件并重新渲染；适合快速原型、远程预览和浏览器审查。
- `naxui.native`：Linux 默认通过 GTK3 + `GtkGLArea` 打开窗口，X11 和 Wayland 共用同一套 GL 渲染（X11/Xvfb 与 Weston 嵌套 Wayland 已复验），GTK3 不可用时回退 X11 + EGL/GLES2，再回退 X11 + Cairo；Windows 使用 Win32 + D3D11/DXGI（GDI/DIB 回退）；macOS 使用 Cocoa + Metal present，并保留 CoreGraphics/CoreText 光栅与回退。各平台都可以离屏渲染 PNG，便于 CI/无头环境。
- `naxui.headless`：不创建 DOM、不打开窗口，直接输出节点树和布局盒，供测试、截图流水线或代码代理检查界面。
- `naxui.gpu`：EGL/GLES2 离屏渲染后端，矩形/线段走 GPU，文字用 Cairo 合成；没有 EGL 时自动回退 Cairo。
- `naxui.webview`：仓库内的原生 WebView 适配器，把 `web.html` 的页面装进原生窗口；Linux 使用 GTK3/WebKitGTK 4.1，Windows 使用 Win32/WebView2，macOS arm64 使用 Cocoa/WKWebView，不是另一个仓库。

框架本身是一个 Nax library package（checkout 根目录的 `package.toml`），示例放在同一个 package 的 `examples/` 下。

版本线保持在 **0.2.x**；原计划的 0.3.0 已按维护者要求拆入 0.2.5 / 0.2.6，日常迭代只递增 patch 版本。

0.2 参考 MyGo 的交互和布局能力，补上了四块：

- **flex 子集**：`grow`/`shrink`、`min_w`/`max_w`、`min_h`/`max_h`、`stretch`；Native 布局与 Web 内联 CSS 同步。
- **真实 Web 输入**：逐键 `input` 事件，服务端重渲染后恢复焦点与光标，不再只在 `change`/Enter 时提交。
- **Native 文本编辑**：输入框可点击/Tab 聚焦，支持 ASCII 输入、Backspace 与焦点框；仍是受控组件。
- **基础可访问性**：Web 输出 `aria-label`、`progressbar`/`separator` 角色和 `:focus-visible` 样式。

0.2.1 继续把差距补齐：

- **Native 文本编辑**：XIM/Xutf8LookupString 接收 IME 提交的 UTF-8 文本，支持选区（Shift+方向键、Ctrl+A、Shift+点击）、Home/End、Delete、鼠标点击定位光标和滚轮滚动。
- **高级布局**：`flex-basis`、row wrap、grid、滚动容器、裁剪与滚动命中测试；Native/Web 同步。
- **Native 无障碍语义树**：`node_t` 的 role/label/hint 生成 JSON，通过 X11 `_NAXUI_A11Y` 属性发布。
- **GPU 后端**：EGL + GLES2 离屏渲染，批量矩形/线段、scissor 裁剪、Cairo 文字合成与自动回退。
- **WebView 后端**：仓库内 `webview/shim.c`、`webview/win32.c`、`webview/macos.m` + `webview/webview.n`，Linux 使用 GTK3/WebKitGTK 4.1，Windows 使用 Win32 + WebView2，macOS arm64 使用 Cocoa + WKWebView。

0.2.2 完成上一轮列出的剩余限制中的五项：

- **Native 剪贴板**：Ctrl+C/X/V 接入 X11 `CLIPBOARD` 选择，服务 `TARGETS`/`UTF8_STRING` 请求，跨进程复制粘贴保持 UTF-8。
- **Native IME preedit**：XIM 使用 `XIMPreeditCallbacks` 在光标位置绘制预编辑文本、下划线和候选项定位点；XIM 不支持时自动回退 `XIMPreeditNothing`。
- **多行输入**：`ui.input_multiline` 与 `.rows(n)`，Native 支持 Enter 换行、上下方向键跨行移动和逐行选区，Web 输出 `<textarea>`。
- **WebView 双向消息**：页面用 `window.naxui.post()` 发给 native，native 用 `webview.post()` 触发页面 `naxui-message`；新增 `pump`/`poll`。
- **GPU 圆角**：矩形填充改为圆角三角扇，描边圆角用折线弧段，不再退回方角。

0.2.3 把 Native 主路径从 Cairo 切到 GPU：

- **Native GPU 窗口**：`native/gl.c` 复用 `gpu/shim.c` 的矩形/线段批处理，通过 `eglCreateWindowSurface` 直接画到 X11 窗口；EGL/GLES2 用 `dlopen` 加载，仍不需要开发头文件。
- **自动回退**：`NAXUI_NATIVE=cairo` 可强制走旧的 X11 + Cairo 路径；没有 `libEGL.so.1` / `libGLESv2.so.2` 时也会自动回退。
- **输入链路不变**：XIM/IME、剪贴板、选区、a11y 语义树仍由原 `native/shim.c` 处理，GPU 只替换绘制与 present。
- **文本合成**：第一版窗口 GPU 路径把 Cairo 文字渲染到透明 RGBA 纹理，再叠加到 GPU 图形上；真实字体度量与 glyph atlas 放到后续版本。

0.2.4 把 Native 窗口层切到 GTK3，并保留 Wayland 路径：

- **GTK3 + `GtkGLArea` 默认后端**：`native/shim.c` 用 `dlopen` 加载 GTK3/GDK，`native/gl.c` 以外部 GL context 模式接入 `GtkGLArea` 的 render 信号；桌面 GL 与 GLES2 分别加载 `libGL.so.1` / `libGLESv2.so.2`。
- **Wayland 与 X11 共用窗口路径**：同一份 GTK3 代码同时服务 X11 和 Wayland，`GtkIMContext` 负责输入法提交；2026-12-05 已在 Weston 13 嵌套 compositor 下复验 native 与 WebView 的 Wayland client 路径。
- **后端选择**：默认 `gtk`；`NAXUI_NATIVE=gtk` 强制 GTK，`gl`/`x11` 强制旧的 X11 + EGL 路径，`cairo` 强制 X11 + Cairo，GTK 初始化失败会自动回退 X11。
- **桌面 GL 兼容**：为 core profile 补齐 VAO、桌面着色器变体和延迟初始化，避免 `GtkGLArea` 下几何不可见。

0.2.5 把文本从“估算宽度”升级为真实字体度量：

- **Pango 度量注入**：`core` 增加可替换的 `text_measure_fn_t`；Native/GPU 在布局前通过 `nu_measure_text` 注入 Pango advance，Web/headless 继续使用确定性的估算值。
- **Pango 渲染**：`native/text.c` 通过 `dlopen` 加载 Pango/PangoCairo，Cairo 回退、GPU 文字合成和 IME preedit 都用同一套字体描述；缺少 Pango 时退回 Cairo toy API。
- **GL 字符串纹理缓存**：`native/gl.c` 不再每帧清空并上传整屏 RGBA 叠层，而是按文本/字号/颜色缓存小纹理，逐条带裁剪地绘制；重复文本只上传一次。
- **布局一致性**：`wrap_text`、`caret_for_x`、`x_for_caret` 与文本绘制共享同一度量，输入框光标和换行位置不再依赖 ASCII/CJK 经验系数。

0.2.6 接上原计划 0.3.0 的跨平台与打包范围，并把结论收在可验证的边界内：

- **后端描述符**：新增 `native/platform.c`，`native.backend_name()`/`native.backend_verified()` 让宿主在运行时报告编译目标和验证状态；Linux 返回 `linux-gtk3`/已验证，macOS 返回 `macos-cocoa-metal-coregraphics`/已验证，portable 返回 `portable-stub`/未验证。
- **portable ABI 脚手架**：新增 `native/portable.c`，在非 Linux 或无 X11/Cairo 环境保留全部 `nu_*` 符号，`nu_open`/`nu_snapshot_begin` 干净返回 `0`，不会因缺符号而链接失败；`scripts/build-portable.sh` 可用同一份示例构建出无窗口依赖的二进制。
- **Windows 后端**：新增 `native/win32.c`（Win32 + D3D11/DXGI flip-model 真实窗口，GDI/DIB 回退；resize、点击/键盘、IMM32 preedit、MSAA 与真实 UIAutomationCore fragment provider、PNG 快照），`native/platform.c` 在 Windows 返回当前活动的 `windows-d3d11`/`windows-d3d11-warp`/`windows-win32-gdi` 且 `nu_backend_runtime_verified()` 为 1；已在 Windows 11 主机完成窗口/截图/输入/IME/MSAA/UIA 真机验证（Invoke/Value、TextPattern/ITextRangeProvider、Toggle、RangeValue，以及 Invoke/Text/Selection/Structure/Name/Value/Toggle/Range 事件、逐节点 bounds），NVDA 2026.3 的无人值守文本框 name/value 播报未通过且脚本 fail-closed 记录 blocker，详见 `docs/windows-bringup.md` 第 6.4 节。
- **Windows Web/WebView2**：`scripts/build-web.ps1` 构建四个 Nax HTTP Web 目标，已通过 HTTP smoke 和已安装 Edge 的 Playwright E2E；`webview/win32.c` 使用 Evergreen WebView2 和 `WebView2Loader.dll` 创建 `NaxUIWebView2` 窗口，Session 1 已验证 `ExecuteScript` 和双向消息。CI 服务会话只覆盖构建、HTTP/Edge E2E 和 WebView2 probe。
- **macOS 后端**：`native/macos.m` 使用 Cocoa `NSWindow`/`NSView` + Metal `CAMetalLayer` present；CoreGraphics/CoreText 继续负责光栅和文本，并作为可强制回退。新增 `NSTextInputClient`/`NSTextInputContext` IME 和 `NSAccessibilityElement` 树桥接；`native/platform.c` 在 macOS 返回 `macos-cocoa-metal-coregraphics`；已在 macOS 26.3 arm64 主机完成 Metal 首帧、resize、IME、点击/键盘、Cocoa a11y、截图和 forced fallback 验证，详见 `docs/macos-bringup.md`。
- **macOS WebView 载体**：`webview/macos.m` 用 Cocoa `NSWindow` + `WKWebView` 实现共享 `webview_*` C ABI；已在 macOS 26.3 arm64 的真实 Aqua 会话验证真实窗口、`evaluateJavaScript`、page→native、native→page、窗口截图和干净退出。macOS CI 只覆盖 Objective-C 构建、WebKit 链接、arm64 Mach-O 和 marker，不声称 GUI 运行时证据。
- **Native 打包**：Linux/macOS 用 `scripts/package-native.sh` 生成 tar.gz，Windows 用 `scripts/package-native.ps1` 生成 zip；归档含 `naxui-native`、README、DESIGN、`package.toml` 和 `BUILD_INFO`，并在旁边写出 SHA-256 校验文件。macOS 默认做 ad-hoc `codesign`（明确记录 `ad-hoc (not notarized)`），配置 Developer ID 与公证凭据时才执行真实签名和 `notarytool --wait`；Windows 的 `signtool` 签名始终带 RFC 3161 时间戳。要求签名但身份/公证凭据不可用时打包失败且不产出归档，未配置时 `BUILD_INFO` 如实记录 ad-hoc 或 `skipped`。

## 快速开始

### 依赖

Native/GPU/WebView 的主线验证是 Linux x86_64；macOS native、macOS packaging
和 macOS WKWebView 载体另在 macOS 26.3 arm64 验证；Windows native、Web 与
WebView2 在 Windows 11 验证；Web 另在 macOS 26.3 arm64 上完成真实浏览器验证。
Ubuntu 24.04 上安装：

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

- Web 后端只依赖 Nax 标准库 `std/http`；Windows Web 目标用 `web/win32_entropy.c` 提供 pinned runtime 缺失的 `getentropy` 和 `fsync`；WebView 运行时 Linux 需要 `libwebkit2gtk-4.1-0`，Windows 需要 Evergreen WebView2 Runtime 和 `WebView2Loader.dll`，macOS 使用系统 WebKit framework。
- Native 默认使用 GTK3 + `GtkGLArea`，GTK3 不可用时回退 X11；X11 路径需要 `libX11`、`libxcb`、`libcairo`，GL 快照需要 `libEGL.so.1`、`libGLESv2.so.2`（Mesa）。
- Native 的 GTK3、Pango、EGL/GLES2 和 GPU 后端用 `dlopen` 加载，运行时不要求开发头文件；构建 shim 需要 `gcc`、`ar`。安装 `libgtk-3-dev`/`libatk1.0-dev` 时 `scripts/build-native.sh` 会额外编译 `native/atspi.c` 的真实 ATK bridge，缺少头文件仍可回退到无 AT-SPI 的 GTK `dlopen` 路径。
- WebView 后端在 Linux 需要 GTK3 与 WebKitGTK 4.1 运行库，已通过 Xvfb/X11 与 Weston 嵌套 Wayland 的真实窗口、JS eval、双向消息和非空截图 smoke；Windows 的 Session 1 真实窗口、`ExecuteScript`、双向消息和截图也已验证；macOS arm64 使用系统 WebKit framework，已在 macOS 26.3 真实 Aqua 窗口验证同一组能力。CI 只对 Linux/Windows 运行 fail-closed 的 runtime probe，对 macOS 只做构建和静态检查。
- 中文字体建议安装 Noto Sans CJK SC；浏览器自动化需要 Node 20+、
  `npm ci` 和 pinned Playwright 浏览器。
- portable 目标只依赖 libc/libm；native 打包额外需要 `tar`（Linux/macOS）或 PowerShell（Windows），以及 `sha256sum`/`shasum`。签名工具只在配置签名时使用。

### 构建固定版本的 Nax

在 checkout 根目录执行：

```bash
./scripts/bootstrap-nax.sh
.toolchain/nax-src/build/nax --version
```

脚本固定使用 Nax tag `weekly.2026.49`、commit `ec02d4607d78cb9099b9c92d40aa69c2ace251dc`，并校验 tarball SHA-256 后才解压和构建。编译器放在 `.toolchain/nax-src/build/nax`，这个目录已加入 `.gitignore`；构建脚本默认使用它，不需要再设置 `../nax-src`。需要换位置时设置 `NAX_TOOLCHAIN_DIR`，需要换已安装的编译器时设置 `NAX_ROOT`/`NAX_BIN`。

`-U_FORTIFY_SOURCE` 等必要的 CMake 参数已写入 bootstrap 脚本，调用者不需要手工复制。

### 运行 Web 计数器

```bash
./scripts/build-web.sh
./web_counter
# 打开 http://127.0.0.1:8080
```

`scripts/build-web.sh` 按宿主选择 pinned Nax 目标：Linux x86_64 使用原有
ELF 路径，macOS arm64 使用 Darwin runtime 和 `--target darwin_arm64`。
Windows 使用 `scripts/build-web.ps1 -Source <file> -Output build-win/web/<name>.exe`；
其他宿主会显式报错，不会假装构建成功。Windows 的 HTTP/Edge/WebView2 smoke
见 [`docs/windows-bringup.md`](docs/windows-bringup.md)。

Todo 示例使用 8081 端口：

```bash
./scripts/build-web.sh examples/todo/todo.n todo
./todo
# 打开 http://127.0.0.1:8081
```

两个示例都接受可选端口参数，便于本地并行运行：

```bash
./web_counter 8082
./todo 8083
```

每个浏览器首次访问会收到 `naxui_session` Cookie，示例通过
`web.serve_sessions` 为该会话创建独立的 counter/todo/输入/滚动状态。
页面同时内嵌该会话的 CSRF token，事件 POST 必须携带
`X-CSRF-Token`；`POST /event` 和 `POST /session/reset` 还拒绝跨源请求。
默认 HTTP 模式的 Cookie 不带 `Secure`。生产部署可改用
`web.serve_sessions_secure` / `web.serve_sessions_with_ttl_secure`，让
`naxui_session` 带 `Secure`。这些无认证入口只适合 demo；需要登录的应用
使用下一节的认证会话入口。Web 后端本身不提供 TLS，必须放在 HTTPS
反向代理后面。
旧入口 `web.serve(view, ...)` 仍保留，但所有客户端共享同一视图。

`scripts/build-web.sh` 的默认源文件是 `examples/web_counter/web_counter.n`，也可以传入源文件和输出路径构建其他 Web 示例。

### 浏览器 Web E2E

Playwright 套件会构建并启动真实 Nax HTTP 服务器，不读取静态 HTML：

```bash
npm ci
npx playwright install chromium firefox webkit
./scripts/test-web-e2e.sh
```

本项目固定使用 `@playwright/test 1.65.2`。CI 在 Ubuntu 上运行
Chromium、Firefox 和 WebKit 三套项目；测试失败于空白页、控制台错误、
页面异常、失败请求、HTTP 4xx/5xx 或交互状态不一致。三引擎各跑六个场景：
counter、todo、fixture、CSRF/同源/Secure Cookie 服务端边界、两个独立
Cookie 的会话隔离/重置/过期，以及 390×844 窄视口的布局、输入、滚动和
a11y 检查；认证套件另跑未登录拒绝、登录/登出、会话固定轮换、认证 CSRF、
reset、重启恢复、文件权限和 PBKDF2 校验。

### 认证、持久化与 HTTPS

认证入口使用磁盘上的用户与会话存储，密码为 PBKDF2-HMAC-SHA256
（120000 次迭代、16 字节 salt、32 字节 hash）。启动时数据目录必须是新目录
或已有受保护目录；首次空用户库可通过环境变量创建唯一用户：

```bash
mkdir -p /var/lib/naxui-web
chmod 700 /var/lib/naxui-web
NAXUI_WEB_BOOTSTRAP_USER=admin \
NAXUI_WEB_BOOTSTRAP_PASSWORD='replace-with-a-long-password' \
./your-authenticated-web-app 8080
```

应用代码使用
`web.serve_auth_sessions_secure(make_view, 8080, "App", "/var/lib/naxui-web")`
并把上游端口只绑定在 `127.0.0.1`。HTTPS 由仓库内置的 Node TLS
terminator 提供（Nax `std/http` 本身没有服务端 TLS）：

```bash
node scripts/web-tls-terminate.mjs \
  --cert /etc/naxui/fullchain.pem --key /etc/naxui/privkey.pem \
  --listen-host 0.0.0.0 --listen-port 8443 \
  --upstream-host 127.0.0.1 --upstream-port 8080 \
  --hsts-max-age 15552000
```

公网部署必须使用 CA 签发、覆盖实际 DNS 名的证书；`scripts/test-web-https.sh`
生成的 `127.0.0.1` 自签名证书只用于测试，`curl --cacert` 和 Chromium
`ignoreHTTPSErrors` 都不代表公共信任。认证 Cookie 为
`HttpOnly; SameSite=Lax; Secure`，登录、登出和 reset 都轮换 session ID 与
CSRF token；事件和 reset 同时要求认证、CSRF 和同源。CSRF 不是认证。

用户和会话分别原子写入 `users.tsv`、`sessions.tsv`，目录权限 `0700`、文件
`0600`；会话跨进程重启保留，但每个会话的 `ui.signal`/视图状态会重新创建。
存储没有文件锁，不能把同一个数据目录挂给多个进程；没有外部 IdP、MFA、
密码重置、限速或账户锁定。完整部署边界见
[`docs/web-bringup.md`](docs/web-bringup.md) 第 10 节。

HTTPS 自动化测试同时使用 curl 和 Chromium：

```bash
./scripts/test-web-https.sh
```

macOS 本机还可以直接驱动已安装的 Chrome/Edge：

```bash
NAXUI_REAL_CHROMIUM=1 ./scripts/test-web-e2e.sh \
  --project=chrome-real --project=edge-real
```

真实 Firefox 和 Safari 使用 WebDriver smoke：

```bash
brew install geckodriver
./scripts/test-web-real-browser.sh firefox
./scripts/test-web-real-browser.sh safari
```

Safari 需要当前登录用户的 Aqua 会话，并在 Safari Settings → Developer
中启用 “Allow Remote Automation”。Playwright WebKit 只能证明 WebKit
引擎行为，不能替代真实 Safari。完整版本、截图、命令和限制见
[`docs/web-bringup.md`](docs/web-bringup.md)。

Windows 上使用 `tests/smoke/web_browser_smoke.ps1` 驱动已安装的 Edge
（`edge-real`），真实浏览器证据见 [`docs/windows-bringup.md`](docs/windows-bringup.md)。

### 运行 Native 计数器

```bash
./scripts/build-native.sh
./native_counter
```

脚本会做四件事：

1. 用 `gcc -fPIC` 编译 `native/shim.c`、`native/gl.c`、`native/text.c` 和 `native/platform.c`；
2. 用 `ar` 打包成 `native/lib/libnaxui_native.a`；
3. 从宿主解析 `ld`、ELF interpreter、`libX11-xcb.so.1` 和 `libcairo.so.2`，再传给 Nax 自带链接器；不写死 `/usr/lib/x86_64-linux-gnu` 或 `/lib64`；
4. 启动时打印 `native: GTK3 + GtkGLArea window backend`；回退时打印 `native: EGL/GLES2 window backend` 或 `native: Cairo window backend`。

强制后端：

```bash
NAXUI_NATIVE=gtk ./native_counter
NAXUI_NATIVE=gl ./native_counter
NAXUI_NATIVE=cairo ./native_counter
```

Wayland 下不需要额外代码，GTK 会使用当前 `WAYLAND_DISPLAY`；没有 Wayland 时使用 `DISPLAY`。嵌套 Weston 的 client 路由可用 `./tests/smoke/wayland_smoke.sh` 复验。

没有显示器时不要用“编译通过”代替窗口验证。smoke 脚本内部用 `xvfb-run -a` 启动真实 X server，并检查窗口 resize、expose 和非空 framebuffer：

```bash
./tests/smoke/native_smoke.sh
```

### 运行 macOS 原生计数器

macOS arm64 使用 Xcode、CMake 和 Homebrew libuv：

```bash
brew install cmake libuv
./scripts/bootstrap-nax.sh
./scripts/test-nax-macos.sh
./scripts/build-native-macos.sh
./build-macos/run/native_counter
```

macOS 后端是 Cocoa + Metal present；CoreGraphics/CoreText 负责软件光栅并作为
fallback。`native.backend_name()` 返回 `macos-cocoa-metal-coregraphics`，
运行时可读取 `render=metal|coregraphics`、`present-frames` 和
`metal-frames`。无头快照、确定性协议和真实桌面 smoke：

```bash
mkdir -p build-macos/snapshot-run
(cd build-macos/snapshot-run && ../macos_snapshot)
mkdir -p build-macos/protocol-run
(cd build-macos/protocol-run && ../macos_protocols)
./tests/smoke/macos_smoke.sh
```

`macos_protocols` 是无 GUI 的确定性检查，覆盖 marked text/caret/commit/cancel、
Cocoa accessibility 树和 Metal 离屏读回。smoke 需要当前登录用户的 Aqua
会话；它先验证 Metal first-frame，再用 `CGWindowList` 找到真实窗口、用
`screencapture -l` 截图，并验证 resize、点击、IME、键盘、forced
CoreGraphics fallback 和关闭。需要 Screen Recording/Automation 权限；不能把
无头 PNG 当作窗口截图。Metal 设备/drawable 不可用时会明确回退，不会标记为
Metal。完整环境和证据见 [`docs/macos-bringup.md`](docs/macos-bringup.md)。

### 运行 portable 目标

```bash
./scripts/build-portable.sh
./native_counter_portable
# native: portable is a compile-time scaffold; no window backend on this host
```

portable 归档只包含 `native/portable.c` 与 `native/platform.c`，不链接 X11、Cairo、GTK 或 EGL。它用于确认 Nax 侧的 `nu_*` ABI 在没有桌面运行库的平台上仍可链接；它不是可用的窗口后端，`native.snapshot()` 也会返回 `false`。

### 运行 headless 快照

```bash
./scripts/build-headless.sh
./headless_report
# column
# ...
# 0 @ 0,0 178x134
```

headless 不创建 DOM 或窗口，输出节点树和布局盒，适合无显示器 CI 和界面检查。

### 运行 GPU 快照

```bash
./scripts/build-gpu.sh
./gpu_snapshot
# [NaxUI] EGL/GLES2 available
# [NaxUI] wrote ./naxui-gpu.png
```

GPU 快照使用 EGL/GLES2 pbuffer，文字由 Cairo 合成；没有 EGL 时回退 Cairo。Linux CI 会检查 PNG 非空。

### 打包 Native

```bash
# Linux / macOS
./scripts/package-native.sh
find dist -maxdepth 1 -type f -print
# naxui-native-0.2.6-linux-x86_64.tar.gz
# naxui-native-0.2.6-<platform>.tar.gz.sha256
# Linux:  (cd dist && sha256sum -c naxui-native-0.2.6-linux-x86_64.tar.gz.sha256)
# macOS:  (cd dist && shasum -a 256 -c naxui-native-0.2.6-macos-arm64.tar.gz.sha256)

# Windows PowerShell
pwsh -NoProfile -File scripts/package-native.ps1
```

归档顶层目录内的 `naxui-native`（Windows 为 `naxui-native.exe`）是 native
计数器；`BUILD_INFO` 记录 `version`、`platform`、`backend` 和实际
`signing` 状态。Linux 不做 native code signing；macOS 默认 ad-hoc，只有显式
提供 Developer ID/公证凭据才会记录 Developer ID 和 notary 接受状态；Windows
只有 `signtool`、时间戳和校验全部成功才记录 `signed`。签名变量、fail-closed
规则、CI secrets、校验命令和限制见 [`docs/packaging.md`](docs/packaging.md)。
安装器、自动更新仍未实现。

### 运行 WebView 示例

Linux 需要 GTK3/WebKitGTK 4.1 和图形会话，CI/无头环境可用 Xvfb：

```bash
./scripts/build-webview.sh
xvfb-run -a ./webview_demo
```

macOS arm64 先构建固定 Nax，再链接系统 `Cocoa`/`WebKit` framework：

```bash
./scripts/bootstrap-nax.sh
./scripts/build-webview.sh
./webview_demo
# 需要当前登录用户的 Aqua 会话
```

双向消息桥示例：

```bash
./scripts/build-webview.sh examples/webview_bridge/webview_bridge.n ./webview_bridge
xvfb-run -a ./webview_bridge   # Linux
./webview_bridge               # macOS Aqua
# [bridge] page -> native: hello from page
# [bridge] page ack: ack:native -> page
```

Linux 的 WebView 运行时和双向消息用下面的 smoke 复验；它会在真实
WebKitGTK 窗口中加载 HTML、执行 JS，并分别检查 page→native 与 native→page：

```bash
./tests/smoke/webview_smoke.sh
```

macOS 使用真实 WKWebView 窗口 smoke；`-Require` 会在缺 GUI 或截图权限时
失败而不是静默跳过，并验证非空首屏、`last_eval=42`、双向消息、窗口可见、
`screencapture -l` 的真实窗口 PNG 和干净退出：

```bash
./tests/smoke/webview_smoke_macos.sh -Require
```

Windows 上使用 `tests/smoke/webview_smoke.ps1`；Session 1 真实窗口、
Evergreen WebView2 Runtime 和 `WebView2Loader.dll` 前置条件见
[`docs/windows-bringup.md`](docs/windows-bringup.md) 第 12 节。

### 测试

```bash
./scripts/test-nax.sh
```

脚本依次运行 `tests/tests.n` 和 `tests/alignment/alignment.n`。本轮结果分别是 **41/41** 和 **9/9**，没有把未执行的测试计入。测试拆成两个文件，是因为 pinned Nax 对单个测试闭包有 255 个 SSA 变量上限。

测试覆盖 signal、节点树、事件分发、布局、命中测试、canvas、HTML 序列化、文本换行/度量、flex、grid、滚动、UTF-8 光标、可访问性、多行输入、`pad_xy`、parent/child 对齐、文本对齐、按钮几何、Web scroll listener 和编辑光标 padding。

完整的 Linux 证据、后端矩阵和已知限制见 [`docs/linux-bringup.md`](docs/linux-bringup.md)；
真实浏览器矩阵和 Web 交接见 [`docs/web-bringup.md`](docs/web-bringup.md)。

## 一分钟看懂 API

```nax
mod counter

import fmt
import naxui.core as ui
import naxui.web

fn make_view(ref<ui.signal_t<int>> count):fn():ui.node_t {
    return fn():ui.node_t {
        return ui.column().pad(28).gap(16).fill().with_children([
            ui.heading('NaxUI · Counter'),
            ui.text(fmt.sprintf('%d', count.get())).font(56).bold().center(),
            ui.row().gap(10).center().with_children([
                ui.button('−1').on_click(fn() {
                    count.set(count.get() - 1)
                }),
                ui.primary_button('+1').on_click(fn() {
                    count.set(count.get() + 1)
                }),
                ui.button('Reset').on_click(fn() {
                    count.set(0)
                }),
            ]),
            ui.progress(count.get() % 100),
        ])
    }
}

fn make_session():fn():ui.node_t {
    var count = ui.signal<int>(0)
    return make_view(count)
}

fn main() {
    web.serve_sessions(make_session, 8080, 'NaxUI Counter')
}
```

`make_session()` 返回一个绑定了本会话 signal 的 view 闭包；上面的示例
完整工厂见 `examples/web_counter/web_counter.n`。

几个刻意贴合 Nax 的点：

- `ui.column().pad(28).gap(16).fill()` 是值链：每个修饰符返回新的 `node_t`，没有 builder 对象，也没有 `this`/`self` 生命周期。
- `with_children([...])` 接收真正的 `[node_t]` 数组，类型前置的数组语法直接参与 UI 描述。
- 事件处理器是 `fn() { ... }`、`fn(string) { ... }`、`fn(bool) { ... }` 闭包，直接捕获 Nax 的 `ref<signal_t<T>>`。
- `signal<T>` 是泛型 struct，创建方式是 `signal<int>(0)`，`get`/`set`/`update` 都是泛型方法。
- 没有宏、没有 JSX、没有隐藏的运行时反射；所有 UI 都是普通 Nax 声明。

## API

### 节点工厂

| 工厂 | 说明 |
| --- | --- |
| `ui.column()` | 纵向容器 |
| `ui.row()` | 横向容器 |
| `ui.grid(n)` | 固定 `n` 列的网格容器 |
| `ui.card()` | 带内边距、圆角、边框和白色底的面板 |
| `ui.text(s)` / `ui.heading(s)` / `ui.muted_text(s)` | 文本、标题、弱化说明 |
| `ui.button(label)` / `ui.primary_button(label)` | 次要/主要按钮 |
| `ui.input(placeholder)` / `ui.input_value(placeholder, value)` | 文本输入框；带初值/受控值时用 `input_value`（Web 逐键，Native 支持 IME、选区和光标定位） |
| `ui.input_multiline(placeholder, value, rows)` | 多行输入框；Native 支持 Enter、上下方向键和逐行选区，Web 渲染为 `<textarea>` |
| `ui.checkbox(label, checked)` | 复选框 |
| `ui.divider()` | 水平分隔线 |
| `ui.spacer(h)` | 固定高度占位 |
| `ui.progress(percent)` | 进度条 |

### 链式修饰符

| 修饰符 | 作用 |
| --- | --- |
| `.pad(n)` / `.pad_xy(x, y)` | 统一内边距 / 水平 `x`、垂直 `y` 分别设置 |
| `.gap(n)` | 子节点间距 |
| `.w(n)` / `.h(n)` / `.size(w, h)` | 固定尺寸 |
| `.fill()` | 在父容器内容宽度内撑满 |
| `.grow(n)` / `.shrink(n)` | flex 主轴增长/收缩权重 |
| `.basis(n)` | flex 主轴初始尺寸（`flex-basis`） |
| `.min_w(n)` / `.min_h(n)` / `.max_w(n)` / `.max_h(n)` | 尺寸约束 |
| `.stretch()` | 在交叉轴撑满父内容 |
| `.wrap()` | row 子节点超出时换行 |
| `.cols(n)` | 设置 grid 列数 |
| `.scroll()` | 把容器变成纵向滚动视口 |
| `.scroll_to(n)` | 设置滚动偏移，便于受控滚动 |
| `.bg(color)` / `.fg(color)` | 背景/前景色 |
| `.font(n)` / `.bold()` | 字号/粗体 |
| `.radius(n)` / `.border(color, width)` | 圆角/边框 |
| `.rows(n)` | 多行输入的行数（最小 2） |
| `.align(ui.align_t.CENTER)` / `.center()` | 设置容器交叉轴默认；作为子节点时显式覆盖父默认；文本节点同时对齐行内文字 |
| `.with_children([...])` / `.add(node)` | 设置/追加子节点 |
| `.set_checked(bool)` / `.set_disabled(bool)` | 状态 |
| `.set_text(s)` | 设置输入框/文本节点的内容（配合受控输入） |
| `.named(s)` | 给节点一个可读 key，便于 headless 调试 |
| `.role(s)` / `.label(s)` / `.hint(s)` | 设置无障碍角色、标签和提示 |
| `.on_click(fn() { ... })` | 点击 |
| `.on_input(fn(string) { ... })` | 输入 |
| `.on_change(fn(bool) { ... })` | 复选框状态变化 |
| `.on_scroll(fn(int) { ... })` | 容器滚动，参数为像素增量 |

颜色使用 `ui.rgb(r, g, b)`、`ui.rgba(r, g, b, a)`、`ui.gray(v)`，也可以 `ui.primary_color()`、`ui.ink()`、`ui.muted()` 等语义色。

### Signal

```nax
var name = ui.signal<string>('')
name.set('Nax')
name.update(fn(string s):string {
    return s + '!'
})
name.subscribe(fn() {
    println('changed:', name.get())
})
```

`signal_t<T>` 只有 `value` 和 `subscribers` 两个字段。订阅回调是普通闭包；NaxUI 的默认渲染模型是“事件后重新执行视图函数”，signal 负责状态和自定义通知，不强制依赖细粒度 diff。

### 事件

```nax
type event_t = union {
    click_ev_t click
    input_ev_t input
    change_ev_t change
    scroll_ev_t scroll
}
```

Web 的 `data-path="0.2.1"` 与 Native 的布局盒路径使用同一种以 `0` 为根的下标路径。`ui.dispatch(root, event)` 按路径递归找到节点并触发对应闭包；`ui.tap(root, path)` 是 Native 的语义化点击：复选框翻转，其余节点触发 click。

### 受控输入

`input_value` 让输入框的显示值来自 signal，这样 Native 逐键编辑和 Web 重渲染都不会丢字：

```nax
var name = ui.signal<string>('')
var field = ui.input_value('你的名字', name.get()).on_input(fn(string value) {
    name.set(value)
})
```

### 后端

```nax
import naxui.web
web.serve_sessions(make_session, 8080, 'Title')
web.serve_sessions_secure(make_session, 8443, 'Title')  // HTTPS 反向代理后
web.serve(view, 8080, 'Single shared view')  // 兼容旧代码
```

```nax
import naxui.native as native
native.run('Title', 480, 560, view)      // GTK3 + GtkGLArea（X11/Wayland）+ Pango 度量
native.snapshot(view(), 480, 560, 'x.png') // 无头 PNG
println(native.backend_name())            // linux-gtk3
println(native.backend_verified())        // true
```

```nax
import naxui.headless as headless
println(headless.tree(root))
println(headless.boxes(root, 720))
```

```nax
import naxui.gpu as gpu
gpu.snapshot(view(), 520, 380, 'gpu.png')   // EGL/GLES2，失败时回退 Cairo
```

```nax
import naxui.web.html as html
import naxui.webview as webview
var page = html.page('Title', view())
webview.run_html('Title', page, 560, 480)   // GTK3/WebKitGTK, WebView2 or WKWebView
```

需要双向消息时不要让 `run` 独占循环，改用 `pump` 推进 GTK 事件：

```nax
var w = webview.create('Bridge', 480, 360)
webview.set_html(w, '<script>window.naxui.post("hello")</script>')
var msg = ''
for msg.len() == 0 {
    webview.pump(w)
    msg = webview.poll(w)
}
webview.post(w, 'native -> page')   // 页面收到 naxui-message 事件
```

### Canvas 接口

核心绘制只依赖接口：

```nax
type canvas_t = interface {
    fn clear(int w, int h, color_t bg)
    fn rect(int x, int y, int w, int h, int radius, color_t c)
    fn stroke(int x, int y, int w, int h, int radius, int width, color_t c)
    fn line(int x1, int y1, int x2, int y2, int width, color_t c)
    fn text(int x, int y, string s, int size, bool bold, color_t c)
    fn push_clip(int x, int y, int w, int h)
    fn pop_clip()
}
```

`native`、`gpu` 里的 `surface_t:canvas_t` 把每个方法转发给 C shim；测试里的 `fake_canvas_t` 只统计调用次数。以后接 SVG、终端或图片后端，只需要实现这七个方法。

## 架构

```mermaid
flowchart TD
    View["视图函数 fn():node_t"] --> Tree["node_t 值树"]
    Tree --> Layout["layout: flex/grid/scroll + 文本换行"]
    Layout --> Boxes["box_t 布局盒（Pango/估算度量）"]
    Boxes --> Paint["core.paint(canvas_t)"]
    Paint --> Native["native.surface_t -> GTK3 + GtkGLArea（X11/Wayland）"]
    Paint --> GPU["gpu.surface_t -> EGL/GLES2 + Pango 文字"]
    Tree --> HTML["web.html -> HTML/CSS"]
    HTML --> HTTP["std/http: GET / + POST /event"]
    HTML --> WebView["webview -> GTK3/WebKitGTK (Linux) / Win32 WebView2 (Windows) / Cocoa WKWebView (macOS arm64)"]
    Boxes --> Headless["headless.tree / headless.boxes"]
    Event["click/input/change/scroll"] --> Dispatch["ui.dispatch / ui.tap"]
    Dispatch --> View
```

目录结构：

```text
NaxUI/
  package.toml
  naxui.n                  # 包根模块，版本信息
  core/
    core.n                 # 颜色、样式、节点、signal、事件
    layout.n               # measure/arrange、命中测试、布局盒
    paint.n                # canvas_t 接口 + 与后端无关的绘制
  web/
    web.n                  # std/http 服务与事件 POST
    html/
      html.n               # HTML/CSS 序列化、内联事件脚本
  native/
    native.n               # C FFI、canvas_t 实现、窗口循环、PNG 快照
    shim.c                 # GTK3 窗口/输入/IME/剪贴板/a11y + X11/Cairo 回退
    atspi.c                # `_NAXUI_A11Y` JSON → GTK/ATK accessible tree + actions
    gl.c                   # GtkGLArea/EGL 的 GL 渲染与呈现
    text.c                 # Pango 度量/渲染 + GL 字符串纹理
    macos.m                # Cocoa 窗口/事件 + Metal present + CoreGraphics 回退 + IME/a11y
    platform.c             # 编译期后端描述符（macOS 为 Metal+CoreGraphics 混合）
    platform.h             # nu_backend_name / nu_backend_runtime_verified
    portable.c             # 无窗口 portable ABI 脚手架
  gpu/
    gpu.n                  # EGL/GLES2 canvas_t 实现、PNG 快照
    shim.c                 # EGL/GLES2 + Cairo 文字合成 C shim
  webview/
    webview.n              # WebView 句柄 API
    shim.c                 # GTK3 + WebKitGTK 4.1 C shim
    win32.c                # Win32 + WebView2 C backend
    macos.m                # Cocoa NSWindow + WKWebView (ARC)
  headless/
    headless.n             # 无 DOM 后端
  examples/
    web_counter/            # Web 计数器
    todo/                   # Web todo（动态列表、增删、勾选）
    native_counter/         # Native 计数器 + PNG
    showcase/               # 全组件展示 + PNG
    gpu_snapshot/           # GPU PNG 快照
    webview_demo/           # WebKitGTK 窗口示例
    webview_bridge/         # JS ↔ native 双向消息
  scripts/
    bootstrap-nax.sh
    test-nax.sh
    build-native.sh
    build-headless.sh
    build-web.sh
    build-gpu.sh
    build-webview.sh
    build-portable.sh
    build-native-macos.sh
    build-portable-macos.sh
    build-headless-macos.sh
    test-nax-macos.sh
    test-web-e2e.sh
    test-web-real-browser.sh
    package-native.sh
    package-native.ps1
    lib.sh
  tests/
    tests.n
    alignment/alignment.n
    macos_snapshot/macos_snapshot.n
    macos_protocols/macos_protocols.n
    web_e2e/web_e2e.n
    web/e2e/web.spec.js
    smoke/
  docs/
    linux-bringup.md
    windows-bringup.md
    macos-bringup.md
    web-bringup.md
```

## 与 MyGo 的比较

| 维度 | MyGo | NaxUI 0.2.6 |
| --- | --- | --- |
| 视图模型 | 视图是应用状态的 Go 函数；原生 UI 通过 `ui.Column(c).Children(func(){...})` 命令式构造 | 视图是 `fn():node_t`；`node_t` 值链返回新树，子节点是真正的 `[node_t]` |
| 状态 | Go 闭包/字段 | `signal<T>` + 普通 Nax `struct` |
| 原生渲染 | Go 自绘 GPU，不依赖 WebView | GTK3 + `GtkGLArea` GPU 主路径（X11/Wayland），X11 EGL 与 Cairo 回退；Nax 负责布局和绘制指令 |
| Web 模式 | 系统 WebView 承载网页，Go 通过生成的 TS 客户端通信 | 同一棵节点树序列化为 HTML；HTTP Web 和仓库内 WebKitGTK WebView 两种承载方式 |
| 事件 | `Clicked()` 轮询式 API | `event_t` tagged union + `on_click`/`on_input`/`on_change` 闭包 |
| 交互/布局 | flexbox/grid、GPU 动画、原生 IME、无障碍 | flex 子集 + basis/wrap/grid/滚动、Native IME/preedit/剪贴板/多行、Native 无障碍语义树、Web `aria-*` |
| 交付 | 单文件 Go 二进制，带完整桌面 API | Nax library package + 示例；Linux/macOS tar.gz 与 Windows zip 打包脚本、SHA-256、macOS ad-hoc/Developer ID+公证钩子和 Windows 时间戳签名钩子可用，窗口/菜单/托盘和签名安装器仍在路线图 |

NaxUI 借用了 MyGo 最重要的判断：**视图就是状态的函数**。区别在于 Nax 的值语义让“构造一棵新树”非常自然，不需要在 builder 和回调之间来回切换；同时 Nax 的泛型/union/interface 足以把 signal、事件和后端抽象直接写进语言，而不是生成 TypeScript 或依赖反射。

## 与 NSGo 的比较

| 维度 | NSGo | NaxUI 0.2.6 |
| --- | --- | --- |
| 组件 | `func Root(cx *core.Scope) core.Node`，组件只运行一次 | 组件就是返回 `node_t` 的 Nax 函数；默认每次事件重新执行 |
| 更新 | signal 只更新读取它的部分，保留节点树 | 先做事件驱动的整树重建；signal 订阅为未来细粒度更新留接口 |
| 样式/布局 | flexbox、grid、CSS/Tailwind、主题、动画 | column/row/grid + grow/shrink/basis/wrap/min/max/stretch、滚动容器、文本换行；Web 端用内联 CSS |
| 平台 | 各平台原生控件，覆盖桌面/移动/手表/小程序 | 0.2.6 在 Linux 提供 GTK3 + GtkGLArea（X11/Xvfb 与 Weston 嵌套 Wayland 验证）+ GPU + Web + WebView + headless；Windows 提供 Win32 + D3D11/DXGI 真实窗口后端（GDI/DIB 回退）、Web 和 WebView2，并在 Windows 11 验证；macOS 提供 Cocoa + Metal present（CoreGraphics fallback）、NSTextInputClient IME、NSAccessibility 桥接和 Cocoa + WKWebView WebView 载体，并在 macOS 26.3 arm64 验证；macOS 全 GPU 文本仍未实现 |
| 测试 | `nsgotest` 模拟按键、输入、截图 | headless 树/布局检查 + `nax test` 单元测试 + Native PNG 快照 |
| 工具链 | `nsgo` CLI 创建、热更新、打包、DevTools | 0.2.6 提供 native/gpu/webview/portable 构建脚本、示例构建命令和 Linux/macOS/Windows native 打包 |

NSGo 的“组件只运行一次 + 细粒度 signal”在超大型界面上更省，但对编译器/运行时要求更高。NaxUI 选择先实现可验证的 immediate-mode 路径：事件后重新执行视图函数，布局和绘制都是纯值操作，GC 回收旧树；这在 Nax 的 `.n` 模式（带 GC、协程调度）下实现成本低、行为可预测。后续可以在 `node_t.path` 和 signal 订阅的基础上做按路径的局部重绘。

## 与 nature-webview / WebView 路线

`nature-webview` 证明了 Nax 可以通过 C FFI 驱动系统 WebView。参照 MyGo 的“WebView 属于框架本体”路线，NaxUI 从 0.2.2 起把适配器直接放在本仓库，而不是拆成另一个库：

- `webview/shim.c` 用 `dlopen` 加载 GTK3 与 WebKitGTK 4.1；`webview/win32.c` 通过 Evergreen WebView2 和 `WebView2Loader.dll` 创建 `NaxUIWebView2` 窗口；`webview/macos.m` 用 Cocoa `NSWindow` + `WKWebView` 创建真实 macOS 窗口；`webview/webview.n` 暴露 `create`/`set_html`/`navigate`/`eval`/`run`/`pump`/`poll`/`post`/`destroy`；
- `run_html` 把 `web.html` 的同一份序列化结果装进原生窗口，不需要 HTTP 往返；
- HTTP Web 后端继续保留，服务无头环境、远程预览和 CI；
- page→native 分别经 WebKitGTK `script-message-received`、WebView2 `WebMessageReceived` 和 WKWebView `WKScriptMessageHandler` 进入 native FIFO；native→page 统一调用页面 `window.naxui.receive()` 并触发 `naxui-message`；`pump`/`poll` 让宿主循环非阻塞取消息；

## 实现细节

### 布局

布局是两阶段递归：

1. `measure(node, avail)` 计算自然尺寸：Native/GPU 使用注入的 Pango advance 换行，Web/headless 使用确定性估算；按钮按文本 + 内边距，容器累加子节点和 `gap`；
2. `arrange(node, path, x, y, w, h)` 生成 `box_t` 树：column 从上到下、row 从左到右；主轴按 `grow`/`shrink` 权重分配剩余空间，再用 `min_*`/`max_*` 夹紧；交叉轴按 `align_t` 定位，`fill()`/`stretch()` 撑满父内容。

对齐的优先级是显式的：容器自己的 `.align()`/`.center()` 决定 `align-items` 默认值；子节点显式设置对齐时，作为 `align-self` 覆盖父默认；Native 的 `arrange_column`/`arrange_row`/wrap/grid 和 Web 的 `align-items`/`align-self`/`justify-items` 使用同一优先级。文本节点还会用显式对齐值决定行内文字位置，Native 绘制和 Web `text-align` 因此保持一致。

`padding` 分成 `padding_x`/`padding_y` 两轴；`.pad(n)` 同时设置两者，`.pad_xy(x, y)` 分别设置。编辑光标、文本绘制、布局和 Web CSS 都读取同一对字段，不再把 `y` 丢掉。

按钮的尺寸契约是 `text_width + padding_x * 2 + border_width * 2` 与 `line_height(font) + padding_y * 2 + border_width * 2`，Web 使用相同 `line-height:1.4`、`padding` 和边框宽度，不再使用半垂直 padding。Native GTK 的 `size-allocate` 会触发重新布局、命中测试和无障碍树发布；GL present 在 resize/expose 时重新设置 viewport 并重绘最后一帧，避免空帧。

0.2.1 在这套两阶段布局上补了 `basis`、row wrap、grid 和滚动容器：`basis` 作为主轴初始尺寸，wrap 按父内容宽度分行，grid 按固定列数计算单元尺寸，滚动容器用 `scroll_y` 偏移子节点并在 paint/hit-test 时裁剪。0.2.5 把 Native/GPU 的文本宽度切换为 Pango 真实 advance；0.2.6 保持 Web/headless 的 ASCII 0.55em、CJK 1em 估算值，因此纯逻辑测试保持确定，桌面端则按实际字体换行。虚拟列表和嵌套滚动仍未实现。

### Web 事件协议

- 初始 `GET /` 返回完整 HTML；
- `GET /` 在 `<meta name="naxui-csrf-token">` 中返回当前会话的 32 字节
  （64 hex）CSRF token；创建会话和 `POST /session/reset` 都会轮换 session ID
  与 CSRF token；
- 可交互节点带 `data-path`、`data-click`/`data-input`/`data-change`；
- 页面脚本用事件委托监听点击、逐键 `input`、复选框 `change`，`fetch POST /event` 发送 `path`、`event`、`value`，并携带当前会话的 `X-CSRF-Token`；
- 滚动容器输出 `data-scroll`，滚轮增量通过同一 `POST /event` 发送 `scroll` 事件；
- 服务端解析表单（`net.url.decode`）、重新执行视图函数、`ui.dispatch` 触发闭包，再返回 `#naxui-root` 片段；
- 首次请求设置 `naxui_session` Cookie（`Path=/; HttpOnly; SameSite=Lax`，
  默认 30 分钟空闲过期），后续请求按 Cookie 选择独立会话；`POST
  /session/reset` 删除旧会话并轮换 Cookie 和 CSRF token；
- `POST /event` 和 `POST /session/reset` 缺失 token 返回 `403 forbidden:
  missing CSRF token`，token 伪造、属于另一会话或 reset 后失效返回 `403
  forbidden: invalid CSRF token`，未知/过期会话返回 `403 forbidden: unknown
  or expired session`；失败请求不修改目标会话；
- 请求带 `Origin`（优先）或 `Referer` 时，其 scheme/host/port 必须与请求
  Host 完全同源；跨源返回 `403 forbidden: cross-origin state-changing
  request`。两者都缺失时允许非浏览器客户端继续，但仍强制校验会话自己的
  CSRF token，不因缺头关闭保护；
- `serve_sessions_secure` / `serve_sessions_with_ttl_secure` 输出
  `naxui_session=<64 hex>; Path=/; HttpOnly; SameSite=Lax; Secure;
  Max-Age=<ttl>`；默认 API 保持非 Secure，Secure 模式需要 HTTPS 反向代理，
  后端不内置 TLS。CSRF 防跨站请求伪造，不是身份认证；
- 前端用 `outerHTML` 替换根节点，事件监听器挂在 `document` 上，因此不需要重新绑定；重渲染后按 `data-path` 恢复输入焦点、光标和选区。
- 可访问性输出包括 `aria-label`、`aria-description`/`role`、`aria-valuenow` 和 `:focus-visible` 焦点环；Native 侧生成同源的语义树。

### Native shim

`native/shim.c` 负责 GTK3 窗口、输入与平台服务，并保留 X11 回退；`native/gl.c` 负责 GtkGLArea/EGL 的 GPU 渲染；`native/text.c` 负责 Pango 度量/绘制和 GL 字符串纹理。C ABI 新增 `nu_measure_text` 和后端描述函数，其余原语没有变化：

- `nu_open`/`nu_poll`/`nu_present`/`nu_close`：GTK3 窗口和事件，GTK 不可用时回退 X11；
- `nu_rect`/`nu_stroke`/`nu_line`/`nu_text`/`nu_clear`：默认转发给 `gl.c` 的 `GtkGLArea` 渲染；`NAXUI_NATIVE=gl` 使用 X11 + EGL，`NAXUI_NATIVE=cairo` 使用 Cairo xlib surface；
- `ng_open`/`ng_present`/`ng_close`：创建 EGL window surface、批量提交矩形/线段、把 Cairo 文字叠加为 RGBA 纹理并 `eglSwapBuffers`；
- XIM/Xutf8LookupString：接收输入法提交的 UTF-8 文本；preedit 回调在光标处叠加预编辑文本，Shift/Ctrl+A/方向键/Home/End/Delete 和鼠标位置进入同一套编辑循环；
- `nu_set_clipboard`/`nu_request_paste`：拥有 X11 `CLIPBOARD` 选择，处理 `SelectionRequest`/`SelectionNotify`，Ctrl+C/X/V 走同一套 UTF-8 文本路径；
- `nu_preedit_active`/`nu_preedit_text`/`nu_preedit_caret`/`nu_set_spot`：把输入法预编辑状态和候选框定位暴露给 Nax 绘制层；
- `nu_event_scroll`：把滚轮转换成 `scroll_ev_t`；
- `_NAXUI_A11Y`：把 role/label/hint 语义树 JSON 发布到窗口属性；
- `nu_snapshot_begin`/`nu_snapshot_end`：Cairo image surface + PNG。

`native/platform.c` 另外提供 `nu_backend_name`/`nu_backend_runtime_verified`，供宿主区分“编译目标”和“已在目标机验证”的后端；`native/portable.c` 在同一套 `nu_*` ABI 下提供无窗口脚手架，二者都不改变 `canvas_t`。

Cairo 和 EGL/GLES2 都通过稳定 C ABI、`dlopen` 或显式函数指针调用，不依赖开发头文件；这样在只装了运行库的容器里也能构建。Nax 自带链接器只接受静态 `.a`/`.o`，所以 native 示例使用：

```bash
NAX_LD="$(command -v ld)"
LIBCAIRO="$(gcc -print-file-name=libcairo.so.2)"
LIBX11_XCB="$(gcc -print-file-name=libX11-xcb.so.1)"
LINKER="$(gcc -print-file-name=ld-linux-x86-64.so.2)"

--ld "$NAX_LD" \
--ldflags "-lc -ldl -lm -lX11 -lxcb \
  $LIBX11_XCB $LIBCAIRO \
  <checkout-root>/native/lib/libnaxui_native.a \
  -dynamic-linker $LINKER"
```

`scripts/build-native.sh` 已经做了这一步；上面的路径解析只用于解释脚本为什么不再写死发行版目录。

`shim.c` 里的 `__dso_handle` 是静态链接 libc 时补齐 `crtbegin` 符号所需的。WebView shim 另外注册各自的 `naxui` 通道：Linux 用 `webkit_user_content_manager_register_script_message_handler`，Windows 用 `WebMessageReceived`，macOS 用 `WKScriptMessageHandler`；三者都注入 `window.naxui.post`/`receive` 辅助函数。macOS 的 native→page 走 `evaluateJavaScript` 调用 `window.naxui.receive(<JSON string>)`，消息在页面导航完成前保留在 outbound 队列。

## Linux 验证（2026-12-05）

下表只列本轮实际执行的检查。环境、命令和完整输出见 [`docs/linux-bringup.md`](docs/linux-bringup.md)。

| 检查 | 环境 | 结果 |
| --- | --- | --- |
| `./scripts/bootstrap-nax.sh` | Linux x86_64，从已校验 tarball 完整重建 | `nax v0.7.4` 构建成功 |
| `./scripts/test-nax.sh` | 无显示，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 |
| `./scripts/build-native.sh` | Linux x86_64 | GTK3/Cairo/X11 shim 编译链接成功 |
| `./scripts/build-portable.sh` + `./native_counter_portable` | 无窗口后端 | 构建成功；启动打印 `portable-stub` 并退出 0 |
| `./scripts/build-headless.sh` + `./headless_report` | 无显示 | 输出 `column` 树和 `0 @ 0,0 178x134` 布局盒 |
| `./scripts/build-gpu.sh` + `./gpu_snapshot` | 无显示 | 输出 `EGL/GLES2 available`，写出 520×380 `naxui-gpu.png` |
| `./scripts/build-web.sh` + `./tests/smoke/web_smoke.sh` | HTTP/curl | 单一 `text/html; charset=utf-8`；`scroll-total 0→40→50`；scroll listener 存在 |
| `./tests/smoke/web_browser_smoke.sh` | Chromium headless + CDP | 滚动触发 `scroll-total 40`，重渲染后 `scrollTop=40`（本地额外验证；新的 Playwright CI 见 `.github/workflows/web.yml`） |
| `./scripts/build-webview.sh` | Linux x86_64 | WebKitGTK 4.1 shim 构建成功 |
| `./tests/smoke/webview_smoke.sh` | Xvfb + WebKitGTK 4.1 | 真实窗口、JS eval、page→native、native→page、非空 PNG 通过 |
| `./tests/smoke/wayland_smoke.sh` | Weston 13 + Wayland clients | native 与 WebView 均报告 `wayland-*`；framebuffer 非空且与空 compositor 不同 |
| `./tests/smoke/gtk_ime_a11y_smoke.sh` | Xvfb + GTK3 | marked text/caret/commit marker 与 `_NAXUI_A11Y` JSON 通过（真实输入法引擎未验证） |
| `./tests/smoke/real_ime_smoke.sh` | Ubuntu 24.04 容器 + Xvfb + D-Bus + IBus/libpinyin | 真实 engine preedit `年`→`你好`，空格 commit `你好` bytes=6；textbox value=`你好`；Left+ShiftRight+CtrlX 后 value=`你` |
| `./tests/smoke/atspi_smoke.sh` | Ubuntu 24.04 容器 + Xvfb + D-Bus + AT-SPI | tree 含 frame/panel/status/entry/button；entry name=`名字` value=`你好 42`；`click` action 使 status `你好 41`→`你好 42` |
| `./tests/smoke/gpu_wayland_harness.sh` | 主机 DRM/EGL 探针 + Xvfb | `card0=bochs-drm`、无 `renderD*`、无 seat、renderer=llvmpipe；`mode=blocked status=software`，未产出硬件证据 |
| `./scripts/package-native.sh` | Linux x86_64 | 生成 tar.gz 与 SHA-256，`sha256sum -c` 通过 |
| `./scripts/test-native-signing.sh` | macOS 26.3 arm64 | ad-hoc `codesign --verify --strict`、runtime 标记、checksum 和 archive 校验通过；缺少身份/公证凭据时无归档 |
| `./scripts/test-windows-signing.ps1 -SkipBuild` | Windows CI + Windows SDK | 临时自签证书经 `signtool` + RFC 3161 时间戳；Root 信任可用时验证完整 zip，否则记录非交互 Root 信任 blocker 并验证严格路径 fail-closed |
| `./tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe | GTK3 + GtkGLArea，GL 4.5 Core/GLSL 4.50；480×620 → 560×360；resize 和 expose 后 framebuffer 非空 |

本轮 Linux 阶段已验证 Weston 嵌套 Wayland 的 client 路由、WebView 运行时与
双向消息、GTK IME commit/preedit signal、X11 `_NAXUI_A11Y` property、真实
IBus/libpinyin 中文输入，以及 AT-SPI tree/value/action。仍未复验：
`NAXUI_NATIVE=gl`/`cairo` 回退、Fcitx5、屏幕阅读器端到端、硬件 Wayland/GPU
（本机只有 `bochs-drm`、无 render node/seat、llvmpipe）。Web counter/Todo 交互已由
`docs/web-bringup.md` 的真实浏览器矩阵覆盖。Windows 已在独立主机验证 D3D11/GDI
窗口、Web HTTP/Edge E2E 以及 WebView2 真实窗口与双向消息，macOS 也已在独立
arm64 主机验证 Cocoa + Metal present/CoreGraphics 回退窗口、截图、IME、
点击/键盘、resize 和 WKWebView 载体，分别见
`docs/windows-bringup.md` 和 `docs/macos-bringup.md`；编译成功只说明目标
可构建，不说明运行时可用。

## macOS WebView P2 验证（2026-12-05）

验证主机为 Apple M4、macOS `26.3`（build `25D125`）、Xcode `26.3`
（build `17C529`）、Apple clang `17.0.0`、arm64。分支
`naxui-macos-webview-p2`，基线
`1f5e3f3dd7599c0244c127f9979a6f44c716444e`，pinned Nax `v0.7.4`。下表只列
本机实际执行的检查：

| 检查 | 环境 | 结果 |
| --- | --- | --- |
| `./scripts/build-webview.sh tests/webview_runtime/webview_runtime.n build-macos/webview_runtime_smoke` | macOS 26.3 arm64 + Xcode 26.3 | 用 `xcrun clang -fobjc-arc -fblocks` 编译 `webview/macos.m`，链接 `Cocoa`/`Foundation`/`WebKit`/`CoreGraphics`；产物 712,256 字节，`file` 为 `Mach-O 64-bit executable arm64`，`otool -L` 含 WebKit framework，marker `webview-macos-wkwebview` 存在 |
| `./tests/smoke/webview_smoke_macos.sh -Require` | 当前登录用户的真实 Aqua 会话 + Screen Recording | 窗口 id 7363、`onscreen=1`；page→native `page-ready`；`eval:42`；`last-eval=42`；native→page `ack:native->page` 与 `ack:native->page-2`；`window-visible=1`；`clean-exit` |
| 同一 smoke 的 `screencapture -l 7363` | 真实窗口 | `build-macos/smoke/webview/webview-runtime.png`：1120×1024、64,414 字节、330 色；BMP 像素 SHA-256 `c67268f5077b28a93fbd341b1ed12f9a739f0fd7dc28792c611fb716603485f7`；PNG SHA-256 `6ac1a5a4908e85320e2cd944a1310cb18ad5e4895a05ce5199d0b0744435fd38` |
| `./scripts/test-nax-macos.sh` | 无窗口，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 |
| `./scripts/build-native-macos.sh` + `./macos_protocols` | 无窗口，Metal 设备可用 | 四份 native 产物均为 Mach-O arm64；IME=1、A11Y=1、Metal offscreen=1、`metal-available=1` |
| `./tests/smoke/macos_smoke.sh` | 当前登录用户的 Aqua 桌面 | Metal first-frame、点击、IME、键盘、resize、forced CoreGraphics fallback 与关闭均 `PASS` |

macOS WebView smoke 在缺少 GUI 或截图权限且没有 `-Require` 时显式 `SKIP`；
加 `-Require` 时失败，不会把 skip 当作通过。CI 侧只覆盖 Objective-C 构建、
WebKit 链接、arm64 Mach-O 和 marker；真实 Aqua 窗口、JS eval、双向消息和
截图证据是 matching-host local-only，不能由 CI 绿勾替代。

## 限制与路线图

当前明确不做/未完成：

- Native 输入框已有 IME 提交、preedit、剪贴板、多行输入、选区、鼠标光标和键盘编辑实现；GTK `GtkIMContext` commit/preedit signal 和 Windows IMM32 preedit/commit 已有 runtime smoke，且 Linux 已用真实 IBus/libpinyin 在 Xvfb 中验证 preedit、候选提交和提交后的中文 value/caret/selection；Fcitx5、物理 seat 和无人值守 IME 引擎矩阵仍未验证；
- 布局已支持 `flex-basis`、wrap、grid 和滚动容器，但还没有虚拟列表、嵌套滚动和完整 CSS flex/grid 语义；
- Native 无障碍在 Linux 发布 role/label/hint 语义树 JSON 到 `_NAXUI_A11Y`，并由 `native/atspi.c` 桥接到 GTK/ATK；AT-SPI client 已验证 frame/panel/status/entry/button 的 name/value/role 和 `click` action（41→42）。Windows 同时保留 MSAA `IAccessible` 与真实 `UIAutomationCore` fragment provider（ControlType/Name/Value/BoundingRectangle、InvokePattern/ValuePattern、TextPattern/ITextRangeProvider、TogglePattern、RangeValuePattern，以及 Invoke/Text/Selection/Structure/PropertyChanged 事件）；Orca 等屏幕阅读器端到端、Wayland AT-SPI 验证仍未完成，Windows 仍没有 word/paragraph 文本单位、多选区、完整 AutomationPeer，NVDA 2026.3 的无人值守 name/value 播报仍是 fail-closed blocker（见 `docs/windows-bringup.md` 6.4）；
- Native 窗口 GPU 路径是矩形/线段批处理 + Cairo 文字纹理合成，圆角用三角扇/折线弧段近似，还没有 glyph atlas、动画和图片管线；
- WebView 覆盖 Linux GTK3 + WebKitGTK 4.1、Windows Win32 + WebView2 与 macOS arm64 Cocoa + WKWebView；X11/Xvfb、Weston 嵌套 Wayland、Windows Session 1 和 macOS Aqua 的真实窗口与双向消息均已验证。macOS WebView 的 CI 证据只到构建、WebKit 链接和 marker，不包含 GUI runtime；
- 没有动画、主题系统、SVG/图标、图片、富文本和 glyph atlas；
- macOS 已提供 Cocoa + Metal present（CoreGraphics/CoreText 光栅与回退）真实窗口后端，并接入 `NSTextInputClient` IME 和最小 `NSAccessibility` 桥接；已在 macOS 26.3 arm64 验证 first-frame、resize、截图和输入。Metal 路径不是全 GPU 文本光栅；Windows 已提供 Win32 + D3D11/DXGI flip-model 真实窗口后端（GDI/DIB 回退），均在目标机验证；
- 没有窗口菜单、托盘、对话框、多窗口、热重载、安装器和自动更新；Linux/macOS tar.gz 与 Windows zip 打包已可用，macOS ad-hoc/Developer ID+公证和 Windows 时间戳签名开关见 `docs/packaging.md`；
- Web 的 `serve_sessions` 兼容入口仍使用单进程内存会话表（默认 30 分钟空闲过期、最多 512 个）；P3 认证入口增加 PBKDF2 用户库、磁盘会话恢复和登录/登出，但仍是单进程存储，没有跨进程锁或分布式会话协调。TLS 由仓库内置 terminator 终止，生产证书、外部 IdP/OIDC/SAML、MFA、密码重置、限速和审计不在当前范围内；CSRF 不是 auth，缺 `Origin`/`Referer` 时仍由 token 兜底；移动证据仍只是 390×844 viewport，不是真实触控、软键盘或 IME 验证；
- 本轮原生后端在 Linux x86_64 的 Xvfb/X11 与 Weston 嵌套 Wayland 验证 GTK3 + GtkGLArea，在 Windows 11 验证 Win32 + D3D11/DXGI（GDI/DIB 回退），并在 macOS 26.3 arm64 验证 Cocoa + Metal present/CoreGraphics fallback 与 WKWebView WebView 载体；Linux GPU 探针只看到 `bochs-drm`、无 render node/seat 和 llvmpipe，因此硬件 Wayland/GPU 仍未验证，EGL/Cairo 回退和 macOS 全 GPU 文本也未验证。Windows WebView2 与 macOS 的真实窗口和双向消息证据分别见 `docs/windows-bringup.md` 和 `docs/macos-bringup.md`。

路线图优先级：

1. Orca 等屏幕阅读器端到端与 Wayland AT-SPI 验证；
2. HarfBuzz shaping + glyph atlas，替换逐字符串纹理；
3. `node_t.path` + signal 订阅的局部重绘；
4. Windows 的 GPU 文本/atlas、UIA word/paragraph 文本单位/多选区/完整 AutomationPeer 与 NVDA 无人值守 SR E2E、macOS 的全 GPU 文本、图片/图标、虚拟列表、富文本、动画/主题；
5. 多窗口、菜单/托盘/对话框桌面 API、安装器/公证与证书管理/自动更新。

## 许可

MIT。示例和文档中的第三方项目名称仅用于比较与致谢。
