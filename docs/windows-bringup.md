# Windows bring-up 记录

本文记录 2026-12-05 在 Windows 11 x86_64 上实际执行过的 NaxUI 验证。
macOS、Wayland、WebKitGTK 和 Linux 上的行为不能从本文的 Windows 结果推断。

## 1. 验证主机与环境

| 项 | 值 |
| --- | --- |
| 主机 | `LAPTOP-9MQ4MLTN` |
| 系统 | Windows 11 Pro `10.0.26300` x86_64 |
| 用户会话 | 构建 shell 在 Session 0；真实桌面是 Console Session 1 |
| Nax tag | `weekly.2026.49` |
| Nax commit | `ec02d4607d78cb9099b9c92d40aa69c2ace251dc` |
| Nax 编译器 | `.toolchain/git-src/build-release/nax.exe`（本机固定 commit checkout） |
| Nax 版本 | `nax v0.7.4 - release build 2026-12-05` |
| Nax Windows runtime | `.toolchain/git-src/lib/windows_amd64/libruntime.a` |
| Zig | `0.14.1` |
| MSYS2 UCRT64 | GCC `16.2.0` (Rev7)，CMake `4.5.1`，Ninja `1.13.2`，Git `2.56.1` |
| MSVC Build Tools | `cl 19.44.35228`（只用于额外语法编译检查，不参与最终链接） |
| Windows SDK | `10.0.26100.0`，提供 `Gdi32.Lib` |
| 仓库 | `wzzc-dev/NaxUI`，分支 `naxui-windows-bringup`，基线 `8ac2c92d` |

最终产物是 Nax 自带内部 COFF linker 直接写出的原生 x86_64 Windows PE，
输入是 GNU ABI 的 `.obj` 和 GDI import library。没有使用 WSL、Linux runner 或
Linux 交叉编译产物来证明 Windows GUI 可用。

`scripts/bootstrap-nax.ps1` 的默认目录是 `.toolchain/nax-src`；本机证据复用了
已有的固定 commit checkout `.toolchain/git-src`，两者是同一个
`ec02d4607d78cb9099b9c92d40aa69c2ace251dc` 构建，脚本参数 `-NaxSrc` 可以显式
指向任一目录。

## 2. 工具链安装与复现

主机的 MSYS2 安装在 `C:\msys64`，UCRT64 环境提供 GCC/CMake/Ninja/Git。
可以从零安装：

```powershell
winget install --id MSYS2.MSYS2 -e
# 在 MSYS2 UCRT64 shell 中：
pacman -S --needed `
  mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-binutils `
  mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-ninja git tar curl
```

Zig 使用官方 0.14.1 Windows zip；`scripts/bootstrap-nax.ps1 -InstallZig` 会下载
并校验它，也可以自行安装后放进 `PATH`：

```powershell
pwsh -File scripts/bootstrap-nax.ps1 -InstallZig
```

`scripts/bootstrap-nax.ps1` 的固定输入：

- tag `weekly.2026.49`，commit `ec02d4607d78cb9099b9c92d40aa69c2ace251dc`；
- 如果 `.toolchain/nax-weekly.2026.49.tar.gz` 的 SHA-256 等于 Linux 侧已验证的
  `14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787`，直接解压复用；
- 否则 `git clone --depth 1 --branch weekly.2026.49` 并校验 `git rev-parse HEAD`
  等于上面的 commit；
- 用 `cmake/windows-amd64-toolchain.cmake` + Zig 编译
  `lib/windows_amd64/libruntime.a`；
- 用 MSYS2 UCRT64 GCC + CMake/Ninja 编译 `build-release/nax.exe`，
  固定 `-DBUILD_TESTING=OFF -DNAX_BUILD_NLS=OFF -DNAX_BUILD_NPKG=OFF`。

本次主机的实际执行路径是第一种：复用固定 commit 的 checkout，并重新构建出
`nax v0.7.4`。脚本是幂等的，已有匹配 checkout 和产物时会直接复用。

