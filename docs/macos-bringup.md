# macOS bring-up 记录

本文记录 2026-12-05 在 macOS 26.3 arm64 上实际执行过的 NaxUI macOS P1
验证，以及 P2 的 WKWebView 载体验证。Windows、Linux 和 iOS 的行为不能从
本文结果推断；Web 目标由 [`docs/web-bringup.md`](web-bringup.md) 单独记录。
P2 的 macOS WebView 证据单列第 8 节，不能从 P1 的 native/Web 结果推断。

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
| Homebrew | `/opt/homebrew`，运行时使用 libuv `1.53.0` |
| Nax tag | `weekly.2026.49` |
| Nax commit | `ec02d4607d78cb9099b9c92d40aa69c2ace251dc` |
| Nax tarball SHA-256 | `14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787` |
| Nax 编译器 | `.toolchain/nax-src/build/nax`，`nax v0.7.4 - release build 2026-12-05` |
| Nax runtime | `.toolchain/nax-src/lib/darwin_arm64/libruntime.a` |
| 仓库 | `wzzc-dev/NaxUI`，分支 `wzzc-dev/naxui-macos-p1`，基线 `011a822` |

最终窗口、截图和输入验证都在本机原生 macOS 进程中完成。没有使用 Linux/Windows
交叉编译产物，也没有把无头 PNG 当作真实窗口截图。

## 2. 固定工具链与复现

`scripts/bootstrap-nax.sh` 按宿主分派：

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

macOS 构建和验证命令：

```bash
./scripts/test-nax-macos.sh
xcrun clang -fobjc-arc -fblocks -fsyntax-only -Wall -Wextra \
  -Wno-unused-parameter native/macos.m
xcrun clang -fobjc-arc -fblocks -fsyntax-only -Wall -Wextra \
  -Wno-unused-parameter -DNAXUI_MACOS_TEST_CONTROL native/macos.m
xcrun clang -fobjc-arc -fblocks -fsyntax-only -Wall -Wextra \
  -Wno-unused-parameter webview/macos.m
./scripts/build-native-macos.sh
./scripts/build-webview.sh tests/webview_runtime/webview_runtime.n \
  build-macos/webview_runtime_smoke
./scripts/build-portable-macos.sh
./scripts/build-headless-macos.sh
./scripts/build-web.sh
```

`build-native-macos.sh` 用 `-fobjc-arc -fblocks` 编译 `native/macos.m`，同时
编译一份启用 `NAXUI_MACOS_TEST_CONTROL` 的 smoke 二进制；两者都链接
`Cocoa`、`CoreText`、`ImageIO`、`Metal` 和 `QuartzCore`。headless 快照也由
同一份 Cocoa + CoreGraphics 后端生成，只是调用
`nu_snapshot_begin`/`nu_snapshot_end`，不创建窗口。P2 的
`build-webview.sh` 在 Darwin arm64 上编译 `webview/macos.m`，并通过 pinned
Nax 链接 `Cocoa`、`Foundation`、`WebKit`、`CoreGraphics` 和 `-lobjc`。

无 GUI 的确定性协议检查：

```bash
mkdir -p build-macos/protocol-run
(cd build-macos/protocol-run && ../macos_protocols)
```

该命令验证 `NSTextInputClient` 的 marked text/caret/commit/cancel、Cocoa
`NSAccessibilityElement` 树，以及 Metal 离屏渲染和 PNG 读回。没有 Metal 设备
时输出 `METAL offscreen unavailable` 和 `metal=0 metal-available=0`，不会
伪装成 Metal 成功。

无头 CoreGraphics 快照：

```bash
mkdir -p build-macos/snapshot-run
(cd build-macos/snapshot-run && ../macos_snapshot)
sips -g pixelWidth -g pixelHeight build-macos/snapshot-run/naxui-native-macos.png
```

真实窗口 smoke：

```bash
./tests/smoke/macos_smoke.sh
```

smoke 需要当前登录用户的 Aqua 会话、Screen Recording 权限和 Automation/
Accessibility 权限。它先验证 Metal drawable 首帧，再用 `CGWindowList` 找到
真实窗口、用 `screencapture -l` 截图，并验证点击、IME、键盘、resize、
CoreGraphics 强制回退和关闭。

## 3. 后端实现

### 3.1 Cocoa 窗口、Metal present 与 glyph atlas

`native/macos.m` 使用 AppKit/Cocoa 的 `NSApplication`、`NSWindow` 和翻转
坐标的自定义 `NSView`。共享的 `node_t`、`canvas_t`、布局、绘制命令和事件
分发仍由 `core` 与 `native/native.n` 提供，macOS 文件只实现既有 `nu_*`
ABI。

本轮 Metal 路径把**窗口文本**升级为真实的 glyph-atlas GPU 路径，但非文字
图元仍是 CoreGraphics 软件光栅，因此整体仍是混合渲染：

