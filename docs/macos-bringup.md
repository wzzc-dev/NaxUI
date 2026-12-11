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
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/desktop_smoke" \
  ./scripts/build-native-macos.sh examples/desktop/desktop.n build-macos/desktop
./tests/smoke/macos_desktop_smoke.sh
```

`build-native-macos.sh` 用 `-fobjc-arc -fblocks` 编译 `native/macos.m`，同时
编译一份启用 `NAXUI_MACOS_TEST_CONTROL` 的 smoke 二进制；两者都链接
`Cocoa`、`CoreText`、`ImageIO`、`Metal`、`QuartzCore`、`Carbon` 和
`UserNotifications`。headless 快照也由同一份 Cocoa + CoreGraphics 后端生成，只是调用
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
4. 每个普通字形生成带 UV/颜色的三角形 quad，Metal pipeline 采样 R8 atlas，
   按裁剪 scissor 分批绘制到 `CAMetalLayer` 的 drawable；
5. 不含 deferred 文本的 RGBA 背景帧只在 hash 变化时上传；atlas 只上传新增
   或重建后的脏矩形，所以重复文本不再产生每帧整帧纹理上传；
6. 矩形、圆角、描边和线段仍由 `CGBitmapContext` + CoreGraphics 生成背景帧；
   文本、CJK/Latin fallback 字体和 advance 都来自同一条 CoreText line，
   `nu_measure_text` 不变，布局宽度与 quad 位置使用同一组 advances；
7. 只有 `nextDrawable`、命令缓冲区提交和完成都成功后，运行时 backend 才
   标记为 `metal`，并打印
   `RENDER backend=metal first-frame=1 ... text=glyph-atlas+color-textures`。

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

#### 3.1.1 颜色 emoji 独立 RGBA texture path（2026-12-08）

R8 atlas 仍然只保存普通字形的 coverage，不能承载颜色。颜色 emoji 使用同一
CoreText line/advance，但从 glyph quad 到 GPU 资源走另一条路径：

1. `core` 先按合法 UTF-8 scalar 做 grapheme cluster 扫描；简单 emoji、VS16、
   肤色修饰、ZWJ sequence、flag、keycap 和 subdivision tag 都保持为一个
   cluster，wrap、caret、`drop_last_char`、文本宽度估算和 fallback 共用这套
   边界，不会把 ZWJ family 拆开或产生 replacement character；
2. Metal 文本重建时仍用 `CTLineGetGlyphRuns` 获取真实字体和 advance。若
   `CTFontGetSymbolicTraits(run_font) & kCTFontTraitColorGlyphs` 命中，则该
   run 走 color 分支，不把字形插入 R8 atlas；
3. color 字形按 `(font, size, weight, glyph)` 缓存在独立的、有界 256 项
   premultiplied RGBA `MTLTexture` 数组中；cache miss 时 CoreText 将实际
   bbox（带 1 px padding）光栅化为
   `kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big`；
4. `nax_color_fragment` 采样 RGBA texture，返回
   `sample.rgb * alpha, sample.a * alpha`；pipeline 使用 premultiplied
   blending、独立 vertex buffer 和按 texture/clip 分组的 scissor batches，
   因此 Apple Color Emoji 的黄色、肤色、服装等颜色不会被 alpha mask 抹成单色；
5. 每个 color glyph 仍复用 CoreText 的 advance 和与普通字形相同的
   `(x + position, y + ascent + position)` 定位；文本指标、换行、a11y label、
   surrounding UTF-8 和 caret 不因颜色路径分叉；
6. color 光栅化或 texture 分配失败时返回硬失败，当前帧整体清空 deferred
   命令并回退 CoreText 软件绘制，不合成色块；missing glyph 不产生 color
   run，保留平台 tofu/普通字形 fallback；
7. `nui_clear_text_commands`/`nui_atlas_shutdown` 同时重置 color cache；
   clear/shutdown 后不会复用已释放的 `MTLTexture`。

`nu_color_emoji_selftest()` 不依赖窗口，直接检查 CoreText color run、RGBA
palette、ZWJ sequence、missing-glyph fallback，并写出 800×160 PNG。CI 断言
该自测、`color=1` 和 PNG 尺寸；真实 Aqua 像素证据由
`tests/smoke/color_emoji_macos_smoke.sh` 生成。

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
textbox、role、label、hint 和 value。2026-12-08 的 public AX/VoiceOver
基线只暴露窗口标题和 group；2026-12-09 在 macOS 26.3 arm64 Aqua 中用
真实 VoiceOver 10 复测后，`counter`、`form_widgets` 和 `widgets` 的
public AX 可递归到控件，真实 last phrase 读到控件 name/role/state。
`overlays_smoke` 的独立复测还验证：关闭的 modal/popover panel 和 toast
从公开树移除；打开的 modal 与 popover panel 暴露 label、`AXDialog`
subrole 和 expanded；trigger 是带 expanded 的 `AXButton`；Enter 打开
popover 后焦点进入第一个 panel item，Escape 关闭并把焦点还给 trigger；
toast 以 live region 在两个独立 episode 中各朗读一次 `Draft saved`，
timeout 后不残留且不重复公告。public AX dump 只作辅助，真实语音证据见
[`docs/evidence/macos-voiceover/2026-12-09/`](evidence/macos-voiceover/2026-12-09/)。
这些结果是上述 native 场景的控件级 PASS，不是 full VoiceOver parity；
segmented、Safari/Web VoiceOver 和其他 macOS/VoiceOver 版本仍未覆盖。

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

### 3.5 Desktop services：NSMenu、panel、alert 与 Carbon hotkey

`desktop/desktop.n` 把菜单模型序列化为 native 可消费的稳定值，并把 Nax
callback 登记在进程内 callback 表；`native/macos.m` 不为自定义菜单项保存
Nax 闭包，只在选中时把 token 投递成事件码 `11`。`native.run` 收到事件后
重建视图并调用对应 callback，因此菜单操作仍进入同一个 immediate-mode
循环，没有另建 native UI 生命周期。

- `set_menu_bar` 创建真实 `NSMenu`，先放标准 App 菜单（About/Quit）和
  Edit 菜单（Cut/Copy/Paste/Select All 的系统 selector），再把 Nax 菜单模型
  追加为 custom top-level menu。submenu、separator、checkbox/radio、
  `checked`/`disabled` 和 Command accelerator 都由 `NSMenuItem` 的
  `keyEquivalent`/modifier mask 表达；自定义 item 不映射到系统编辑 action，
  选中时只投递自己的 callback token。
- `set_context_menu` 创建真实右键 `NSMenu`；窗口原生 `rightMouseDown` 和显式
  `popup_context_menu(x, y)` 都走同一条 `popUpMenuPositioningItem:` 路径。
  smoke 的 `context-show` 使用显式 API，因为合成右键/菜单项选择在本机
  `NSMenu` 事件跟踪循环里不稳定；它不是通过条件。
- `open_file`/`save_file` 在 AppKit 主线程调用 `NSOpenPanel`/`NSSavePanel`，
  只允许单文件，取消返回空路径。`message` 用真实 `NSAlert`，返回值是
  0-based button index（0 表示第一个按钮）。测试控制只在
  `NAXUI_MACOS_TEST_CONTROL` 构建中调度 panel 取消或选择指定 alert 按钮。
- `notification.show` 实现 `UNUserNotificationCenter` 路径，但
  `nu_desktop_supported(NOTIFICATION)` 先检查 main bundle 的
  `CFBundleIdentifier`。raw 可执行文件没有 bundle identity，因此
  `notification_supported=false`，调用返回 `0` 并给出包含 `.app` 和
  `CFBundleIdentifier` 的 blocker；本 PR 没有创建 `.app` 来声称通知投递成功。
  可投递的 bundle 仍需要 bundle identity、UserNotifications 可见性/授权和
  用户 grant；这些运行时条件尚未在这里验证。
- `hotkey.register` 用 Carbon `RegisterEventHotKey` 注册，`CmdOrCtrl` 在 macOS
  映射为 Command，`unregister` 调用 `UnregisterEventHotKey`。注册成功只证明
  OS 接受热键表和进程内 callback；smoke 的 `hotkey-fire` 是 test-control
  进程内投递，不是物理键盘端到端事件。
- 原有 `nu_poll()` 的 click/close/IME/scroll/resize 编码保持 1..10，桌面事件
  只新增 `11`；右键、菜单 callback 和 hotkey callback 都经
  `nui_event_push_desktop` 进入同一队列。

## 4. 实际证据

“构建”只表示编译/链接；“运行”表示进程真的启动；“窗口运行”表示
`CGWindowList` 找到真实屏幕上的窗口；“截图”表示对
`screencapture -l <window-id>` 产生的真实窗口像素做尺寸、颜色和哈希检查；
“输入”表示点击、IME 或键盘事件进入 Cocoa 视图并改变共享模型/帧缓冲。

| 命令 | macOS 环境 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `./scripts/bootstrap-nax.sh` | macOS 26.3 arm64 + Xcode 26.3 + CMake 4.2.1 + libuv 1.53.0 | SHA-256 校验通过；构建 `nax v0.7.4` 和 `darwin_arm64/libruntime.a` | 工具链构建 |
| `./scripts/test-nax-macos.sh` | 无窗口，pinned Nax | `tests/tests.n` 42/42；`tests/alignment/alignment.n` 9/9；`tests/widgets/widgets.n` 7/7；`tests/visuals/visuals.n` 9/9；accessibility labels 1/1；`tests/desktop/desktop.n` 4/4 | 运行（单元测试） |
| 两次 `xcrun clang -fsyntax-only ... native/macos.m` | Apple clang 17；普通和 `-DNAXUI_MACOS_TEST_CONTROL` 变体 | 两份语法检查均通过，无警告/错误 | 编译检查 |
| `./scripts/build-native-macos.sh` | Apple clang 17 + Nax Darwin linker | `native_counter`、`native_counter_smoke`、`macos_snapshot`、`macos_protocols` 均为 Mach-O 64-bit arm64，含 `macos-cocoa-metal-coregraphics` 标记；本次分别 1,839,504 / 1,900,528 / 1,603,504 / 743,920 字节 | 仅构建 |
| `./scripts/build-portable-macos.sh` + `./build-macos/native_counter_portable` | 无窗口 | 构建成功；打印 `portable-stub` 和 no-window 消息，退出 0 | 无头运行 |
| `./scripts/build-headless-macos.sh` + `./build-macos/headless_report` | 无窗口 | 输出 `column` 节点树和 `0 @ 0,0 232x138` 布局盒 | 无头运行 |
| `./scripts/build-web.sh` + `./tests/smoke/web_smoke.sh` | HTTP/curl | 构建成功；`text/html; charset=utf-8`，滚动 `0->40->50`，scroll listener 存在 | 无头运行 |
| `mkdir -p build-macos/protocol-run && cd build-macos/protocol-run && ../macos_protocols` | 无窗口，Metal device 可用 | IME=1、A11Y=1、Metal offscreen=1、atlas=1、color emoji=1、benchmark=1；128×128 四色 PNG、800×120 atlas/old PNG、800×160 color emoji PNG、60 帧重复文本上传字节对比 | 运行（确定性协议） |
| `mkdir -p build-macos/snapshot-run && cd build-macos/snapshot-run && ../macos_snapshot` | 无窗口，CoreGraphics/CoreText | 写出 480×620 PNG，33,383 字节，采样 599 色 | 无头快照 |
| `./tests/smoke/macos_smoke.sh` | 当前登录用户的 Aqua 桌面 | 找到真实窗口、onscreen=1；Metal first-frame=1，drawable 960×1240，`text=glyph-atlas glyphs=12 quads=117 atlas=1024x1024 atlas-glyphs=85` | 窗口运行 + Metal 首帧 |
| 同一 smoke 的 `screencapture -l` | 真实窗口 | 初始 PNG 960×1304、113,425 字节、536 色、含 64 px chrome | 截图 |
| 同一 smoke 的点击 | 真实窗口 | 计数器 12→13；`framehash` 改变；窗口截图改变 | 窗口运行 + 输入 + 截图 |
| 同一 smoke 的 IME | 真实窗口 + 确定性 `NSTextInputClient` hook | marked `にほん`、caret 3→1 UTF-16、取消恢复、提交 `日本`；截图 960×1304、523 色 | 窗口运行 + IME + 截图 |
| 同一 smoke 的键盘 | System Events 真实输入源 | 依次收到 marked `N`/`Na`/`N'a'x`，Return 提交 `Nax`；截图 960×1304、534 色 | 窗口运行 + 真实输入源 |
| 同一 smoke 的 resize | 真实窗口 | 480×620 → 620×420；像素 1240×840；`render=metal`；截图 1240×904、554 色 | 窗口运行 + Metal resize + 截图 |
| 同一 smoke 的 forced fallback | 真实窗口，`NAXUI_MACOS_RENDER=coregraphics` | `render=coregraphics reason=forced-by-env`；截图 960×1304、426 色 | 窗口运行 + 回退 |
| `NAXUI_MACOS_SMOKE_OUTPUT=build-macos/color_emoji_smoke ./scripts/build-native-macos.sh examples/color_emoji/color_emoji.n build-macos/color_emoji` + `./tests/smoke/color_emoji_macos_smoke.sh` | 当前登录用户的 Aqua 桌面，Apple M4，Retina scale 2 | `text=glyph-atlas+color-textures glyphs=11 quads=284 color-glyphs=6 color-quads=6`；简单 emoji yellow=1913、family blue=1814、fallback saturated=0；截图 1520×1264、1056 色、64 px chrome | 窗口运行 + color pixels + 截图 |
| 同一 smoke 的 close | 真实窗口 | 事件循环退出码 0；窗口从 `CGWindowList` 消失 | 窗口运行 + 关闭 |
| `NAXUI_MACOS_SMOKE_OUTPUT=... ./scripts/build-native-macos.sh examples/desktop/desktop.n build-macos/desktop` | Apple clang 17 + Nax Darwin linker | `build-macos/desktop` 2,976,592 B、`desktop_smoke` 3,041,312 B，均为 Mach-O 64-bit arm64；`otool -L` 含 Cocoa/Carbon/UserNotifications | 仅构建 |
| `./tests/smoke/macos_desktop_smoke.sh` | 当前登录用户的 Aqua 桌面 | Metal first-frame 1440×1240 Apple M4；menu-supported=1、menu-bar-items=4、context-items=4、dialog-supported=1、notification-supported=0、hotkey-supported=1、hotkey-count=1；真实菜单 callback 和 explicit context popup 截图 | 窗口运行 + 截图 |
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
[macos-protocols] ime=1 a11y=1 metal=1 metal-available=1 atlas=1 color=1 benchmark=1
```

