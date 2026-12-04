# macOS bring-up 记录

本文记录 2026-12-05 在 macOS 26.3 arm64 上实际执行过的 NaxUI 验证。
Windows、Linux、iOS 和 WebView 的行为不能从本文的 macOS 结果推断；Web
目标由 [`docs/web-bringup.md`](web-bringup.md) 单独记录。

## 1. 验证主机与环境

| 项 | 值 |
| --- | --- |
| 主机 | Apple Mac mini `Mac16,10`，Apple M4，16 GB 内存 |
| 系统 | macOS `26.3`，build `25D125`，Darwin `25.3.0` arm64 |
| 用户会话 | 当前登录用户的真实 Aqua 图形会话 |
| Xcode | `26.3`，build `17C529` |
| `xcode-select -p` | `/Applications/Xcode.app/Contents/Developer` |
| Apple clang | `17.0.0 (clang-1700.6.4.2)`，target `arm64-apple-darwin25.3.0` |
| CMake | `4.2.1` |
| Homebrew | `/opt/homebrew`，libuv `1.53.0` |
| Nax tag | `weekly.2026.49` |
| Nax commit | `ec02d4607d78cb9099b9c92d40aa69c2ace251dc` |
| Nax tarball SHA-256 | `14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787` |
| Nax 编译器 | `.toolchain/nax-src/build/nax`，`nax v0.7.4 - release build 2026-12-05` |
| Nax runtime | `.toolchain/nax-src/lib/darwin_arm64/libruntime.a` |
| 仓库 | `wzzc-dev/NaxUI`，分支 `wzzc-dev/naxui-macos-bringup`，基线 `c4c1a20` |

最终窗口、截图和输入验证都在本机原生 macOS 进程中完成。没有使用 Linux/Windows
交叉编译产物，也没有把无头 PNG 当作真实窗口截图。

## 2. 固定工具链与复现

`scripts/bootstrap-nax.sh` 现在按宿主分派：

- Linux x86_64：保留原有 Nax runtime/compiler 构建和 amd64 frame 补丁；
- Darwin arm64：使用 Nax 自带的 `cmake/darwin-arm64-toolchain.cmake` 构建
  `lib/darwin_arm64/libruntime.a`，用 Xcode 的 `/usr/bin/clang` 构建编译器，
  通过 Homebrew 的 `libuv` 提供 runtime 依赖；
- 其他宿主直接报错，不会把未验证的平台误标成支持。

脚本先下载固定 tarball 并校验 SHA-256，再解压、写入 `.nax-pin`、构建 runtime
和编译器。Darwin 不应用 Linux 专用的 frame 补丁。默认产物在
`.toolchain/nax-src`；`NAX_TOOLCHAIN_DIR`、`NAX_ROOT`、`NAX_BIN` 和
`NAX_RUNTIME` 可覆盖路径。

```bash
brew install cmake libuv
./scripts/bootstrap-nax.sh
.toolchain/nax-src/build/nax --version
```

本机在默认目录和独立目录各执行了一次完整 bootstrap：

```bash
NAX_TOOLCHAIN_DIR="$PWD/.toolchain/repro" ./scripts/bootstrap-nax.sh
```

两次都从同一 SHA-256 的 tarball 解压并生成 `nax v0.7.4`。第二次执行不依赖
原来的 `.toolchain`，用于确认脚本没有依赖本机 shell 历史或已有构建目录。

macOS 构建工具：

```bash
./scripts/test-nax-macos.sh
./scripts/build-native-macos.sh
./scripts/build-portable-macos.sh
./scripts/build-headless-macos.sh
```

`build-native-macos.sh` 用 `-fobjc-arc -fblocks` 编译 `native/macos.m`，同时
编译一份启用 `NAXUI_MACOS_TEST_CONTROL` 的 smoke 二进制；两份都链接
`Cocoa`、`CoreText`、`ImageIO` 和 `libobjc`。headless 快照也由同一份 Cocoa +
CoreGraphics 后端生成，只是调用 `nu_snapshot_begin`/`nu_snapshot_end`，不创建
窗口。