1. Metal + atlas 可用时，`nu_text` 不立即调用 CoreText，而是把文本和裁剪
   信息放进有界命令队列；超出队列/单条文本上限时，本帧整体退回软件文本，
   避免部分文本走不同路径；
2. `nui_metal_present` 用 `CTLine`/`CTRun` 取出字形、字体和相对 advance；
   只有 cache miss 的字形才由 CoreGraphics/CoreText 光栅化；
3. 字形按 `(PostScript font, size, weight, glyph)` 缓存到单通道 R8 coverage
   atlas，采用 shelf 装箱和脏矩形跟踪；初始 1024×1024，最大 4096×4096，
   翻倍时保留已有位置，到上限后清空并重放当前帧，内存有界；
4. 每个字形生成带 UV/颜色的三角形 quad，Metal pipeline 采样 R8 atlas，
   按裁剪 scissor 分批绘制到 `CAMetalLayer` 的 drawable；
5. 不含 deferred 文本的 RGBA 背景帧只在 hash 变化时上传；atlas 只上传新增
   或重建后的脏矩形，所以重复文本不再产生每帧整帧纹理上传；
6. 矩形、圆角、描边和线段仍由 `CGBitmapContext` + CoreGraphics 生成背景帧；
   文本、CJK/Latin fallback 字体和 advance 都来自同一条 CoreText line，
   `nu_measure_text` 不变，布局宽度与 quad 位置使用同一组 advances；
7. 只有 `nextDrawable`、命令缓冲区提交和完成都成功后，运行时 backend 才
   标记为 `metal`，并打印 `RENDER backend=metal first-frame=1 ... text=glyph-atlas`。

回退边界：`NAXUI_MACOS_RENDER=coregraphics`、Metal 设备/队列/shader/pipeline/
texture/drawable 失败、atlas 初始化失败或 atlas 重放失败时，清空 deferred
命令并用 CoreText 直接绘制到 RGBA 帧缓冲，再走 `NSImage` 路径。文本命令队列
超限时同样在当帧全部走软件绘制，避免 caret/selection 与字形位置分叉。
显示器 backing scale 改变时，现有 atlas 会被销毁并按新像素比例重建，避免
Retina/非 Retina 切换后继续复用旧分辨率字形。

运行时状态通过以下 API/输出可观察：

- `native.present_backend_name()`：`metal` 或 `coregraphics`；
- `native.present_backend_reason()`/状态行 `reason=`：回退原因；
- `present-frames` 和 `metal-frames`：成功 present 的累计帧数；
- `NAXUI_MACOS_RENDER=coregraphics`：强制 CoreGraphics/NSImage 回退；
- `native.metal_available()`：系统默认 Metal 设备是否存在。

任何设备、队列、shader、pipeline、texture、drawable 或命令缓冲区错误都会
切换到 CoreGraphics/NSImage，并打印
`RENDER backend=coregraphics fallback=1 reason=...`。resize 后
`CAMetalLayer` 的 `frame`/`drawableSize` 会更新，
新的帧继续走 Metal；smoke 验证 resize 后仍是 `render=metal` 且
`metal-frames` 增加。

`nu_metal_selftest()` 不依赖窗口：创建 128×128 render target，渲染四象限
红/绿/蓝/白，blit 读回并检查四色、PNG 写出和哈希。它用真实
`MTLCommandBuffer` 完成和 `MTLBlitCommandEncoder` 读回，不只检查设备存在。

同一协议二进制还运行 `nu_atlas_selftest()` 和 `nu_atlas_benchmark()`，二者不
依赖窗口和 Metal drawable：

- `nu_atlas_selftest()` 把 `Atlas 日本 国 g A — 你好` 分别通过 atlas quad
  合成和旧的 `CTLineDraw` 软件路径渲染到 800×120 alpha mask，按 3×3 邻域
  检查 90% 以上覆盖互相命中；同时断言第二次遍历零新光栅、CJK/Latin glyph
  数/atlas occupancy 一致，并用 32×32 小 atlas 验证溢出、翻倍、最大值失败和
  reset 后重新插入。它在工作目录写出 `naxui-glyph-atlas.png` 与
  `.old.png` 供人工对照；
- `nu_atlas_benchmark()` 用 480×620、60 帧的重复混合文本比较旧 macOS 每帧
  整帧上传与新路径“背景一次 + atlas 脏矩形一次”的纹理上传量，输出 upload
  bytes 和 reduction。

### 3.2 IME preedit

`NaxUIView` 实现 `NSTextInputClient`，并用 `NSTextInputContext` 接管非
Command/Control 键盘事件：

- `setMarkedText:selectedRange:replacementRange:` 更新 marked text、UTF-16
  光标和 UTF-8 caret 字节偏移；
- `insertText:replacementRange:` 清 preedit，并通过 `nu_event_text` 的文本
  事件提交给共享 Nax 输入模型；