颜色 emoji 协议输出（同一协议运行）：

```text
COLOR emoji-selftest ok=1 text="Nax 😀 👨‍👩‍👧‍👦 done" color-runs=2 \
color-glyphs=2 rasterized=2 color-pixels=6704 non-gray-pixels=4968 \
unique-colors=199 fallback-color-runs=0 fallback-glyphs=9 \
png=./naxui-color-emoji.png
[macos-protocols] ime=1 a11y=1 metal=1 metal-available=1 atlas=1 color=1 \
benchmark=1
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

### 颜色 emoji、fallback 与真实 Aqua 像素证据

真实窗口命令：

```bash
NAXUI_MACOS_SMOKE_OUTPUT=build-macos/color_emoji_smoke \
  ./scripts/build-native-macos.sh \
    examples/color_emoji/color_emoji.n build-macos/color_emoji
./tests/smoke/color_emoji_macos_smoke.sh
```

关键日志：

```text
RENDER backend=metal first-frame=1 frames=1 drawable=1520x1200 \
device=Apple M4 text=glyph-atlas+color-textures glyphs=11 quads=284 \
color-glyphs=6 color-quads=6 atlas=1024x1024 atlas-glyphs=123
SMOKE state label=initial window-id=0 content=760x600 pixels=1520x1200 \
scale=2 ... render=metal present-frames=6 metal-frames=6 reason=-
PASS real Aqua screenshot 1520x1264 colors=1056 chrome=64
crop=simple pixels=42592 saturated=2517 yellow=1913 blue=0 red=1927 green=0
crop=family pixels=38368 saturated=1826 yellow=0 blue=1814 red=0 green=0
crop=surrounding pixels=39088 saturated=2069 yellow=925 blue=836 red=927 green=0
crop=wrapped pixels=50000 saturated=1875 yellow=804 blue=748 red=841 green=0
crop=fallback pixels=28784 saturated=0 yellow=0 blue=0 red=0 green=0
```

smoke 先从 live `NSAccessibility` JSON 读取
`Simple emoji: 😀`、`ZWJ family: 👨‍👩‍👧‍👦`、surrounding/wrap 和
`Missing-glyph fallback: ▯ / ` 的 bounds，再裁切真实
`screencapture -l` 像素；因此像素检查与 accessibility text/layout 共用同一组
坐标。输出文件：

- 真实窗口截图：`build-macos/color-emoji-run/native-color-emoji.png`；
- 仓库截图：[`docs/screenshots/readme/native-color-emoji.png`](screenshots/readme/native-color-emoji.png)；
- 运行 log：`build-macos/color-emoji-run/app.log`；
- 小 emoji/run log：`build-macos/color-emoji-run/emoji-run.log`；
- BMP 截图像素和统计：`build-macos/color-emoji-run/native-color-emoji.bmp` /
  `screenshot.stats.txt`。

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

这是 Cocoa `accessibilityChildren` 的直接查询结果。2026-12-08 的真实
VoiceOver 10 审计进一步确认：internal tree 可读，但 public AX/VoiceOver
只稳定暴露窗口标题和 group，不能朗读大多数 focused controls；因此这里
只声称最小 NSAccessibility 桥接，不声称 VoiceOver parity。详见
[`docs/a11y-audit.md`](a11y-audit.md#macos-voiceover-审计2026-12-08)。

### Desktop services smoke（2026-12-07）

构建和运行：

```bash
export NAX_ROOT=/Users/zc/orca/workspaces/NaxUI/naxui-showcase-window/.toolchain/nax-src
export NAX_BIN="$NAX_ROOT/build/nax"
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/desktop_smoke" \
  ./scripts/build-native-macos.sh examples/desktop/desktop.n build-macos/desktop