注意：`nax.exe` 依赖 MSYS2 UCRT64 的运行时 DLL，所以调用 Nax 时需要把
`C:\msys64\ucrt64\bin` 放进 `PATH`；仓库里的 PowerShell 脚本已经自动处理。
生成的 `native_counter.exe` 自身不依赖 MSYS2，可在普通 Windows 会话直接运行。

## 3. 从 checkout 根目录执行

```powershell
pwsh -File scripts/bootstrap-nax.ps1
pwsh -File scripts/test-nax.ps1
pwsh -File scripts/build-native.ps1

# 无桌面也可运行的快照验证（CI 路径）
pwsh -File tests/smoke/native_smoke.ps1

# 真实桌面上的窗口 / 截图 / 输入 / resize 验证
pwsh -File tests/smoke/native_smoke.ps1 -Interactive
```

`scripts/build-native.ps1` 会：

1. 用 `zig cc -target x86_64-windows-gnu` 编译 `native/win32.c` 和 `native/platform.c`；
2. 从已安装 Windows SDK 复制 `Gdi32.Lib` 到空格无关的 `.toolchain/sdk/gdi32.lib`；
3. 调用 `nax build --target windows_amd64`，把两个 `.obj`、`gdi32.lib` 和
   `examples/native_counter/native_counter.n` 链接成 `build-win/native_counter.exe`；
4. 在 `build-win/run/native_counter.exe` 留一份便于直接运行的副本。

## 4. 后端实现

新增 `native/win32.c`，使用现有 `canvas_t` / `nu_*` 边界，没有另建 UI 模型：

- 真实 Win32 顶层窗口，类名 `NaxUIWin32`，窗口过程 + `PeekMessage`/`DispatchMessage`
  事件循环，`nu_poll` 非阻塞推进；
- 32bpp top-down DIB 软件帧缓冲，绘制完成后 `BitBlt` 到窗口；
- 基本 `clear`/`rect`/圆角矩形/`stroke`/`line`，软件 alpha 混合；
- GDI 文字绘制和 `nu_measure_text` 真实度量，粗体通过 `LOGFONTW.lfWeight` 传递；
- 事件映射：`WM_SIZE`→resize(7)、`WM_CLOSE`→close(2)、`WM_LBUTTONDOWN`→click(1)、
  `WM_MOUSEWHEEL`→scroll(5)、`WM_CHAR`→printable text(4)（含 UTF-8/surrogate pair）、
  `WM_KEYDOWN`→方向/Home/End/Delete/Enter/Esc 和 Ctrl+A/C/X/V；
- 剪贴板、preedit 空实现、a11y JSON 缓冲区；
- `nu_snapshot_begin/end` 用自带 PNG 编码器写出快照，供无桌面 CI 验证。

选择 **Win32 + GDI/DIB** 的原因：它是能被本轮可靠验证的最小真实渲染路径，
同样走 `nu_*` 后端接口，后续可以在不改 `core` 的前提下换成 D3D11/GPU。
本轮没有尝试 D3D11，因此不声称 D3D11 可用。

resize 复用 Linux 的教训：`WM_SIZE` 触发 Nax `run()` 里的 relayout，重新
`layout_root`/`hit_test`/`publish_a11y` 并置 dirty，随后重绘。窗口不依赖初始尺寸。
`native_counter.n` 的副标题改为读取 `native.backend_name()`，Windows 上显示
`windows-win32-gdi`，Linux 上仍显示 `linux-gtk3`。

## 5. 实际证据

“运行”表示进程真的启动并完成检查；“构建”表示只验证编译/链接；“截图”表示
对 `CopyFromScreen` 的真实窗口像素做哈希和颜色数检查；“输入”表示窗口收到
点击/键盘并触发重绘。