- `unmarkText`、`hasMarkedText`、`markedRange`、`selectedRange`、
  `attributedSubstringForProposedRange` 和
  `firstRectForCharacterRange` 提供 Cocoa 输入法所需协议；
- `doCommandBySelector:` 映射删除、换行、Tab、方向键、Home/End 和取消；
- 焦点变化和窗口失焦会调用 `nu_preedit_reset`，避免旧 marked text 残留；
- Nax 侧新增 redraw 事件码 `8`；焦点绘制时每帧调用 `nu_set_spot`，preedit
  在 caret 位置绘制文本、下划线和光标。

确定性 smoke hook 不依赖系统输入法，直接调用同一套 `NSTextInputClient`
方法，并检查：

```text
IME selftest ok=1 mark-text=にほん mark-bytes=6 mark-utf16=3 \
  commit=日本 commit-event=1 cancel=1
```

smoke 的 test-control 还覆盖 `ime-mark`、`ime-select`、`ime-commit`、
`ime-cancel`，并验证 marked text 重绘、caret 移动、取消恢复和提交进入共享
模型。

真实桌面键盘路径也在本机执行：System Events 输入 `Nax` 时，当前输入源把
ASCII 作为 marked text 依次送成 `N`、`Na`、`N'a'x`，随后 Return 提交
`Nax`。这说明真实 `NSTextInputContext` 路径被走通，但不是对某个具体日文/
中文输入法的完整 IME 验收。系统若没有 Automation/Accessibility 权限，
smoke 会失败；仅在显式设置 `NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS=1` 时才回退到
进程内 `NSEvent` 注入，并标注 `synthetic-exact-text`，不能把该回退当成
系统 IME 证明。

本机这次运行仍出现一条非致命运行时日志：

```text
error messaging the mach port for IMKCFRunLoopWakeUpReliable
```

输入、marked text 和提交都成功；该日志作为 macOS IMK 的剩余观察项记录，
不作为成功率或 VoiceOver/IME 完整性的证据。

### 3.3 NSAccessibility bridge

`nu_set_a11y_json` 接收 Nax 生成的 role/label/hint/value/children JSON，
用 `NSJSONSerialization` 解析，并为每个节点创建真实的
`NSAccessibilityElement`。当前映射包括：

- `button` → `AXButton`
- `textbox` → `AXTextField`
- `checkbox` → `AXCheckBox`
- `progressbar` → `AXProgressIndicator`
- `grid` → `AXGrid`
- `list` → `AXList`
- `text` → `AXStaticText`
- `separator` → `AXSplitter`
- 其他 → `AXGroup`

元素会设置 `accessibilityLabel`、`accessibilityHelp`、
`accessibilityValue`（textbox/progressbar 缺省回退到 label）、
`accessibilityIdentifier`、parent/child 关系和屏幕 frame；JSON 更新后发送
`NSAccessibilityLayoutChangedNotification`。这是 Cocoa accessibility 树桥接，
不是屏幕阅读器完整适配。

确定性验证使用 `nu_a11y_selftest()` 和 `a11y-native` Cocoa test hook，直接
查询 `g_view.accessibilityChildren`，检查 root、嵌套 group、button、
textbox、role、label、hint 和 value。没有使用 AppleScript/AXUIElement 做
VoiceOver 会话审计，因此本文不声称 VoiceOver parity。

### 3.4 事件、resize 与回退

- 窗口生命周期：常规激活策略、标题栏、可关闭/可缩放窗口、主菜单 Quit、
  `NSWindowDelegate` 的 resize/close 回调和手动 `nu_open`/`nu_close`；
- 事件循环：`nu_poll` 从 `NSApplication` 抽取并分发 Cocoa 事件，再消费
  后端事件队列；关闭按钮先投递 `close`，由共享循环退出而不是直接终止进程；
- 输入：鼠标点击、滚轮（优先滚动指针下的滚动容器，否则滚动窗口内容）、
  IME 文本、编辑键、Command/Ctrl+A/C/X/V；
- 窗口视口：超过窗口高度的根内容可用滚轮或方向键/PageUp/PageDown/Home/End
  滚动，绘制和命中测试都裁剪到内容视口，不会滚出 24 px 外边距；
- 平台服务：NSPasteboard 剪贴板、PNG 快照、裁剪栈、a11y JSON 缓冲区；
- resize：`windowDidResize` → `nu_event_push_resize` → Nax 重新布局/命中
  测试/重绘，帧缓冲按新内容尺寸重新分配，不保留初始尺寸；
- 回退：`NAXUI_MACOS_RENDER=coregraphics` 或 Metal 初始化/提交失败时，
  通过 `NSImage` 走 CoreGraphics 绘制，并保留相同的 `nu_*` ABI。

## 4. 实际证据