./tests/smoke/macos_desktop_smoke.sh
```

本次实际输出（Aqua 会话，Apple M4）：

```text
RENDER backend=metal first-frame=1 frames=1 drawable=1440x1240 device=Apple M4 \
text=glyph-atlas glyphs=16 quads=453 atlas=1024x1024 atlas-glyphs=140
SMOKE desktop menu-supported=1 menu-bar-items=4 context-items=4 \
dialog-supported=1 notification-supported=0 hotkey-supported=1 hotkey-count=1 \
notification-blocker=macOS notifications require an .app bundle with a \
CFBundleIdentifier and a UserNotifications authorization grant; a raw Nax \
executable has no notification identity
SMOKE action=desktop-menu token=4
SMOKE action=menu-id id=demo.about found=1 invoked=1
SMOKE state label=after-menu-about ... framehash=9a6437c19d4f804d
SMOKE action=menu-id id=demo.auto found=1 invoked=1
SMOKE state label=after-menu-auto ... framehash=424d9eea10b5a962
SMOKE action=context-cancel
SMOKE action=context-show x=200 y=220 shown=1
SMOKE action=menu-id id=context.refresh found=1 invoked=1
SMOKE state label=after-context ... framehash=8f9164a4f0e8c96f
SMOKE action=dialog-open result=0 path=
SMOKE action=dialog-save result=0 path=
SMOKE action=dialog-message kind=1 result=1
SMOKE action=hotkey-fire token=11 delivery=in-process-dispatch
SMOKE state label=after-hotkey ... framehash=3745c592a5418ece
SMOKE action=hotkey-unregister token=11 removed=1 count=0
SMOKE action=hotkey-fire token=0 delivery=no-registration
PASS close event-loop exit=0 window-removed
```

截图和 artifact 位于 gitignored 的 `build-macos/desktop-smoke/`：

- `initial.png`：真实窗口 1440×1304，177,506 B，676 色，
  SHA-256 `ab48bbd19a0602df99bf500d29c3df38553d12bac8c5a94bc2b4aa79f79f6950`；
- `context-live.png`：显式 right-click popup 后的全屏截图 3840×2160，
  4,352,859 B，12,473 色，
  SHA-256 `c328ff153357f4da391e836a5fed1c3ed900233ec6b76d05134c81056c147068`；
- `app.log` 保留上面的菜单/context panel/alert/hotkey 日志，`summary.txt`
  保留 artifact 路径和手工 runbook。

`demo.about` 是嵌套 submenu item，`demo.auto` 是 checkbox item；两者的
`menu-id` 调用都通过真实 `NSMenuItem` target/action 投递事件码 `11`，对应
framebuffer/framehash 均发生变化。explicit `popup_context_menu` 返回
`shown=1`，截图证明菜单栏/菜单窗口已真实显示；随后 `context.refresh` 的
menu-id 调用进入同一 callback 路径。

限制和手工 runbook：

- 自动化不合成 context menu item selection。NSMenu 的 tracking loop 在无
  交互 Aqua 会话中不能可靠选择菜单项，且合成选择不改变 framebuffer，因此
  不作为通过条件；`menu-id` 的 target/action 日志和 explicit popup 截图是
  本机证据，真实右键选择需要手工确认。
- 通知的 raw executable 路径是 fail-closed：`notification-supported=0`，
  `notification-show` 返回 `0` 并打印 `.app`/`CFBundleIdentifier` blocker。
  可投递的 `.app` 仍需要 bundle identity、用户授权和实际投递验证；本 PR
  没有声称该 bundle 路径已经成功。
- `hotkey-fire` 是 test-control 进程内投递，只证明 Carbon 注册成功和 callback
  生命周期；物理键盘 `Cmd+Shift+K` 需要在真实交互桌面手工复验，也可能被
  系统级快捷键占用。

手工右键/全局快捷键 runbook：

```bash
./build-macos/desktop
```

1. 在窗口内右键，选择 `Refresh`；状态必须变成 `Context: Refresh`。
2. 使用菜单栏 `Demo > More > About this demo`；状态必须变成
   `Menu: About this demo`。
3. 让窗口获得焦点，按 `Cmd+Shift+K`；状态必须变成
   `Global shortcut fired 1 time(s)`（若系统占用了该组合，先换一个未占用的
   Command 组合再注册）。

## 5. CI

`.github/workflows/macos.yml` 与 Linux/Windows 工作流并行：

- `macos-latest` arm64；安装 Homebrew `cmake`/`libuv`，运行固定版本
  bootstrap；
- 运行 `./scripts/test-nax-macos.sh` 的全部 Nax 测试（core、alignment、
  widgets、visuals、accessibility labels 和 desktop model）；
- 编译普通和 `NAXUI_MACOS_TEST_CONTROL` 两份 Objective-C 后端，并对
  `native/glyph_atlas.c` 做 `-Wall -Wextra` 语法检查；
- 编译 `webview/macos.m`，并检查 `tests/smoke/webview_smoke_macos.sh` 和
  `tests/smoke/macos_desktop_smoke.sh` 的 shell 语法；
- 构建 native/portable/headless/protocol targets、headless snapshot、
  `webview_runtime_smoke` WebView target，`examples/desktop/desktop.n` 的
  `build-macos/desktop`/`desktop_smoke`，以及
  `examples/desktop_shell/desktop_shell.n` 的
  `build-macos/desktop_shell`/`desktop_shell_smoke`，以及
  `examples/color_emoji/color_emoji.n` 的
  `build-macos/color_emoji`/`color_emoji_smoke`；
- 断言 `build-macos/desktop`/`desktop_smoke` 是 arm64 Mach-O，包含
  `NSOpenPanel`、`NSSavePanel`、`NSAlert`、`RegisterEventHotKey`、
  `UNUserNotificationCenter`、`CFBundleIdentifier` 和 test-control marker，
  `otool -L` 含 Carbon/UserNotifications framework；
- 断言 desktop-shell 产物是 arm64 Mach-O，包含 `NSStatusItem`、
  `application:openURLs:`、`NSDocumentController`、`SMAppService` 和
  deep-link fail-closed marker，`otool -L` 含 ServiceManagement framework；
  不运行 Aqua 托盘、LaunchServices、recent store 或 login-item toggle；
- 运行 `macos_protocols`，断言 IME=1、A11Y=1、atlas=1、color=1、
  benchmark=1；检查 800×120 atlas/old PNG、800×160 color emoji PNG 和
  benchmark 输出；Metal device 可用时断言 offscreen Metal=1、128×128 四色
  PNG；不可用时接受并明确输出
  `metal=0 metal-available=0 atlas=1 color=1 benchmark=1`；
- 运行 `./scripts/build-web.sh` 和 `./tests/smoke/web_smoke.sh`；
- 断言四份 Mach-O 产物是 arm64、包含
  `macos-cocoa-metal-coregraphics`；
- 断言 WebView 产物是 arm64 Mach-O、`otool -L` 含 WebKit framework、包含
  `webview-macos-wkwebview` marker；
- 不启动 GUI 窗口、不调用 `screencapture`、不注入键盘，也不运行 VoiceOver。

因此 CI 绿勾只代表构建、完整 Nax 单元测试、确定性 IME/a11y/Metal/atlas/
color emoji 探针、上传字节基准、无头渲染、Web HTTP、WebView 构建/静态检查和 desktop/
desktop-shell 二进制/API marker 检查，不代表真实 desktop GUI、Aqua 菜单
popup、右键选择、dialog cancellation、hotkey callback、`NSStatusItem` 菜单
点击、LaunchServices URL delivery、NSDocumentController store、SMAppService
toggle、窗口截图、WKWebView GUI/JS eval、System Events 输入、Metal drawable
resize、VoiceOver 或完整输入法矩阵。真实 desktop/shell services 证据只在本文
第 4 节、7.1 和 7.2 的 Aqua smoke 中成立。

## 6. 后端状态

| 后端 | 本轮构建 | 本轮运行 | 说明 |
| --- | --- | --- | --- |
| `naxui.native`（macOS Cocoa + Metal present） | 是 | 是 | 真实窗口、Metal first-frame、CoreText R8 glyph atlas 普通文本、独立 RGBA color emoji texture/pipeline、resize、点击、IME、键盘、截图、Cocoa a11y；本机目标验证 |
| `naxui.native`（macOS CoreGraphics fallback） | 是 | 是 | `NAXUI_MACOS_RENDER=coregraphics` 强制真实窗口路径；截图非空 |
| `naxui.desktop`（macOS） | 是 | 是（Aqua smoke） | 真实 NSMenu/NSMenuItem、标准 App/Edit 角色、右键/显式 popup、`NSOpenPanel`/`NSSavePanel`/`NSAlert`、Carbon hotkey 注册/注销；raw 非 bundle 通知 fail-closed |
| `naxui.desktop` shell（macOS） | 是 | 是（Aqua smoke） | 真实 `NSStatusItem`/菜单、LaunchServices cold/running URL、`NSDocumentController` recent-document store、`SMAppService.mainAppService` start-at-login；raw binary 的 deep-link/recent/login fail-closed，tray 仍可用 |
| `naxui.native`（Linux GTK3） | Linux 基线 | Linux 历史验证 | 本轮新增跨后端 ABI stub，未重新执行 Linux GUI |
| `naxui.native`（Windows Win32 + GDI） | Windows 基线 | Windows 历史验证 | 本轮新增跨后端 ABI stub，未重新执行 Windows GUI |
| portable ABI | 是 | 不是窗口后端 | `portable-stub` |
| `naxui.headless` | 是 | 通过 | 节点树和布局盒 |
| `naxui.gpu`（EGL/GLES2） | Linux 基线 | Linux 历史验证 | macOS 的 GPU 路径只做帧缓冲 present，不复用 EGL |
| `naxui.web` | 是 | 通过 | macOS HTTP smoke；真实浏览器矩阵见 `docs/web-bringup.md` |
| `naxui.webview`（macOS Cocoa + WKWebView） | 是 | 是 | 真实窗口、HTML 首屏、`evaluateJavaScript`/`last_eval=42`、双向消息、窗口截图和干净退出；2026-12-09 又验证 typed IPC/events、navigation、download、permission、print.pdf、protocol 和 dropped files。CI 只做构建/静态检查 |

## 7. 已知限制与交接

- macOS Metal 普通文本已经是 CoreText 逐字形 R8 atlas + textured quads，
  color emoji 走独立 RGBA premultiplied texture/pipeline；R8 atlas 仍是
  alpha-only。矩形/圆角/描边/线段仍由 CoreGraphics 软件帧缓冲生成，也没有
  GPU 矢量图和图片管线。
- 颜色路径的平台边界：Web 保持普通 UTF-8 文本，由浏览器/宿主字体决定是否
  使用彩色 emoji 字体；macOS Metal 使用 CoreText/Apple Color Emoji RGBA
  texture 并在真实 Aqua 验证；macOS CoreGraphics/headless 由 CoreText 软件
  绘制保留平台颜色；Linux Pango/Cairo 只有在 fontconfig/Pango 实际选择到
  color emoji 字体时才可能保留颜色，否则可能单色/tofu；Windows GDI 不保证
  color emoji，可能单色/tofu。两条非 macOS 原生路径都不声称 color parity，
  也不合成颜色。
- IME 已走真实 `NSTextInputClient`/`NSTextInputContext`，并用当前输入源观察到
  ASCII marked text 和 Return 提交；尚未建立日文/中文等多个真实输入法的
  自动化矩阵，不能声称完整 IME parity。
- 本机出现非致命 `IMKCFRunLoopWakeUpReliable` mach port 日志；成功路径不受
  影响，但仍是 macOS IMK 的观察项。
- NSAccessibility 是 JSON → `NSAccessibilityElement` 的 Cocoa public AX
  桥接；节点带实际 Nax bounds/frame 时使用精确矩形，缺失时才回退到父
  frame 的切分近似。2026-12-09 的真实 VoiceOver 10 复测已覆盖
  counter/form/widgets 控件级朗读，以及 overlay 的 modal/popover
  role/state/focus 和 toast live-region 公告；public AX dump 只是辅助，
  Safari + VoiceOver、segmented 和其他版本/缩放仍未覆盖，见
  [`docs/a11y-audit.md`](a11y-audit.md) 与
  [`docs/evidence/macos-voiceover/2026-12-09/`](evidence/macos-voiceover/2026-12-09/)。
- Desktop services smoke 不使用合成右键菜单选择作为通过条件。explicit
  `popup_context_menu` 的 `shown=1`、全屏 popup 截图和 `menu-id` 的
  `found=1 invoked=1` 是自动化证据；真实右键选择、物理 `Cmd+Shift+K` 和
  dialog 的交互式按钮点击仍需按 3.5/4 节 runbook 手工复验。
- 通知只有 raw executable 的 fail-closed 证据：本机返回 unsupported 并打印
  `.app`/`CFBundleIdentifier` blocker。可识别的 `.app` bundle、用户
  authorization grant 和实际 notification delivery 尚未验证，不能把
  `UNUserNotificationCenter` 链接存在当作投递成功。
- `naxui.desktop` 的菜单/对话框/通知/hotkey façade 继续按 key/focused 窗口
  工作；shell façade 的托盘、深链接、最近文档和 start-at-login 已实现。macOS
  `.app` 支持 LaunchServices `naxui:` URL、NSDocumentController store 和
  SMAppService/LaunchAgent toggle；raw 非 bundle 二进制的这三项 fail-closed，
  但 `NSStatusItem` tray 仍可用。Windows tray 只有编译/static marker 证据，
  deep-link/recent/login 明确 blocked；Linux 四个 shell 服务全部 blocked，
  Windows 通知 unsupported，Linux GTK 菜单/通知 unsupported，Wayland 全局
  快捷键 blocked，详见各自 bring-up 文档。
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
  没有 Developer ID、notarization、安装器或崩溃恢复；未配置签名时产物记录
  `signing: skipped`。`.app` 已包含 `CFBundleURLTypes` 的 `naxui` scheme 和
  菜单栏 tray 入口；多窗口和 shell 证据见 7.1/7.2，本轮提交的是源码、测试和
  本机证据。

### 7.1 macOS 多窗口基础与 Aqua 证据（2026-12-08）

本分支以 `main` 的 `f179a33352b20fe53f2fa562b277218bd5544771` 为基线。native
API 为 `window_spec_t`、`run_windows`/`run_all`、`close_window(id)`、
`focus_window(id)`、`window_count()`、`window_exists/title/width/height(id)` 和
`quit()`；id 是输入下标 `[0,15]`，`native.run` 保持为 id 0 的单窗口兼容包装。

Cocoa backend 不再使用一个 `NSWindow *g_window`/`NSView *g_view`。每个窗口拥有
独立 `NaxUIWindowContext`（NSWindow、view、delegate 身份、关闭状态、backing
scale、CoreGraphics surface、Metal layer/texture 和 present 计数器）。Metal
device、pipeline 和 glyph atlas 是进程共享的，但每个窗口的 CAMetalLayer、
texture、surface 与呈现统计独立，绘制前由 `nu_select_window(id)` 选择目标，避免
一个窗口覆盖另一个窗口。delegate 的 close/resize/key/resign/mouse/IME/scroll
事件都从通知对象或 view 反查 window id；Nax loop 只 poll 一次并按 id 路由。

Aqua 复现命令：

```bash
NAXUI_MACOS_SMOKE_OUTPUT=build-macos/multiwindow_smoke \
  ./scripts/build-native-macos.sh examples/multiwindow/multiwindow.n \
    build-macos/multiwindow