## 3. 后端实现

新增 `native/macos.m`，使用 AppKit/Cocoa 的 `NSApplication`、`NSWindow` 和
翻转坐标的自定义 `NSView`，没有创建并行的 UI 模型。共享的 `node_t`、
`canvas_t`、布局、绘制命令和事件分发仍由 `core` 与 `native/native.n` 提供，
macOS 文件只实现既有 `nu_*` ABI。

- 窗口生命周期：常规激活策略、标题栏、可关闭/可缩放窗口、主菜单 Quit、
  `NSWindowDelegate` 的 resize/close 回调和手动 `nu_open`/`nu_close`；
- 事件循环：`nu_poll` 从 `NSApplication` 抽取并分发 Cocoa 事件，再消费
  后端事件队列；关闭按钮先投递 `close`，由共享循环退出而不是直接终止进程；
- 渲染：`CGBitmapContext` 的 RGBA 软件帧缓冲，`clear`、矩形、圆角矩形、
  描边、线段和文本；Retina 时用 `backingScaleFactor` 分配 2× 像素，
  布局坐标保持点（point）；
- 文本：CoreText 的 `CTFontCreateUIFontForLanguage` 和
  `CTLineGetTypographicBounds`；粗体使用 emphasized system font，绘制和
  `nu_measure_text` 共用同一字体缓存，避免布局/光标度量分叉；
- 输入：鼠标点击、滚轮、`keyDown` 的 printable UTF-8 字符、方向键/Home/
  End/Delete/Enter/Esc、Command/Ctrl+A/C/X/V；
- 平台服务：NSPasteboard 剪贴板、PNG 快照、裁剪栈、a11y JSON 缓冲区；
  preedit 目前是空实现；
- resize：`windowDidResize` → `nu_event_push_resize` → Nax 重新布局/命中测试/
  重绘，帧缓冲按新内容尺寸重新分配，不保留初始尺寸。

选择 Cocoa + CoreGraphics 而不是 Metal：这是本轮能在真实桌面上可靠验证的
最小真实渲染路径，也保持了与 Linux/Windows 相同的 `canvas_t` 边界。没有宣称
Metal 或 GPU 已可用。

## 4. 实际证据

“构建”只表示编译/链接；“运行”表示进程真的启动；“窗口运行”表示
`CGWindowList` 找到真实屏幕上的窗口；“截图”表示对
`screencapture -l <window-id>` 产生的真实窗口像素做尺寸、颜色和哈希检查；
“输入”表示点击或键盘事件进入 Cocoa 视图并改变共享模型/帧缓冲。