“构建”只表示编译/链接；“运行”表示进程真的启动；“窗口运行”表示
`CGWindowList` 找到真实屏幕上的窗口；“截图”表示对
`screencapture -l <window-id>` 产生的真实窗口像素做尺寸、颜色和哈希检查；
“输入”表示点击、IME 或键盘事件进入 Cocoa 视图并改变共享模型/帧缓冲。

| 命令 | macOS 环境 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `./scripts/bootstrap-nax.sh` | macOS 26.3 arm64 + Xcode 26.3 + CMake 4.2.1 + libuv 1.53.0 | SHA-256 校验通过；构建 `nax v0.7.4` 和 `darwin_arm64/libruntime.a` | 工具链构建 |
| `./scripts/test-nax-macos.sh` | 无窗口，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 | 运行（单元测试） |
| 两次 `xcrun clang -fsyntax-only ... native/macos.m` | Apple clang 17；普通和 `-DNAXUI_MACOS_TEST_CONTROL` 变体 | 两份语法检查均通过，无警告/错误 | 编译检查 |
| `./scripts/build-native-macos.sh` | Apple clang 17 + Nax Darwin linker | `native_counter`、`native_counter_smoke`、`macos_snapshot`、`macos_protocols` 均为 Mach-O 64-bit arm64，含 `macos-cocoa-metal-coregraphics` 标记；本次分别 1,839,504 / 1,900,528 / 1,603,504 / 743,920 字节 | 仅构建 |
| `./scripts/build-portable-macos.sh` + `./build-macos/native_counter_portable` | 无窗口 | 构建成功；打印 `portable-stub` 和 no-window 消息，退出 0 | 无头运行 |
| `./scripts/build-headless-macos.sh` + `./build-macos/headless_report` | 无窗口 | 输出 `column` 节点树和 `0 @ 0,0 178x134` 布局盒 | 无头运行 |
| `./scripts/build-web.sh` + `./tests/smoke/web_smoke.sh` | HTTP/curl | 构建成功；`text/html; charset=utf-8`，滚动 `0->40->50`，scroll listener 存在 | 无头运行 |
| `mkdir -p build-macos/protocol-run && cd build-macos/protocol-run && ../macos_protocols` | 无窗口，Metal device 可用 | IME=1、A11Y=1、Metal offscreen=1、atlas=1、benchmark=1；128×128 四色 PNG、800×120 atlas/old PNG、60 帧重复文本上传字节对比 | 运行（确定性协议） |
| `mkdir -p build-macos/snapshot-run && cd build-macos/snapshot-run && ../macos_snapshot` | 无窗口，CoreGraphics/CoreText | 写出 480×620 PNG，33,383 字节，采样 599 色 | 无头快照 |
| `./tests/smoke/macos_smoke.sh` | 当前登录用户的 Aqua 桌面 | 找到真实窗口、onscreen=1；Metal first-frame=1，drawable 960×1240，`text=glyph-atlas glyphs=12 quads=117 atlas=1024x1024 atlas-glyphs=85` | 窗口运行 + Metal 首帧 |
| 同一 smoke 的 `screencapture -l` | 真实窗口 | 初始 PNG 960×1304、113,425 字节、536 色、含 64 px chrome | 截图 |
| 同一 smoke 的点击 | 真实窗口 | 计数器 12→13；`framehash` 改变；窗口截图改变 | 窗口运行 + 输入 + 截图 |
| 同一 smoke 的 IME | 真实窗口 + 确定性 `NSTextInputClient` hook | marked `にほん`、caret 3→1 UTF-16、取消恢复、提交 `日本`；截图 960×1304、523 色 | 窗口运行 + IME + 截图 |
| 同一 smoke 的键盘 | System Events 真实输入源 | 依次收到 marked `N`/`Na`/`N'a'x`，Return 提交 `Nax`；截图 960×1304、534 色 | 窗口运行 + 真实输入源 |
| 同一 smoke 的 resize | 真实窗口 | 480×620 → 620×420；像素 1240×840；`render=metal`；截图 1240×904、554 色 | 窗口运行 + Metal resize + 截图 |
| 同一 smoke 的 forced fallback | 真实窗口，`NAXUI_MACOS_RENDER=coregraphics` | `render=coregraphics reason=forced-by-env`；截图 960×1304、426 色 | 窗口运行 + 回退 |
| 同一 smoke 的 close | 真实窗口 | 事件循环退出码 0；窗口从 `CGWindowList` 消失 | 窗口运行 + 关闭 |
| `.github/workflows/macos.yml` | `macos-latest` arm64 | CI 新增语法检查、协议测试、条件 Metal probe、marker 和无头快照检查；不启动 GUI | CI |

### Metal 首帧、状态和截图