NAXUI_SMOKE_BIN="$PWD/build-macos/multiwindow_smoke" \
  ./tests/smoke/multiwindow_macos_smoke.sh
```

最近一次本机运行输出 `SUMMARY PASS`，并逐项打印 `PASS real Cocoa windows`、
`PASS screenshots A/B/both`、独立计数/note/focus/scroll/modal、`close-one kept B
responsive`、`last close exited status=0`。证据在
`build-macos/smoke/multiwindow/`：`initial-a.png`、`initial-b.png`、
`initial-both.png`、`app.log`、`controls.txt`。smoke 通过
`CGWindowList` 枚举两个 on-screen Cocoa window，要求 window id 与 Cocoa
window number 一致、bounds 不重叠，并逐窗口截图；`NAXUI_MACOS_CONTROL_FILE`
只负责确定性点击/输入/scroll/modal/close 驱动，不替代真实窗口或截图证据。

纯模型套件 `tests/multiwindow/multiwindow.n` 在本机为 **7/7**，覆盖两窗口独立
状态、key/pointer/window 路由、close-one/last-close、背景 close 不抢 key、
focus 切换、每窗口 scroll/modal/select 和 `native.run` id 0 兼容。

CI 的 macOS job 只构建 `build-macos/multiwindow` 与
`build-macos/multiwindow_smoke`，检查 arm64 Mach-O、Cocoa/Metal backend 和
test-control marker；它不运行 Aqua GUI，也不把 CI 构建当作截图证据。

### 7.2 macOS 桌面 shell 服务与 Aqua 证据（2026-12-08）

本分支以 `origin/main` 的
`702f5e3a3dae9ed92dbf4d1ef485c093084e2b2c` 为基线。公开 Nax API 是：

```nax
desktop.tray_supported()
desktop.tray_blocker()
desktop.set_tray([menu_item_t])
desktop.clear_tray()
desktop.tray_show_window(id)
desktop.tray_hide_window(id)
desktop.tray_focus_window(id)