| 命令 | Windows 环境 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `pwsh -File scripts/bootstrap-nax.ps1` | Win11 + MSYS2 UCRT64 + Zig 0.14.1 | 固定 commit 复现，产出 `nax v0.7.4` 和 `libruntime.a` | 构建 |
| `pwsh -File scripts/test-nax.ps1` | Win11 原生进程 | `tests/tests.n` 40/40；`tests/alignment/alignment.n` 9/9 | 运行 |
| `pwsh -File scripts/build-native.ps1` | Win11 + Zig + Nax 内部 COFF linker | 生成约 1.49 MB（本机实测 1,489,408 字节）x64 PE；导入 `GDI32.dll`/`USER32.dll`/`KERNEL32.dll`；含 `windows-win32-gdi` 标记 | 构建 |
| `native_counter.exe`（无桌面） | Win11 | 写出 `build-win/run/naxui-native.png`，PNG 480×620、1,191,178 字节 | 运行 + 截图 |
| `pwsh -File tests/smoke/native_smoke.ps1` | Win11，无桌面分支 | `PASS snapshot png size=480x620`；GUI 步骤明确 SKIP | 运行 |
| `pwsh -File tests/smoke/native_smoke.ps1 -Interactive` | Win11 Console Session 1 真实桌面 | 找到 `NaxUIWin32` 窗口；初始 502×676；键盘、点击、resize 620×420、WM_CLOSE 全部 PASS | 窗口运行 + 截图 + 输入 |
| `.github/workflows/windows.yml` | `windows-latest` | 本机未执行；PR 上实际状态以 CI check 为准 | CI |

`native_smoke.ps1 -Interactive` 的实际输出（Windows PowerShell 5.1）：

```text
PASS snapshot png bytes=1191178 size=480x620
PASS gui render 502x676 colors=178 shot=...\build-win\smoke\gui\shot_initial.png
PASS gui client screenshot 480x620 shot=...\build-win\smoke\gui\shot_initial_client.png
PASS gui keyboard changed framebuffer shot=...\build-win\smoke\gui\shot_keyboard.png
PASS gui click changed framebuffer shot=...\build-win\smoke\gui\shot_click.png
PASS gui resize 620x420 repainted shot=...\build-win\smoke\gui\shot_resize.png
PASS gui WM_CLOSE exited the event loop
SUMMARY PASS
```

截图路径（都在 gitignored 的构建目录，可由上面的 smoke 重新生成）：

- 初始窗口：`build-win/smoke/gui/shot_initial.png`（502×676 含边框，客户区 480×620）
- 初始客户区：`build-win/smoke/gui/shot_initial_client.png`（480×620，只含窗口内容，不含桌面）
- 键盘输入：`build-win/smoke/gui/shot_keyboard.png`（输入框出现 `NaxUI`，问候语更新）
- 点击后：`build-win/smoke/gui/shot_click.png`（计数器 12→13）
- resize 后：`build-win/smoke/gui/shot_resize.png`（620×420，重新布局）
- 无桌面快照：`build-win/smoke/snapshot/naxui-native.png` 与 `build-win/run/naxui-native.png`

仓库内附一张真实窗口截图：`docs/windows-bringup-window.png`（由
`shot_initial_client.png` 复制而来，是对真实窗口客户区做的 `CopyFromScreen`
截图，不含桌面背景）。窗口正文是共享示例的文案；副标题现在由
`native.backend_name()` 生成。`colors` 数量会随窗口背后可见的桌面背景略有波动，
smoke 只要求 `unique > 50`。

### 关于 Session 0 的 GUI 验证

本 worker 的 shell 在 Windows Session 0，直接 `CopyFromScreen` 看不到 Console
Session 1 的桌面。为了不把“CI 服务会话”当成可视窗口，实际做法是：用一个
SYSTEM 计划任务，经 `WTSQueryUserToken` + `CreateProcessAsUserW`
（`lpDesktop = "winsta0\\default"`）在 Console Session 1 启动上面的
`native_smoke.ps1 -Interactive`。窗口、鼠标点击、键盘输入、resize 和关闭都是
在该真实桌面会话里完成并截图的。验证结束后删除该临时计划任务。