```text
RENDER backend=metal first-frame=1 frames=1 drawable=960x1240 device=Apple M4 \
text=glyph-atlas glyphs=12 quads=117 atlas=1024x1024 atlas-glyphs=85
SMOKE state label=initial content=480x620 pixels=960x1240 scale=2 \
framebuffer=e470e3d76dd34278 framehash=54c4d760145b3f51 colors=16 render=metal present-frames=1 \
metal-frames=1 reason=-
PASS initial screenshot bytes=113425 width=960 height=1304 colors=536 \
hash=6ab460c0277ba90fa01c75f5fb2f16c5ff3618dc202989fb94bb359870fd804f chrome=64px
```

`framehash` 是软件帧缓冲 hash 与 deferred 文本命令签名的组合。atlas 文本不再
写入 `CGBitmapContext`，所以只比较 `framebuffer` 会漏掉文本-only 变化；smoke
用 `framehash` 验证点击、IME、键盘和滚动后的状态变化，`framebuffer` 仍保留
用于观察非文字图元。

Metal 离屏确定性读回：

```text
METAL offscreen ok=1 device=Apple M4 size=128x128 quadrants=4 colors=4 \
hash=93b557e4ede98383 png=./naxui-metal-probe.png
GLYPH atlas-selftest ok=1 text="Atlas 日本 国 g A — 你好" quads=13 unique=12 \
rasters=12 second-rasters=0 occupancy=22359 atlas=512x512 \
old-pixels=11185 atlas-pixels=11185 overflow-glyphs=4 grew=1 \
rebuilds=0 png=./naxui-glyph-atlas.png
GLYPH atlas-benchmark ok=1 text="NaxUI 你好 日本 atlas 123" frames=60 \
frame=480x620 quads=17 unique-glyphs=15 rasters=15 second-rasters=0 \
old-texture-uploads=60 old-upload-bytes=71424000 \
atlas-texture-uploads=2 atlas-upload-bytes=1193630 \
saved-bytes=70230370 reduction=98%
[macos-protocols] ime=1 a11y=1 metal=1 metal-available=1 atlas=1 benchmark=1
```

probe 文件为 128×128 RGBA PNG，621 字节；BMP 像素统计
`colors=4 sha256=c7394dbfd5a5901e588d342847bfc8e204a6924c4470862d4fd332288877f285`；
PNG 文件 SHA-256 为
`44e14cc1be34cd27320cd9b863cefd78855b649c72743e79ba8f80d95ad7a3b5`。

`naxui-glyph-atlas.png` 和 `naxui-glyph-atlas.png.old.png` 都是 800×120 RGBA
PNG；仓库内分别复制为 `docs/macos-glyph-atlas.png` 和
`docs/macos-glyph-atlas-old.png`。旧路径像素覆盖率与 atlas 输出一致
（`old-pixels=11185 atlas-pixels=11185`），二者的人工对照见本节末尾。

无头快照为 480×620 RGBA PNG，33,383 字节；BMP 像素统计
`colors=599 sha256=b04563f7e8bafa7140abd4cf18dcb2eefb4dfcbbe2ae4cc5d90728cf7d4c2f47`；
PNG 文件 SHA-256 为
`d52c560412be3df10a90ab26c0fcaad3e825ee492dcd6749a87a8bbb64aedda9`。

### IME、键盘、resize 和回退

```text
PASS IME marked text にほん caret-utf16=3 caret-bytes=9 \
shot=bytes=117053 width=960 height=1304 colors=563 \
hash=6b29be63713439c08074291678d032a8a63e2ec1271caae2b544ee243d235d7f
PASS IME caret move caret-utf16=1 caret-bytes=3 framebuffer=79007301eb1c7c6c
PASS IME cancel restored framebuffer=1c4694a52c2d28d3
PASS IME commit 日本 framebuffer=d66ef7a7385f570f \
shot=bytes=107658 width=960 height=1304 colors=523 \
hash=8b3a1ce9445fc73679f2102a93279dcff2916e7ce3df3b97cc71d64ad20e806d
PASS keyboard system-events framebuffer=67d8935b10bd183d \
shot=bytes=111092 width=960 height=1304 colors=534 \
hash=fa13016287999848a63c1ea1459bf03952f1cbc853443789b271ed5d0cc5f889
PASS resize 480x620->620x420 pixels=1240x840 \
shot=bytes=81704 width=1240 height=904 colors=554 \
hash=850dce1acc8b951bab5de6eebe75645c3ab8cf32b6400f95958283f5496c139e
PASS CoreGraphics fallback render=coregraphics reason=forced-by-env \
shot=bytes=114025 width=960 height=1304 colors=426 \
hash=d6c9e4385cb159f73e94aa3d0d5ddf504c2a647ff953f5b13cb385e20805186e
PASS close event-loop exit=0 window-removed
SUMMARY PASS
```

窗口截图和 smoke 产物在 gitignored 的构建目录：