desktop.deep_link_supported()
desktop.take_deep_link()
desktop.on_deep_link(fn(string url) { ... })
desktop.handle_deep_link_event()

desktop.note_recent_document(path)
desktop.recent_documents()
desktop.clear_recent_documents()

desktop.start_at_login_supported()
desktop.start_at_login_enabled()
desktop.set_start_at_login(true)
```

实现边界：

- 托盘复用 `menu_item_t` 序列化模型，普通项仍经桌面事件码 `11` 回到 Nax
  callback；平台 Show/Hide/Quit tag 为 `-1/-2/-3`。macOS 安装真实
  `NSStatusItem`/`NSMenu`，不绘制伪图标。安装 tray 后关闭最后一个窗口只
  `orderOut:` 隐藏，显式 tray Quit 投递事件码 `15` 并以 0 退出；无 tray 时保留
  原 close-last-window 行为。
- `Info.plist` 生成
  `CFBundleURLTypes -> CFBundleURLSchemes -> naxui`。Cocoa delegate 的
  `application:openURLs:` 接收 cold-start 和 running URL；cold URL 在首个 view
  构建前进入有界队列，`take_deep_link()` 逐条消费。running URL 额外投递事件码
  `14`，目标为当前 focused window id；无窗口时 target 为 `-1`，URL 保留给下一次
  首帧，不发给不存在的 view。`open -a` 在 smoke 中验证同一 PID 的第二条 URL。
- recent documents 使用系统 `NSDocumentController`；`note_recent_document` 先
  检查文件存在并解析 `/tmp -> /private/tmp` 等路径，再以真实 store 是否出现该
  URL 判定成功。读取列表按最近优先、去重、上限 12；clear 同时清空系统 store。
- start-at-login 首选 `SMAppService.mainAppService`；若状态未达到 Enabled，使用
  带 bundle executable、`RunAtLoad` 和 Aqua session 的 per-user LaunchAgent
  回退。enable/disable 幂等，禁用后 `launchctl bootout` 并删除 plist；smoke
  断言没有 stale plist/loaded job。
- raw 非 bundle 二进制保留真实 `NSStatusItem`，但 deep-link、recent documents
  和 start-at-login 均返回 `supported=false`，blocker 要求 `.app`、
  `CFBundleIdentifier` 和 bundle executable。

复现命令（当前 macOS 26.3 arm64、Aqua host）：

```bash
NAXUI_MACOS_SMOKE_OUTPUT=build-macos/desktop_shell_smoke \
  ./scripts/build-native-macos.sh examples/desktop_shell/desktop_shell.n \
    build-macos/desktop_shell