这不是 WSL 或 Linux 跨构建：所有二进制和 GUI 调用都发生在 Windows 本机。
CI 服务会话没有可见桌面，所以 `.github/workflows/windows.yml` 只运行
无桌面快照分支，不声称做过窗口截图或输入验证。

## 6. Nax 测试

`scripts/test-nax.ps1` 在 Windows 上直接编译并运行两个测试文件：

```text
== tests/tests.n ==
All 40 tests passed.
== tests/alignment/alignment.n ==
All 9 tests passed.
```

测试文件仍保持拆分：pinned Nax 编译器对单个测试闭包有 255 个 SSA 变量上限，
与 Linux 侧 `scripts/test-nax.sh` 的原因一致。没有削弱或删除任何 Linux 测试。

## 7. CI

新增独立的 `.github/workflows/windows.yml`，与 `linux.yml` 并行、互不替代：

- `windows-latest` + MSYS2 UCRT64（GCC/CMake/Ninja/Git）+ Zig 0.14.1；
- 复用 `scripts/bootstrap-nax.ps1` 构建固定 Nax；
- 运行两个 Nax 测试套件；
- 构建 Windows 原生后端和 `native_counter.exe`；
- 运行 `tests/smoke/native_smoke.ps1` 的无桌面快照分支；
- 断言输出是非空 PE、含 `windows-win32-gdi` 标记。

CI 是服务会话，不跑 `-Interactive`，因此 CI 的绿勾只代表构建和无桌面渲染，
不代表窗口截图或输入。窗口/输入证据以本文第 5 节的真实桌面结果为准。

## 8. 后端状态

| 后端 | 本轮构建 | 本轮运行 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（Win32 + GDI/DIB） | 是 | 是 | 真实窗口、resize、点击、键盘、PNG 快照；本轮目标机验证 |
| `naxui.native`（Linux GTK3） | 是（Linux 基线） | 是（历史 Linux 记录） | 本轮未改动 Linux 运行时行为 |
| portable ABI | 可构建 | 不是窗口后端 | `portable-stub` |
| `naxui.gpu`（EGL/GLES2） | Linux 基线 | Linux 历史验证 | Windows 未接 GPU |
| `naxui.web` / `naxui.webview` | Linux 基线 | 不受本文影响 | Windows 未验证 Web/WebView |
| macOS（独立验证） | 见 `docs/macos-bringup.md` | 已在 macOS 26.3 arm64 验证 Cocoa + CoreGraphics 窗口、截图、点击/键盘和 resize | 非本轮 Windows 结果 |

## 9. 已知限制与交接

- Windows 后端本轮是 GDI/DIB 软件渲染，不是 D3D11/GPU；圆角/描边是软件近似，
  没有 glyph atlas、动画和图片管线。
- IME preedit 目前是空实现；`WM_CHAR` 能收到已提交文本并处理 UTF-8/surrogate
  pair，但完整 IME 桥接仍需补。剪贴板已可用。
- a11y 语义 JSON 会写入进程内缓冲区，但还没有 UI Automation/屏幕阅读器桥接。
- `windows-latest` CI 只验证构建 + 无桌面 PNG；真实窗口/截图/输入是另一条
  桌面会话验证，不能由 CI 绿勾替代。
- macOS 已在独立目标机验证 Cocoa + CoreGraphics 窗口，不能从本轮 Windows 结果
  推断；Web/WebView 本轮没有 Windows 实现。Windows 的改动没有触碰 Linux C shim、
  Linux 测试或 `linux.yml`。

## 10. Windows Web backend evidence (2026-12-05)