- `build-macos/smoke/initial.png`（960×1304）
- `build-macos/smoke/after-ime-mark.png`（960×1304）
- `build-macos/smoke/after-ime-commit.png`（960×1304）
- `build-macos/smoke/after-keyboard.png`（960×1304）
- `build-macos/smoke/resized.png`（1240×904）
- `build-macos/smoke/fallback.png`（960×1304）
- `build-macos/snapshot-run/naxui-native-macos.png`（480×620）

仓库内新增真实窗口 atlas 证据：`docs/macos-glyph-atlas-window.png`，由
`build-macos/smoke/after-ime-commit.png` 原样复制而来。它包含窗口标题栏和
真实桌面合成后的窗口像素；正文显示计数器 13、focused 输入框 `日本`、
Latin/CJK 文案和按钮，文本由 Metal atlas quad 绘制。

![macOS Metal glyph-atlas window](macos-glyph-atlas-window.png)

确定性 atlas 对照（左为 atlas quad 合成，右为旧 `CTLineDraw` 软件路径）。
两者都是 800×120 单通道覆盖率放大后的 RGBA：

![atlas glyph render](macos-glyph-atlas.png)

![old CoreText glyph render](macos-glyph-atlas-old.png)

### Accessibility 证据

```text
A11Y selftest ok=1 count=2 root-label=根 child0-role=AXGroup \
child0-label=卡片 child0-children=1 nested-role=AXTextField nested-value=名字
SMOKE a11y-native label=after-click count=8 root-role=AXGroup root-label=group
SMOKE a11y-native child0 role=AXStaticText label=NaxUI · Native ...
SMOKE a11y-native child3 role=AXTextField label=你的名字 ...
SMOKE a11y-native child7 role=AXProgressIndicator label=progressbar ...
```

这是 Cocoa `accessibilityChildren` 的直接查询结果；没有运行 VoiceOver 会话，
因此只声称最小 NSAccessibility 桥接，不声称 VoiceOver parity。

## 5. CI

`.github/workflows/macos.yml` 与 Linux/Windows 工作流并行：

- `macos-latest` arm64；安装 Homebrew `cmake`/`libuv`，运行固定版本
  bootstrap；
- 运行两个 Nax 测试套件；
- 编译普通和 `NAXUI_MACOS_TEST_CONTROL` 两份 Objective-C 后端，并对
  `native/glyph_atlas.c` 做 `-Wall -Wextra` 语法检查；
- 编译 `webview/macos.m`，并检查 `tests/smoke/webview_smoke_macos.sh` 的
  shell 语法；
- 构建 native/portable/headless/protocol targets、headless snapshot 和
  `webview_runtime_smoke` WebView target；
- 运行 `macos_protocols`，断言 IME=1、A11Y=1、atlas=1、benchmark=1；
  检查 800×120 atlas/old PNG 和 benchmark 输出；Metal device 可用时断言
  offscreen Metal=1、128×128 四色 PNG；不可用时接受并明确输出
  `metal=0 metal-available=0 atlas=1 benchmark=1`；
- 运行 `./scripts/build-web.sh` 和 `./tests/smoke/web_smoke.sh`；
- 断言四份 Mach-O 产物是 arm64、包含
  `macos-cocoa-metal-coregraphics`；
- 断言 WebView 产物是 arm64 Mach-O、`otool -L` 含 WebKit framework、包含
  `webview-macos-wkwebview` marker；
- 不启动 GUI 窗口、不调用 `screencapture`、不注入键盘，也不运行 VoiceOver。

因此 CI 绿勾只代表构建、core/alignment 测试、确定性 IME/a11y/Metal/atlas
探针、上传字节基准、无头渲染、Web HTTP 和 WebView 构建/静态检查，不代表
真实 WKWebView 窗口、JS eval、双向消息、窗口截图、System Events 输入、
Metal drawable resize、VoiceOver 或完整输入法矩阵。真实窗口 atlas 证据只
在本文第 4 节和第 8 节的 Aqua 会话结果中成立。

## 6. 后端状态

| 后端 | 本轮构建 | 本轮运行 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（macOS Cocoa + Metal present） | 是 | 是 | 真实窗口、Metal first-frame、CoreText R8 glyph atlas 文本、resize、点击、IME、键盘、截图、Cocoa a11y；本机目标验证 |
| `naxui.native`（macOS CoreGraphics fallback） | 是 | 是 | `NAXUI_MACOS_RENDER=coregraphics` 强制真实窗口路径；截图非空 |
| `naxui.native`（Linux GTK3） | Linux 基线 | Linux 历史验证 | 本轮新增跨后端 ABI stub，未重新执行 Linux GUI |
| `naxui.native`（Windows Win32 + GDI） | Windows 基线 | Windows 历史验证 | 本轮新增跨后端 ABI stub，未重新执行 Windows GUI |
| portable ABI | 是 | 不是窗口后端 | `portable-stub` |
| `naxui.headless` | 是 | 通过 | 节点树和布局盒 |
| `naxui.gpu`（EGL/GLES2） | Linux 基线 | Linux 历史验证 | macOS 的 GPU 路径只做帧缓冲 present，不复用 EGL |
| `naxui.web` | 是 | 通过 | macOS HTTP smoke；真实浏览器矩阵见 `docs/web-bringup.md` |
| `naxui.webview`（macOS Cocoa + WKWebView） | 是 | 是 | 真实窗口、HTML 首屏、`evaluateJavaScript`/`last_eval=42`、双向消息、窗口截图和干净退出；本机目标验证，CI 只做构建/静态检查 |