NAXUI_MACOS_APP_NAME=NaxUIDesktopShellSmoke \
NAXUI_MACOS_BUNDLE_ID=dev.naxui.desktop.smoke \
NAXUI_MACOS_BINARY="$PWD/build-macos/desktop_shell_smoke" \
  ./scripts/package-macos-app.sh

./tests/smoke/desktop_shell_macos_smoke.sh
```

最近一次运行 `SUMMARY PASS`，证据在
`build-macos/smoke/desktop_shell/`：`out.log`、`err.log`、`raw-out.log`、
`summary.txt`、`tray-menu.png`。输出确认：

- `Info.plist` URL scheme 为 `naxui`；cold URL target=`-1`，首帧收到 URL；
- running URL PID 相同（本次 `85490`）并路由到 view，隐藏窗口 URL 重新显示
  同一 window id；
- 临时文件 note=`1`、列出精确路径、clear 后 count=`0`；
- start-at-login 方法为 `SMAppService.mainAppService`，enable/disable 和幂等
  通过，`launch-agent-exists=0`、`launch-agent-loaded=0`；
- 真实 `NSStatusItem` 出现，8 个 menu item，Show/Hide/Focus、非法 id `999` 失败、
  close-keeps-alive、menu callback 和 tray Quit 全部通过；
- raw binary tray=1、deep-link=0、recent=0、start-at-login=0，tray Quit 退出 0。

菜单栏截图已裁为
[`docs/screenshots/readme/native-tray-deeplinks.png`](screenshots/readme/native-tray-deeplinks.png)；
全屏原始截图保留在 `build-macos/smoke/desktop_shell/tray-menu.png`。截图显示
真实 NaxUI `NSStatusItem` 和打开的下拉菜单，不是合成图标。

CI 的 macOS job 构建 `desktop_shell`/`desktop_shell_smoke`，检查 arm64 Mach-O、
`NSStatusItem`、`application:openURLs:`、`NSDocumentController`、`SMAppService`
和 ServiceManagement framework marker；app/DMG 测试断言 `naxui` URL scheme。
CI 不运行 Aqua smoke，因此不得把 CI marker 当作托盘、LaunchServices、recent
store 或 login-item 的交互式运行时证据。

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

### 8.5 Typed IPC 与受控 host boundary（2026-12-09）

`webview/macos.m` 复用共享 `webview/bridge.c`，在真实 WKWebView 中增加
schema typed carrier：`webview/schema.json` 生成 C method table、页面 client
JS 和 `.d.ts`；`naxui.request/on/emit` 使用 JSON request/response/event
envelope 和稳定 id，不使用方法名拼接或 `eval` dispatch。共享 bridge 负责
未知方法/事件、非法 id、重复/迟到 response、超时、消息上限和 bounded queue；
macOS backend 执行 native navigation、download、permission、print、custom
protocol 和 dropped-file 操作。

Policy 在 construction 时安装，custom protocol 必须使用
`webview.create_with_policy`；因为 WKWebView 的 scheme handler 只能在
configuration 阶段注册。`webview.configure` 可在运行中替换 policy，候选
policy 校验失败时保留旧 policy。根目录必须是绝对路径；navigation 使用
scheme/origin allowlist，external 默认关闭，download/print 使用 safe
filename，drop/protocol 路径做 percent-decode、`..`、realpath、root
containment 和 symlink escape 检查；permission 缺失时默认 deny。macOS 的
WKWebView permission callback、download `WKDownload` delegate、PDF
`WKPDFConfiguration`、`WKURLSchemeHandler` 和 OS dropped paths 都走这些
边界，不把拒绝路径静默转成允许。

复现命令：

```sh
NAXUI_WEBVIEW_SMOKE_ARTIFACT_DIR=docs/evidence/webview-ipc/macos \
  ./tests/smoke/webview_smoke_macos.sh --require