This section supersedes the section 8 rows that said Windows Web/WebView were
unverified.  The Windows Web target is a pure Nax `std/http` server: it does
not use the Linux GTK/WebKitGTK shim.  `scripts/build-web.sh` still rejects
Windows by design; `scripts/build-web.ps1` is the Windows x86_64 entry point.
That script also compiles `web/win32_entropy.c` with Zig and links it into each
Web binary.  The shim is needed because latest `web/web.n` generates session
tokens with `libc.getentropy`, which the pinned Nax Windows runtime does not
provide; it implements `getentropy` with `BCryptGenRandom`.  Linux and macOS
continue to use their native libc implementations.

Host and toolchain:

| Item | Value |
| --- | --- |
| Host | `LAPTOP-9MQ4MLTN`, Windows 11 Pro `10.0.26300` x86_64 |
| Sessions | worker shell in Session 0; real console desktop is Console Session 1 |
| Pinned Nax | `weekly.2026.49`, commit `ec02d4607d78cb9099b9c92d40aa69c2ace251dc`, `nax v0.7.4` |
| Zig / MSYS2 | Zig `0.14.1`; MSYS2 UCRT64 GCC `16.2.0` |
| Node / npm | Node `v24.16.0`, npm `11.13.0` |
| Browser | installed Microsoft Edge `158.0.4370.45` |
| Test driver | `@playwright/test 1.65.2`, installed with `npm ci` |
| Windows SDK | `10.0.26100.0` present locally; the WebView2 host no longer links `Ole32.Lib` |

Reproducible commands:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test-nax.ps1

powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source examples/web_counter/web_counter.n -Output build-win/web/web_counter.exe
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source examples/todo/todo.n -Output build-win/web/todo.exe
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source tests/web_scroll/web_scroll.n -Output build-win/web/web_scroll.exe
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source tests/web_e2e/web_e2e.n -Output build-win/web/web_e2e.exe

powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/web_smoke.ps1
npm ci
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/web_browser_smoke.ps1
```

Actual evidence on this host:

| Check | Observed result | Evidence type |
| --- | --- | --- |
| `scripts/test-nax.ps1` | `tests/tests.n` 41/41; `tests/alignment/alignment.n` 9/9 | run |
| `scripts/build-web.ps1` × 4 | `web_counter.exe` 1,645,568 B; `todo.exe` 1,684,992 B; `web_scroll.exe` 1,592,320 B; `web_e2e.exe` 1,767,936 B | build |
| `tests/smoke/web_smoke.ps1` | health 200; single `Content-Type: text/html; charset=utf-8`; one `HttpOnly; SameSite=Lax` `naxui_session` cookie; `data-scroll` and scroll listener present; `scroll-total 0`; POST `0→40`; negative delta `40→50` with the same cookie jar | real local HTTP server |
| `tests/smoke/web_browser_smoke.ps1` | Playwright `edge-real` 5/5 passed in 15.9 s: counter click/reset/controlled input/focus/caret/centering; todo checked/add/remove/labels; disabled/checkbox/scroll/a11y/multiline/alignment; independent sessions/reload/expiry; 390x844 mobile viewport | installed Edge, headless, real Nax servers |

The Edge project uses `channel: "msedge"` and the installed browser, so no
Playwright browser bundle is downloaded.  The smoke fails closed with exit code
2 and the exact missing prerequisite when Node, Playwright (`npm ci`) or Edge
is absent.  Committed screenshots:

- `docs/screenshots/web/edge-real-windows-counter.png`
- `docs/screenshots/web/edge-real-windows-fixture.png`

Honest limits: only the installed Edge channel is exercised on Windows; the
Chromium/Firefox/WebKit matrix remains Linux CI work.  a11y is verified as DOM
roles/ARIA attributes, not with NVDA/VoiceOver.  The smoke runs in Session 0
with headless Edge, so it is a real browser but not a visible interactive
window; the native window evidence below is separate.

## 11. Windows WebView2 carrier (2026-12-05)

`webview/win32.c` is a real WebView2 COM backend in C mode
(`CINTERFACE`/`COBJMACROS`).  It loads the pinned
`Microsoft.Web.WebView2 1.0.4370.26` `WebView2Loader.dll` at runtime, calls
`CreateCoreWebView2EnvironmentWithOptions`, creates an
`ICoreWebView2Controller` on a `NaxUIWebView2` Win32 window, injects the
`window.naxui.post`/`receive` bridge through
`AddScriptToExecuteOnDocumentCreated`, and dispatches
`WebMessageReceived` into a bounded native queue.  The Linux GTK/WebKitGTK
`webview/shim.c` path is unchanged; only additive wrappers expose
`diagnostic`, `ready`, `last_eval` and `window_visible` on the shared
`naxui.webview` API.

Build and smoke:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-webview.ps1

# CI/service-session probe: PASS only if a real controller/window can be made;
# otherwise prints SKIP + the exact runtime diagnostic and exits 0 with
# -AllowUnverifiedRuntime.
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/webview_smoke.ps1 -AllowUnverifiedRuntime
```