## 7. 已知限制与交接

- macOS Metal 文本已经是 CoreText 逐字形 R8 atlas + textured quads，不是
  每帧整帧文本纹理；但矩形/圆角/描边/线段仍由 CoreGraphics 软件帧缓冲生成，
  颜色 emoji 不走 alpha-only atlas，也没有 GPU 矢量图和图片管线。
- IME 已走真实 `NSTextInputClient`/`NSTextInputContext`，并用当前输入源观察到
  ASCII marked text 和 Return 提交；尚未建立日文/中文等多个真实输入法的
  自动化矩阵，不能声称完整 IME parity。
- 本机出现非致命 `IMKCFRunLoopWakeUpReliable` mach port 日志；成功路径不受
  影响，但仍是 macOS IMK 的观察项。
- NSAccessibility 是 JSON → `NSAccessibilityElement` 的最小桥接；子元素 frame
  由父 frame 的纵向切分近似，不是 Nax 布局盒的精确映射，也没有 VoiceOver
  会话审计。
- CI 不执行 GUI、截图、System Events 输入或 VoiceOver；这些证据只在本机
  Aqua 会话成立。
- System Events 键盘 smoke 需要 Automation/Accessibility 权限；不可用时
  只有显式 `NAXUI_MACOS_ALLOW_SYNTHETIC_KEYS=1` 才使用进程内事件回退，并
  标注为 synthetic。
- macOS WKWebView 载体已在 matching-host Aqua 会话验证，但 CI 不运行
  WKWebView GUI、JS eval、双向消息或截图；WebView 只是系统 WKWebView，
  不是 Safari 或多浏览器矩阵，也没有 WebView 内 IME/点击自动化证据。
- pinned Nax 的内部 Darwin linker 只接受 arm64，因此 Intel Mac 和 x86_64
  `macos-latest-large` 不在本轮支持范围；需要使用 arm64 runner。
- 打包脚本支持可选 `codesign`（配置 `NAXUI_MACOS_SIGNING_IDENTITY` 时），但
  没有 notarization、Hardened Runtime/entitlements、安装器、菜单栏应用打包、
  多窗口或崩溃恢复；未配置签名时产物记录 `signing: skipped`。本轮提交的是
  源码、测试和本机证据。

## 8. macOS WebView P2 addendum (2026-12-05)

本节只记录 WKWebView 载体本身。它复用现有 `naxui.webview` C ABI，不修改
Linux WebKitGTK、Windows WebView2 或 Cocoa native renderer 的公开 ABI。
分支为 `naxui-macos-webview-p2`，基线
`1f5e3f3dd7599c0244c127f9979a6f44c716444e`；主机、OS、Xcode、Apple clang
和 pinned Nax 与第 1 节相同（macOS `26.3` build `25D125`、Xcode `26.3`
build `17C529`、arm64、Nax `v0.7.4`）。

### 8.1 实现边界

- `webview/macos.m` 用 ARC Objective-C 创建真实
  `NSApplication`/`NSWindow` 和 `WKWebView`；窗口、标题、内容尺寸、关闭和
  destroy 都在主线程处理。
- `set_html` 调用 `loadHTMLString:baseURL:nil`；`navigate` 解析真实
  `NSURL` 后调用 `loadRequest`；`eval` 用
  `evaluateJavaScript:completionHandler:`，把返回值的 JSON fragment 写入
  `last_eval`（本次 `42`）。JavaScript 异常会写入 `diagnostic` 并清空
  `last_eval`。
- `WKUserContentController` 注册 `naxui` message handler，并在 document
  start 注入 `window.naxui.post` 和 `window.naxui.receive`。page→native
  使用与 Linux/Windows 相同的 32 槽、每槽 4096 字节 FIFO。
- native→page 在导航完成前保留在 64 项 outbound 队列；页面 ready 后按
  FIFO 顺序用 `evaluateJavaScript` 调用
  `window.naxui.receive(<JSON string>)`，投递成功后才移出队列。
- `ready` 要求 live `WKWebView` 和可见 `NSWindow`；
  `window_visible` 查询真实 `NSWindow.isVisible` 和 window number。缺
  WKWebView、无 active display、主线程不符或窗口未上屏时 `create` 返回
  null，`diagnostic` 给出可复现前置条件，不会伪装 ready。