```

本轮 matching-host 运行（macOS 26.3，arm64）实际通过：真实窗口和
1120×1024 截图；legacy `window.naxui.post`/`naxui-message`/`eval`/`poll`/
`pump`；typed echo/host ping；page→native 和 native→page events 及
unsubscribe；camera allow、microphone deny、absent deny；custom protocol
serve/missing deny；`print.pdf`（`%PDF-` header）；download allow、
too-large deny、cancel；drop allow、outside deny、symlink deny；navigation
allow/deny、malformed deny、target=_blank deny 和后续 allowed navigation。
证据、日志、PDF、PNG 和复现说明在
[`docs/evidence/webview-ipc/macos/README.md`](evidence/webview-ipc/macos/README.md)
及同目录 artifact。

精确边界：自动 smoke 不调用交互式 `print.dialog`；没有 Windows/Linux GUI
parity、Safari 多浏览器矩阵、WKWebView 内 IME/点击自动化或未来 macOS
版本保证。共享 bridge 的消息上限是 65536 bytes；native/page event queue
各 64 项，pending request 记录最多 256 项，每侧订阅最多 32 项；队列溢出
按 oldest-first 丢弃并计数，因此 request 仍必须设置 timeout。

## 9. Desktop application lifecycle（2026-12-09）

本轮补上单实例/二次启动交接、`.naxdoc` 文件关联、Nax 自有 Documents 生命周期、
dirty quit-cancel、进程内 relaunch 和真实 Dock menu。文档层不是 `NSDocument`
子类；macOS 只把最近文档写入现有 `NSDocumentController` store。

### 9.1 API 与 `.naxdoc`

Nax API：

```nax
shell.single_instance_supported()
shell.single_instance_start()
shell.handoff_open_file(path)
shell.handoff_open_url(url)
shell.handoff_activate()
shell.take_open_file()
shell.take_activate()
shell.set_quit_guard(dirty)
shell.quit_cancel_pending()
shell.quit_allow()
shell.relaunch(args)
shell.set_dock_menu(shell.dock_menu(items))