| 命令 | macOS 环境 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `./scripts/bootstrap-nax.sh` | macOS 26.3 arm64 + Xcode 26.3 + CMake 4.2.1 + libuv 1.53.0 | SHA-256 校验通过；构建 `nax v0.7.4` 和 `darwin_arm64/libruntime.a` | 工具链构建 |
| `NAX_TOOLCHAIN_DIR=.toolchain/repro ./scripts/bootstrap-nax.sh` | 同上，独立空目录 | 复用已校验 tarball 并独立构建 runtime/compiler，不依赖默认 `.toolchain/nax-src` | 工具链构建 |
| `./scripts/test-nax-macos.sh` | 无窗口，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 | 运行（单元测试） |
| `./scripts/build-native-macos.sh` | Apple clang 17 + Nax Darwin linker | 生成 `native_counter` 1,593,408 字节、`native_counter_smoke` 1,595,728 字节、`macos_snapshot` 1,423,920 字节；都是 Mach-O 64-bit arm64，包含 `macos-cocoa-coregraphics` 标记 | 仅构建 |
| `./scripts/build-portable-macos.sh` + `./build-macos/native_counter_portable` | 无窗口 | 打印 `portable-stub`，退出 0 | 无头运行 |
| `./scripts/build-headless-macos.sh` + `./build-macos/headless_report` | 无窗口 | 输出 `column` 节点树和 `0 @ 0,0 178x134` 布局盒 | 无头运行 |
| `mkdir -p build-macos/snapshot-run && cd build-macos/snapshot-run && ../macos_snapshot` | 无窗口，CoreGraphics/CoreText | 写出 480×620 PNG，33,337 字节，采样颜色 599 | 无头快照 |
| `./tests/smoke/macos_smoke.sh` | 当前登录用户的 Aqua 桌面 | 找到真实窗口 id 6740、onscreen=1；初始内容 480×620、像素 960×1240、scale=2 | 窗口运行 |
| 同一 smoke 的 `screencapture -l` | 真实窗口 | 初始 PNG 960×1304、113,663 字节、425 色、含 64 px 窗口 chrome | 截图 |
| 同一 smoke 的点击 | 真实窗口 | 计数器 12→13；帧缓冲哈希改变；a11y 为 `"label":"13"`；窗口截图哈希改变 | 窗口运行 + 输入 + 截图 |
| 同一 smoke 的键盘 | System Events 注入 | 依次收到 `N`、`a`、`x` 的 key-down；输入框重绘；截图 960×1304、106,572 字节、412 色 | 窗口运行 + 输入 + 截图 |
| 同一 smoke 的 resize | 真实窗口 | 480×620 → 620×420；像素 1240×840；窗口仍在 `CGWindowList`；截图宽 1240 | 窗口运行 + 截图 |
| 同一 smoke 的 close | 真实窗口 | 事件循环退出码 0；窗口从 `CGWindowList` 消失 | 窗口运行 + 关闭 |
| `.github/workflows/macos.yml` | `macos-latest`（当前为 arm64） | 工作流已加入；CI 只做构建、测试、无头快照和产物身份检查 | CI |

原生 smoke 的关键输出：

```text
PASS window id=6740 onscreen=1 window=6740 onscreen=1 pid=86700 bounds=720,114,480,652 owner=native_counter_smoke title=NaxUI Native Counter
PASS initial state SMOKE state label=initial content=480x620 pixels=960x1240 scale=2 framebuffer=9a081e175288c92d colors=96
PASS initial screenshot bytes=113663 width=960 height=1304 colors=425 hash=f3afe4aba2aecd3278b28c80f33255efdbe6a952745b75ff00c7456ac5e8c87b chrome=64px
PASS click 12->13 framebuffer=c6c6e8c229b490a6 shot=bytes=112800 width=960 height=1304 colors=425 hash=a89b6d9ed677ce0fd6b63fab3d1c0f00b31e560e124fe05f3bb7c66dbabf26a7
PASS input focus framebuffer=c3f9a3d2442102ad
PASS keyboard system-events framebuffer=54bbd53a501fa0fe shot=bytes=106572 width=960 height=1304 colors=412 hash=ef6390230077c972335f43abd5d40b2c3a95cd0e962bb12df4e6b5a63cfc9d31
PASS resize 480x620->620x420 pixels=1240x840 shot=bytes=83836 width=1240 height=904 colors=440 hash=7a8aa62f1fc63870bc7319131b75c6079797f8708a859d16de1e09842e4ed27d
PASS close event-loop exit=0 window-removed
SUMMARY PASS
```

截图和 smoke 产物在 gitignored 的构建目录：

- `build-macos/smoke/initial.png`（960×1304）
- `build-macos/smoke/after-click.png`（960×1304）
- `build-macos/smoke/after-keyboard.png`（960×1304）
- `build-macos/smoke/resized.png`（1240×904）
- `build-macos/snapshot-run/naxui-native-macos.png`（480×620）