The interactive window path must run on the logged-in console desktop because
the worker shell is Session 0.  `tests/smoke/session1_exec.ps1` creates a
one-shot SYSTEM scheduled task, uses `WTSQueryUserToken` +
`CreateProcessAsUserW` with `lpDesktop = "winsta0\default"`, and returns the
child exit code.  It is test infrastructure only.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/session1_exec.ps1 `
  -Script tests/smoke/webview_smoke.ps1 -OutLog build-win/smoke/webview/session1.log `
  -ScriptArgs "-Interactive -LogFile C:\...\build-win\smoke\webview\interactive.log"
```

Actual evidence from the Session 1 desktop:

| Check | Observed result |
| --- | --- |
| Loader/runtime diagnostic | `WebView2 runtime 158.0.4370.45 via WebView2Loader.dll` |
| Window | `ready=true visible=true`; top-level class `NaxUIWebView2` |
| Page → native | `hello from page` |
| JS evaluation | `eval:42` round trip; `ExecuteScript` result JSON `42` |
| Native → page | `ack:native -> page` round trip |
| Screenshot | client area 936×661, 32,425 B PNG, 103 sampled colors: `docs/windows-webview2-window.png` |

`docs/windows-webview2-window.png` is a real `CopyFromScreen` capture of the
WebView2 client area, not a mock or a Playwright page.  The 640×480 logical
window appears as 936×661 physical client pixels because the desktop is at
150% DPI and the capture helper is DPI-aware.

Runtime boundary and diagnostics:

- If `WebView2Loader.dll` is missing, the diagnostics say to copy it from the
  pinned NuGet `build/native/x64` directory (or add that directory to `PATH`).
- If the Evergreen runtime is missing, the probe prints the loader's version
  lookup failure and asks for Microsoft Edge WebView2 Runtime.
- In Session 0 the runtime loads but controller creation can fail with
  `HRESULT=0x80070578` (`ERROR_INVALID_WINDOW_HANDLE`); the smoke reports
  `SUMMARY SKIP ... controller/window unverified`, not PASS.
- The SDK header needs `EventToken.h`; the repo vendors a minimal
  `webview/win32_compat/EventToken.h` so the build does not depend on an
  optional MSYS2 header package.  `CoInitializeEx` and `CoTaskMemFree` are
  loaded from `ole32.dll` at runtime, so the build needs no Windows SDK import
  library either.

Honest limits: the host uses the installed Evergreen WebView2 runtime; it does
not pin or bundle a runtime.  There is no DevTools, download, new-window,
navigation-filter, permission-UI, or IME bridge yet.  CI runs only the
unverified-runtime probe because GitHub's service session has no visible
desktop; the PASS above is Session 1 desktop evidence.  Linux WebKitGTK
behavior is not revalidated by this work.