- 这是系统 WKWebView 载体，不是 Metal/GPU 文本渲染，也不是 Safari 或多
  浏览器矩阵；没有 WebView 内 IME、点击、剪贴板或 DevTools 自动化证据。

### 8.2 精确构建命令与产物

```bash
./scripts/build-webview.sh \
  tests/webview_runtime/webview_runtime.n \
  build-macos/webview_runtime_smoke
```

脚本按宿主分派：Darwin arm64 用
`xcrun clang -fobjc-arc -fblocks -O2 -Wall -Wextra -Wno-unused-parameter`
编译 `webview/macos.m`，再通过 pinned Nax
`--target darwin_arm64` 链接
`-framework Cocoa -framework Foundation -framework WebKit
-framework CoreGraphics -lobjc`。Linux 路径保持原样。

本次产物：

```text
build-macos/webview_runtime_smoke: Mach-O 64-bit executable arm64
built webview_runtime_smoke (712256 bytes)
```

`otool -L` 包含
`/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit`；`strings`
包含 marker `webview-macos-wkwebview`。

### 8.3 真实窗口 smoke

```bash
./tests/smoke/webview_smoke_macos.sh -Require
```

smoke 构建并启动真实 WKWebView，等待 `pump` 驱动到 ready，用
`CGWindowList` 找到 on-screen window，再用 `screencapture -l` 抓真实窗口。
`-Require` 在无 GUI、无 active display 或无 Screen Recording 权限时失败；
不加 `-Require` 时才显式 `SKIP`。本次关键输出：

```text
PASS window id=7363 onscreen=1 window=7363 onscreen=1 pid=49373 \
bounds=560,119,560,512 owner=webview_runtime_smoke \
title=NaxUI WebView Runtime Smoke
PASS screenshot bytes=64414 width=1120 height=1024 colors=330 \
pixel-sha256=c67268f5077b28a93fbd341b1ed12f9a739f0fd7dc28792c611fb716603485f7 \
png-sha256=6ac1a5a4908e85320e2cd944a1310cb18ad5e4895a05ce5199d0b0744435fd38 \
path=build-macos/smoke/webview/webview-runtime.png
webview: webview-macos-wkwebview macOS Version 26.3 (Build 25D125) \
window id=7363 content=800x600 ready=1
[webview-smoke] diagnostic: WKWebView available on macOS Version 26.3 \
(Build 25D125) with 1 active display(s); creating a window also requires \
main-thread AppKit and a logged-in Aqua session.
[webview-smoke] runtime=ready visible=1
[webview-smoke] window-visible=1
[webview-smoke] message=page-ready
[webview-smoke] page->native=page-ready
[webview-smoke] message=eval:42
[webview-smoke] eval=eval:42
[webview-smoke] last-eval=42
[webview-smoke] message=ack:native->page
[webview-smoke] native->page=ack:native->page
[webview-smoke] listener=naxui-message detail=native->page
[webview-smoke] message=ack:native->page-2
[webview-smoke] native->page-2=ack:native->page-2
[webview-smoke] ready
[webview-smoke] clean-exit
SUMMARY PASS: real WKWebView window, eval=42, page->native, native->page, \
window-visible=1, screenshot validated, clean-exit
```

`content=800x600` 是创建时默认尺寸日志；Nax 随后调用
`webview.set_size(560, 480)`，所以 CGWindow 内容区是 560×480，整窗
bounds 512 高（32 px 标题栏）。Retina scale=2 使截图为 1120×1024，其中
内容区 1120×960、标题栏 64 px。截图不是无头 PNG，也不是纯 WKWebView
snapshot。

仓库内附本次真实窗口截图：

![macOS WKWebView runtime smoke](macos-webview-bringup-window.png)

### 8.4 回归与 CI 边界

| 检查 | 结果 |
| --- | --- |
| `./scripts/test-nax-macos.sh` | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 |
| `./scripts/build-native-macos.sh` | `native_counter`、`native_counter_smoke`、`macos_snapshot`、`macos_protocols` 均为 Mach-O arm64 |
| `(cd build-macos/protocol-run && ../macos_protocols)` | `IME selftest ok=1`、`A11Y selftest ok=1`、`METAL offscreen ok=1`、`GLYPH atlas-selftest ok=1`、`GLYPH atlas-benchmark ok=1`、`atlas=1 benchmark=1` |
| `./tests/smoke/macos_smoke.sh` | Metal first-frame `text=glyph-atlas`、点击、IME、键盘、resize、forced CoreGraphics fallback 和关闭均 `PASS` |

`.github/workflows/macos.yml` 新增 `webview/macos.m` 语法检查、
`webview_smoke_macos.sh` shell 语法检查、WebView target 构建，以及
Mach-O arm64、WebKit framework 链接和 `webview-macos-wkwebview` marker
检查。GitHub Actions 不运行真实 WKWebView GUI、JS eval、双向消息或
`screencapture`；这些是 matching-host local-only 证据，不写成 CI runtime
claim。