仓库内附一张真实窗口截图：`docs/macos-bringup-window.png`，由
`build-macos/smoke/after-keyboard.png` 原样复制而来。它包含窗口标题栏和
真实桌面合成后的窗口像素；正文显示计数器 13、输入框 `Nax`，副标题显示
`macos-cocoa-coregraphics`。

![macOS Cocoa window](macos-bringup-window.png)

## 5. CI

新增 `.github/workflows/macos.yml`，与 Linux/Windows 工作流并行：

- `macos-latest`；GitHub 当前的 `macos-latest` 是 arm64，和 Nax Darwin linker
  只产出 arm64 的限制一致；
- 安装 Homebrew `cmake`/`libuv`，运行固定版本 bootstrap；
- 运行两个 Nax 测试套件；
- 编译 Objective-C 后端，构建 native/portable/headless 和 headless snapshot；
- 运行 `./scripts/build-web.sh` 和 `./tests/smoke/web_smoke.sh`，验证 macOS
  Web 构建和 HTTP smoke；
- 断言产物是 Mach-O arm64、包含 `macos-cocoa-coregraphics`、PNG 为 480×620
  且非平坦；
- 不启动 GUI 窗口、不调用 `screencapture`、不注入键盘，也不运行 Safari，
  因此 CI 绿勾只代表构建、测试、无头渲染和 Web HTTP，不代表窗口/截图/输入
  或真实 Safari 验证。

真实窗口证据只在本文第 4 节的 Aqua 会话结果中成立。后续 PR 的实际 CI
状态以 GitHub checks 为准。

## 6. 后端状态

| 后端 | 本轮构建 | 本轮运行 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（macOS Cocoa + CoreGraphics） | 是 | 是 | 真实窗口、resize、点击、键盘、截图、关闭；本机目标验证 |
| `naxui.native`（Linux GTK3） | Linux 基线 | Linux 历史验证 | 本轮未改动 Linux 运行时行为 |
| `naxui.native`（Windows Win32 + GDI） | Windows 基线 | Windows 历史验证 | 本轮未改动 Windows 后端 |
| portable ABI | 是 | 不是窗口后端 | `portable-stub` |
| `naxui.headless` | 是 | 通过 | 节点树和布局盒 |
| `naxui.gpu`（EGL/GLES2） | Linux 基线 | Linux 历史验证 | macOS 未接 GPU |
| `naxui.web` | 是 | 通过 | macOS 26.3 arm64 上真实 HTTP + Chrome/Edge/Firefox/Safari；见 `docs/web-bringup.md` |
| `naxui.webview` | Linux 基线 | 未实现 | macOS WebView 仍未实现 |

## 7. 已知限制与交接

- 这是 Cocoa + CoreGraphics/CoreText 软件渲染，不是 Metal、GPU 或 glyph atlas；
  圆角/描边和文本都是 CoreGraphics 逐命令绘制。
- IME preedit 目前是空实现，`nu_set_spot`/`nu_preedit_draw` 不驱动系统输入法；
  本轮只验证 printable key-down、编辑键和 System Events 的 ASCII 输入。
- a11y 语义 JSON 只写入进程内缓冲区，没有 `NSAccessibility`/VoiceOver 桥接。
- 没有 macOS WebView 后端；WebView 仍是 Linux GTK3/WebKitGTK 4.1 专属。
  Web 已在 macOS 上单独验证，不能把 Web 结果推断成 WebView 可用。
- pinned Nax 的内部 Darwin linker 只接受 arm64，因此 Intel Mac 和 x86_64
  `macos-latest-large` 不在本轮支持范围；需要使用 arm64 runner。
- System Events 键盘 smoke 需要当前会话授予 Automation/Accessibility；不可用时
  测试会失败。仅当显式设置 `NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS=1` 时才回退到
  进程内 `NSEvent` 注入，并在输出中标注 `synthetic-view-event`。
- 没有签名、公证、安装器、菜单栏应用打包、多窗口或崩溃恢复；本轮提交的是
  可复现源码和构建脚本。