documents.document_new(window_id, title)
documents.document_open(window_id, path)
documents.document_save(id)
documents.document_save_as(id, path)
documents.document_close(id, document_model.close_choice_t.SAVE)
documents.document_is_dirty(id)
documents.document_title(id)
documents.document_path(id)
documents.documents_recent()
```

对应事件码为 `19` open-file、`20` open-url、`21` activate、`22` quit-cancel；
它们仍按 focused/window id 路由，不把 callback 指针放进 Cocoa。`desktop/desktop.n`
提供 `on_open_file`、`on_activate`、`on_quit_cancel` 和对应
`handle_*_event()`。

`.naxdoc` v1 是 UTF-8 JSON：

```json
{"version":1,"title":"Document title","body":"line one\nline two 😀"}
```

限制是 title 非空/无控制字节/≤512 B，body ≤3 MiB、只禁止 NUL 和其它非换行控制
字节，整个文件 ≤4 MiB，路径必须绝对且以 `.naxdoc` 结尾。打开不存在、非普通文件、
非 UTF-8、坏 JSON、错 version/type 都返回可见错误，不替换当前文档。保存走同目录
临时文件 + `fsync` + `rename`，失败保留旧文件；Save As 成功后才更新 path/title
和 dirty，recent 只在 `NSDocumentController` 接受后记录。

### 9.2 Info.plist 文件关联

`scripts/package-macos-app.sh` 现在始终写入：

- `CFBundleDocumentTypes`：UTI `dev.naxui.naxdoc`、扩展名 `naxdoc`、role
  `Editor`、name `NaxUI Document`；
- `UTExportedTypeDeclarations`：`dev.naxui.naxdoc` conforms to `public.json` /
  `public.data`，tag 包含 `naxdoc` 和
  `application/vnd.naxui.naxdoc+json`；
- 既有 `CFBundleURLTypes` 的 `naxui` scheme 保持。

`application:openFile:`、`openFiles:` 和 `openURLs:` 同时覆盖冷启动和运行中；
LaunchServices 注册后 `lsregister -dump` 能查到 UTI 和 bundle id，`mdls` 对 fixture
报告 `kMDItemContentType=dev.naxui.naxdoc`。本机未安装 `duti`，因此没有修改默认
`.naxdoc` handler，也没有伪造 handler 断言；`summary.txt` 记录
`duti unavailable` blocker。

### 9.3 单实例与 handoff

锁身份默认是 bundle id；raw binary 使用 `realpath(argv[0])`。lock/socket 位于
`~/Library/Application Support/NaxUI/SingleInstance/`（不可写时用户临时目录），
名称包含 uid 和身份 FNV-1a hash，权限 0600，不写仓库。主实例以
`flock(LOCK_EX|LOCK_NB)` 为准；只有持锁后才清理 stale socket。

协议是 `NAXUI-HANDOFF/1` + tab 分隔的 `OPEN_FILE`/`OPEN_URL`/`ACTIVATE`；
单条消息 ≤8192 B，connect timeout 500 ms，ACK timeout 1500 ms。OPEN_FILE 只接受
绝对 `.naxdoc`、无控制字节且存在/普通文件；OPEN_URL 只接受 `naxui:`。secondary
必须收到 `OK` 才 exit 0；不可达、拒绝、超时、坏 ACK 都有精确 blocker，不静默
丢弃。主实例先捕获冷启动 file/URL 参数，在首个 view build 前交付；运行中请求
先聚焦/恢复窗口，没有窗口时创建首帧后再交付。

`open -n` 和 LaunchServices 的差别：前者会启动第二进程，随后由我们的 POSIX
lock/socket 判为 secondary 并交接；后者由 LaunchServices 把文件/URL 直接交给已注册
的 `.app`。raw binary 既走同一 POSIX 锁和 socket，也不会获得 LaunchServices
document/URL handler 身份。

### 9.4 Quit-cancel、relaunch 与 Dock

Nax 只在 dirty document 存在时 arm quit guard。Cmd-Q、Dock Quit、菜单 Quit 和无
tray 的最后窗口 close 都进入 `applicationShouldTerminate:`；guard armed 时返回
`NSTerminateCancel`，投递事件码 `22`，Nax 显示 Save/Discard/Cancel。Cancel 保持
进程和文档；Save 成功或明确 Discard 后才 `quit_allow`；保存失败仍保持文档。
外部 `SIGKILL`、Activity Monitor 强制退出和系统强制终止不可拦截；没有崩溃恢复或
自动保存。

`relaunch()` 在 dirty guard 未解除时拒绝。允许后启动 detached helper，helper 等待
旧 PID 消失，再用 `open -na <bundle> --args ...` 启动同一 bundle；raw binary 直接
exec 同一路径。测试断言旧 PID 退出、新 PID 出现和新窗口存在，不使用 fork 生成
两个同时运行的主实例。

`applicationDockMenu:` 返回真实 NSMenu。示例包含 New Document、Open…、运行时
Open Recent、Relaunch 和 Quit，全部复用 `menu_item_t` stable id + 桌面事件码 `11`。
Dock menu 不替代 tray，现有 tray Show/Hide/Focus/Quit 回归仍由 desktop-shell smoke
覆盖。

### 9.5 Aqua 证据与复现

```bash
NAX_ROOT=<pinned-nax-root> NAX_BIN=<pinned-nax-bin> \
  ./tests/smoke/desktop_lifecycle_macos_smoke.sh

# 或全套；本命令会构建/打包 lifecycle app 后运行所有 Aqua smoke
NAX_ROOT=<pinned-nax-root> NAX_BIN=<pinned-nax-bin> \
  NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh
```

本机通过的 lifecycle 摘要：

```text
PASS plist bundle=dev.naxui.desktop.lifecycle.smoke documents=1 uti=dev.naxui.naxdoc url=naxui
PASS cold ... before-first-frame=1 docs=2
PASS running ... same-process=1
PASS secondary-open -n -W exit=0 ... same-pid=1
PASS save-as bytes=103 recent=1 title=roundtrip dirty=0
PASS dock-menu items=7 open-recent=1
PASS dock-new-document invoked=1 title=Untitled
PASS close-cancel kept document and window dirty=1
PASS close-save wrote document before closing
PASS close-discard preserved file bytes and kept application alive
PASS dock-quit-cancel ... alive=1 dirty=1
PASS relaunch old-pid=82228 new-pid=84407 arguments=1 window=1
PASS invalid-open visible-error=1 current-document-preserved=1
PASS menu-quit-cancel ... alive=1
PASS final menu-quit save ... exit=1 bytes-round-trip=1
PASS raw-secondary exit=0 ... same-pid=1
PASS raw-quit ... exit=1
SUMMARY PASS
```

artifact 在 `build-macos/smoke/desktop_lifecycle/`：`out.log`、`quit-out.log`、
`raw-out.log`、`dock-menu-window.png`、`dock-menu-full.png`、`summary.txt`。
Dock menu 截图提交到
[`docs/screenshots/readme/native-desktop-lifecycle.png`](screenshots/readme/native-desktop-lifecycle.png)，
312×304、19,318 B、219 colors，PNG SHA-256
`6282046d1a30894ddb16d86de1148bd58a2891396729a0cb0b44328a9b36568a`。

smoke 通过 test-control 点击/键盘驱动真实 Cocoa 窗口，不把 AX tree 查询或
`applicationDockMenu:` 枚举当作点击证据。若目标主机缺少 Screen Recording 或
Accessibility automation consent，脚本会 fail-closed；本机本轮未被 consent 阻断。

### 9.6 回归与诚实边界

`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 的纯 Nax 部分为
**229/229**（其中 `overlays` **19/19**，新增 overlay 公开 AX 剪枝、
dialog/popover state 和 toast live-region 字段断言）。本机还在干净的
`build-macos/smoke/overlays-clean-2` 输出目录完整运行
`tests/smoke/overlays_macos_smoke.sh`，得到 full `SUMMARY PASS`；产物已
提升到 `build-macos/smoke/overlay_ax/`，不再使用旧输出目录中被 race
污染的 overlay 结果。此次没有把完整 Aqua driver 序列作为一个命令重新
全绿，不能据此声称整条 driver 通过；lifecycle、desktop-shell、tray、
deep-link/recent 和 multiwindow 仍以各自独立 smoke 回归。macOS CI 只做
编译/static marker，不运行 Aqua 生命周期、VoiceOver 或 overlay 交互
smoke；真实证据来自 matching-host macOS arm64 Aqua 会话。

未交付：崩溃恢复、自动保存、文件锁/外部修改冲突、iCloud/`NSDocument` 版本浏览、
Windows/Linux GUI parity、Windows jump list、Linux launcher actions 和 delta update。
Windows/Linux 的 ABI fail-closed blocker 见各自 bring-up 文档。
