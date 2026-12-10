# NaxUI

[![linux](https://github.com/wzzc-dev/NaxUI/actions/workflows/linux.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/linux.yml)
[![macos](https://github.com/wzzc-dev/NaxUI/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/macos.yml)
[![windows](https://github.com/wzzc-dev/NaxUI/actions/workflows/windows.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/windows.yml)
[![web](https://github.com/wzzc-dev/NaxUI/actions/workflows/web.yml/badge.svg?branch=main)](https://github.com/wzzc-dev/NaxUI/actions/workflows/web.yml)

NaxUI 是面向 [Nax](https://github.com/naxlang/nax) 的声明式原生 UI 框架，同时提供 Web 与 WebView 目标。它的核心不是把某个外部 UI 工具包逐项翻译成 Nax 绑定，而是用 Nax 的值语义、类型前置语法、`struct`/`union`/`interface`/泛型和 C FFI 定义一棵可组合的节点树、两阶段布局、事件模型和绘制契约；平台 shim 负责窗口、输入法、GPU 呈现、无障碍和 WebView 载体。

当前 `package.toml` 版本为 **0.2.6**。仓库包含 Nax 核心库、Linux/Windows/macOS 原生窗口后端、Web 与 WebView 载体、headless/GPU/portable 目标、可运行示例、运行时 smoke 和四个平台的 CI workflow。

默认视觉基线是一套 Astryx-inspired dark tokens：canvas/surface/recess/popover 层级、text/border/overlay 状态、brand/success/warning/danger、control heights、radius、type scale 和 motion duration 都集中在 `core/core.n` 的 `astryx_tokens_t`。现有 `theme_t` 只是这些 token 的兼容投影，`ui.set_theme()`、`ui.astryx_light_theme()` 与 `ui.reset_theme()` 可以切换或恢复默认主题。

## 目录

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

以下截图均来自仓库自身示例的真实构建与运行结果。`native-showcase.png` 与 `native-counter.png` 已切换到默认 Astryx dark tokens，并由 Linux x86_64 pinned toolchain 的 native `--snapshot` 入口生成；其余 Native 证据图仍来自对应平台的 Cocoa/CoreGraphics、Aqua/Linux Xvfb 或 Windows DirectWrite/D2D 路径，Web 图由 Playwright Chromium 访问真实 Nax `std/http` 服务捕获。macOS 真实窗口的 glyph-atlas 与颜色 emoji 证据另见 [`docs/macos-bringup.md`](docs/macos-bringup.md)；Linux 原生 color emoji 证据见 [`docs/linux-bringup.md`](docs/linux-bringup.md) 第 10 节；Windows 颜色 emoji 与文本路径证据见 [`docs/windows-bringup.md`](docs/windows-bringup.md) §16。

Showcase 截图可以按当前主题重新生成：

```bash
# Linux x86_64
./scripts/build-native.sh examples/showcase/showcase.n ./build/showcase
./build/showcase --snapshot docs/screenshots/readme/native-showcase.png

# macOS arm64
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase --snapshot docs/screenshots/readme/native-showcase.png
```

<table>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-showcase.png"><img src="docs/screenshots/readme/native-showcase.png" alt="NaxUI Showcase 示例截图" width="100%"></a><br>
      <sub><a href="examples/showcase/showcase.n"><code>examples/showcase/showcase.n</code></a>：Astryx dark 默认主题、按钮/表单、grid/wrap/scroll 与 token/代码卡片。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-counter.png"><img src="docs/screenshots/readme/native-counter.png" alt="NaxUI Native Counter 示例截图" width="100%"></a><br>
      <sub><a href="examples/native_counter/native_counter.n"><code>examples/native_counter/native_counter.n</code></a>：默认 Astryx dark 下的原生计数器、复选框和单行/多行输入。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-counter.png"><img src="docs/screenshots/web/playwright-chromium-counter.png" alt="NaxUI Web Counter 示例截图" width="100%"></a><br>
      <sub><a href="examples/web_counter/web_counter.n"><code>examples/web_counter/web_counter.n</code></a>：服务端渲染的计数器与受控逐键输入。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-todo.png"><img src="docs/screenshots/web/playwright-chromium-todo.png" alt="NaxUI Todo 示例截图" width="100%"></a><br>
      <sub><a href="examples/todo/todo_core.n"><code>examples/todo/todo_core.n</code></a>：Web/Native 共用 model、视图和事件；入口为 <code>todo.n</code> 与 <code>native.n</code>。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-widgets.png"><img src="docs/screenshots/readme/native-widgets.png" alt="NaxUI Widgets 原生示例截图" width="100%"></a><br>
      <sub><a href="examples/widgets/widgets.n"><code>examples/widgets/widgets.n</code></a>：tabs、table 和 10,000 行虚拟列表的 native 窗口。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-widgets.png"><img src="docs/screenshots/web/playwright-chromium-widgets.png" alt="NaxUI Widgets Web 示例截图" width="100%"></a><br>
      <sub><a href="examples/widgets_web/widgets_web.n"><code>examples/widgets_web/widgets_web.n</code></a>：同一棵树的语义 tabs、真实 table 和滚动虚拟列表。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-overlays-stack.png"><img src="docs/screenshots/readme/native-overlays-stack.png" alt="NaxUI Overlays 原生 popover 与 toast stack 截图" width="100%"></a><br>
      <sub><a href="examples/overlays/overlays.n"><code>examples/overlays/overlays.n</code></a>：真实 macOS Aqua/Metal 窗口中的 pinned layer、collision popover 和 toast stack；由 <code>tests/smoke/overlays_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-overlays-stack.png"><img src="docs/screenshots/web/playwright-chromium-overlays-stack.png" alt="NaxUI Overlays Web popover 与 toast stack 截图" width="100%"></a><br>
      <sub><a href="tests/web_overlays/web_overlays.n"><code>tests/web_overlays/web_overlays.n</code></a>：Playwright Chromium 访问真实 Nax <code>std/http</code> 服务的 popover/toast 组合截图。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-overlays-modal.png"><img src="docs/screenshots/readme/native-overlays-modal.png" alt="NaxUI Modal 原生截图" width="100%"></a><br>
      <sub>modal backdrop、初始焦点、Tab 约束、Escape/backdrop dismissal 和关闭后焦点恢复均在真实窗口中验证。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-overlays-modal.png"><img src="docs/screenshots/web/playwright-chromium-overlays-modal.png" alt="NaxUI Modal Web 截图" width="100%"></a><br>
      <sub>Web 输出 <code>role=dialog</code> + <code>aria-modal=true</code>；Playwright 验证 Tab/Shift+Tab 包裹、Escape、backdrop 和 opener 焦点恢复。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-overlays-edge.png"><img src="docs/screenshots/readme/native-overlays-edge.png" alt="NaxUI Popover 边缘翻转与夹紧原生截图" width="100%"></a><br>
      <sub>真实 Aqua/Metal 窗口：panel 在视口底部翻到 trigger 上方并夹紧到 8 px 安全边距；滚动跟随与 clipped-trigger 证据在同目录 <code>after-scroll-popover.png</code>/<code>after-scroll-clipped.png</code>。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-overlays-queue.png"><img src="docs/screenshots/web/playwright-chromium-overlays-queue.png" alt="NaxUI Toast 队列 Web 截图" width="100%"></a><br>
      <sub>Playwright Chromium/Firefox/WebKit：toast cap=3、queue 溢出保持 hidden/open、hover 暂停和 remaining-time 恢复。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-tooltip.png"><img src="docs/screenshots/readme/native-tooltip.png" alt="NaxUI Tooltip 原生窗口截图" width="100%"></a><br>
      <sub><a href="examples/tooltip/native.n"><code>examples/tooltip/native.n</code></a>：真实 macOS Aqua/Metal 窗口中的 hover tooltip、clipped row、viewport-edge flip 和键盘焦点；截图与 lifecycle log 由 <code>tests/smoke/tooltip_macos_smoke.sh</code> 生成。</sub>
    </td>
    <td width="50%" valign="top">
      <code>tests/web/e2e/tooltip.spec.js</code><br>
      <sub>Playwright Chromium/Firefox/WebKit 验证 Web hover、键盘焦点、semantic <code>role=tooltip</code>/<code>aria-describedby</code>、viewport clamp/flip、scroll 和 blur dismissal。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/visuals/native-light.png"><img src="docs/screenshots/visuals/native-light.png" alt="NaxUI Visuals 原生浅色主题截图" width="100%"></a><br>
      <sub><a href="examples/visuals/visuals.n"><code>examples/visuals/visuals.n</code></a>：light token、700 ms 动画中点、PNG fixture；<code>--time 1350</code> 固定时钟。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/visuals/web-light.png"><img src="docs/screenshots/visuals/web-light.png" alt="NaxUI Visuals Web 浅色主题截图" width="100%"></a><br>
      <sub>同一视图的 Web 输出：CSS 变量、CSS keyframes、<code>/asset?path=</code> 图片；Playwright 在动画 350 ms 处暂停。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/visuals/native-dark.png"><img src="docs/screenshots/visuals/native-dark.png" alt="NaxUI Visuals 原生深色主题截图" width="100%"></a><br>
      <sub>同一 native 示例切换到 <code>dark_theme()</code> 后的确定性快照。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/visuals/web-dark.png"><img src="docs/screenshots/visuals/web-dark.png" alt="NaxUI Visuals Web 深色主题截图" width="100%"></a><br>
      <sub>点击主题按钮后 Web 端重渲染；paper token 从 <code>rgb(244,246,250)</code> 变为 <code>rgb(18,21,28)</code>。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-form-widgets.png"><img src="docs/screenshots/readme/native-form-widgets.png" alt="NaxUI Form Widgets 原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的 radio、switch、slider、select 和 tree。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="examples/form_widgets/form_widgets.n"><code>examples/form_widgets/form_widgets.n</code></a>：第二波表单控件的值语义 native 示例；截图由 <code>tests/smoke/form_widgets_macos_smoke.sh</code> 捕获。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-form-widgets-search.png"><img src="docs/screenshots/readme/native-form-widgets-search.png" alt="NaxUI 可搜索 select 过滤 AP 的原生窗口截图" width="100%"></a><br>
      <sub>可搜索 select：真实输入框过滤 <code>AP</code>，匹配 Apple/Apricot，仍映射原始选项索引。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-form-widgets-multi.png"><img src="docs/screenshots/readme/native-form-widgets-multi.png" alt="NaxUI 多选 select 勾选状态的原生窗口截图" width="100%"></a><br>
      <sub><code>ui.multi_select_menu</code>：普通索引集合 <code>0,1,2</code> 的勾选状态；click/Space 切换，Enter 关闭。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-form-widgets-search-empty.png"><img src="docs/screenshots/readme/native-form-widgets-search-empty.png" alt="NaxUI 可搜索 select 无匹配空态原生截图" width="100%"></a><br>
      <sub>输入 <code>zz</code> 时的明确 <code>No matches</code> 空态，不提交旧索引。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-form-widgets-radio.png"><img src="docs/screenshots/readme/native-form-widgets-radio.png" alt="NaxUI radio group roving focus 原生窗口截图" width="100%"></a><br>
      <sub>radio 方向键循环选中 Charlie；禁用 Delta 被跳过，组内只有一个 Tab stop。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-controls-wave1.png"><img src="docs/screenshots/readme/native-controls-wave1.png" alt="NaxUI Controls Wave 1 原生窗口截图" width="100%"></a><br>
      <sub><a href="examples/controls_wave1/controls_wave1.n"><code>examples/controls_wave1/controls_wave1.n</code></a>：真实 macOS Aqua/Metal 窗口中的 accordion、breadcrumbs、segmented、stepper、rating、avatar、badge 和 skeleton。</sub>
    </td>
    <td width="50%" valign="top">
      <code>tests/smoke/controls_wave1_macos_smoke.sh</code><br>
      <sub>Accordion 点击/Up/Down/Home/End/Enter/Space、segmented roving focus 与 disabled skip、stepper 边界、rating hover/keyboard、breadcrumb 当前项和 skeleton 不抢焦点均有真实窗口证据。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-layout-maturity.png"><img src="docs/screenshots/readme/native-layout-maturity.png" alt="NaxUI Layout Maturity 原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的 sibling z-index 重叠、四边 sticky、横向/双轴滚动和可拖动横纵 scrollbar。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="docs/screenshots/web/playwright-chromium-layout-primitives.png"><img src="docs/screenshots/web/playwright-chromium-layout-primitives.png" alt="NaxUI Layout Primitives Web 截图" width="100%"></a><br>
      <sub><a href="examples/layout_primitives/layout_primitives.n"><code>examples/layout_primitives/layout_primitives.n</code></a> 与 <code>tests/web_layout_primitives/</code>；Web 几何由 Playwright 数值断言覆盖。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-scroll-interaction.png"><img src="docs/screenshots/readme/native-scroll-interaction.png" alt="NaxUI Native 嵌套滚动与自定义 scrollbar 截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的嵌套 `.scroll()` 自定义 track/thumb、hover、thumb 拖动和 track 页进；由 <code>tests/smoke/scroll_interaction_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="examples/scroll_interaction/scroll_interaction.n"><code>examples/scroll_interaction/scroll_interaction.n</code></a>：inner→outer→root 键盘消费、输入/select/tree 非劫持和实际 <code>on_scroll</code> delta 示例。Web 路由由 Playwright Chromium/Firefox/WebKit 覆盖。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-svg.png"><img src="docs/screenshots/readme/native-svg.png" alt="NaxUI SVG 原生 Aqua 窗口截图" width="100%"></a><br>
      <sub><a href="examples/svg/svg.n"><code>examples/svg/svg.n</code></a>：真实 macOS Aqua/Metal 窗口中的 CoreGraphics SVG 光栅、viewBox meet 居中、裁剪、透明度与可访问性几何；由 <code>tests/smoke/svg_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="tests/web_svg/web_svg.n"><code>tests/web_svg/web_svg.n</code></a><br>
      <sub>同一受限子集的真实 inline <code>&lt;svg&gt;</code> Web fixture；Playwright Chromium/Firefox/WebKit 验证 intrinsic/aspect sizing、裁剪、active content 拒绝和 unsupported diagnostics。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-rich-text.png"><img src="docs/screenshots/readme/native-rich-text.png" alt="NaxUI 富文本 runs 原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的 bold、italic、mixed size、theme token 和 literal color runs；截图由 <code>tests/smoke/rich_text_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="examples/rich_text/rich_text.n"><code>examples/rich_text/rich_text.n</code></a>：native 入口为 <a href="examples/rich_text/native.n"><code>native.n</code></a>，共享视图在 <code>rich_text_core.n</code>；Web 输出语义 <code>span</code> runs 并由 Playwright 三引擎检查样式与换行。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-rich-editor.png"><img src="docs/screenshots/readme/native-rich-editor.png" alt="NaxUI 可编辑富文本编辑器原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的受控 styled runs、caret/selection、工具栏样式切换和 value 状态；由 <code>tests/smoke/rich_editor_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="examples/rich_editor/rich_editor.n"><code>examples/rich_editor/rich_editor.n</code></a>：native 入口为 <a href="examples/rich_editor/native.n"><code>native.n</code></a>，共享视图在 <code>rich_editor_core.n</code>；Web 输出真实 <code>contenteditable</code> textbox + semantic spans，并由 Playwright Chromium/Firefox/WebKit 执行输入、选择和样式切换。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-markdown.png"><img src="docs/screenshots/readme/native-markdown.png" alt="NaxUI 安全 Markdown 显示原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的标题、嵌套列表/引用、fenced code、行内样式和 fail-closed 链接；由 <code>tests/smoke/markdown_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="examples/markdown/markdown.n"><code>examples/markdown/markdown.n</code></a>：native 入口为 <a href="examples/markdown/native.n"><code>native.n</code></a>，共享 fixture 在 <code>markdown_core.n</code>；Web 输出 semantic escaped HTML，并由 Playwright Chromium/Firefox/WebKit 检查 XSS、危险 scheme 和长文本。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/readme/native-color-emoji.png"><img src="docs/screenshots/readme/native-color-emoji.png" alt="NaxUI 颜色 emoji macOS Aqua 窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的普通 emoji 与 ZWJ family；<code>tests/smoke/color_emoji_macos_smoke.sh</code> 从 a11y bounds 裁切并验证颜色像素，R8 atlas 仍为 alpha-only。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="examples/color_emoji/color_emoji.n"><code>examples/color_emoji/color_emoji.n</code></a><br>
      <sub>覆盖 surrounding text、wrapping、missing-glyph fallback 和真实窗口路径；Linux Xvfb + Noto Color Emoji 的 <code>state=color</code>/像素证据在 <a href="docs/screenshots/linux/linux-color-emoji.png"><code>linux-color-emoji.png</code></a>；Web 对应 <code>tests/web/e2e/emoji.spec.js</code> 的 Chromium/Firefox/WebKit E2E。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="docs/screenshots/windows/native-color-emoji-windows.png"><img src="docs/screenshots/windows/native-color-emoji-windows.png" alt="NaxUI Windows DirectWrite/D2D 颜色 emoji 截图" width="100%"></a><br>
      <sub>Windows 11 <code>10.0.26300</code> 本机真实 DirectWrite/D2D 离屏 DIB 输出；简单 emoji、VS16、ZWJ family、CJK/Latin surrounding text、wrapping 和 missing-glyph fallback 均由 <code>tests/smoke/color_emoji_windows_smoke.ps1</code> 校验像素，截图 760×600。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="examples/color_emoji_windows/color_emoji_windows.n"><code>examples/color_emoji_windows/color_emoji_windows.n</code></a><br>
      <sub>默认需要 DirectWrite/D2D；<code>NAXUI_WINDOWS_TEXT=gdi</code> 只保留 GDI 回退检查，不把单色输出计为 color evidence。D3D11 仍是整帧 DIB 纹理上传，不是 GPU glyph atlas。</sub>
    </td>
  </tr>
</table>

## 核心概念

### 值语义的节点树

`node_t` 是普通 Nax `struct`，子节点是 `[node_t]` 数组。`ui.column()`、`ui.button()`、`.pad()`、`.gap()` 等 API 都返回新的节点值；视图函数每次返回完整的树，旧树由 Nax 的 GC 回收。跨渲染共享的状态使用 `ref<signal_t<T>>`，signal 的订阅是同步闭包。

### 即时模式渲染循环

一次交互的基本流程是：

1. 事件（点击、输入、复选框/开关变化、select/range/toggle、滚动）通过 `event_t` union 到达；
2. 事件闭包更新 signal 或普通值；
3. 重新执行视图函数，得到新的 `node_t` 树；
4. 核心执行 `measure`/`arrange`，生成 `box_t` 布局树；
5. 通过 `canvas_t` 接口按后端绘制。

核心没有保留树 diff；输入焦点、光标和选区依靠稳定的下标路径恢复。`node_t.path`、signal 订阅和 `canvas_t` 是后续局部重绘和后端扩展的插入点；动画 v1 把补间参数放在 `node_t` 上，由 native paint 或 Web CSS 按当前时钟解析。

### 后端契约与布局

`core/paint.n` 中的 `canvas_t` 包含 `clear`、`rect`、`stroke`、`line`、`text`、`image`、`svg`、`push_clip` 和 `pop_clip` 九个原语。Native、GPU、headless 和 Web 序列化层都围绕同一套布局结果工作。

布局是确定性的两阶段递归：`measure` 计算自然尺寸并按 min/max 夹紧，`arrange` 累加主轴尺寸和 `gap`，再分配 `grow`/`shrink` 权重。当前实现支持 column/row、`basis`、row wrap、固定列数 grid、aspect、absolute、sibling z-index、四边 sticky、纵向/横向/双轴滚动容器、按轴嵌套 wheel/键盘滚动链、裁剪和滚动命中测试；布局约束会同步翻译为 Web 内联 CSS。Native 路径在布局前注入真实文本 advance 和 ascent/descent，Web/headless 保留确定性的文本宽度估算；baseline 只在真实 metrics 可用时启用。

### 典型调用层次

```text
view() -> node_t -> measure/arrange -> box_t -> canvas_t -> native / gpu / headless / web
                                                          \
                                                           web.html -> browser
```

## 核心能力

以下能力均在 `main` 的实现和测试/运行时 smoke 中有对应验证；平台边界见[平台支持](#平台支持)和[已知限制](#无障碍与已知限制)。

### 核心与布局

- 值语义节点树、链式修饰符、泛型 `signal<T>`、`ref` 状态和闭包事件。
- `event_t` 覆盖点击、逐键输入、复选框变化、纵向 `scroll` 和独立横向 `scroll_x` 事件，`ui.dispatch` 按稳定路径分发。
- column/row、`grow`/`shrink`/`basis`、`min_*`/`max_*`、`stretch`、row wrap、grid、tabs/table、滚动容器、裁剪和命中测试。
- `ui.tabs` 的 tab strip 与活动 panel、`ui.table` 的 header/rows/columns、固定列宽/对齐和 row-click；虚拟列表按 `scroll_y` 只物化可见窗口加 overscan。
- 表单/交互控件：`ui.radio`/`ui.radio_group`、`ui.switch`、`ui.slider`、`ui.select_menu`/`ui.multi_select_menu` 和可组合的 `ui.tree_node`/`ui.tree`。它们共享 `value` 语义、禁用状态、焦点路径、原生命中/键盘路径和 Web ARIA；select 支持可搜索过滤和多选，radio group 使用 roving focus。
- 控件广度 wave 1：`ui.accordion`、`ui.avatar`、`ui.badge`/`ui.badge_count`、`ui.breadcrumbs`、`ui.segmented`、`ui.stepper`、`ui.rating` 和 `ui.skeleton`。它们继续使用 `node_t.value`/`checked`/`expanded` 与 `on_toggle`/`on_select`/`on_range` 回调，共享布局、绘制、命中、焦点、Native 键盘和 Web 语义 HTML；skeleton 与 avatar 状态点不进入焦点/命中。
- 单行/多行受控输入、光标与选区、焦点路径；Native 与 Web 共享同一套事件语义。
- 值语义可编辑富文本：`rich_editor_t`、UTF-8 byte caret/anchor、跨 run 编辑和样式切换；Native/Web 都有真实输入路径，`ui.rich_text` 仍保持只读 paragraph primitive。
- 安全 Markdown 显示子集：`ui.markdown(source)` 生成复用现有 `COLUMN`/`ROW`/`TEXT`/`RICH_TEXT` 的节点树，支持标题、段落、嵌套列表/引用、fenced code、行内 code、bold/italic 和白名单链接；raw HTML 只作文本，危险 scheme fail-closed，Web 输出 semantic escaped HTML，Native 为 display-only。
- Web 输出 `role=tablist/tab/tabpanel`、真实 `<table>`、`role=radiogroup/radio/switch/slider`、真实 `<select>`、`role=tree/treeitem/group`、accordion 的真实 `<button>` + `aria-expanded` + `region`、breadcrumb `nav` + `aria-current`、stepper `spinbutton`、badge `status`、avatar `img`、`aria-checked`/`aria-expanded`/`aria-selected`/`aria-valuemin/max/now` 和 `:focus-visible` 焦点样式，Native 发布同源的语义树。

### 方向、逻辑属性、受限 transform 与 transition

RTL 使用最近显式祖先的方向，根默认 LTR；文本方向默认等于解析后的布局方向，也可用 `.text_direction(...)` 单独覆盖。逻辑边、主轴排列、文本对齐、命中、裁剪、焦点与 Native 无障碍 bounds 都由同一棵已解析方向的树驱动：

```nax
ui.column().w(420).direction(ui.direction_t.RTL).with_children([
    ui.row().margin_start(8).padding_end(12).with_children([
        ui.text('start').w(160).align_start(),
        ui.text('end').w(160).align_end(),
    ]),
    ui.column().w(40).h(28).absolute_inset(8, -1, -1, 8).inset_end(16),
    ui.column().w(80).h(40).translate(12, 6).scale_centered(1.5)
        .rotate_centered(30.0).transition(ui.transition(240, ui.easing_t.EASE_OUT)),
])
```

- **方向继承**：未设置 `.direction(...)` 的节点继承最近显式祖先；显式 RTL 不会泄漏到祖先的兄弟子树。`.text_direction(...)` 未设置时继承布局方向；设置后只影响该节点的文本测量、换行、对齐、caret/selection 和实际文字绘制，不改变父级主轴几何。Web 在根/显式方向节点输出 `dir="ltr|rtl"`，容器继续保留语义角色和 ARIA。
- **逻辑盒属性**：`.margin_start/.margin_end` 在 LTR 映射 left/right，在 RTL 映射 right/left；`.padding_start/.padding_end` 只覆盖 `.pad()/.pad_xy()` 的对应物理侧，另一侧仍保留原 padding；`.inset_start/.inset_end` 只覆盖 `absolute_inset(top, right, bottom, left)` 的同一个物理侧，另一侧物理值保持不变。逻辑属性没有设置时不会写入或静默覆盖无关物理值。Web 输出 `margin-inline-start/end`、`padding-inline-start/end` 和 `inset-inline-start/end`，不是把逻辑属性提前降级成固定的 left/right。
- **逻辑对齐与镜像**：`.align_start()`/`.align_end()` 是 `align_t.START/END` 的便捷入口；column、row 的交叉轴、row/row wrap/grid 的主轴和列顺序按解析后的方向解析。row wrap 的换行顺序和 grid 的列填充顺序也在 RTL 下镜像，absolute inset、溢出裁剪、滚动跟随、命中矩形和焦点链读取同一几何。显式 `.align(ui.align_t.LEFT/RIGHT)` 仍是物理语义；显式 center 不随方向变化。
- **受限 2D transform**：`.translate(int x, int y)`、`.scale_centered(float factor)`、`.rotate_centered(float degrees)` 只建立视觉层，不改变布局占位。组合顺序固定为 translate → centered scale → centered rotate；不支持任意矩阵、skew、3D、独立 transform-origin 或透视。`scale_centered` 只接受正的有限值，稳定夹紧到 `[0.01, 100.0]`，非法/NaN 为 identity；`rotate_centered` 将有限值夹紧到 `[-3600, 3600]` 度，NaN 为 0。绘制、裁剪、命中、hover/tooltip 锚点和 Native a11y bounds 使用变换后的几何；Web 用同一顺序的 CSS `transform`，macOS 用 CoreGraphics CTM。布局树和 sibling `.z()` 顺序不被 transform 改写，也不是完整 CSS stacking context。
- **显式 transition**：`.transition(ui.transition(duration_ms, easing))` 只为显式 opt-in 的节点启用 background、foreground、border、opacity 和 transform 的数值/颜色/token 插值。transition 从上一棵树的当前视觉值开始，状态树中的目标值仍是唯一真源；快速切换会从当前插值值重新出发，不使用不可释放的宿主计时器。Native 使用既有 `ui.clock`/motion clock，Web 输出 CSS transition 并在 `prefers-reduced-motion: reduce` 下关闭；Native 的共享 reduced-motion setting 下立即落到终态。动效不参与布局/命中/键盘/焦点语义，输入事件始终按当前逻辑状态处理。
- **平台边界**：Linux GTK/X11、Windows DIB 和 portable 当前没有共享的可变换绘制路径，`nu_transform_supported()==0`，draw transform 为 identity/no-op，hit 保持同一坐标空间；这些平台不声明 transform GUI parity，也不声称 macOS 的 CoreGraphics transform 与浏览器逐像素一致。Web 与 macOS 的文本 shaping、断行、字体和抗锯齿仍由各自真实后端决定。

### 布局原语（z-index / 四边 sticky / 横向与双轴滚动 / baseline）

公开修饰符都返回值语义的 `node_t`，Native 几何和 Web CSS 使用同一组约束：

```nax
ui.column().w(320).with_children([
    ui.column().aspect(16, 9).fill(),
    ui.column().absolute(24, 16).z(2).w(80).h(40),
    ui.column().absolute_inset(8, 8, -1, 8),
    ui.column().h(160).scroll_both().with_children([
        ui.column().w(300).h(20).sticky_top(8).sticky_left(8),
        ui.column().h(20).sticky_bottom(8),
        ui.column().w(80).h(20).sticky_right(8),
    ]),
])
```

- **Aspect ratio**：`.aspect(int width_ratio, int height_ratio)` 接受正整数比例。显式 `.w()`/`.h()` 优先于比例：只设置一轴时由该轴推导另一轴；两轴都显式时 `aspect` 不生效，不会覆盖任一尺寸。两轴都未设置时，column/card 的已知内容宽度、row 的已知内容高度、`fill`/`stretch` 的父内容尺寸或 grid 的最终单元宽度可作为已知轴。推导后依次应用 `min_*`/`max_*` 夹紧，因此夹紧可能使实际宽高不再严格等于输入比例。Native `measure`/`arrange` 覆盖 column/card、row、row wrap、grid、overlay 非 floating 流和 absolute 子节点；Web 输出 `aspect-ratio`，并对已知 row 高度或已知 column/card 宽度的上下文补上确定性百分比尺寸。
- **Sibling z-index / stacking**：`.z(int)` 只对**同一父节点内的兄弟**排序：较高 z 后绘制、后命中，z 相同保持原始子节点顺序，负值允许并先绘制；父背景始终先于子节点。absolute 子节点参与同一套兄弟排序，不再固定为“子节点顺序”；`floating`/layer/overlay 仍在普通兄弟之后绘制和命中，普通 `.z()` 不会把内容抬到这些层之上。该语义不是完整 CSS stacking context：不处理祖先 context 隔离、3D/transform context、跨祖先层级或 opacity/filter 形成的独立 context。
- **Absolute positioning**：`.absolute(int x, int y)` 从父 containing block 原点偏移；`.absolute_inset(int top, int right, int bottom, int left)` 使用 `-1` 表示 auto。left/right 同时有值时确定宽度，top/bottom 同时有值时确定高度；只给一侧时另一轴用自然尺寸。节点从正常主轴流中移除，后续兄弟不预留它的尺寸。Containing block 是最亲近祖先的 padding box；NaxUI 当前盒模型没有 CSS border 宽度，因此该 padding box 的原点等于父盒原点、尺寸等于父盒尺寸。absolute 子节点与普通兄弟一起使用 `.z()` 排序，裁剪、滚动 containment、焦点顺序和 overlay 内的普通顺序保持不变。Web 在最近祖先输出 `position:relative`，在节点上输出 `position:absolute`、对应 offset 与 sibling z-index。
- **Sticky in scroll**：`.sticky(int)` 是 `.sticky_top(int)` 的兼容别名；显式 API 为 `.sticky_top()` / `.sticky_bottom()` / `.sticky_left()` / `.sticky_right()`。sticky 只作用于对应滚动容器的直接子节点：top/bottom 要求纵向容器（`.scroll()` 或 `.scroll_both()`），left/right 要求横向容器（`.scroll_x()` 或 `.scroll_both()`）。自然位置未越过 sticky 线时保持自然位置；越过 `viewport_top + offset`（或左/右对应边）后固定，并在内容末端夹紧到 `content_end - child_size`。同轴同时设置时采用确定性的“最后一次 setter 生效”规则，例如 `.sticky_top(20).sticky_bottom(5)` 最终是 bottom，`.sticky_left(12).sticky_right(6)` 最终是 right。Native paint/hit/box geometry 与 Web `position:sticky` 共用这套语义；嵌套 sticky、sticky 子节点自己的独立滚动和任意祖先 overflow 的 CSS sticky 尚未实现。
- **Nested / axis scrolling**：`.scroll()` 只启用纵向滚动，`.scroll_x()` 只启用横向滚动，`.scroll_both()` 同时启用两轴；`scroll_to()`/`scroll_x_to()` 分别保持原有纵向/横向偏移语义。Native 和 Web 的 wheel 路径按轴建立“指针路径下最深的可滚动节点优先”的 inner→outer 链：横向 delta 与 Shift+wheel 路由到最近的横向可滚动祖先，纵向 delta 路由到最近的纵向容器；容器只消费当前轴上实际可应用的 delta，剩余部分传给父容器。`on_scroll` 接收实际应用的纵向 delta，`on_scroll_x` 单独接收横向 delta，不复用无符号混合参数。
- **Keyboard scrolling**：焦点在滚动容器内时，`Left`/`Right` 走横向链，`Up`/`Down` 走纵向链；`PageUp`/`PageDown` 使用对应轴 viewport 页进，`Home`/`End` 优先纵向容器，否则横向容器。容器只消费实际可应用的 delta；内容不足一屏、隐藏或禁用的容器不参与；`input`/`textarea`/`contenteditable`、select、slider/range 和 tree/tree-item 保留自己的键盘行为。Native 的 select popup 与 tree 导航、Web 原生表单和树控件均由真实键盘 smoke/E2E 覆盖。
- **Native Scrollbar**：纵向 `.scroll()`/`.scroll_both()` 容器在右侧绘制 10px track/thumb，横向 `.scroll_x()`/`.scroll_both()` 容器在底部绘制 10px track/thumb；`scroll_both()` 预留右下角并把两条 strip 从内容裁剪和子节点命中中排除。横向、纵向 thumb 都可拖动，点击 track 按页进，hover 与 drag 使用不同高亮；绘制和命中共用同一套 scrollbar geometry。select popup、tooltip 与 floating overlay 保持既有后置命中/绘制顺序。真实交互证据在 macOS arm64 Aqua/Metal：`tests/smoke/scroll_interaction_macos_smoke.sh`、`tests/smoke/layout_maturity_macos_smoke.sh` 和 [`native-layout-maturity.png`](docs/screenshots/readme/native-layout-maturity.png)。Linux/Windows 走同一 Native 代码并由 CI 编译/共享 core 测试覆盖；本次没有可交互的 Linux/Windows GUI 会话，因此不声明 parity。
- **Scrollbar 边界**：Native 自绘纵向与横向 overflow track/thumb，但不实现通用 CSS scrollbar 主题、惯性/回弹、无限滚动或 OS 原生 scrollbar 外观。Web 继续使用浏览器原生 overflow scrollbar，其 wheel/键盘路由与 Native 保持同一消费语义，但不共享 Native 的 track/thumb 绘制。scrollbar strip 是 overlay 式绘制/命中排除，不会把 scrollbar 当作内容布局列或行。
- **Baseline**：`align_t.BASELINE` 只在 row 和 row wrap 的交叉轴生效，Web 输出 `align-items:baseline`；column、grid 和其他容器没有 baseline 语义。Core 通过 `set_text_metrics` 注入 selector `0=width`、`1=ascent`、`2=descent` 的真实后端度量，`text_ascent`/`text_descent` 直接使用这些值。macOS CoreText `CTLineGetTypographicBounds`、Linux Pango logical extents、Windows DirectWrite `IDWriteTextLayout` metrics（失败回退 GDI `TEXTMETRICW`）提供真实 ascent/descent；portable shim 返回 `-1` 并 fail closed。某一行没有可用度量时，该行按 START 回退，不使用常量比例或猜测的 line-height 偏移。当前真实 Native 运行时证据是 macOS CoreText；Windows color-emoji smoke 也实际经过 DirectWrite text layout 和 metrics，但独立的 Interactive baseline 运行证据仍以 macOS 为准。

### SVG 渲染子集（macOS native / Web）

SVG 是布局树中的值语义图片节点，不是浏览器、XML DOM 或通用矢量平台。公开 API 只有内嵌 markup 和文件路径两种入口，尺寸仍由既有布局修饰符决定：

```nax
var mark = ui.svg('''
<svg viewBox="0 0 24 24">
  <rect x="2" y="2" width="20" height="20" fill="#3563e9"/>
  <path d="M 7 12 L 10 15 C 12 17 14 17 17 13" fill="none" stroke="#ffffff" stroke-width="2"/>
</svg>''').size(32, 32).label('NaxUI mark')

var logo = ui.svg_file('assets/logo.svg').w(160).label('Company logo')
```

- **元素白名单**：`svg`、`g`、`rect`、`circle`、`line`、`polyline`、`polygon`、`path`。`rect` 只绘制直角矩形，`rx`/`ry` 会记录 ignored warning 但不实现圆角。`g` 继承并叠加 `fill`、`stroke`、`stroke-width` 和 opacity；group opacity 按逐 shape alpha 近似，不创建隔离合成层。不支持 `CSS style` 或 class 级联。
- **path 子集**：仅支持绝对命令 `M`、`L`、`C`、`Q`、`Z`，允许重复坐标组。相对命令、`A/H/V/S/T` 等未列入命令、空 `d` 和缺失起始 `M` 均 fail closed。数字支持可选符号和小数；分隔符可为空白或逗号，不接受单位、百分比或 `e/E` 指数记法。
- **viewBox 与变换**：支持 `viewBox`，以及 `translate(x[, y])`、`scale(s[, s])` 的正数 uniform 变换组合。`rotate`、`skew`、非 uniform scale 和超出上限的缩放拒绝整份文档。无 `viewBox` 时读取根 `width`/`height`，缺失则使用 240×160；有 `viewBox` 时 intrinsic 尺寸以 viewBox 宽高为基准，按 1–240 像素 clamp，只设置一轴时用约分后的 viewBox 比例推导另一轴。
- **绘制属性**：`fill`、`stroke`、`stroke-width`、`fill-opacity`、`stroke-opacity`、`opacity`。颜色仅支持 `none`、`transparent`、`black`、`white`、`red`、`green`、`blue`、`gray`/`grey`、`#RGB`、`#RRGGBB`；默认 fill 为黑色、stroke 为 none、stroke-width 为 1。所有形状绘制到统一的 `NAXSVG 1 ...` 命令流，由后端按 `xMidYMid meet` 保持比例、居中并裁剪到布局盒。
- **安全边界**：不执行脚本，不跟随 `href`/`xlink:href`/`src`，不读取外部 URL，不展开 XML entity，不解析 DOCTYPE，不支持嵌套 `svg`、`style`/CSS、`foreignObject`、`image`、`use`、filter、mask、clipPath、gradient、pattern、marker、动画、字体或事件属性（`on*`）。遇到 `script`、`style`、外部引用或 entity 时整份文档被拒绝并返回错误；未实现的元素和属性不渲染，会计入 `ignored` 并写入 `svg_warnings()`，包括无害的 `xmlns`、`id`、`class`、ARIA/role 和 `preserveAspectRatio`。
- **资源上限**：source 256 KiB、元素嵌套 16、shape 256、累计路径段 8192、单 path 2048 段、polyline/polygon 256 点、单元素属性 32、数值绝对值 1,000,000、warning 缓冲 9000 字符。`parse_svg_file` 在读取前检查文件大小；空文件、坏标签、坏数值、坏 hex、负 stroke-width、未闭合根和超限输入均返回显式错误。
- **公开诊断**：`ui.svg(markup)`、`ui.svg_file(path)`、`node_t.svg_error()`、`node_t.svg_warnings()`、`node_t.svg_ignored_count()`。无效文档在 Native 绘制 error placeholder，在 Web 输出 `.nax-svg-missing` 并保留 escaped 错误文本。
- **真实后端**：macOS arm64 的 `nu_svg` 把 canonical 命令流解析成 CoreGraphics `CGPath`，在保存的 graphics state 内按布局盒裁剪、缩放居中，然后真实 fill/stroke；Web 生成由解析结果重写的 inline `<svg>`，用 `preserveAspectRatio="xMidYMid meet"` 和 wrapper `overflow:hidden` 保持相同 sizing/clipping 意图。两端的可访问性角色都是 `img`，label 走既有 `aria-label`/native a11y 路径。
- **非 macOS native 边界**：Linux native、Windows native、GPU/Cairo 离屏和 portable 都返回显式 unsupported，不绘制伪造矩形，core 绘制 `SVG unsupported by backend` placeholder。当前没有 Linux/Windows 原生 SVG 光栅化证据，也没有跨平台 GUI parity 声明。
- **剩余 gap**：不是完整 SVG DOM/XML/CSS 引擎；没有 text、rounded rect、gradients、filters、masks、clipPath、patterns、markers、images、`use`、animation、fonts、external assets、CSS selectors、nested svg 或 `preserveAspectRatio` 变体（该属性会被记录为 ignored，渲染器固定使用 meet）。group opacity 不是隔离透明组合成，重叠 fill/stroke 可能与浏览器不同。没有第三方 SVG 引擎或 rasterizer vendored；实现是本仓库的 Nax 解析器、canonical 命令流和 macOS CoreGraphics 桥接，CoreGraphics/AppKit 来自系统框架。

### 富文本 runs（rich text）

`ui.rich_text([text_run_t])` 把同一段落中的多个 run 保存为普通值，`text_run_t` 也是普通 struct；`.bold()`、`.italic()`、`.size()`、`.fg()` 和 `.token()` 都返回新的 run，不修改原值。`ui.text` 仍是原来的单字符串文本节点，rich text 不新增 `canvas_t` 方法；在 SVG 之后 `canvas_t` 仍保持既有的九个原语，现有 plain text 调用和 C ABI 不改变。

```nax
ui.rich_text([
    ui.text_run('Regular '),
    ui.text_run('bold').bold(),
    ui.text_run(' and '),
    ui.text_run('italic').italic(),
    ui.text_run(' / '),
    ui.text_run('large').size(24).token(ui.color_token_t.PRIMARY),
    ui.text_run(' / '),
    ui.text_run('red').fg(ui.rgb(214, 40, 40)),
]).font(16).fg(ui.ink()).w(280).align(ui.align_t.START)
```

- **样式与继承**：run 未设置 `.size()` 时继承段落 `.font()`；run 的 bold 与段落 bold 取并集；run 未设置颜色时继承段落解析后的 foreground，`.token(...)` 在绘制/序列化时解析当前主题，`.fg(...)` 使用 literal color。当前没有 unbold、per-run underline/background、font family 或个人段落 alignment。
- **度量与换行**：Native 在布局前注入 style-aware 的真实 metric selector（width/ascent/descent）；`wrap_rich_text` 先按 run 收集 UTF-8 codepoint，再以累计真实 advance 做 greedy codepoint-boundary wrapping，不按字符数估算。`\n` 产生新行（包括空行和 trailing empty line），空格按 `pre-wrap` 保留并计入 advance。该 primitive 不会把 combining marks/emoji ZWJ 合并成 grapheme cluster，因此可能在这些序列内部断开。
- **行高与对齐**：段落 `.font()` 的 `1.4` 倍行高保持不变；混合字号的一行按该行最大 run 字号计算 `14/10` 行高，Native 与 Web 的 unitless `line-height:1.4` 对应。段落 `.align(START/CENTER/END)` 对每条 rich line 生效；`BASELINE` 仍是 row/row wrap 的交叉轴语义，rich paragraph 单独使用它时按 START 绘制。
- **Web 输出**：`.nax-rich-text` 是 `white-space:pre-wrap` 的段落 div，每个 run 输出一个转义后的 semantic `<span>`；bold 输出 `font-weight:700`，italic 输出 `font-style:italic`，size 输出 `font-size`，theme color 输出 `var(--nax-color-*)`，literal color 输出 `rgb(...)`。Playwright Chromium/Firefox/WebKit 验证 computed style、显式换行、visual line wrapping 和 plain-text label。
- **Native 绘制**：macOS 通过 CoreText italic trait、Linux 通过 Pango italic/Cairo slant、Windows 通过 DirectWrite italic text format（失败回退 GDI `lfItalic`）接入 `nu_text_styled`/`nu_measure_text_styled`；legacy `nu_text`/`nu_measure_text` 保持原签名。macOS arm64 的真实 Aqua/Metal 截图验证实际 run 样式；Linux/Windows 的 styled 路径已实现并由 CI 编译/static 覆盖，但本轮没有单独的交互式 rich GUI 证据。
- **Plain projection 与回退**：`ui.rich_plain_text(runs)`、`ui.node_plain_text(node)`、`node.text`、`default_label`、hit-test text、Native a11y 和 Web `aria-label` 使用同一 plain projection。后端未安装 styled draw hook 或 hook 返回 0 时，`paint_rich_text` 回退到 legacy `canvas_t.text`，保留 size/bold/foreground 但丢失 italic，并通过 `note_rich_text_style_loss`/`rich_text_style_loss_count()` 显式累计；`reset_rich_text_style_loss()` 可清零。portable 等无真实绘制后端不会假装 italic 成功。
- **范围边界**：这是一段不可编辑的富文本 paragraph primitive，不包含富文本 editor、selection/caret model，也不解析 Markdown/HTML（安全 Markdown 显示由独立的 `ui.markdown` 节点工厂提供，见后续「安全 Markdown 显示」一节）；不支持 bidi overhaul、remote font loading、超链接、图文混排或 per-run baseline shift。

### 可编辑富文本（rich editor）

`ui.rich_editor` 是独立于 `ui.rich_text` 的受控编辑器，不把只读段落 primitive 和编辑状态混在一起。`rich_editor_t` 是普通 Nax 值：

```nax
var editor = ui.signal<ui.rich_editor_t>(ui.rich_editor_value([
    ui.text_run('Hello '),
    ui.text_run('bold').bold(),
    ui.text_run(' text.'),
], 0, 0))

ui.rich_editor(editor.get())
    .label('Message')
    .placeholder('Start typing…')
    .font(18)
    .w(520)
    .h(160)
    .on_editor_change(fn(ui.rich_editor_t next) {
        editor.set(next)
    })
```

`ui.rich_editor_runs(runs, anchor, caret)` 是同一值的便捷构造。编辑回调发送完整 `rich_editor_t`；调用方更新自己的 `signal` 后重新执行视图，不从隐藏 retained editor 或私有 DOM 状态读取正文。

- **值与坐标**：`runs`、`anchor`、`caret` 都是值。`anchor`/`caret` 是 plain projection 中的 UTF-8 byte offset，允许 `anchor > caret` 表示反向选择。构造和每次 edit 都执行 `rich_editor_normalize`：删除空 run、只合并完整 style tuple 相同的相邻 run、把不合法的 selection byte offset 夹到 UTF-8 codepoint 边界。空文档是合法的 `runs=[]`、`anchor=0`、`caret=0`。
- **编辑操作**：纯函数覆盖替换选区插入、Backspace/Delete、跨 run 删除、Enter（包括 trailing empty line）、左右移动（UTF-8 codepoint boundary）、Shift+方向扩展选择、Home/End、上下行、全选、copy/cut/paste plain text。无选区时 Backspace/Delete 删除 caret 前后的一个 UTF-8 codepoint；有选区时两者都先替换/删除整个方向无关的选区。
- **样式操作**：`ui.rich_editor_set_bold`/`set_italic`/`set_size`/`set_color`/`set_token`/`clear_color` 和对应 toggle 先在 selection 两端按 run 拆分，再对相交 run 应用样式，最后合并相邻同 style run。选中范围的 anchor/caret 保持不变；输入文本继承插入点之前的 run style，替换选区时继承 selection start 所在的 run style。
- **caret-only 规则**：没有选区时，样式操作确定性地应用到“当前 run”：`caret > 0` 时是包含 `caret - 1` 的那个 run，`caret == 0` 时是第一个 run；在文档末尾时是最后一个 run。空文档没有 run，样式操作保持空值不变；不保存“待输入 style”这种隐藏状态。这样工具栏按钮和键盘输入始终从同一个受控值重建。
- **序列化**：`ui.rich_editor_serialize` 先规范化，再输出 ASCII-only canonical form `rte1|anchor|caret|count|bold,italic,size,color_set,token,r,g,b,a,hex...`；text 按 UTF-8 byte 编码为 hex。`ui.rich_editor_deserialize` 校验字段数量、整数范围、颜色/token 和合法 UTF-8；格式错误、负 size/count 或越界颜色返回空编辑器 fail closed。round-trip 保留 style 边界及合法范围内的 caret/anchor。
- **布局与命中**：`ui.rich_editor_layout` 复用 styled metrics，记录每条视觉行的 plain byte start/end；`ui.rich_editor_caret_point` 和 `ui.rich_editor_caret_at` 把 caret、点击和选区映射到同一组 UTF-8 codepoint boundary。显式 `\n` 产生空行，长行按真实 advance 贪心换行；`node_t` 的 `.font/.fg/.w/.h/.fill/.label/.placeholder/.hint` 沿用既有修饰符。
- **Web 真实编辑路径**：`.nax-rich-editor` 输出 `role="textbox"`、`aria-multiline="true"`、`aria-label`、`aria-placeholder`/`aria-description` 和 `contenteditable="true"`，每个 run 是转义后的 semantic `<span>`。浏览器原生 typing、方向键、Shift+方向、Home/End、全选、Backspace/Delete 和 Enter 都进入真实编辑路径；每次 input/selection 变化把 canonical value 和 UTF-8 anchor/caret 回传服务端。服务器重渲染后按 `data-path` 快照恢复 selection；页面不保存另一份正文模型。paste 只读取 `text/plain`，先 `preventDefault`，再插入已转义文本，不会把粘贴内容当 HTML 解析。
- **Native 真实编辑路径**：复用现有 input 的焦点、anchor/caret、键盘、鼠标和 IME preedit/commit 路径。Cocoa/Metal 真实窗口 smoke 覆盖输入、跨 run 选择和样式、方向/Home/End/Shift、Backspace/Delete/Enter、全选、copy/cut/paste plain text、IME commit、空文本、focus/blur 和 screenshot；点击/拖动以同一 styled layout 的 caret hit-test 更新 selection。
- **无障碍**：Native 将 editor 发布为 `AXTextArea`/textbox，带 label、multiline、value 和 UTF-16 selection start/length；Web 输出 textbox/multiline/label/placeholder/value DOM 语义。两者都没有 VoiceOver/NVDA 实机读屏通过声明，Web 只验证 Playwright DOM/ARIA，Native 只验证 Cocoa accessibility tree。
- **证据与边界**：核心 `tests/rich_editor/rich_editor.n` **16/16**；Playwright 三引擎 `tests/web/e2e/rich-editor.spec.js` **12/12**，覆盖 typed text、跨 run 选择、bold/italic/color/size computed style、空文本、换行和 label/ARIA；macOS arm64 `tests/smoke/rich_editor_macos_smoke.sh` 生成 [真实窗口截图](docs/screenshots/readme/native-rich-editor.png)，日志/controls/PNG/BMP stats 在 `build-macos/smoke/rich_editor/`。Linux/Windows 只有共享 core + CI 编译/static marker 证据，没有独立 GUI parity 或截图。editor 本身不解析 Markdown/HTML（显示 Markdown 见下一节「安全 Markdown 显示」），也不接受富 HTML paste、图片/表格嵌入、collaboration、完整 bidi、远程字体、arbitrary CSS 或 per-run paragraph alignment；纯文本 paste 是刻意边界。`ui.rich_text` 仍是只读 paragraph primitive，上述 editor 能力不会改变它的行为或 ABI。

### 安全 Markdown 显示（display-only）

`ui.markdown(source)` 把受限 Markdown 子集解析成现有值语义节点树：文档是普通 `COLUMN`，标题/段落/行内 code 复用 `RICH_TEXT` 与 `text_run_t`，块引用/列表复用 `COLUMN`/`ROW`，没有新增 HTML/脚本节点或第二套渲染栈。空文本返回空文档；解析深度上限 32，超限部分按字面文本输出。

```nax
ui.markdown('# Notes\n\nA **bold** and *italic* `code` [link](https://example.com).\n\n- one\n  - nested\n\n> quoted')
```

- **支持的块级语法**：ATX 标题 `#`…`######`（0–3 个前导空格、有内容时 `#` 后必须有空格、可选的闭合 `#`）；段落；无序列表 `-`/`*`/`+`；有序列表数字 `.`/`)`；按缩进嵌套的列表；`>` 嵌套引用；三反引号或 `~~~` fenced code。未闭合 fence 把剩余内容全部作为字面 code，不生成 HTML。
- **支持的行内语法**：单反引号 inline code；`**`/`__` bold；`*`/`_` italic；`[label](destination)` 链接；ASCII 标点的反斜杠转义。畸形或未闭合标记保持字面文本，不 panic。
- **链接是 fail-closed 白名单**：只允许 `https://`、`http://`（scheme 大小写不敏感）、非空 `mailto:`、`/` 开头的绝对路径、`./`、`../` 和 `#` fragment；拒绝 `//` protocol-relative、空或超过 4096 字节、含控制字符/空白/反斜杠、未知或畸形 scheme，以及 `javascript:`、`data:`、`vbscript:`、`file:` 等危险目标。危险链接只保留 label 文本；Web 端还会在序列化时再次校验，手工构造的 unsafe run 也不会变成 `<a href>`。
- **Web semantic HTML 与转义**：文档输出 `<article class="nax-markdown">`，标题/段落/引用/列表/code 分别输出 `<h1>`–`<h6>`、`<p>`、`<blockquote>`、`<ul>/<ol>/<li>`、`<pre><code>`，行内样式输出 `<code>/<strong>/<em>` 和安全 `<a rel="noopener noreferrer">`。所有文本、code block 与链接属性都经过 escape；raw HTML 只作为文本显示，不保留任意标签、脚本、事件属性或外部资源。链接 href 仅由白名单校验后的值写出。
- **Native 路径**：macOS arm64 使用真实 Aqua 窗口渲染，复用现有 rich text 布局、滚动、主题和 Metal 文本路径；截图见 [`docs/screenshots/readme/native-markdown.png`](docs/screenshots/readme/native-markdown.png)，日志/controls、`initial.png` 与 `initial.stats.txt` 在 `docs/evidence/markdown/`。Native 链接是 display-only，不提供点击/导航；富文本 editor、文本布局、滚动和主题行为不变。
- **证据**：核心 `tests/markdown/markdown.n` **13/13** 覆盖空文本、标题级别、列表/引用嵌套、未闭合 fence、畸形标记、长文本、raw HTML/XSS、危险 scheme 和 plain/rich/editor 契约；Playwright `tests/web/e2e/markdown.spec.js` 在 Chromium/Firefox/WebKit **12/12**（4 个用例 × 3 引擎）验证 semantic DOM、转义、URL 白名单和长文本；`tests/smoke/markdown_macos_smoke.sh` 生成真实 Aqua/Metal 截图。
- **明确不支持**：raw HTML、HTML entity 解码、tables、images、autolinks、reference links、task lists、setext headings、horizontal rules、CommonMark soft/hard line-break 语义（段落内换行按字面换行保留）、syntax highlighting、footnotes、math、arbitrary CSS/scripts、native 链接激活/导航和 grapheme-cluster 重构。Linux/Windows 只有共享 core + CI 编译/static marker 证据，不声称 GUI parity 或链接运行。

### 表单与交互控件（第二波）

这一轮把常用表单控件做成真正的 immediate-mode 值树，而不是文本占位行。`node_t.value`/`checked`/`expanded` 是唯一状态载体，回调只通过 `on_change`、`on_select`、`on_range`、`on_toggle` 发出；下一次视图重建后，布局、绘制、命中测试和无障碍都读取新值。

- `ui.radio(label, selected)` 与 `ui.radio_group(labels, selected_index)`：真实圆点/外环、整行 label 命中目标、组内单选、索引夹紧、`on_change`/`on_select`、禁用状态，以及 `radiogroup`/`radio` + `aria-checked`。radio group 只有一个 Tab stop：选中项（不可用时首个可用项）为 `tabindex=0`；Up/Down/Left/Right 在可用项间循环并在移动时同步选择，Home/End 跳到首/末可用项，Space 选择，disabled 项跳过；鼠标点击仍直接更新选择。
- `ui.switch(label, on)`：真实 track/knob 绘制；点击或焦点态 Space/Enter 切换；`on_change`；`role="switch"` + `aria-checked`。
- `ui.slider(value, min, max, step)`：构造时夹紧并按 step 量化；track/knob 绘制；macOS/Windows 支持连续拖动，Linux shim 路径支持点击定位和键盘；方向键、Home/End、PageUp/PageDown 走同一 `on_range`；Web 使用 `type="range"` + `role="slider"` + `aria-valuemin/max/now`。
- `ui.select_menu(options, selected_index)`（`select` 是 Nax 保留字）：默认行为不变。Native 是紧凑按钮 + 绘制选项弹层，支持点击和 Up/Down/Home/End/PageUp/PageDown/Enter/Space。Web 的普通单选仍输出真实 `<select>` + `<option>`；`combobox` 语义和索引值保持不变。
- `ui.select_menu(...).searchable(true)`：Native 弹层内是真实搜索输入，按大小写不敏感的 substring 过滤；Up/Down/Home/End 在匹配项间移动，Enter 选择并关闭，Escape 取消，Backspace 删除，无匹配时显示 `No matches`。过滤结果始终携带原始 option 索引，回调不会收到过滤后位置。Web 对该模式输出语义 combobox/listbox，带 `aria-expanded`、`aria-controls`、运行时 `aria-activedescendant` 和每项 `aria-selected`，鼠标与键盘路径一致。
- `ui.multi_select_menu(options, selected_indices)` + `.on_multi_select(fn([int]))`：状态是普通 `[int]` 索引集合，重复和越界索引在构造时丢弃并稳定排序，不用逗号拼接字符串或隐藏 DOM 冒充多选。Native 绘制 checkbox 行；click/Space 切换，Enter 确认并关闭；Web 使用 `role=listbox` + `aria-multiselectable="true"`、每项 `aria-selected`，重新打开后沿用受控索引集合。整个控件 disabled、空 options 和越界 toggle 都安全失败。
- `ui.tree_node(label, children)` / `ui.tree(nodes)`：递归、可组合的 `tree_node_t`，不复制隐藏 DOM；展开/收起、扁平索引选中、禁用节点、鼠标 disclosure 与整行命中、Up/Down/Left/Right/Enter/Space 键盘导航，以及 `tree`/`treeitem`/`group` + `aria-expanded`/`aria-selected`。

```nax
ui.column().gap(12).with_children([
    ui.radio_group(['Alpha', 'Bravo'], 0)
        .label('Plan')
        .on_select(fn(int index) { plan.set(index) }),
    ui.switch('Notifications', notifications.get())
        .on_change(fn(bool on) { notifications.set(on) }),
    ui.slider(volume.get(), 0, 100, 5)
        .label('Volume')
        .on_range(fn(int value) { volume.set(value) }),
    ui.select_menu(['Apple', 'Banana'], fruit.get())
        .label('Fruit')
        .on_select(fn(int index) { fruit.set(index) }),
    ui.select_menu(['Apple', 'Banana', 'Cherry', 'Apricot'], search.get())
        .label('Search fruit')
        .searchable(true)
        .on_select(fn(int index) { search.set(index) }),
    ui.multi_select_menu(['Apple', 'Banana', 'Cherry', 'Apricot'], picks.get())
        .label('Fruit picks')
        .on_multi_select(fn([int] indices) { picks.set(indices) }),
    ui.tree([
        ui.tree_node('Root', [
            ui.tree_node('Leaf A', []),
            ui.tree_node('Leaf B', []),
        ]).expanded(true),
    ])
        .selected(tree_selected.get())
        .on_select(fn(int index) { tree_selected.set(index) })
        .on_toggle(fn(int index, bool expanded) { tree_open.set(expanded) }),
])
```

搜索、多选和 roving focus 的边界：option 只有显示字符串和 `0..options.len()-1` 索引，不包装任意 `<select>` option value/object；没有异步/远程 options、远程过滤、fuzzy ranking、前缀 typeahead 输入法模型、分组、虚拟化或逐 option disabled 多选状态。搜索过滤是大小写不敏感 substring；多选回调返回新的稳定排序 `[int]`，应用必须把结果写回 `signal` 才会在下一帧生效。Native 控件仍是 NaxUI 自绘而非 OS 原生主题控件；Windows/Linux 只有共享 core/CI 编译证据，不声称本轮 GUI parity。

### 控件广度 wave 1（accordion / avatar / badge / breadcrumbs / segmented / stepper / rating / skeleton）

这一轮把 8 个常用控件接入同一棵 `node_t` 值树，不新增 retained widget、隐藏 DOM 或第二套状态。状态仍是 `value`/`checked`/`expanded`/`disabled`，回调仍是 `on_toggle`/`on_select`/`on_range`/`on_change`；布局、绘制、命中、Native 焦点/键盘和 Web HTML/ARIA 读取同一份节点值。颜色、字号、间距和圆角走 `theme_t` token（新增 `warning` token 供 warning badge 和 rating 星），normal/disabled/hover/press/focus 均走共享绘制状态；禁用状态会真实阻止焦点和回调，而不是只降低透明度。

| 控件 | API 与状态 | 键盘 / 命中 | Web | Native |
| --- | --- | --- | --- | --- |
| **accordion** | `ui.accordion([ui.accordion_item(title, body)], expanded_index)`；`-1` 全收起，一次只展开一项；`.on_toggle(fn(int index, bool open){})` | Up/Down 在 header 间循环，Home/End 首尾，Enter/Space 切换；header 是可聚焦命中区 | 真实 `<button type="button">` + `aria-expanded`；展开 body 是 `role="region"` + `aria-labelledby`，收起时 `hidden` | 点击 header 切换；header 绘制 chevron、focus ring；展开 body 才参与布局，收起 body 高 0 |
| **avatar** | `ui.avatar(initials, size)`；`.status_dot(ui.avatar_status_t.ONLINE/BUSY/OFFLINE/NONE)`；`.label(...)`；最小 16 px | 不进入 Tab/命中焦点；initials 垂直居中 | `role="img"` + `aria-label`；状态点输出 `aria-description="Status: online"` 等；圆形容器 `border-radius:50%` | 圆形裁切、状态点右下角、`role=img` 的 Native a11y label；无图片 avatar 路径 |
| **badge** | `ui.badge(label, tone)`、`ui.badge_count(count, max_count, tone)`；tone = neutral/primary/success/warning/danger；`count > max_count` 显示 `99+` | 不可聚焦，不影响父行基线或父控件命中 | `role="status"`，无 `tabindex`；warning 使用 `--nax-color-warning`，深色主题用深色前景 | small pill 绘制，尺寸由真实文本宽度 + padding 测量；不参与焦点顺序 |
| **breadcrumbs** | `ui.breadcrumb_item(label, on_click)` + `ui.breadcrumbs([...])`；最后一项是当前项，不挂 click | 链接项有命中/焦点；当前项不可点击但仍被读屏识别 | `<nav aria-label="Breadcrumb">`；链接是 `<a href="#">`，当前项 `aria-current="page"` + `aria-disabled="true"` 且无 `href` | 当前项加粗/下划线且 `actionable=false`；窄宽度按真实文本宽度保留最后 N 项并显示 `...` |
| **segmented** | `ui.segmented([string], selected)`；`.on_select(fn(int index){})`；`.item_disabled(index, true)`；`.selected(index)` | 组只有一个 Tab stop；Left/Right 循环、Home/End、Space/Enter 选择；disabled option 跳过 | `role="radiogroup"` + 每个 `button role="radio"`、`aria-checked`、`tabindex=0/-1`、真实 `disabled` | 选中块绘制 card/阴影、hover/press/focus ring；点击和键盘都更新同一 `value` |
| **stepper** | `ui.stepper(value, min, max, step)`；构造时夹紧并量化；`.on_range(fn(int value){})` | −/+ 按钮命中区 28×28；Up/Down 一步、PageUp/PageDown 十步、Home/End 边界；越界不写回调 | `role="spinbutton"` + `aria-valuemin/max/now`；两个真实 `<button>`，边界 `disabled` | 绘制 −/值/+，边界按钮视觉禁用但值保持可读；键盘和点击共用 `stepper_*` 夹紧 helper |
| **rating** | `ui.rating(value, max)`；整数星，value 夹紧到 `1..max`；`.on_range(fn(int value){})` | 点击星、Left/Right/Up/Down、Home/End；hover 预览后恢复当前值；边界夹紧 | 父容器 `role="slider"` + `aria-valuemin/max/now`；每星 `aria-hidden`；hover 用 `data-preview` | Native hover 由 pointer x 计算预览星，paint 递归携带 `rating_preview`；无半星、无计时器 |
| **skeleton** | `ui.skeleton(ui.skeleton_variant_t.LINE/CIRCLE/RECT, width, height)`；line/circle/rect 圆角与尺寸稳定 | 不参与命中、不抢焦点，`aria-hidden` | `aria-hidden="true"`；`@media (prefers-reduced-motion:reduce)` 关闭 pulse 并保留静态占位 | 共享 motion clock 1.6 s pulse；`ui.set_motion_reduced(true)`/平台 motion setting 下不闪烁，不泄漏 timer |

```nax
ui.column().gap(12).with_children([
    ui.accordion([
        ui.accordion_item('Account', ui.text('Profile and security')),
        ui.accordion_item('Billing', ui.text('Invoices and plans')),
    ], open.get())
        .on_toggle(fn(int index, bool expanded) {
            if expanded { open.set(index) } else { open.set(-1) }
        }),
    ui.row().gap(8).with_children([
        ui.avatar('WC', 40).status_dot(ui.avatar_status_t.ONLINE).label('Wave user'),
        ui.badge_count(120, 99, ui.badge_tone_t.DANGER),
    ]),
    ui.breadcrumbs([
        ui.breadcrumb_item('Workspace', fn() { go(0) }),
        ui.breadcrumb_item('Controls', fn() { go(1) }),
        ui.breadcrumb_item('Wave 1', fn() {}),
    ]).label('Breadcrumb'),
    ui.segmented(['Day', 'Week', 'Month'], period.get())
        .label('Period')
        .item_disabled(1, true)
        .on_select(fn(int index) { period.set(index) }),
    ui.stepper(quantity.get(), 0, 10, 2)
        .label('Quantity')
        .on_range(fn(int value) { quantity.set(value) }),
    ui.rating(stars.get(), 5)
        .label('Quality')
        .on_range(fn(int value) { stars.set(value) }),
    ui.skeleton(ui.skeleton_variant_t.LINE, 200, 12),
])
```

本轮的明确边界：`avatar` 只有 initials 版本，没有 bitmap/image 路径；breadcrumb 窄宽度在 Native 采用“保留最后 N 项 + `...`”，Web 采用 flex + `text-overflow:ellipsis`，没有点击 `…` 展开的 overflow menu；sep 固定为 ` / ` 主题化文本；skeleton 只有 line/circle/rect 和 pulse，不是 shimmer 方向/渐变 API；rating 不实现半星或拖动选择。Windows/Linux 只提供共享 core/CI 编译证据，不声称本轮 GUI parity；macOS 真实窗口证据见 `tests/smoke/controls_wave1_macos_smoke.sh` 和 `docs/screenshots/readme/native-controls-wave1.png`。

### Overlay 原语（Native/Web）

这一轮新增了 `OVERLAY`、`LAYER`、`MODAL`、`POPOVER`、`POPOVER_PANEL`、`TOAST_STACK` 和 `TOAST` 节点，公开构造器是 `ui.overlay`、`ui.layer`、`ui.modal`/`ui.dialog`、`ui.popover`、`ui.toast` 和 `ui.toast_stack`。它们仍由同一棵 `node_t` 值树描述，状态通过 `.set_open(...)`、`.on_open_change(...)`、`.on_dismiss(...)`、`.timeout(...)`、`.action(...)`、`.placement(...)`、`.popover_placement(...)`、`.max_visible(...)` 和 `.overflow_policy(...)` 回到视图函数。

- **层与绘制顺序**：overlay/layer 使用窗口 viewport 而不是默认 24 px 内容边距；非 floating 内容先布局/绘制/命中，floating 子节点后布局/绘制/命中，因此同一路径末尾的浮层覆盖前面的内容。Native paint 和 `hit_test_viewport` 共用这个顺序，隐藏的 modal/toast 子树不绘制也不产生命中目标；Web 对应 `z-index` 为 layer 30、popover 70、modal 80、toast stack 90。
- **不透明 surface 与 scrim**：modal/popover/toast 面板会绘制自己的不透明 surface；modal 的 scrim 是最先绘制的 viewport 覆盖层，alpha 固定为半透明但不会二次预乘。Native 后端会在每个 floating surface 边界 flush 已排队的文字批次，防止 underlay 文本在之后的光栅化中越过不透明面板。这个修复同时覆盖 modal、popover、toast 和 layer；Web 也为 `.nax-dialog` 和 `.nax-popover-panel` 显式设置不透明背景。
- **Modal/dialog**：`.set_open(true)` 时绘制 backdrop，初始焦点进入 scope 内第一个可聚焦控件；Tab/Shift+Tab 在 modal 内循环，点击 backdrop/outside 或 Escape 触发 `.on_dismiss`。关闭后 Native 和 Web 都把焦点恢复到打开前的 opener；Web 输出 `role="dialog"`、`aria-modal="true"` 和可聚焦容器。Native modal 仍是 NaxUI 自绘层，不是 `NSModalPanel`/GTK dialog；Web 也没有使用原生 `<dialog>.showModal()` 的 top-layer。
- **Popover placement**：`ui.popover(trigger, panel)` 的 panel 默认从 trigger 下方、按 `.placement(...)` 的 alignment 开始；`.popover_placement(ui.popover_placement_t.AUTO/BOTTOM_START/BOTTOM_CENTER/BOTTOM_END/TOP_START/TOP_CENTER/TOP_END)` 可选择首选方向，`AUTO` 等价于“下方 + 当前 alignment”。每帧用实际 viewport 和 panel 测量做 collision：下方不足时翻到上方，水平方向 clamp 到默认 8 px 安全边距；四个角都限制在 viewport 内。`.popover_flip(false)` 明确关闭反翻，`.popover_margin(px)` 可改安全边距。`.popover_panel_label('...')` 给 Web panel 提供可访问名称。
- **Popover 跟随与生命周期**：panel 的几何依赖 trigger 的当前布局盒，因此滚动容器滚动后 Native 重新 arrange/paint、Web 在 scroll/resize 后按实际 trigger/panel `getBoundingClientRect()` 重定位。trigger 被滚动容器完全裁剪或隐藏时 panel 不布局/不渲染，不会留下悬空浮层。trigger 点击切换 open，Escape 或 scope 外点击触发 dismissal，`.on_open_change` 让视图同步 `signal`；Web trigger 输出 `aria-haspopup="dialog"`/`aria-expanded`，panel 输出 dialog/popup 语义。
- **Toast stack 与队列**：`ui.toast(title).timeout(ms).level(...).set_description(...).action(...).on_dismiss(...)` 形成通知；timeout 以 `started_at + now_ms` 计算，缺省 5000 ms，负值可关闭超时。`ui.toast_stack(...).max_visible(n)` 的默认可见上限是 **3**，`0` 表示不设上限；`.overflow_policy(REPLACE_OLDEST)`（默认）会 dismiss 最旧 episode，`.overflow_policy(QUEUE)` 保留超出的 toast 为 open 但隐藏、不触发 `on_dismiss`。最旧按 `started_at`，相同时间按树中顺序稳定排序；每个 episode 的 dismiss 只发一次。Native 事件循环每轮调用 `enforce_toast_stacks` 和 `expire_toasts`，Web 在 GET/POST 时执行同样逻辑并向浏览器下发/恢复剩余 timer。
- **Hover 暂停**：默认 `.pause_on_hover(true)`；鼠标进入 stack 或任一 toast 时暂停该 stack 的所有 toast，离开后从剩余时间继续。共享时钟可用 `ui.freeze_clock`/`ui.set_clock` 确定性测试；timeout 仍可在暂停外关闭，恢复时不会重置为完整 timeout。Native 和 Web 都走真实 hover/pointer 路径；Web 的浏览器 timer 与服务端剩余时间状态会同步。
- **未实现边界**：没有按 key/level 的分组或合并（不会把多个 toast 合成一个），没有跨窗口/跨会话的队列协调，也没有 OS 原生 modal/panel；Windows/Linux 的 native GUI 交互证据仍未建立。

```nax
ui.overlay([
    ui.column().pad(28).with_children([page]),
    ui.layer(ui.text('pinned').pad(8)),
    ui.dialog('Rename', form)
        .set_open(rename_open.get())
        .on_dismiss(fn() { rename_open.set(false) }),
    ui.popover(
        ui.button('Open menu'),
        ui.column().with_children([ui.button('Duplicate'), ui.button('Close')]),
    )
        .popover_placement(ui.popover_placement_t.BOTTOM_START)
        .popover_margin(8)
        .popover_panel_label('Actions')
        .set_open(menu_open.get())
        .on_open_change(fn(bool open) { menu_open.set(open) }),
    ui.toast_stack([
        ui.toast('Draft saved')
            .set_open(toast_open.get())
            .set_started_at(toast_started.get())
            .timeout(5000)
            .action('Undo', fn() { undo() })
            .on_dismiss(fn() { toast_open.set(false) }),
    ]).max_visible(3)
        .overflow_policy(ui.toast_overflow_t.REPLACE_OLDEST)
        .pause_on_hover(true)
        .placement(ui.align_t.END, ui.align_t.END),
])
```

**Hover 与 pointer move**：core 新增值语义的 `pointer_ev_t { path, x, y }` 和
`pointer_move` / `hover_enter` / `hover_leave` 事件；节点提供
`.on_hover(fn() ...)`、`.on_leave(fn() ...)`、`.on_pointer_move(fn(int,int) ...)`。
enter/leave 从裁剪后的 `hit_t` 路径链计算，只在链路变化时触发；子节点移动到父节点
只会产生 child leave，父节点保持已进入状态，不会每个像素重复触发。路径链继承现有
scroll clipping、overlay/layer 后置命中、隐藏 modal/toast、disabled 和 floating 规则。

**Tooltip**：`.tooltip('...')` 使用默认 500 ms 延迟，`.tooltip_delay(ms)` 可覆盖；
延迟走 Nax 共享时钟，`ui.set_clock`/`freeze_clock` 可确定性推进，native 循环在
延时到期时自动重绘。Native tooltip 是绘制在内容之后的 floating overlay，锚定
trigger、限制在 viewport 内、空间不足时翻到上方，且不参与命中。离开 trigger、
pointer down、滚动、窗口失焦、Escape、modal dismissal 或 trigger 被裁剪/移除都会
隐藏；可聚焦 trigger 的键盘焦点使用同一延时显示并在 blur 时隐藏。disabled 节点默认
不触发 hover callback，但显式 `.tooltip(...)` 仍可显示，该行为由测试固定。Web 输出
`role="tooltip"`、`aria-describedby` 和固定定位 overlay，并通过现有事件通道发送
pointerenter/leave/move；pointermove 在浏览器侧 100 ms 合并，避免洪泛服务端。

```nax
ui.button('Hover for tooltip')
    .tooltip('Anchored, delayed tooltip')
    .tooltip_delay(500)
    .on_hover(fn() { hovered.set(true) })
    .on_leave(fn() { hovered.set(false) })
    .on_pointer_move(fn(int x, int y) { pointer_x.set(x) })
```

| 平台 | Hover/tooltip 实现与验证边界 |
| --- | --- |
| macOS arm64 | `NSTrackingArea` + `mouseMoved/Entered/Exited`、真实 Aqua/Metal 窗口 smoke 和截图 |
| Web | `pointerenter/leave/move` 经 Web 事件通道；Playwright Chromium/Firefox/WebKit 验证 |
| Windows x86_64 | button-independent `WM_MOUSEMOVE`、`TrackMouseEvent(TME_LEAVE)`/`WM_MOUSELEAVE`、每窗口队列合并；仅编译/static 与共享 core 测试，未声称交互式 GUI 证据 |
| Linux x86_64 | GTK `motion-notify-event`/`leave-notify-event` 和 X11 PointerMotion/Enter/Leave；id 0 单窗口路径，id>0 GL 明确 fail-closed，CI 只证明编译/static 与共享 core，未声称交互式 GUI 证据 |

### 文本、输入与平台服务

- Native 文本编辑：IME 提交和 preedit、剪贴板、多行输入、Home/End/Delete、Shift/Ctrl+A、鼠标定位、滚轮滚动。
- Linux 默认使用 GTK `GtkIMContext`；X11 回退路径保留 XIM/Xutf8LookupString；已验证真实 IBus/libpinyin 中文输入。
- Windows 使用 IMM32 composition/result/spot/candidate，保留 MSAA `IAccessible` 回退/兼容路径，并提供真实 UIAutomationCore fragment provider。
- macOS 使用 Cocoa `NSTextInputClient`/`NSTextInputContext`，并提供最小 `NSAccessibilityElement` 桥接。
- Pango/CoreText/DirectWrite 字体度量；Linux 窗口 GPU 路径按文本/字号/颜色缓存 per-string 纹理，Windows 文本优先走 DirectWrite/D2D color-glyph 到 32bpp DIB，失败回退 GDI，D3D11 仍是整帧 DIB 纹理上传；macOS Metal 窗口的普通字形按 `(font, size, weight, glyph)` 缓存到 R8 glyph atlas，CoreText 标记为 color glyph 的字形则单独缓存 RGBA Metal texture；离屏 GPU 路径仍将文字用 Cairo 合成到 EGL/GLES2 输出。

### 颜色 emoji 与缺字回退

Nax 核心用 UTF-8 scalar 解码后的 grapheme cluster 识别 emoji run：简单 emoji、VS16、肤色修饰、ZWJ sequence、regional-indicator flag、keycap 和 subdivision tag 都不会在 wrap、caret、metric 或文本切片时被拆开。核心只负责 UTF-8/布局边界，不合成颜色；颜色由平台字体/渲染路径提供。

| 平台 | 颜色 emoji 路径与精确边界 |
| --- | --- |
| **Web** | emoji 保持普通 UTF-8 文本，经浏览器正常 `<div>`/文字排版与字体回退路径渲染；浏览器和宿主字体决定是否显示彩色以及 fallback 形状。NaxUI 不注入 `<img>`/canvas/SVG 假 emoji。Playwright 三引擎测试验证 DOM、ARIA、UTF-8 切片、ZWJ wrap 和 surrounding layout；Linux CI 安装 `fonts-noto-color-emoji`。 |
| **macOS Metal window** | CoreText 将 color glyph run 以 `kCTFontTraitColorGlyphs` 标出；逐字形按实际 bbox 由 CoreText/Apple Color Emoji 光栅化为 premultiplied RGBA，上传为独立 `MTLTexture`，使用独立 color pipeline、scissor batches 和 premultiplied alpha blending 绘制。R8 glyph atlas 不存颜色；真实 Aqua 截图与像素验证见 [<code>native-color-emoji.png</code>](docs/screenshots/readme/native-color-emoji.png)。 |
| **macOS CoreGraphics/headless** | 同一 CoreText line 直接绘制到 RGBA surface，颜色由平台字体提供；协议自测用 offscreen 800×160 PNG 验证简单 emoji、ZWJ、非灰度像素量和 missing-glyph fallback。 |
| **Linux native** | GTK3/Pango/Cairo 窗口路径在首次文本布局前用 fontconfig `color=true` 探测真实彩色字体，将检测到的 family 追加到 Pango family fallback list；`native.color_emoji_state()` 在 64 px 😀 offscreen Pango/Cairo probe 找到饱和像素后返回 `color`，选中字体但 probe 失败时保留 `fallback`，fontconfig 没有彩色字体时返回 `monochrome`。真实 Xvfb + 本地解包 Noto Color Emoji 的窗口截图与黄色像素/连通域检查见 [<code>linux-color-emoji.png</code>](docs/screenshots/linux/linux-color-emoji.png)；该 font 版本的 ZWJ family glyph 是灰度占位，family 颜色不作为通过条件。 |
| **Windows native** | 文本优先走 DirectWrite `IDWriteTextLayout` + Direct2D DC render target，使用 `D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT` 绘制到现有 32bpp DIB；初始化或绘制失败回退 GDI `TextOutW`。本机 Windows 11 `10.0.26300` 的 760×600 offscreen DIB smoke 验证简单 emoji、VS16、ZWJ family、CJK/Latin surrounding text、wrapping 的真实颜色像素，missing-glyph 区域不伪造彩色块；证据见 [<code>native-color-emoji-windows.png</code>](docs/screenshots/windows/native-color-emoji-windows.png)。GDI 回退不保证颜色，字体缺失仍是平台 tofu/fallback；这不是 D3D11 GUI parity、穷尽字体矩阵或未来 Windows 版本保证。 |

缺字形时保留平台的 tofu/fallback glyph，并继续使用普通文本指标、换行和 accessibility label；测试不会把 fallback 区域计为 color run。

### 主题、动画与图片（v1）

- **主题令牌**：`astryx_tokens_t` 是默认视觉基线的 canonical token 集（Astryx dark/light），`theme_t` 是面向既有组件的兼容投影。`theme()` 未设置时返回 `astryx_dark_theme()`；`light_theme()`、`dark_theme()`、`astryx_light_theme()`、`astryx_theme()`、`set_theme()`、`reset_theme()` 和 `toggle_theme()` 支持运行时切换或恢复默认；`space_*()`、`font_*()`、`radius_*()` 读取当前投影。
- **语义 token**：组件默认样式保存 `color_token_t`（如 `CARD`、`INK`、`PRIMARY`），native 在 draw 时解析，Web 输出 `--nax-color-*` CSS 变量，因此切换主题不需要重建另一套组件。按钮 hover 使用 `overlay_pressed` 兼容投影，输入框/select focus 使用 brand/focus token，disabled 在 native 与 Web 都真实降低可交互视觉；自定义主题可修改 token 字段后调用 `ui.set_theme()`。
- **动画 v1**：`ui.animate(from, to, duration_ms, easing)` 和 `ui.animate_color(from, to, duration_ms, easing)` 创建补间；`*_at(start_ms, ...)` 版本用于固定起始时间。节点修饰符支持 `.opacity()`、`.offset()`、`.animate_opacity()`、`.animate_offset_x/y()` 与 `.animate_bg/fg/border()`。Native 使用现有 16 ms poll/present 循环重绘，Web 序列化为 CSS keyframes；没有新增线程。
- **确定性时钟**：native 窗口安装单调时钟，`animations_active()` 驱动动画帧。测试/headless 可调用 `freeze_clock(ms)`、`set_clock(fn)`、`clear_clock()` 和 `animations_active_at(root, ms)`，在同一毫秒得到相同的 opacity、offset 和颜色。
- **图片**：`ui.image(path).size(w, h).alt('...')` 在 native 走 `canvas_t.image` 光栅路径，Web 输出带 missing fallback 的 `<img>`。macOS 使用 ImageIO，Linux/Windows/GPU 使用 vendored `stb_image`；解码器启用 PNG/JPEG，当前 fixture、测试和截图验证 PNG。Native 路径按进程工作目录解析；Web 资源只允许 `assets/`、`examples/` 和 PWA 图标目录 `packaging/icons/` 下的 PNG/JPEG，并通过 `/asset?path=` 提供。

```nax
ui.set_theme(ui.dark_theme())
var root = ui.card()
    .opacity(0)
    .animate_opacity(ui.animate(0, 255, 700, ui.easing_t.EASE_OUT))
    .offset(-28, 0)
    .animate_offset_x(ui.animate(-28, 0, 700, ui.easing_t.EASE_OUT))
    .with_children([
        ui.image('examples/visuals/assets/naxui-mark.png').size(220, 140).alt('NaxUI mark'),
    ])
```

### 后端与载体

- `naxui.native`：Linux GTK3 + `GtkGLArea`、Windows Win32 + D3D11/DXGI（GDI/DIB 回退，文本优先 DirectWrite/D2D color-glyph）、macOS Cocoa + Metal present（CoreText R8 glyph atlas 普通文本 + 独立 RGBA color-glyph texture path；CoreGraphics 非文字图元与回退）。
- `naxui.gpu`：EGL/GLES2 pbuffer 离屏渲染和 PNG 快照；缺少 EGL 时回退 Cairo。
- `naxui.headless`：不创建窗口或 DOM，直接输出节点树和布局盒，适合无头 CI 和界面审查。
- `naxui.web`：Nax `std/http` 服务端 HTML、逐键 input、滚动事件、焦点/光标恢复、独立会话、CSRF 与同源校验、PBKDF2 认证和磁盘持久化。
- `naxui.webview`：Linux GTK3/WebKitGTK 4.1、Windows Win32/WebView2、macOS arm64 Cocoa/WKWebView；支持 HTML 注入、JS 执行、page ↔ native 双向消息，以及 schema 生成的 typed request/response、事件订阅和受控导航/下载/打印/权限/协议/拖放 host boundary。
- `naxui.portable`：保留全部 `nu_*` 符号的编译期脚手架；它不创建窗口，也不是可用的 native 后端。
- `naxui.desktop` / `naxui.desktop.model`：`menu_item_t`、菜单栏/右键菜单、native 文件/消息对话框、通知和全局快捷键 facade；菜单回调经事件码 `11` 回到同一个 immediate-mode 视图函数。

### 多窗口原生窗口

`naxui.native` 提供真实的多窗口生命周期，不只是描述性配置。窗口规格是值语义的
`window_spec_t { title, width, height, view: fn(): ui.node_t }`；`run_windows(specs)`
按输入顺序创建真实 OS 窗口，窗口 id 就是数组下标，范围为 `[0, 15]`，本次运行内稳定。
`run_all` 与 `run_windows` 等价；查询和生命周期 API 为
`close_window(id)`、`focus_window(id)`、`window_count()`、`window_exists(id)`、
`window_title(id)`、`window_width(id)`、`window_height(id)` 和显式 `quit()`。
`native.run(title, w, h, view)` 保留为单窗口兼容包装，始终使用 id 0。

```nax
var specs = vec<native.window_spec_t>.cap_of(2)
specs.push(native.window_spec_t{
    title: 'NaxUI Multi-Window A',
    width: 420,
    height: 520,
    view: view_a,
})
specs.push(native.window_spec_t{
    title: 'NaxUI Multi-Window B',
    width: 420,
    height: 520,
    view: view_b,
})
if !native.run_windows(specs) {
    println('[NaxUI] multi-window backend unavailable')
}
```

每个窗口独立持有 view closure、根树、焦点/可编辑焦点、anchor/caret、scroll_y、
box/hits、select 弹层、slider drag、modal/overlay 所有权、return focus、尺寸和动画
状态。视图闭包每个窗口每帧分别求值；一个窗口的 signal 或焦点修改不会写入另一个
窗口的模型。事件循环只 poll 一次，事件携带 window id：键盘/text/paste 到 key
window，click/scroll 到命中窗口且 click 更新 key window，close/resize/redraw/
range/select/desktop/deep-link/drag 到事件所属窗口，quit 事件没有窗口目标。关闭一个
窗口只销毁该窗口；未安装托盘时，最后一个窗口关闭后退出并返回成功。安装托盘时，
最后一个窗口关闭只隐藏并保持进程存活，只有显式 Quit 才退出。

| 平台 | 多窗口实现与证据 |
| --- | --- |
| **macOS arm64** | 真实 `NSWindow`/`NSView`/delegate 表和每窗口 Cocoa/Metal 层；`tests/smoke/multiwindow_macos_smoke.sh` 在 Aqua 会话打开两个真实窗口，验证独立计数/输入/焦点/滚动/modal、截图、关闭一个后另一个仍响应、最后关闭退出 0 |
| **Windows x86_64** | 每窗口 `HWND`、DIB/D3D11 swap chain 和显式事件 window id；构建与 PE/static marker 已验证，当前没有交互式 Windows 主机运行证据 |
| **Linux x86_64** | 仅 id 0 保留真实 GTK/X11 单窗口路径；id > 0 因 `native/gl.c` 的全局 EGL surface/texture cache 明确 fail-closed，不创建伪窗口；CI 只覆盖构建和 blocker marker |
| **portable/Web** | portable 的同名 ABI 全部 fail-closed 并打印精确原因；Web 不使用 native 窗口 API |

托盘、深链接、最近文档和 start-at-login 在下一节的桌面 shell 服务中提供；它们与
多窗口生命周期共用 window id 和桌面事件通道。

### 桌面服务

菜单是 Nax 值：`menu_item_t` 带稳定 `id`、`label`、`accelerator`、`normal/checkbox/radio/separator/submenu` 类型、`checked`、`disabled`、children 和 Nax callback；`menu_bar`、`context_menu`、`set_menu_bar`、`set_context_menu`、`popup_context_menu`、`menu_supported` 都由 `desktop/desktop.n` 暴露。选择菜单项只投递一个桌面事件码，不把回调指针塞进平台菜单；Nax 循环重建视图并更新 `signal`。

平台矩阵如下；“实现/构建”不等于交互式运行时证据。

| 平台 | 菜单 | 文件/消息对话框 | 通知 | 全局快捷键 |
| --- | --- | --- | --- | --- |
| **macOS arm64** | 真实 `NSMenu`/`NSMenuItem`：App/Edit、custom、nested submenu、separator、checkbox/radio、Command 快捷键；右键和显式 popup | 主线程真实 `NSOpenPanel`/`NSSavePanel`/`NSAlert` | 实现 `UNUserNotificationCenter` 路径；raw 非 bundle 二进制无 `CFBundleIdentifier`，`supported=false` 且 fail-closed；`.app` 身份、UserNotifications usage 与 authorization 尚未验证投递 | 真实 Carbon `RegisterEventHotKey` 注册/注销；自动化证明登记与进程内 callback，物理全局按键需按 bring-up runbook 手测 |
| **Windows x86_64** | Win32 `HMENU` 菜单栏/右键菜单、submenu、separator、checked/disabled 和 accelerator table；CI 仅构建/静态 marker，未做交互式 Win32 GUI 验证 | `GetOpenFileNameW`/`GetSaveFileNameW`、动态 `TaskDialogIndirect`，受限按钮集回退 `MessageBoxW`；未做交互式运行时验证 | 明确 unsupported：需要 packaged app identity 和 WinRT/AppUserModelID toast 集成 | 真实 `RegisterHotKey`/`UnregisterHotKey` 路径；未做交互式运行时验证 |
| **Linux x86_64** | 明确 unsupported：当前 GTK shim 不伪造菜单，返回 blocker | GTK3 file chooser/message dialog 在 GTK 窗口路径可用；当前 PR 仅编译，无线程化运行时证据 | 明确 unsupported：未实现 `org.freedesktop.Notifications` D-Bus/portal 客户端 | X11 `XGrabKey`/`XUngrabKey` 路径；Wayland 明确 blocked（需要 XDG Desktop Portal GlobalShortcuts）；CI 仅编译，无运行时证据 |
| **Web / portable** | unsupported，返回 `false` + blocker | unsupported，返回 `false`/`-1` + blocker | unsupported | unsupported |

macOS 的 Aqua smoke 会验证真实菜单栏、右键 `NSMenu` popup 截图、嵌套/checkbox/context callback、`NSOpenPanel`/`NSSavePanel`/`NSAlert` 取消/第二按钮、hotkey 注册/注销和 callback 生命周期。合成菜单选择不作为通过条件；真实右键和物理 `Cmd+Shift+K` 的手册步骤见 [`docs/macos-bringup.md`](docs/macos-bringup.md)。

### 桌面 shell 服务

`naxui.desktop` 新增值语义的托盘、深链接、最近文档和 start-at-login facade。平台回调
仍然只写入事件队列，不把 Nax closure/function pointer 塞进 `NSStatusItem`、`HWND`
或 `HMENU`。服务失败时返回 `service_result_t{ok:false, blocker}`，不会把 parser 或
内存列表当成真实平台操作。

| 服务 | API | 事件与目标策略 |
| --- | --- | --- |
| 托盘/菜单栏 | `tray_supported()`、`tray_blocker()`、`set_tray([menu_item_t])`、`clear_tray()`、`tray_active()`、`tray_show_window(id)`、`tray_hide_window(id)`、`tray_focus_window(id)`、`tray_quit()` | tray 菜单项复用 `menu_item_t`；普通项经桌面事件码 `11` 返回，Show/Hide/Quit 使用保留 tag `-1/-2/-3`。显式 id 缺失时返回失败，不静默改为 id 0。 |
| 深链接 | `deep_link_supported()`、`deep_link_blocker()`、`take_deep_link()`、`on_deep_link(fn(string))`、`handle_deep_link_event()`、`last_deep_link()` | 冷启动 URL 在首个 view 构建前进入有界队列，`take_deep_link()` 逐条消费。运行中 URL 同时投递事件码 `14`，目标是当前 focused window id；没有窗口时保留队列、目标为 `-1`，下一次首帧再消费，不投给不存在的 view。 |
| 最近文档 | `recent_documents_supported()`、`recent_documents_blocker()`、`note_recent_document(path)`、`recent_documents()`、`clear_recent_documents()` | `note...` 只在真实 OS store 接受后返回成功；列表按最近优先、去重、上限 12 项。Nax 内存列表不能替代平台 store。 |
| start-at-login | `start_at_login_supported()`、`start_at_login_blocker()`、`start_at_login_enabled()`、`set_start_at_login(bool)` | 查询返回实际 OS 注册状态；重复 enable/disable 幂等，失败返回实际 blocker。 |

目标平台矩阵如下；“实现/构建”仍不等于运行时证据。

| 平台 | 托盘 | 深链接 | 最近文档 | start-at-login |
| --- | --- | --- | --- | --- |
| **macOS arm64** | 真实 `NSStatusItem`/`NSMenu`；Aqua smoke 验证菜单栏图标、Show/Hide/Quit、Close 保持进程存活和截图 | 生成的 `.app` 写入 `CFBundleURLTypes` 的 `naxui` scheme；`application:openURLs:` 同时处理冷启动和运行中 URL，Aqua smoke 验证同一 PID 的第二条 URL 和隐藏窗口重新显示 | 真实 `NSDocumentController` recent-documents store；临时文件 note/read/clear round-trip 已通过 | 真实 `SMAppService.mainAppService`；enable/disable、幂等和 LaunchAgent/job 清理已通过。raw 二进制无 bundle identity，这三项 fail-closed |
| **Windows x86_64** | 实现真实 `Shell_NotifyIconW`、message-only callback window、`HMENU` 和 `NIM_DELETE` 清理；CI 仅构建/PE/static marker，无交互式托盘运行时证据 | 明确 blocked：需要注册 `naxui:` URL handler 与 `WM_COPYDATA`/命名 IPC 单实例 handoff | 明确 blocked：需要 `SHAddToRecentDocs` 和真实 shell jump-list/recent-store 集成 | 明确 blocked：需要带测试 disable/cleanup 的 per-user `HKCU\Run` 条目 |
| **Linux x86_64** | 明确 blocked：需要 GTK/AppIndicator bridge（`libayatana-appindicator3`） | 明确 blocked：需要 desktop entry 的 `MimeType=x-scheme-handler/naxui`、默认 handler 和单实例 handoff | 明确 blocked：需要 `GtkRecentManager` bridge | 明确 blocked：需要测试过的 XDG autostart enable/disable/cleanup |
| **Web / portable** | unsupported + blocker | unsupported + blocker | unsupported + blocker | unsupported + blocker |

macOS 的 packaging 默认 ad-hoc 签名，但 `scripts/package-macos-app.sh` 现在始终生成
`naxui` URL scheme；smoke 通过 LaunchServices 注册 `.app`，用 `open` 验证 cold-start
和 running URL。真实托盘/URL/recent/login 证据来自
[`tests/smoke/desktop_shell_macos_smoke.sh`](tests/smoke/desktop_shell_macos_smoke.sh)，
截图在 [`docs/screenshots/readme/native-tray-deeplinks.png`](docs/screenshots/readme/native-tray-deeplinks.png)。
raw 非 bundle 二进制仍无通知/深链接/recent/start-at-login identity；`set_tray` 可走真实
`NSStatusItem`。

### 桌面应用生命周期

这一层把桌面 shell 推进到可交付应用所需的单实例、文件关联、文档、退出保护和进程内
relaunch。Nax 文档模型是 NaxUI 自有的值模型，不是 `NSDocument` 子类；macOS 仅把
最近文档写入系统 `NSDocumentController` store。

#### 单实例与二次启动

进程启动时先调用 `single_instance_start()`，其结果是 `PRIMARY`、`SECONDARY` 或
`ERROR`。锁身份默认取 `.app` 的 bundle id；raw 二进制取 `realpath(argv[0])` 的哈希。
锁名和本地 UNIX socket 名都带当前 uid，位于
`~/Library/Application Support/NaxUI/SingleInstance/`（不可写时回退到用户临时目录），
不会写入仓库。只有 `flock(LOCK_EX | LOCK_NB)` 成功的主实例可以清理 stale socket；
锁文件本身保留，但以 flock 而不是文件存在性判断主实例。

第二个进程必须把待处理请求经有界本地 socket 交给主实例：

| 请求 | 编码 | 校验 |
| --- | --- | --- |
| open-file | `OPEN_FILE\t<absolute .naxdoc path>` | 绝对路径、`.naxdoc` 扩展名、无控制字节，主实例再次 `stat` 并要求普通文件 |
| open-url | `OPEN_URL\t<naxui: URL>` | 仅 `naxui:` scheme、长度上限、无控制字节 |
| activate | `ACTIVATE` | 无 payload |

协议头是 `NAXUI-HANDOFF/1`，单条消息上限 8192 B；connect 上限 500 ms，ACK 上限
1500 ms。主实例收到请求后聚焦/恢复窗口；没有窗口时先创建首帧，再把 open-file /
open-url / activate 事件交给 Nax。secondary 只有在收到 `OK` ACK 后返回成功并退出 0；
不可达、超时、拒绝或坏 ACK 都返回精确 blocker，不静默丢弃请求，也不无限重试。
macOS 的 `open -n` 第二进程、cold-start 参数和 raw binary 共用同一 POSIX 锁与
socket 路径；LaunchServices 仍只负责把 URL / file 交给已注册的 `.app`，raw 二进制
不会被 LaunchServices 当作 document/URL handler。

#### `.naxdoc` 文档格式与 Documents API

`.naxdoc` 是 UTF-8 JSON，schema 为：

```json
{"version":1,"title":"Document title","body":"exact UTF-8 text"}
```

`version` 必须是 `1`；`title` 必须非空、无控制字节且不超过 512 B；`body` 最多
3 MiB，可保留 `\n`、`\t`、`\r`；整个文件最多 4 MiB。路径必须绝对、UTF-8、无控制
字节并以 `.naxdoc` 结尾。解码不合法时返回可见错误，不替换当前文档。保存使用同目录
临时文件 + flush + `rename`：POSIX/macOS/Linux 使用 `fsync`，Windows 使用 CRT
`_commit`；失败时删除临时文件并保留旧文件。

`naxui.desktop.documents` 提供 `document_new(window_id,title)`、
`document_open(window_id,path)`、`document_save(id)`、`document_save_as(id,path)`、
`document_close(id, choice)`、`document_discard_and_close(id)`、
`document_save_and_close(id)`、`document_is_dirty(id)`、`document_title/path/body`、
`documents_recent()`、`documents_for_window(window_id)`。每个文档有 stable id 和
所属 window id；未命名文档的 Save 返回 `needs_path=true`，由 Nax 走 Save As；
Save As 成功后更新 path/title/dirty，并仅在真实 recent backend 接受后记录最近文档。
Close 的 `CANCEL` 保持窗口和文档，`SAVE` 只有写盘成功才关闭，`DISCARD` 不写盘；
clean 文档直接关闭。关闭最后一个窗口仍遵守 tray 语义：有 tray 时隐藏，无 tray
时退出。

纯格式/状态机在 `naxui.desktop.document_model`，注册表在
`naxui.desktop.documents`；handoff 编解码在 `naxui.desktop.handoff_model`。
`naxui.desktop` 只负责 native ABI 和值语义 façade，不把 Cocoa delegate 当作唯一
状态机。

#### quit-cancel 与 relaunch

Nax 在任一文档 dirty 时调用 `set_quit_guard(true)`。macOS 的 Cmd-Q、Dock Quit、
菜单 Quit 或关闭最后一个无 tray 窗口进入 `applicationShouldTerminate:` 时返回
`NSTerminateCancel`，向 focused window 投递事件码 `22`。Nax 用
`handle_quit_cancel_event()` 弹保存/丢弃/取消：Cancel 调
`quit_cancel_pending()` 保持进程；Save 成功或明确 Discard 后调 `quit_allow()` 才
真正退出；保存失败仍保持文档和进程。外部 `SIGKILL` 和系统强制终止无法拦截；
未保存文档只在本次运行内保护。

`relaunch(args)` 在 quit guard 未保护 dirty 文档时启动 detached helper；helper 先
等待旧 PID 退出，再以同一 `.app` bundle 或 raw executable 启动一个替代实例。
Nax 在退出前保留当前文档参数（如 `--open-file=<path>`），测试断言旧 PID 消失、
新 PID 出现且新窗口存在，不使用 fork 同时保留两个主实例。

#### Dock menu 与平台矩阵

macOS `set_dock_menu()` 安装真实 `applicationDockMenu:`，复用 `menu_item_t` 和
桌面事件码 `11`。示例包含 New Document、Open…、运行时出现的 Open Recent、
Relaunch 和 Quit；动作与按钮/菜单走同一 Nax callback 路径，不替代 tray。

| 平台 | 单实例/文件关联 | Documents | quit-cancel/relaunch | Dock/jump list/launcher |
| --- | --- | --- | --- | --- |
| **macOS arm64** | 真实 POSIX lock + UNIX socket；`CFBundleDocumentTypes`/`UTExportedTypeDeclarations` 声明 `dev.naxui.naxdoc`，`CFBundleURLTypes` 保留 `naxui`；Aqua smoke 验证 cold/running `open-file`、`open-url`、`open -n` 同 PID 和 raw 二进制 | 自有 `.naxdoc` 模型；Save/Save As 原子写、dirty、Close 三选一和 `NSDocumentController` recent round-trip 已真实验证 | Cocoa terminate cancel → event 22；Dock/menu quit cancel/save 和进程内 relaunch 新 PID/新窗口已真实验证 | 真实 `applicationDockMenu:`；Aqua smoke 枚举 7 项、Open Recent、New Document 和截图 |
| **Windows x86_64** | 仅编译/PE/static 检查；`nu_desktop_*` fail-closed，精确 blocker 要求注册 `.naxdoc` ProgID/安装器、per-user named pipe 或 `WM_COPYDATA` 和 AppUserModelID | 共享 Nax model 测试与编译；没有真实 `SHAddToRecentDocs`/shell recent-store 验证 | ABI fail-closed；没有已打包 AppUserModelID 的 detached wait-then-launch helper | 未实现 `ICustomDestinationList` jump list；需要稳定 AppUserModelID 和 Win GUI 验证 |
| **Linux x86_64** | 仅编译/静态检查；blocker 要求 desktop entry `%f`/`%u`、默认 handler 和运行实例 IPC | 共享 Nax model 测试与编译；没有 `GtkRecentManager` bridge | ABI fail-closed；没有已验证的 detached relaunch helper | 未实现/未验证 desktop entry `Actions=` launcher actions |
| **portable/Web** | unsupported + blocker | 可用纯 Nax model，无 native recent backend | unsupported + blocker | unsupported + blocker |

真实 macOS 证据由
[`tests/smoke/desktop_lifecycle_macos_smoke.sh`](tests/smoke/desktop_lifecycle_macos_smoke.sh)
生成，artifact 在 `build-macos/smoke/desktop_lifecycle/`，Dock menu 截图在
[`docs/screenshots/readme/native-desktop-lifecycle.png`](docs/screenshots/readme/native-desktop-lifecycle.png)。
smoke 会打包并 `lsregister` `.app`，检查 document type/UTI/URL scheme；本机未安装
`duti`，因此没有修改或断言默认 `.naxdoc` handler，实际 blocker 写入 `summary.txt`。
`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 的纯 Nax 部分为
**259/259**；overlay 场景还在干净的 `build-macos/smoke/overlays-clean-2`
输出目录以独立 smoke 完成 full `SUMMARY PASS`，并生成了公开 AX 剪枝、
dialog/popover state 和 toast live-region 断言。此次没有把完整 Aqua driver
序列作为一个命令重新全绿，因此 lifecycle 证据仍以独立 smoke 为准。
Windows/Linux 的 CI 只做编译/静态检查，不冒充 GUI 运行时证据。

明确未交付：崩溃恢复、自动保存、文件锁/外部修改冲突检测、iCloud/
`NSDocument` 版本浏览、Windows/Linux 未验证的 GUI 路径、delta update、以及
未保存文档跨进程恢复。

### 工具链与交付

- `scripts/bootstrap-nax.sh` / `bootstrap-nax.ps1` 下载并校验固定 Nax tarball，生成运行时和编译器。
- `scripts/test-nax.sh` / `test-nax.ps1` / `test-nax-macos.sh` 运行核心、rich text、markdown、rich editor、alignment、layout primitives、Web layout serializer、RTL/transform/transition、widgets、控件广度 wave 1、Web 控件语义、overlays、tooltip、visuals、accessibility labels、desktop、multiwindow、desktop_shell、desktop_lifecycle 和 SVG 测试；当前结果分别为 **42/42**、**15/15**、**14/14**、**16/16**、**9/9**、**21/21**、**2/2**、**13/13**、**26/26**、**9/9**、**4/4**、**19/19**、**10/10**、**9/9**、**1/1**、**4/4**、**7/7**、**7/7**、**14/14** 和 **17/17**（共 **259/259**）。
- `scripts/package-native.sh` / `package-native.ps1` 生成含 `naxui-native`、README、DESIGN、`package.toml` 和 `BUILD_INFO` 的归档，并写出 SHA-256。
- macOS 默认 ad-hoc `codesign`；只有提供 Developer ID/公证凭据时才执行真实签名和 `notarytool --wait`。Windows `signtool` 签名带 RFC 3161 时间戳。
- `scripts/package-macos-app.sh` 生成可运行 `NaxUI.app` 和带 Applications symlink 的 DMG；`scripts/package-linux-packages.sh` 生成 deb/rpm；`scripts/package-windows-installer.ps1` 生成 per-user NSIS 安装器。
- `scripts/naxui-update.sh` 提供 POSIX 运行时更新器：`check`、`stage`、`apply`、`rollback`、`status`；验证 manifest Ed25519 签名、keyring 多 key、size/SHA-256、稳定 semver、tar.gz 安全解包、staging、backup 和原子/可恢复替换。它不包含后台调度、delta 或 Windows updater；详见 [`docs/updater.md`](docs/updater.md)。
- `scripts/make-update-manifest.sh` / `verify-update-manifest.sh` 保留为发布清单生成/验证器，与运行时 updater 使用同一 schema 和签名约定。

### 示例

- [`examples/web_counter/web_counter.n`](examples/web_counter/web_counter.n)：服务端渲染的计数器、受控输入和逐键事件。
- [`examples/native_counter/native_counter.n`](examples/native_counter/native_counter.n)：原生窗口、IME、多行输入、进度条和无头快照。
- [`examples/todo/todo_core.n`](examples/todo/todo_core.n)：Todo 共享状态、视图和事件逻辑；Web 入口 [`todo.n`](examples/todo/todo.n)，原生入口 [`native.n`](examples/todo/native.n)。
- [`examples/showcase/showcase.n`](examples/showcase/showcase.n)：Astryx dark 默认主题下的布局、控件和样式组合展示入口。
- [`examples/astryx_proto/desktop/desktop.n`](examples/astryx_proto/desktop/desktop.n) / [`examples/astryx_proto/site/site.n`](examples/astryx_proto/site/site.n)：111 个组件、11 个分组的 Astryx 组件目录；共享视图在 [`examples/astryx_proto/view/view.n`](examples/astryx_proto/view/view.n)，Native 与 Web 使用同一组 `astryx_dark_tokens()`；[真实 X11 窗口截图](docs/evidence/astryx/native-catalog-live.png)。
- [`examples/widgets/widgets.n`](examples/widgets/widgets.n)：tabs、table、10,000 行虚拟列表和原生快照/窗口。
- [`examples/widgets_web/widgets_web.n`](examples/widgets_web/widgets_web.n)：Web 端的语义 tabs、真实 table 和 scrollTop 虚拟列表。
- [`examples/form_widgets/form_widgets.n`](examples/form_widgets/form_widgets.n)：radio/switch/slider/普通/搜索/多选 select/tree 的值语义 native 示例，包含快照和真实窗口入口；[真实 macOS 窗口截图](docs/screenshots/readme/native-form-widgets.png)、[搜索过滤](docs/screenshots/readme/native-form-widgets-search.png)、[无匹配空态](docs/screenshots/readme/native-form-widgets-search-empty.png)、[多选](docs/screenshots/readme/native-form-widgets-multi.png) 和 [radio roving focus](docs/screenshots/readme/native-form-widgets-radio.png)。
- [`examples/controls_wave1/controls_wave1.n`](examples/controls_wave1/controls_wave1.n)：8 个控件广度 wave 1 控件、键盘操作说明和状态回调；[真实 macOS Aqua/Metal 窗口截图](docs/screenshots/readme/native-controls-wave1.png)，点击/键盘/hover/焦点证据和 11 张截图由 [`tests/smoke/controls_wave1_macos_smoke.sh`](tests/smoke/controls_wave1_macos_smoke.sh) 写入 `build-macos/smoke/controls_wave1/`。
- [`examples/rtl_transform/rtl_transform.n`](examples/rtl_transform/rtl_transform.n)：LTR/RTL 切换、逻辑 inset/padding、row/grid 镜像、start/end 文本对齐、translate/scale/rotate、变换后命中和显式 transition；真实 macOS Aqua/Metal 截图与键盘/点击证据在 [`docs/screenshots/readme/native-rtl-transform.png`](docs/screenshots/readme/native-rtl-transform.png) 及同目录交互态，smoke 日志/controls/BMP stats 在 `build-macos/smoke/rtl_transform/`。
- [`examples/layout_primitives/layout_primitives.n`](examples/layout_primitives/layout_primitives.n)：sibling z-index、四边 sticky、横向/双轴滚动、Native 横纵 scrollbar 和 CoreText baseline 的 native 示例；[真实 macOS 窗口截图](docs/screenshots/readme/native-layout-maturity.png)，smoke 日志/controls/关键截图在 [`docs/evidence/layout-maturity/`](docs/evidence/layout-maturity/)。
- [`examples/scroll_interaction/scroll_interaction.n`](examples/scroll_interaction/scroll_interaction.n)：Native 自定义 track/thumb 拖动与页进、inner→outer→root 键盘滚动、输入/select/tree 保留自身按键语义；[真实 macOS Aqua 窗口截图](docs/screenshots/readme/native-scroll-interaction.png)，日志、controls 与 PNG/BMP stats 写入 `build-macos/smoke/scroll_interaction/`。
- [`examples/svg/svg.n`](examples/svg/svg.n)：受限 SVG 子集、viewBox meet、uniform transform、opacity 和真实 CoreGraphics 光栅；`--dump` 输出 canonical geometry，`--snapshot` 输出 PNG，真实 Aqua 截图由 [`tests/smoke/svg_macos_smoke.sh`](tests/smoke/svg_macos_smoke.sh) 生成。
- [`examples/rich_text/rich_text.n`](examples/rich_text/rich_text.n)：bold/italic/size/theme token/literal color 的值语义 runs；共享视图在 [`rich_text_core.n`](examples/rich_text/rich_text_core.n)，native 入口为 [`native.n`](examples/rich_text/native.n)，[真实 macOS 窗口截图](docs/screenshots/readme/native-rich-text.png)。
- [`examples/rich_editor/rich_editor.n`](examples/rich_editor/rich_editor.n)：受控 styled runs、caret/selection、跨 run 编辑和 bold/italic/color/size 工具栏；共享视图在 [`rich_editor_core.n`](examples/rich_editor/rich_editor_core.n)，native 入口为 [`native.n`](examples/rich_editor/native.n)，[真实 macOS 窗口截图](docs/screenshots/readme/native-rich-editor.png)。
- [`examples/markdown/markdown.n`](examples/markdown/markdown.n)：安全 Markdown 显示子集、nested lists/quotes、fenced code、raw HTML 转义、危险 link scheme fail-closed；共享 fixture 在 [`markdown_core.n`](examples/markdown/markdown_core.n)，native 入口为 [`native.n`](examples/markdown/native.n)，[真实 macOS 窗口截图](docs/screenshots/readme/native-markdown.png)，证据在 [`docs/evidence/markdown/`](docs/evidence/markdown/)。
- [`examples/color_emoji/color_emoji.n`](examples/color_emoji/color_emoji.n)：简单 emoji、ZWJ family、surrounding text、wrapping 和 missing-glyph fallback，并输出 `native.color_emoji_state/font/font_path`；[真实 macOS Aqua 颜色 emoji 截图](docs/screenshots/readme/native-color-emoji.png)，Linux Xvfb 证据 [linux-color-emoji.png](docs/screenshots/linux/linux-color-emoji.png)。
- [`examples/color_emoji_windows/color_emoji_windows.n`](examples/color_emoji_windows/color_emoji_windows.n)：Windows 本机 DirectWrite/D2D color-glyph 离屏 DIB 示例；[真实 Windows 11 颜色 emoji 截图](docs/screenshots/windows/native-color-emoji-windows.png) 与 `tests/smoke/color_emoji_windows_smoke.ps1` 覆盖 simple/VS16/ZWJ/surrounding/wrapped/missing-glyph 像素。
- [`examples/overlays/overlays.n`](examples/overlays/overlays.n)：pinned layer、modal focus trap、edge flip/clamp popover、滚动跟随、clipped trigger、toast 队列/replace-oldest 和 hover pause；真实窗口截图由 [`tests/smoke/overlays_macos_smoke.sh`](tests/smoke/overlays_macos_smoke.sh) 生成。
- [`examples/tooltip/tooltip.n`](examples/tooltip/tooltip.n)：button/input tooltip、fully clipped row、viewport-edge flip/clamp 和键盘焦点；native 入口为 [`native.n`](examples/tooltip/native.n)，真实窗口截图由 [`tests/smoke/tooltip_macos_smoke.sh`](tests/smoke/tooltip_macos_smoke.sh) 生成。
- [`examples/visuals/visuals.n`](examples/visuals/visuals.n)：native 主题切换、动画和 PNG fixture；共享视图在 [`examples/visuals/view/view.n`](examples/visuals/view/view.n)，Web 入口为 [`examples/visuals/web/web.n`](examples/visuals/web/web.n)。
- [`examples/webview_bridge/webview_bridge.n`](examples/webview_bridge/webview_bridge.n)：WebView page ↔ native 双向消息。
- [`examples/desktop/desktop.n`](examples/desktop/desktop.n)：真实菜单栏/右键菜单、Open/Save/Message 对话框、通知按钮和 `CmdOrCtrl+Shift+K` 全局快捷键示例。
- [`examples/desktop_shell/desktop_shell.n`](examples/desktop_shell/desktop_shell.n)：托盘状态/动作、deep-link 日志、recent-document add/clear/query 和 start-at-login toggle，并对 unsupported host 显示 blocker。
- [`examples/desktop_lifecycle/desktop_lifecycle.n`](examples/desktop_lifecycle/desktop_lifecycle.n)：单实例 handoff、cold/running open-file/open-url、`.naxdoc` 编辑/Save/Save As/Close、dirty quit-cancel、relaunch 和真实 Dock menu；Aqua smoke 截图见 [`docs/screenshots/readme/native-desktop-lifecycle.png`](docs/screenshots/readme/native-desktop-lifecycle.png)。

## 平台支持

| 平台 | 原生窗口 / 渲染 | 输入法与无障碍 | Web / WebView 载体 | 已验证范围 |
| --- | --- | --- | --- | --- |
| **Linux x86_64** | 默认 GTK3 + `GtkGLArea`（X11/Wayland）；X11 + EGL/GLES2 回退；X11 + Cairo 回退；SVG native/GPU fail-closed placeholder | GTK `GtkIMContext` / XIM；真实 IBus/libpinyin；AT-SPI/ATK 语义树和 action；真实 Orca 46.1 读屏语音 | GTK3 + WebKitGTK 4.1；同一 Nax `std/http` Web 目标 | Ubuntu 24.04：Xvfb/X11、Weston 嵌套 Wayland、真实 IBus、AT-SPI；**Xvfb/Openbox 中真实 Orca + speech-dispatcher/espeak-ng 语音已捕获**，slider 标签+值、select Banana 朗读已通过，但 Space 激活/多选 toggle、隐藏 dialog、Popover ATK role、toast 朗读和 widgets ATK role/focus 仍未通过；精确 blocker 是 `native/atspi.c::role_for_name` 缺少 dialog/menu/menuitem/alert 映射且解析忽略 `liveRegion`，真实 Linux/Orca 复测交给 NaxUI Bot，详见 [`docs/a11y-audit.md`](docs/a11y-audit.md)；没有硬件 Wayland/GPU 证据，也没有 Linux native SVG 光栅证据；native color emoji 已通过 Xvfb + 本地 Noto Color Emoji 的 `state=color`、截图和黄色像素/连通域检查，空 fontconfig 显式 `monochrome`；该 font 版本的 ZWJ family 仍是灰度占位 |
| **Windows x86_64** | Win32 + D3D11/DXGI flip-model；文本优先 DirectWrite/D2D color-glyph 到 DIB，失败回退 GDI；SVG native fail-closed placeholder | IMM32 preedit/commit；MSAA `IAccessible` 回退/兼容路径，以及真实 UIAutomationCore fragment provider | Win32 + WebView2；Windows Edge Web E2E | Windows 11 `10.0.26300` 本机 DirectWrite/D2D 760×600 像素 smoke、Console Session 1 真实窗口、UIA probe/event 客户端、WebView2；CI 覆盖构建、无桌面 DirectWrite/D2D 像素 smoke 和静态 marker，不声称 Windows native SVG 光栅、D3D11 GUI 文本或穷尽字体矩阵 |
| **macOS arm64** | Cocoa + Metal present；普通文本 CoreText 逐字形 R8 glyph atlas + textured quads；color glyph run 独立 RGBA Metal texture path；CoreGraphics 非文字图元和 SVG `CGPath` 光栅与强制回退 | `NSTextInputClient` IME；最小 `NSAccessibilityElement` 桥接；radio/switch/slider/combobox/outline/accordion/radiogroup/spinbutton/rating 角色与状态；`NSTrackingArea` hover/tooltip；2026-12-09 真实 VoiceOver 10 对 overlays 完成复测：关闭 modal/popover/toast 从公开 AX 剪枝，popover 面板暴露 dialog role/label 与 expanded state、键盘 Enter 后首项焦点且 Escape 回焦，toast live-region 两个 episode 各朗读一次 `Draft saved`；counter/form/widgets 控件级复测同日通过，边界见 [`docs/a11y-audit.md`](docs/a11y-audit.md) | Cocoa + WKWebView；同一 Web 目标 | macOS 26.3 arm64 真实 Aqua 窗口、Metal atlas 文本、CoreText styled rich-text runs 与 mixed-size wrapping、安全 Markdown 显示子集（nested lists/quotes、fenced code、escaped raw HTML/XSS、display-only links）、SVG CoreGraphics 光栅/裁剪/几何、简单/ZWJ color emoji 截图与像素验证、表单控件拖动/弹层/树键盘、控件广度 wave 1 点击/键盘/hover/焦点/边界、overlay focus、popover edge flip/clamp、滚动跟随、queue/replace-oldest、hover pause、tooltip hover/focus/clamp/dismissal、WKWebView、截图和输入；2026-12-09 Aqua/VoiceOver 审计通过 counter/form widgets/widgets/overlays 控件级 exposure、焦点顺序、Space 激活、dialog/popover role/state/focus 和 toast announcement；Safari/Web VoiceOver 未覆盖；CI 覆盖构建、SVG Mach-O/CoreGraphics 符号、atlas 像素/装箱自测、color emoji 协议/PNG 自测、上传字节基准、确定性协议、headless 快照和 WebKit 链接 |
| **Web（浏览器 / mobile PWA）** | 不适用，使用服务端 HTML、受限解析结果生成的 semantic Markdown HTML、inline `<svg>` 和语义 rich-text spans；mobile PWA 使用 DOM/HTML 序列化；emoji 走浏览器普通文本/字体路径 | 真实 `<input type=radio>`、`role=switch`、`<input type=range>`、`<select>`、`role=tree`、accordion `<button>`/`aria-expanded`/`region`、breadcrumb `nav`/`aria-current`、`role=radiogroup/radio`、`role=spinbutton`、`role=slider`、`role=status`、`role=img`、Markdown `<article>/<h1>`–`<h6>`/`<p>`/`<blockquote>`/`<ul>/<ol>/<li>`/`<pre><code>`/`<strong>/<em>`、rich-text semantic spans、modal `role=dialog`/`aria-modal`、popover trigger `aria-haspopup=dialog`/`aria-expanded`/`aria-controls`、panel `role=dialog`、toast `role=status`/`aria-live=polite`/`aria-atomic`、tooltip `role`/`aria-describedby` 与 SVG `role=img`；Playwright 仅做 DOM/ARIA 与键盘检查，没有读屏器端到端审计 | Nax `std/http`；独立会话、CSRF、Secure Cookie、PBKDF2 认证、磁盘持久化；manifest + cache-free worker | Linux CI Playwright Chromium/Firefox/WebKit + HTTPS；Markdown semantic HTML/escaped XSS/危险 scheme fail-closed 12/12、SVG aspect/intrinsic/clipping/rejection、rich-text spans/visual wrapping、emoji DOM/UTF-8/ZWJ/fallback、表单控件语义/键盘、控件广度 wave 1 语义/键盘/边界/reduced-motion、overlay 焦点/ARIA/dismissal、popover 边缘 flip/clamp/Enter/Space 打开首项焦点/Escape 回焦、页面/容器滚动跟随、toast queue/hover pause、tooltip hover/focus/clamp/dismissal、390×844 三引擎真实触控 tap、Chromium 触控拖动/safe-area 注入、PWA 路由和认证后 CSRF E2E；本机真实 Chrome/Edge/Firefox/Safari 渲染证据，但 Playwright WebKit 不等同真实 Safari，也没有 Safari/Web VoiceOver 实测 |
| **iOS / Android 原生** | **blocked**：pinned Nax 无 iOS/Android target、runtime、linker 或平台 UI/输入后端 | 不适用 | 不适用；只有浏览器 Web/PWA | `tests/smoke/mobile_native_blocker.sh` 真实验证 `Invalid target`、OS allowlist 和缺失 sysroot；没有原生 App、商店包或 mobile GPU 声明 |

**证据说明**

- Linux 的 native、WebView、真实 IBus/libpinyin、AT-SPI 和 Weston 嵌套 Wayland 验证发生在 Ubuntu 24.04 容器或主机；硬件 DRM/GPU 只看到 `bochs-drm`、无 `renderD*`、无 seat，EGL renderer 为 `llvmpipe`，因此不能把软件渲染结果当作硬件 GPU 证据。
- Windows 的 D3D11、IMM32、MSAA、UIAutomationCore、UIA 事件和 WebView2 结果来自 Windows 11 的真实 Console Session 1。CI 运行在无桌面 service session，`native_uia_probe.ps1`、`native_uia_events.ps1` 和 NVDA 脚本不在 CI 中运行。
- macOS 的 Metal first-frame、atlas 文本渲染、color emoji 像素、点击、IME、resize、Cocoa accessibility、WKWebView 双向消息和截图来自匹配的 macOS 26.3 arm64 主机；2026-12-09 的 VoiceOver 证据覆盖 `counter`/`form widgets`/`widgets`/`overlays` 已执行路径，overlay 场景有 8 张 1640×1864 VoiceOver 截图、last-phrase 语音日志、关闭 AX 剪枝和两次独立 toast episode 的 `Draft saved` 朗读；AX tree dump 只作辅助证据，不能替代语音日志，Safari/Web VoiceOver 未录制。`macos.yml` 运行 atlas/color emoji 自测、基准和协议检查，但不声称做过 GUI 或 VoiceOver 运行时验证。
- Web 的 Playwright WebKit 证明 WebKit 引擎行为，不等同于真实 Safari；Safari 证据要求当前用户的 Aqua 会话和 Remote Automation。
- Web 后端本身是明文 `std/http`。HTTPS 由 [`scripts/web-tls-terminate.mjs`](scripts/web-tls-terminate.mjs) 在前端终止；测试使用自签名证书，生产必须配置 CA 签发的证书。

## 构建与运行

### 固定 Nax 工具链

所有命令默认在 checkout 根目录执行。Linux/macOS 使用：

```bash
./scripts/bootstrap-nax.sh
.toolchain/nax-src/build/nax --version
```

脚本固定 Nax 为 `weekly.2026.50`（commit `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`），校验 tarball SHA-256 后才解压和构建。该版本已包含 GC bitmap 对齐和 Linux amd64 栈帧修复，bootstrap 不再应用下游补丁。Linux x86_64 和 macOS arm64 使用同一套 bootstrap 脚本的不同工具链分支；其他宿主会明确报错。`NAX_TOOLCHAIN_DIR` 可以改变缓存位置，`NAX_ROOT`/`NAX_BIN` 可以指向已有编译器。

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
./visuals --snapshot ./native-visuals-light.png --theme light --time 1350
./visuals --snapshot ./native-visuals-dark.png --theme dark --time 1350
```

Showcase 原生窗口与离屏截图：

```bash
./scripts/build-native.sh examples/showcase/showcase.n ./showcase
./showcase
./showcase --snapshot ./naxui-showcase.png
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
./build-macos/visuals --snapshot ./native-visuals-light.png --theme light --time 1350
./build-macos/visuals --snapshot ./native-visuals-dark.png --theme dark --time 1350
```

Showcase 原生窗口与离屏截图：

```bash
./scripts/build-native-macos.sh examples/showcase/showcase.n build-macos/showcase
./build-macos/showcase
./build-macos/showcase --snapshot ./naxui-showcase.png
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

生产应用应调用 `web.serve_auth_sessions_secure(make_view, 8080, "App", data_dir)`，只让上游端口监听 `127.0.0.1`，再在前端终止 TLS：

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
navigation validation 已接通，但没有本轮新增的真实 GUI parity 声明；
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
`doctor`、`test`、`version` 和 `help`。CLI 不替代 Nax 编译器，也不修改
`nax build` / `nax test` 的语义；它负责在项目根发现配置、准备 local
dependency、调用现有平台构建脚本，并给出稳定、可断言的结果。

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

### 命令与默认值

| 命令 | 用途 | 默认行为 |
| --- | --- | --- |
| `naxui-cli init <dir>` | 从模板创建可构建项目 | `counter`；包名取目录名；写入指向 NaxUI checkout 的 local dependency |
| `naxui-cli dev` | 构建并运行原生应用 | **只构建并运行一次（`--once`）**；`--watch` 必须显式指定 |
| `naxui-cli doctor` | 检查宿主、编译器、NaxUI dependency、构建目录和平台依赖 | 文本逐项 PASS/WARN/FAIL；`--json` 输出稳定字段 |
| `naxui-cli test` | 发现并运行项目测试 | 发现 `tests.n` 和 `tests/**/*.n`；在 NaxUI checkout 根默认跑现有全套平台测试 |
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
包含 `ok`、`mode`、`summary`、`tests[]`、`blockers[]`。

在 NaxUI checkout 根运行且未使用 `--filter` 时，CLI 调用现有
`scripts/test-nax.sh`（Linux）、`scripts/test-nax-macos.sh`（macOS）或
`scripts/test-nax.ps1`（Windows），不会另起一套漏测的 runner。

### 证据与平台边界

新增 smoke 在临时 mktemp 工作区运行 init 三个模板、doctor、test、负例、
native `dev --build-only`、`--snapshot` 和 `--watch`：

```bash
./tests/cli/naxui_cli_smoke.sh --quick
./tests/cli/naxui_cli_smoke.sh --full
```

日志和截图证据写入 `test-results/cli/<run-id>/`，CI 上传为
`linux-cli-evidence`、`macos-cli-evidence`、`windows-cli-evidence`。
Linux CI 在 Xvfb 可达时运行 full smoke；macOS CI 运行 quick smoke，本分支
开发者主机另外执行 full smoke 并验证真实 Aqua/Metal 窗口快照和 watch 重建。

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
| Nax 核心测试 | `./scripts/test-nax.sh`（macOS 用 `test-nax-macos.sh`，Windows 用 `test-nax.ps1`） | `tests/tests.n` **42/42**；`tests/rich_text/rich_text.n` **15/15**；`tests/markdown/markdown.n` **14/14**；`tests/rich_editor/rich_editor.n` **16/16**；`tests/alignment/alignment.n` **9/9**；`tests/layout_primitives/layout_primitives.n` **21/21**；`tests/web_layout_primitives/serializer/serializer.n` **2/2**；`tests/rtl_transform/rtl_transform.n` **13/13**；`tests/widgets/widgets.n` **26/26**；`tests/controls_wave1/controls_wave1.n` **9/9**；`tests/web_widgets/controls_wave1/controls_wave1.n` **4/4**；`tests/overlays/overlays.n` **19/19**；`tests/tooltip/tooltip.n` **10/10**；`tests/visuals/visuals.n` **9/9**；`tests/accessibility_labels/accessibility_labels.n` **1/1**；`tests/desktop/desktop.n` **4/4**；`tests/multiwindow/multiwindow.n` **7/7**；`tests/desktop_shell/desktop_shell.n` **7/7**；`tests/desktop_lifecycle/desktop_lifecycle.n` **14/14**；`tests/svg/svg.n` **17/17**（共 259/259） |
| 开发者 CLI smoke | `./tests/cli/naxui_cli_smoke.sh --quick` 或 `--full` | quick：三个模板 init/doctor/test 发现与 fail-closed 负例；full 另含真实 native 构建、三模板 PNG snapshot、失败测试和 watch 重建/清理；evidence 在 `test-results/cli/` |
| macOS desktop services smoke | `./tests/smoke/macos_desktop_smoke.sh` | Aqua 真实 NSMenu/右键 popup、NSOpenPanel/NSSavePanel/NSAlert、Carbon hotkey 注册/注销、callback/repaint、截图与关闭 |
| Web HTTP/滚动 smoke | `./tests/smoke/web_smoke.sh` | 真实 Nax HTTP server；同一 Cookie jar 的滚动状态 |
| Web 浏览器 E2E | `./scripts/test-web-e2e.sh` | Playwright Chromium/Firefox/WebKit；本轮完整运行 **222 个用例：220 通过、2 个 Chromium-only 用例按引擎跳过**，其中 `tests/web/e2e/markdown.spec.js` **12/12**、`tests/web/e2e/overlays.spec.js` **24/24**、`tests/web/e2e/layout-primitives.spec.js` **39/39**、`tests/web/e2e/rtl-transform.spec.js` **15/15**、`tests/web/e2e/svg.spec.js` **6/6**、`tests/web/e2e/rich-text.spec.js` **6/6**、`tests/web/e2e/rich-editor.spec.js` **12/12**、`tests/web/e2e/emoji.spec.js` **9/9**；安全、会话、移动视口、Markdown semantic HTML/escaped XSS/危险 scheme fail-closed、普通/可搜索/多选表单控件、radio roving focus、RTL 主轴/start-end 逻辑边/文本方向/transform 命中/transition 终态和 reduced-motion、popover 键盘首项焦点/边缘 flip/clamp、页面/容器滚动跟随、toast queue/hover pause、overlay、z-index/四边 sticky/横向与双轴滚动、SVG、rich-text semantic spans/visual wrapping、rich-editor typed text/跨 run 选择和样式、emoji 和 tooltip hover/focus/clamp/dismissal |
| macOS layout maturity smoke | `NAXUI_SMOKE_BIN=build-macos/layout_maturity_smoke ./tests/smoke/layout_maturity_macos_smoke.sh` | Aqua/Metal 真实窗口中的 z 重叠命中、四边 sticky、横纵 scrollbar 颜色/hover/拖动/页进、横纵 wheel 和键盘路由；生成 README 截图与 `docs/evidence/layout-maturity/` |
| HTTPS E2E | `./scripts/test-web-https.sh` | 自签名证书 + curl + Chromium |
| Native Linux smoke | `./tests/smoke/native_smoke.sh` | Xvfb + Mesa llvmpipe；resize/expose 非空 framebuffer |
| Native Linux color emoji | `./tests/smoke/color_emoji_linux_smoke.sh` | Xvfb + Mesa llvmpipe + 本地解包 Noto Color Emoji：`state=color`、GTK3/GL 760×600、`saturated=9050`、`yellow=1294`、3 个黄色大组件；空 fontconfig 对照 `state=monochrome` |
| Native Linux IME/a11y | `./tests/smoke/real_ime_smoke.sh`、`./tests/smoke/atspi_smoke.sh`、`./scripts/audit-linux-orca-a11y.sh` | 真实 IBus/libpinyin；AT-SPI tree/value/action；真实 Orca 46.1 语音、speech-dispatcher 音频与截图；counter/form/overlay 仍有 Space/多选、隐藏 dialog/Popover、toast 失败，widgets 边界失败；2026-12-09 代码核对记录的精确 blocker 是 `native/atspi.c::role_for_name` 缺少 dialog/menu/menuitem/alert 映射且解析忽略 `liveRegion`，真实 Linux 复测交给 NaxUI Bot/Linux host |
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

### CI workflow

| Workflow | Runner | 覆盖内容 |
| --- | --- | --- |
| [`linux.yml`](.github/workflows/linux.yml) | `ubuntu-24.04` | C shim 语法检查、Nax 测试（含 SVG 17/17、rich text 15/15、markdown 13/13、rich editor 16/16、core emoji cluster 用例）、开发者 CLI full smoke（含 Xvfb 下的 init/doctor/test/build/snapshot/watch）并上传 `test-results/cli/`、POSIX updater 测试并上传 `test-results/updater/`、native/portable/GPU/Web/WebView/headless 和 desktop/desktop_shell/multiwindow/rich-editor/markdown example 构建、SVG unsupported placeholder marker、desktop ELF/blocker marker、desktop_shell 精确 fail-closed marker、multiwindow ELF/GTK fail-closed marker、rich-editor ELF 与 textbox/multiline 共享语义 marker、Markdown ELF 与 shared safe-subset/`linux-gtk3` marker、headless 与 GPU 快照、Web HTTP、Xvfb native、Linux native color emoji（Noto Color Emoji + 像素/连通域检查，并上传截图/session）、WebView、GTK IME/a11y、真实 IBus/libpinyin、AT-SPI、Weston Wayland、tar.gz 打包、deb/rpm 内容校验与安装/Xvfb smoke |
| [`macos.yml`](.github/workflows/macos.yml) | `macos-latest`（arm64） | Nax 测试（含 SVG 17/17、rich text 15/15、markdown 13/13、rich editor 16/16、core emoji cluster 用例）、开发者 CLI quick smoke 并上传 `test-results/cli/`、POSIX updater 测试并上传 `test-results/updater/`、Objective-C 语法、macOS native/portable/headless/Web/WebView/desktop/desktop_shell/multiwindow/SVG/rich-text/rich-editor/markdown/color emoji example 构建、SVG Mach-O/`NAXSVG`/CoreGraphics `CGPath`/clip/fill/stroke 符号、desktop 与 desktop_shell Mach-O 和 NSMenu/NSOpenPanel/NSAlert/Carbon/UserNotifications/NSStatusItem/`application:openURLs:`/NSDocumentController/SMAppService/ServiceManagement marker、multiwindow Mach-O/test-control marker、rich-editor Mach-O 与 textbox/multiline/a11y marker、Markdown Mach-O 与 shared safe-subset/control-driver marker、ad-hoc tar.gz 打包测试、app/DMG 构建与挂载/URL scheme/strict codesign/fail-closed 测试、WKWebView Mach-O 与 WebKit 链接、确定性 IME/a11y/Metal/color emoji 协议和 800×160 PNG、headless 快照、Web HTTP；不运行 Aqua SVG/rich-text/rich-editor/markdown/color-emoji/desktop-shell smoke |
| [`windows.yml`](.github/workflows/windows.yml) | `windows-latest` | MSYS2 UCRT64 + Zig + Node、开发者 CLI PowerShell smoke（init/doctor/test/native PE 构建，上传 `test-results/cli/`；不声称交互式 GUI/snapshot/watch）、Nax 测试（含 SVG 17/17、rich text 15/15、markdown 13/13、rich editor 16/16、core emoji cluster 用例）、native/desktop/desktop_shell/multiwindow/rich-editor/markdown/color-emoji 构建、SVG unsupported placeholder marker、desktop PE/菜单/对话框/hotkey marker、desktop_shell `Shell_NotifyIconW` 与精确 deep-link/recent/login blocker marker、multiwindow PE/D3D11/GDI marker、rich_editor.exe PE 与共享 textbox/multiline marker、markdown.exe PE 与 shared safe-subset/`windows-win32-gdi` marker、DirectWrite/D2D color-emoji 像素 smoke 与 PE marker、signtool 自签测试、NSIS 安装器构建、静默安装/hash/版本/native smoke/卸载、无桌面快照、Web HTTP、已安装 Edge E2E（含 `web_svg.exe`、`rich_text.exe`、`rich_editor.exe`、`markdown.exe` 与 `web_color_emoji.exe` spec）、WebView2 构建与 unverified-runtime probe、PE/后端/静态 marker 校验 |
| [`web.yml`](.github/workflows/web.yml) | `ubuntu-24.04` | Node 22、pinned Playwright、Web HTTP smoke、Chromium/Firefox/WebKit E2E（含 Markdown 12/12 semantic HTML/escaped XSS/危险 scheme fail-closed、SVG 6/6、rich-text 6/6、rich-editor 12/12、emoji 9/9、overlay 焦点/ARIA/dismissal 和 tooltip hover/focus/clamp/dismissal）、HTTPS 终止与 curl/Chromium E2E、artifact 上传 |

`.github/workflows/release.yml` 由 `workflow_dispatch` 或 `v*` tag 触发，在 Ubuntu/macOS/Windows 上构建原有 tar.gz/zip，并新增 DMG、deb/rpm 和 NSIS 安装器；汇总 job 重新下载全部 artifacts，校验 native 归档、deb/rpm 元数据、DMG trailer、app/PE 布局，生成并验证 unsigned 或可选 Ed25519 签名的更新清单。它不是普通 PR 的阻断项，也不会自动创建 GitHub Release。

**CI 不等于 GUI 运行时证据。** macOS CI 不打开 Aqua 窗口、不执行 LaunchServices URL delivery、tray 菜单选择、recent-document store 或 start-at-login toggle，也不执行 WKWebView JS 或 VoiceOver；Windows CI 不运行交互式 D3D11/UIA/NVDA、Win32 菜单/对话框/hotkey 或 `Shell_NotifyIconW` 托盘；Linux CI 不打开 GTK desktop dialog/tray，也不写 XDG autostart/recent store，且没有硬件 Wayland/GPU；Web CI 的 WebKit 是 Playwright WebKit，不是 Safari。上述运行时证据来自对应 bring-up 文档记录的真实主机。

**当前状态：** 本分支基于 `origin/main` 的 `aff5ee5`（`aff5ee5b330acfca269ed7e37abbb0507e889045`）；上方徽章和 [Actions](https://github.com/wzzc-dev/NaxUI/actions) 显示实时结果。

## 无障碍与已知限制

### 无障碍能力

| 平台 | 已实现 | 已验证边界 |
| --- | --- | --- |
| **Linux** | Native 将 role/label/hint/checked/expanded/selected/range/focused 语义树 JSON 发布到 X11 `_NAXUI_A11Y`；`native/atspi.c` 桥接 GTK/ATK，并发布 `ATK_STATE_FOCUSED` 与焦点变化事件 | AT-SPI 读取 frame/panel/status/entry/button 的 name、value、role，并解析表单控件的 checked/expanded/selected/range/focused 字段、调用 `click` action；真实 Orca 46.1 + speech-dispatcher 在 Xvfb/Openbox 中端到端捕获语音，slider 标签+值和 select Banana 朗读已通过，但 Space/多选 toggle、隐藏 dialog、Popover ATK role、toast 朗读仍未通过，widgets 的 ATK role/focus 失败；Wayland 会话下的 AT-SPI 仍未验证 |
| **Windows** | MSAA `IAccessible`，以及真实 UIAutomationCore fragment provider：ControlType/Name/Value/BoundingRectangle、InvokePattern、ValuePattern、TextPattern/ITextRangeProvider、TogglePattern、RangeValuePattern、表单控件 role/state 和 Invoke/Text/Selection/Structure/Name/Value/Toggle/Range 事件 | 真实 UIA probe 和事件客户端在 Session 1 通过；TextPattern 只有 document/character/line 和单选区，没有 word/paragraph、多选区或完整 AutomationPeer |
| **macOS** | Cocoa public AX 桥接：`NaxA11yElement` + 真实 Nax bounds/frame、label 优先 Nax label、缺失时回退可见文本；button/textbox/textarea/checkbox/radio/radiogroup/switch/slider/combobox/menu/menuitem/tablist/tab/table/row/cell/list/listitem/tree/treeitem/heading/alert/status/img 等角色，checked/selected/expanded/enabled/min/max/value 状态，以及 layout/focus/value 通知和 Space 激活非编辑控件 | 2026-12-09 真实 Aqua + VoiceOver 10 对 `native_counter`、`form_widgets`、`widgets` 完成控件级复测：public AX 从 `AXWindow` 可递归到控件，真实语音读到 `−1 button`、`你的名字 text field`、`Alpha 已选择 radio button...`、`45% Volume slider`、`Banana Fruit combo box`、`Root ... row`、`Overview/Details radio button` 等；public focused element、roving focus 和 Space/Enter 状态断言通过，不再只有 container group。同日独立 overlay 复测通过：关闭 modal/popover/toast 从公开 AX 剪枝，popover 面板暴露 dialog role/label 与 expanded state、键盘首项焦点和 Escape 回焦，toast live-region 两个 episode 各朗读一次 `Draft saved`。2026-12-08 的 public AX/VoiceOver FAIL 作为修复前基线保留；segmented、Safari+VoiceOver、其他 macOS/VoiceOver 版本仍未覆盖，见 [`docs/a11y-audit.md`](docs/a11y-audit.md) 与 [`docs/evidence/macos-voiceover/2026-12-09/`](docs/evidence/macos-voiceover/2026-12-09/) |
| **Web** | `aria-label`、`aria-description`、`role`、`aria-checked`、`aria-expanded`、`aria-selected`、`aria-valuemin/max/now`、modal `role=dialog`/`aria-modal`、popover trigger `aria-haspopup=dialog`/`aria-expanded`/`aria-controls`、panel `role=dialog`、toast `role=status`/`aria-live=polite`/`aria-atomic`、`:focus-visible` 焦点样式 | Playwright 检查 DOM 属性、角色、select/radio/switch/slider/tree 键盘行为、popover Enter/Space 打开后首项焦点和 Escape 回焦；没有 NVDA/VoiceOver 实机读屏审计，Playwright WebKit 不等同真实 Safari |

### 已知限制（必须明确）

| 限制 | 当前事实 |
| --- | --- |
| **NVDA 验证范围有限（Windows 11 Session 1）** | NVDA 2026.3 在 Windows 11 Console Session 1 无人值守测试通过 9/9：窗口标题、文本框 name/blank/value、三个按钮名、复选框 `已选中` 和进度条 role/value；`tests/smoke/nvda_sr_e2e.ps1` 退出 0。仅此 Windows 11 Session 1/NVDA 2026.3 组合已验证；macOS 26.3 + VoiceOver 10 的 2026-12-09 复测在 counter/form widgets/widgets/overlays 上通过控件级 name/role/value/state、Space/focus、关闭剪枝、dialog/popover role/expanded 和两次独立 toast episode 各一次 `Draft saved` 朗读；segmented、Safari/Web 和其他版本仍未覆盖；Orca/Linux 已在 Xvfb 模拟 seat 做端到端审计但仍有 Space/多选、隐藏 dialog/Popover、toast 和 widgets 边界失败，精确 blocker 是 `native/atspi.c::role_for_name` 缺少 dialog/menu/menuitem/alert 映射且解析忽略 `liveRegion`，真实 Linux 复测交给 NaxUI Bot，其他 locale/读屏器仍未覆盖。Web 仍只有 DOM/ARIA 级检查，没有 NVDA/VoiceOver 实机审计。Windows runbook 见 [`docs/windows-bringup.md`](docs/windows-bringup.md) §6.4；macOS VoiceOver 审计见 [`docs/a11y-audit.md`](docs/a11y-audit.md) 与 [`docs/macos-bringup.md`](docs/macos-bringup.md)；Linux Orca 审计见 [`docs/a11y-audit.md`](docs/a11y-audit.md)，Linux bring-up 见 [`docs/linux-bringup.md`](docs/linux-bringup.md)。 |
| **CI 主机没有可靠的硬件 Wayland/GPU** | 主机 `/dev/dri/card0` 是 `bochs-drm`，没有 `renderD*`、没有 seat，EGL renderer 为 `llvmpipe`；Wayland smoke 使用 Weston 13 的 X11 backend 和 pixman 软件渲染。硬件 DRM/GPU compositor、桌面 Wayland session 和多显示器/输入设备没有证据。 |
| **构建 Mac 没有 Developer ID 签名/公证，只有 ad-hoc** | 当前 macOS 打包默认执行 ad-hoc `codesign`，`BUILD_INFO` 明确写 `ad-hoc (not notarized)`；没有可用的 Developer ID 和公证凭据，ad-hoc 签名不证明发布者身份，也不是 Apple 公证。配置对应 secrets 后 release workflow 才能执行真实签名/公证。 |
| **Web TLS 测试使用自签名证书** | `scripts/test-web-https.sh` 用 `openssl` 生成 `127.0.0.1` 自签名证书，只验证 TLS termination 接线、Secure Cookie 和浏览器行为；不能证明公共 CA 信任、证书透明度、主域名部署或生产证书轮换。生产必须使用 CA 签发的证书。 |
| **Web 持久化是单进程** | 认证入口把用户和会话原子写入 `users.tsv`、`sessions.tsv`，目录 `0700`、文件 `0600`（POSIX）；没有跨进程文件锁、共享存储协议或分布式会话协调，不能把同一数据目录同时给多个进程。Windows 没有等价的 ACL 实现。默认 `serve_sessions` 仍是单进程内存会话表。 |
| **Fcitx 路径未验证** | Linux 的真实输入法证据只覆盖 IBus/libpinyin；Fcitx/Fcitx5 未验证，物理 seat、桌面 Wayland session 和无人值守 IME 矩阵也未验证。 |
| **只有 macOS Metal 窗口文本是真实 glyph atlas；Windows DirectWrite/D2D color glyph 写入 DIB 后整帧上传** | macOS Cocoa + Metal 路径把普通 CoreText 字形光栅到 alpha-only R8 atlas，再以 textured quads 绘制；CoreText color glyph run 单独光栅化为 premultiplied RGBA `MTLTexture` 并用 color pipeline/scissor batches 绘制。R8 atlas 不存颜色，也不应被描述为 color-capable。Linux GTK/GL 仍是 Pango per-string RGBA 纹理，但已接入 fontconfig 彩色字体探测/选择，并由真实 Xvfb + Noto Color Emoji 证明简单 emoji 保留颜色；无彩色字体或 probe 失败时分别显式 `monochrome`/`fallback`。Windows 文本走 DirectWrite/D2D color-glyph 写入 32bpp DIB，GDI 是失败回退，D3D11 仍上传整帧 DIB，不是 GPU glyph atlas；离屏 GPU 仍由 Cairo 合成文字，macOS CoreGraphics/headless 回退仍是 CoreText 软件绘制。Windows DirectWrite 颜色证据只覆盖本机 smoke 场景，仍可能有字体/tofu/未来版本差异；Web 由浏览器字体决定。 |
| **表单控件的 native 交互不是 OS 原生控件** | radio/switch/slider/select/tree 都由 NaxUI 自己布局、绘制和命中；Native select 是紧凑按钮/搜索输入 + 绘制选项弹层，多选是绘制 checkbox 行，不是 macOS `NSPopUpButton`、Windows combo box 或 GTK `GtkComboBox`。macOS 和 Windows 支持 slider 连续拖动；Linux shim 只接点击和键盘 range 事件，不发送 drag 事件，因此不声称 Linux 连续拖动 parity。Tree 没有虚拟化、多选、typeahead 或拖放重排。 |
| **控件广度 wave 1 的 native 交互证据只在 macOS arm64** | `tests/smoke/controls_wave1_macos_smoke.sh` 在真实 Aqua/Metal 窗口验证 accordion 点击/键盘、breadcrumb 当前项、segmented roving/disabled skip、stepper 边界和 28×28 命中、rating hover/restore/键盘、avatar/badge/skeleton 不可聚焦、Cocoa a11y 角色/值和关闭生命周期；截图 `initial.png`、`after-accordion-click.png`、`after-accordion-keys.png`、`after-breadcrumb.png`、`after-segment.png`、`after-stepper.png`、`rating-before-hover.png`、`rating-hover.png`、`rating-restore.png`、`after-rating.png`、`after-skeleton-tab.png` 与 app log 在 `build-macos/smoke/controls_wave1/`。Windows/Linux 只运行共享 core、Web ARIA/HTML 和 CI 编译，不声称 GUI parity。 |
| **wave 1 展示控件是受限值语义** | avatar 只有 initials + 状态点，没有 bitmap/image/裁剪图片路径；breadcrumb Native 在窄宽度保留最后 N 项并显示 `...`，Web 用 flex + `text-overflow:ellipsis`，没有点击 `…` 的 overflow menu，分隔符固定为 ` / ` 主题化文本；skeleton 只有 line/circle/rect + 1.6 s pulse，无 shimmer 方向/渐变，reduced-motion 下静态；rating 只有整数星，无半星或拖动选择；badge count 只显示 `max_count+`。 |
| **富文本 runs 是 paragraph primitive，不是 editor** | 仅支持 bold、italic、foreground color、theme token 和 size 的 flat runs；没有 selection/caret、编辑，也不解析 Markdown/HTML（安全 Markdown 显示是独立的 `ui.markdown` 节点工厂）；没有 bidi overhaul、remote fonts、underline/link/background、per-run alignment 或 grapheme-cluster shaping。换行按 UTF-8 codepoint 贪心切分，combining mark/emoji ZWJ 可能被拆开。macOS arm64 有真实 Aqua/Metal 截图；Linux/Windows styled backend 代码已接通并由 CI 编译覆盖，但没有独立 rich GUI 截图；portable/无 styled hook 回退保留 bold/size/fg 但丢失 italic，并累计 `rich_text_style_loss_count()`。 |
| **安全 Markdown 是封闭显示子集，Native 链接不可激活** | 只支持 ATX 标题 1–6（0–3 前导空格、有内容时 `#` 后空格、可选闭合 `#`）、段落、`-`/`*`/`+` 无序列表、数字 `.`/`)` 有序列表与缩进嵌套、嵌套 `>` 引用、三反引号或 `~~~` fenced code、单反引号 inline code、`**`/`__` bold、`*`/`_` italic、`[label](dest)` 链接和 ASCII 标点反斜杠转义。只允许 `https://`、`http://`、非空 `mailto:`、`/`、`./`、`../`、`#`；`javascript:`/`data:`/`vbscript:`/`file:`/`//`/控制字符/未知或畸形 scheme fail-closed，unsafe 链接只保留 label。明确不支持 raw HTML、HTML entity 解码、tables、images、autolinks、reference links、task lists、setext headings、horizontal rules、CommonMark soft/hard line-break 语义（段落内换行按字面换行保留）、syntax highlighting、footnotes、math、arbitrary CSS/scripts、native 链接激活/导航和 grapheme-cluster 重构。macOS arm64 有真实 Aqua/Metal 截图（`docs/screenshots/readme/native-markdown.png`、`docs/evidence/markdown/`）；Linux/Windows 只有共享 core + CI 编译/static marker 证据，不声称 GUI parity 或链接运行；Web 三引擎 E2E 验证 semantic HTML/escaped XSS/URL 白名单，但 Playwright WebKit 不等同真实 Safari。 |
| **Overlay 的交互式 native 证据只在 macOS arm64** | `tests/smoke/overlays_macos_smoke.sh` 在真实 Aqua/Metal 窗口验证 layer paint、modal/popover 公开 AX role/state/关闭剪枝、键盘 Enter/Space 打开首项焦点与 Escape 回焦、toast live-region 单次公告、modal focus trap/restoration、Escape/backdrop、popover edge flip/clamp、滚动跟随、clipped trigger、toast queue/replace-oldest/hover pause/expiry 和 11 张截图；`tests/smoke/voiceover_macos_overlay_ax.sh` 另以真实 VoiceOver 语音日志验证两个独立 toast episode 各朗读一次 `Draft saved`；Linux/Windows CI 只运行共享核心测试和构建，不声称交互式 overlay GUI parity。 |
| **Tooltip 的交互式 native 证据只在 macOS arm64** | `tests/smoke/tooltip_macos_smoke.sh` 在真实 Aqua/Metal 窗口验证 hover 延时、leave/scroll/blur/pointer-down dismissal、clipped trigger、edge flip/clamp、键盘焦点和截图；Web 由 Playwright 三引擎验证；Windows/Linux 实现真实 mouse-move 事件路径但当前只提供编译/static 和共享 core 证据，不声称交互式 GUI parity。 |
| **SVG 是受限子集，native 光栅只在 macOS arm64** | 仅支持 `svg/g/rect/circle/line/polyline/polygon/path M/L/C/Q/Z`、viewBox、translate/positive-uniform-scale、fill/stroke/stroke-width/opacity；group opacity 是逐 shape alpha 近似，不是隔离组合成。Linux/Windows native、GPU 和 portable 明确返回 unsupported 并绘制 placeholder。没有 text、rounded rect、CSS、gradients/filters/masks/clipPath/patterns、images/`use`、animation、fonts、external fetch、nested svg 或 `preserveAspectRatio` 变体，也不能声称与浏览器 SVG 视觉等价。Web 由 Playwright 三引擎验证受限子集；native Aqua 证据是 `tests/smoke/svg_macos_smoke.sh` 和 `docs/screenshots/readme/native-svg.png`。 |
| **多窗口运行时证据只在 macOS arm64** | macOS 的 `tests/smoke/multiwindow_macos_smoke.sh` 打开两个真实 Cocoa 窗口并验证独立状态、事件路由、截图和 close-one/last-close；Windows 已实现每窗口 HWND/D3D11/GDI 且 CI 编译/static marker 通过，但当前没有交互式 Windows 运行证据；Linux 只有 id 0 GTK/X11，id > 0 明确 fail-closed；portable 全部 fail-closed。 |
| **桌面 shell 运行时证据只在 macOS arm64** | macOS 的 `tests/smoke/desktop_shell_macos_smoke.sh` 在真实 Aqua 会话验证 `NSStatusItem`/菜单、LaunchServices cold/running URL、`NSDocumentController` recent-document round-trip、`SMAppService` login-item toggle/cleanup、隐藏窗口重开和 tray Quit。Windows 托盘实现 `Shell_NotifyIconW` 但 CI 只有编译/PE/marker 证据；Windows 的 deep-link/recent/start-at-login 和 Linux/portable 的四个服务均明确 fail-closed。 |

### 其他未完成或范围外

- 布局已支持 aspect、absolute、sibling z-index、四边 sticky、横向/双轴滚动、按轴 wheel/键盘嵌套滚动链、Native 横纵自定义 scrollbar 和 row baseline，但还不是完整 CSS flex/grid：`z()` 只排序同一父节点的兄弟，不是完整 CSS stacking context（不处理祖先 context、3D/transform 或跨祖先层级）；sticky 只作用于直接滚动子节点，嵌套 sticky 和任意 overflow 祖先的 CSS sticky 未实现；baseline 只覆盖 row/row wrap，column/grid 不高仿 CSS baseline；Web 仍使用浏览器原生 overflow scrollbar，没有通用 CSS scrollbar、惯性/回弹或原生主题；Native scrollbar 的真实交互证据只在 macOS arm64 Aqua，Linux/Windows 仅覆盖共享代码/CI 编译，不声明 GUI parity；嵌套滚动不改变 `scroll_to`、滚动恢复和虚拟列表物化契约；虚拟列表按可见窗口物化，不是惰性节点树。
- 方向感知布局覆盖 LTR/RTL 最近祖先继承、start/end 逻辑边、row/row wrap/grid 主轴镜像、文本 start/end 对齐和同一几何上的命中/裁剪/焦点；它不是完整 Unicode BiDi 引擎，没有 bidi reordering、混合方向 run 的复杂 shaping 或完整 CSS `direction`/`unicode-bidi` 规则。受限 transform 只有 translate/centered scale/centered rotate，固定顺序且不改变布局占位；没有任意矩阵、skew、3D、独立 transform-origin、透视、祖先 transform context 或完整 stacking context。Transitions 只插值已存在的数值/颜色/token 和 transform，不动画布局尺寸；只有显式 `.transition()` 的节点参与。真实 RTL/transform/transition GUI 交互证据只在 macOS arm64 Aqua/Metal 与 Playwright 三引擎；Linux/Windows 只证明共享 core/CI 编译和 fail-closed identity 边界，不声称 GUI parity。
- 表单控件只实现常用单值/单选/受控多选语义：radio group 的 roving focus、select 搜索和多选已接通，但搜索只做大小写不敏感 substring、不提供异步/远程 options/fuzzy ranking 或逐 option disabled 多选；slider 只有整数步长，tree 只展开可见项且没有虚拟化/多选/拖放；这些控件也不提供平台原生主题渲染。
- 控件广度 wave 1 只实现上述常用值语义：avatar 没有图片路径，breadcrumbs 没有 overflow menu，skeleton 没有 shimmer/渐变 API，rating 没有半星/拖动；交互式 native 证据只在 macOS arm64 Aqua/Metal 捕获，Windows/Linux 仅共享 core/CI 编译和 Web ARIA 证据。
- 动画/主题/图片是 v1：动画只支持数值和颜色补间，可做 opacity、offset、背景/前景/边框颜色，不能动画布局尺寸，也没有完整 CSS timeline/keyframes 作者 API；主题是进程全局 `theme_t`，不会按 Web 会话保存；图片 fixture/测试只验证 PNG，JPEG 解码和资源 MIME 路径已接通但没有独立 fixture，也没有远程认证图片、图标系统或纹理图集。SVG 是独立受限渲染节点，不能当作通用 SVG DOM/CSS 或跨平台光栅；富文本是 paragraph runs，不是通用文本布局。Web 动画由浏览器 CSS keyframes 执行，Native 由现有 16 ms 事件/呈现循环重绘，两者不共享逐帧时钟。
- glyph atlas 目前只在 macOS Metal 窗口普通文本路径落地；color emoji 走独立 RGBA texture cache，不进入 R8 atlas。Linux native 仍走 Pango/Cairo per-string RGBA 纹理，并已加入 fontconfig 彩色字体探测/选择和 Xvfb 像素证据；Windows DirectWrite/D2D color-glyph 直接写入 DIB，不是 glyph atlas；离屏 GPU、macOS CoreGraphics/headless 回退和浏览器文本仍走各自的软件/平台路径。
- macOS Metal 的非文字图元（矩形、圆角、描边、线段）仍由 CoreGraphics 生成 RGBA 软件帧缓冲，Metal 只上传变化的背景纹理；文本本身已由 atlas glyph quads 绘制。Windows D3D11 路径是 DirectWrite/D2D 或 GDI 文本写入 DIB → 整帧 GPU 纹理上传 → flip-model present，尚无 GPU 文本或 glyph atlas。
- 桌面服务按 key/focused 窗口工作：macOS 的 `NSMenu`/右键菜单、`NSOpenPanel`/`NSSavePanel`/`NSAlert`、Carbon 全局快捷键和上述桌面 shell 服务，Windows 的 Win32 菜单/文件对话框/`RegisterHotKey` 与 `Shell_NotifyIconW` 托盘，以及 Linux GTK 文件/消息对话框和 X11 `XGrabKey` 已提供。macOS desktop shell 有真实 Aqua 运行时证据；Windows 托盘只有编译/PE/marker 证据；Windows 的 deep-link/recent/start-at-login 与 Linux 的四个 shell 服务明确 blocked，Linux GTK 菜单/通知 unsupported，Wayland 全局快捷键 blocked；Windows 通知 unsupported；macOS raw 非 bundle 二进制通知与 deep-link/recent/start-at-login fail-closed。热重载仍未实现；POSIX updater 已实现显式 check/stage/apply/rollback/status，但没有后台调度、Windows updater、delta、key 轮换/吊销或自动重启。已交付原生 tar.gz/zip、macOS `.app`/DMG、Linux deb/rpm 和 Windows per-user NSIS，未提供 MSI/MSIX/AppImage。
- Overlay 仍是 NaxUI 自绘层，不是 OS modal/panel：Native modal 没有 `NSModalPanel`/GTK dialog 窗口级 modality，Web 也没有使用原生 `<dialog>.showModal()`。Popover 已实现 viewport collision、flip、8 px clamp、显式 placement 和滚动跟随；toast stack 已实现默认上限 3、`REPLACE_OLDEST`/`QUEUE` 溢出策略、共享时钟和 hover 暂停。尚未实现按 key/level 的 toast 分组/合并，也没有跨窗口/跨会话队列协调；交互式 native 证据只在 macOS arm64 Aqua 捕获，2026-12-09 已通过公开 AX、键盘和真实 VoiceOver 覆盖 modal/popover/toast 边界，Windows/Linux 只证明编译/static 和共享 core，不声称 GUI parity。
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
| `.github/workflows/` | Linux、macOS、Windows、Web CI 和 release workflow |
| `DESIGN.md` | 节点树、即时模式、后端和版本策略的设计札记 |
| `package.json`、`playwright.config.js` | pinned Playwright Web E2E 测试配置 |
| `LICENSE` | MIT 许可证 |

## 贡献与许可

### 贡献

仓库当前没有 `CONTRIBUTING.md`、`CODE_OF_CONDUCT.md` 或 issue/PR 模板，因此本文不描述不存在的贡献流程；当前可用的协作入口是 GitHub Issues 和 Pull Requests。提交改动前，至少运行 `./scripts/test-nax.sh`（Windows 用 `scripts/test-nax.ps1`，macOS 用 `scripts/test-nax-macos.sh`）以及与改动相关的 smoke；完整验证由四个 CI workflow 执行。

### 许可证

NaxUI 使用 **MIT** 许可证，完整文本见 [LICENSE](LICENSE)。Copyright (c) 2026 ZC Wang。示例和文档中出现的第三方项目名称仅用于比较与致谢。
