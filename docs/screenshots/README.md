# NaxUI 截图与证据图库

> 本文档由 README 的「截图」章节下沉而来，README 只保留 4 张代表图与链接。
> 图片与文档路径相对本文件，已加 `../../` 前缀。

以下截图均来自仓库自身示例的真实构建与运行结果。`native-showcase.png` 与 `native-counter.png` 已切换到默认 Astryx dark tokens，并由 Linux x86_64 pinned toolchain 的 native `--snapshot` 入口生成；其余 Native 证据图仍来自对应平台的 Cocoa/CoreGraphics、Aqua/Linux Xvfb 或 Windows DirectWrite/D2D 路径，Web 图由 Playwright Chromium 访问真实 Nax `std/http` 服务捕获。macOS 真实窗口的 glyph-atlas 与颜色 emoji 证据另见 [`docs/macos-bringup.md`](../../docs/macos-bringup.md)；Linux 原生 color emoji 证据见 [`docs/linux-bringup.md`](../../docs/linux-bringup.md) 第 10 节；Windows 颜色 emoji 与文本路径证据见 [`docs/windows-bringup.md`](../../docs/windows-bringup.md) §16。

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
      <a href="../../docs/screenshots/readme/native-showcase.png"><img src="../../docs/screenshots/readme/native-showcase.png" alt="NaxUI Showcase 示例截图" width="100%"></a><br>
      <sub><a href="../../examples/showcase/showcase.n"><code>examples/showcase/showcase.n</code></a>：Astryx dark 默认主题、按钮/表单、grid/wrap/scroll 与 token/代码卡片。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-counter.png"><img src="../../docs/screenshots/readme/native-counter.png" alt="NaxUI Native Counter 示例截图" width="100%"></a><br>
      <sub><a href="../../examples/native_counter/native_counter.n"><code>examples/native_counter/native_counter.n</code></a>：默认 Astryx dark 下的原生计数器、复选框和单行/多行输入。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-counter.png"><img src="../../docs/screenshots/web/playwright-chromium-counter.png" alt="NaxUI Web Counter 示例截图" width="100%"></a><br>
      <sub><a href="../../examples/web_counter/web_counter.n"><code>examples/web_counter/web_counter.n</code></a>：服务端渲染的计数器与受控逐键输入。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-todo.png"><img src="../../docs/screenshots/web/playwright-chromium-todo.png" alt="NaxUI Todo 示例截图" width="100%"></a><br>
      <sub><a href="../../examples/todo/todo_core.n"><code>examples/todo/todo_core.n</code></a>：Web/Native 共用 model、视图和事件；入口为 <code>todo.n</code> 与 <code>native.n</code>。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-widgets.png"><img src="../../docs/screenshots/readme/native-widgets.png" alt="NaxUI Widgets 原生示例截图" width="100%"></a><br>
      <sub><a href="../../examples/widgets/widgets.n"><code>examples/widgets/widgets.n</code></a>：tabs、table 和 10,000 行虚拟列表的 native 窗口。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-widgets.png"><img src="../../docs/screenshots/web/playwright-chromium-widgets.png" alt="NaxUI Widgets Web 示例截图" width="100%"></a><br>
      <sub><a href="../../examples/widgets_web/widgets_web.n"><code>examples/widgets_web/widgets_web.n</code></a>：同一棵树的语义 tabs、真实 table 和滚动虚拟列表。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-overlays-stack.png"><img src="../../docs/screenshots/readme/native-overlays-stack.png" alt="NaxUI Overlays 原生 popover 与 toast stack 截图" width="100%"></a><br>
      <sub><a href="../../examples/overlays/overlays.n"><code>examples/overlays/overlays.n</code></a>：真实 macOS Aqua/Metal 窗口中的 pinned layer、collision popover 和 toast stack；由 <code>tests/smoke/overlays_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-overlays-stack.png"><img src="../../docs/screenshots/web/playwright-chromium-overlays-stack.png" alt="NaxUI Overlays Web popover 与 toast stack 截图" width="100%"></a><br>
      <sub><a href="../../tests/web_overlays/web_overlays.n"><code>tests/web_overlays/web_overlays.n</code></a>：Playwright Chromium 访问真实 Nax <code>std/http</code> 服务的 popover/toast 组合截图。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-overlays-modal.png"><img src="../../docs/screenshots/readme/native-overlays-modal.png" alt="NaxUI Modal 原生截图" width="100%"></a><br>
      <sub>modal backdrop、初始焦点、Tab 约束、Escape/backdrop dismissal 和关闭后焦点恢复均在真实窗口中验证。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-overlays-modal.png"><img src="../../docs/screenshots/web/playwright-chromium-overlays-modal.png" alt="NaxUI Modal Web 截图" width="100%"></a><br>
      <sub>Web 输出 <code>role=dialog</code> + <code>aria-modal=true</code>；Playwright 验证 Tab/Shift+Tab 包裹、Escape、backdrop 和 opener 焦点恢复。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-overlays-edge.png"><img src="../../docs/screenshots/readme/native-overlays-edge.png" alt="NaxUI Popover 边缘翻转与夹紧原生截图" width="100%"></a><br>
      <sub>真实 Aqua/Metal 窗口：panel 在视口底部翻到 trigger 上方并夹紧到 8 px 安全边距；滚动跟随与 clipped-trigger 证据在同目录 <code>after-scroll-popover.png</code>/<code>after-scroll-clipped.png</code>。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-overlays-queue.png"><img src="../../docs/screenshots/web/playwright-chromium-overlays-queue.png" alt="NaxUI Toast 队列 Web 截图" width="100%"></a><br>
      <sub>Playwright Chromium/Firefox/WebKit：toast cap=3、queue 溢出保持 hidden/open、hover 暂停和 remaining-time 恢复。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-tooltip.png"><img src="../../docs/screenshots/readme/native-tooltip.png" alt="NaxUI Tooltip 原生窗口截图" width="100%"></a><br>
      <sub><a href="../../examples/tooltip/native.n"><code>examples/tooltip/native.n</code></a>：真实 macOS Aqua/Metal 窗口中的 hover tooltip、clipped row、viewport-edge flip 和键盘焦点；截图与 lifecycle log 由 <code>tests/smoke/tooltip_macos_smoke.sh</code> 生成。</sub>
    </td>
    <td width="50%" valign="top">
      <code>tests/web/e2e/tooltip.spec.js</code><br>
      <sub>Playwright Chromium/Firefox/WebKit 验证 Web hover、键盘焦点、semantic <code>role=tooltip</code>/<code>aria-describedby</code>、viewport clamp/flip、scroll 和 blur dismissal。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/visuals/native-light.png"><img src="../../docs/screenshots/visuals/native-light.png" alt="NaxUI Visuals 原生浅色主题截图" width="100%"></a><br>
      <sub><a href="../../examples/visuals/visuals.n"><code>examples/visuals/visuals.n</code></a>：light token、700 ms 动画中点、PNG fixture；<code>--time 1350</code> 固定时钟。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/visuals/web-light.png"><img src="../../docs/screenshots/visuals/web-light.png" alt="NaxUI Visuals Web 浅色主题截图" width="100%"></a><br>
      <sub>同一视图的 Web 输出：CSS 变量、CSS keyframes、<code>/asset?path=</code> 图片；Playwright 在动画 350 ms 处暂停。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/visuals/native-dark.png"><img src="../../docs/screenshots/visuals/native-dark.png" alt="NaxUI Visuals 原生深色主题截图" width="100%"></a><br>
      <sub>同一 native 示例切换到 <code>dark_theme()</code> 后的确定性快照。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/visuals/web-dark.png"><img src="../../docs/screenshots/visuals/web-dark.png" alt="NaxUI Visuals Web 深色主题截图" width="100%"></a><br>
      <sub>点击主题按钮后 Web 端重渲染；paper token 从 <code>rgb(244,246,250)</code> 变为 <code>rgb(18,21,28)</code>。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-form-widgets.png"><img src="../../docs/screenshots/readme/native-form-widgets.png" alt="NaxUI Form Widgets 原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的 radio、switch、slider、select 和 tree。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="../../examples/form_widgets/form_widgets.n"><code>examples/form_widgets/form_widgets.n</code></a>：第二波表单控件的值语义 native 示例；截图由 <code>tests/smoke/form_widgets_macos_smoke.sh</code> 捕获。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-form-widgets-search.png"><img src="../../docs/screenshots/readme/native-form-widgets-search.png" alt="NaxUI 可搜索 select 过滤 AP 的原生窗口截图" width="100%"></a><br>
      <sub>可搜索 select：真实输入框过滤 <code>AP</code>，匹配 Apple/Apricot，仍映射原始选项索引。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-form-widgets-multi.png"><img src="../../docs/screenshots/readme/native-form-widgets-multi.png" alt="NaxUI 多选 select 勾选状态的原生窗口截图" width="100%"></a><br>
      <sub><code>ui.multi_select_menu</code>：普通索引集合 <code>0,1,2</code> 的勾选状态；click/Space 切换，Enter 关闭。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-form-widgets-search-empty.png"><img src="../../docs/screenshots/readme/native-form-widgets-search-empty.png" alt="NaxUI 可搜索 select 无匹配空态原生截图" width="100%"></a><br>
      <sub>输入 <code>zz</code> 时的明确 <code>No matches</code> 空态，不提交旧索引。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-form-widgets-radio.png"><img src="../../docs/screenshots/readme/native-form-widgets-radio.png" alt="NaxUI radio group roving focus 原生窗口截图" width="100%"></a><br>
      <sub>radio 方向键循环选中 Charlie；禁用 Delta 被跳过，组内只有一个 Tab stop。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-controls-wave1.png"><img src="../../docs/screenshots/readme/native-controls-wave1.png" alt="NaxUI Controls Wave 1 原生窗口截图" width="100%"></a><br>
      <sub><a href="../../examples/controls_wave1/controls_wave1.n"><code>examples/controls_wave1/controls_wave1.n</code></a>：真实 macOS Aqua/Metal 窗口中的 accordion、breadcrumbs、segmented、stepper、rating、avatar、badge 和 skeleton。</sub>
    </td>
    <td width="50%" valign="top">
      <code>tests/smoke/controls_wave1_macos_smoke.sh</code><br>
      <sub>Accordion 点击/Up/Down/Home/End/Enter/Space、segmented roving focus 与 disabled skip、stepper 边界、rating hover/keyboard、breadcrumb 当前项和 skeleton 不抢焦点均有真实窗口证据。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-layout-maturity.png"><img src="../../docs/screenshots/readme/native-layout-maturity.png" alt="NaxUI Layout Maturity 原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的 sibling z-index 重叠、四边 sticky、横向/双轴滚动和可拖动横纵 scrollbar。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/web/playwright-chromium-layout-primitives.png"><img src="../../docs/screenshots/web/playwright-chromium-layout-primitives.png" alt="NaxUI Layout Primitives Web 截图" width="100%"></a><br>
      <sub><a href="../../examples/layout_primitives/layout_primitives.n"><code>examples/layout_primitives/layout_primitives.n</code></a> 与 <code>tests/web_layout_primitives/</code>；Web 几何由 Playwright 数值断言覆盖。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-scroll-interaction.png"><img src="../../docs/screenshots/readme/native-scroll-interaction.png" alt="NaxUI Native 嵌套滚动与自定义 scrollbar 截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的嵌套 `.scroll()` 自定义 track/thumb、hover、thumb 拖动和 track 页进；由 <code>tests/smoke/scroll_interaction_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="../../examples/scroll_interaction/scroll_interaction.n"><code>examples/scroll_interaction/scroll_interaction.n</code></a>：inner→outer→root 键盘消费、输入/select/tree 非劫持和实际 <code>on_scroll</code> delta 示例。Web 路由由 Playwright Chromium/Firefox/WebKit 覆盖。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-svg.png"><img src="../../docs/screenshots/readme/native-svg.png" alt="NaxUI SVG 原生 Aqua 窗口截图" width="100%"></a><br>
      <sub><a href="../../examples/svg/svg.n"><code>examples/svg/svg.n</code></a>：真实 macOS Aqua/Metal 窗口中的 CoreGraphics SVG 光栅、viewBox meet 居中、裁剪、透明度与可访问性几何；由 <code>tests/smoke/svg_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../tests/web_svg/web_svg.n"><code>tests/web_svg/web_svg.n</code></a><br>
      <sub>同一受限子集的真实 inline <code>&lt;svg&gt;</code> Web fixture；Playwright Chromium/Firefox/WebKit 验证 intrinsic/aspect sizing、裁剪、active content 拒绝和 unsupported diagnostics。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-rich-text.png"><img src="../../docs/screenshots/readme/native-rich-text.png" alt="NaxUI 富文本 runs 原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的 bold、italic、mixed size、theme token 和 literal color runs；截图由 <code>tests/smoke/rich_text_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="../../examples/rich_text/rich_text.n"><code>examples/rich_text/rich_text.n</code></a>：native 入口为 <a href="../../examples/rich_text/native.n"><code>native.n</code></a>，共享视图在 <code>rich_text_core.n</code>；Web 输出语义 <code>span</code> runs 并由 Playwright 三引擎检查样式与换行。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-rich-editor.png"><img src="../../docs/screenshots/readme/native-rich-editor.png" alt="NaxUI 可编辑富文本编辑器原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的受控 styled runs、caret/selection、工具栏样式切换和 value 状态；由 <code>tests/smoke/rich_editor_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="../../examples/rich_editor/rich_editor.n"><code>examples/rich_editor/rich_editor.n</code></a>：native 入口为 <a href="../../examples/rich_editor/native.n"><code>native.n</code></a>，共享视图在 <code>rich_editor_core.n</code>；Web 输出真实 <code>contenteditable</code> textbox + semantic spans，并由 Playwright Chromium/Firefox/WebKit 执行输入、选择和样式切换。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-markdown.png"><img src="../../docs/screenshots/readme/native-markdown.png" alt="NaxUI 安全 Markdown 显示原生窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的标题、嵌套列表/引用、fenced code、行内样式和 fail-closed 链接；由 <code>tests/smoke/markdown_macos_smoke.sh</code> 捕获。</sub>
    </td>
    <td width="50%" valign="top">
      <sub><a href="../../examples/markdown/markdown.n"><code>examples/markdown/markdown.n</code></a>：native 入口为 <a href="../../examples/markdown/native.n"><code>native.n</code></a>，共享 fixture 在 <code>markdown_core.n</code>；Web 输出 semantic escaped HTML，并由 Playwright Chromium/Firefox/WebKit 检查 XSS、危险 scheme 和长文本。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/readme/native-color-emoji.png"><img src="../../docs/screenshots/readme/native-color-emoji.png" alt="NaxUI 颜色 emoji macOS Aqua 窗口截图" width="100%"></a><br>
      <sub>真实 macOS Aqua/Metal 窗口中的普通 emoji 与 ZWJ family；<code>tests/smoke/color_emoji_macos_smoke.sh</code> 从 a11y bounds 裁切并验证颜色像素，R8 atlas 仍为 alpha-only。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../examples/color_emoji/color_emoji.n"><code>examples/color_emoji/color_emoji.n</code></a><br>
      <sub>覆盖 surrounding text、wrapping、missing-glyph fallback 和真实窗口路径；Linux Xvfb + Noto Color Emoji 的 <code>state=color</code>/像素证据在 <a href="../../docs/screenshots/linux/linux-color-emoji.png"><code>linux-color-emoji.png</code></a>；Web 对应 <code>tests/web/e2e/emoji.spec.js</code> 的 Chromium/Firefox/WebKit E2E。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a href="../../docs/screenshots/windows/native-color-emoji-windows.png"><img src="../../docs/screenshots/windows/native-color-emoji-windows.png" alt="NaxUI Windows DirectWrite/D2D 颜色 emoji 截图" width="100%"></a><br>
      <sub>Windows 11 <code>10.0.26300</code> 本机真实 DirectWrite/D2D 离屏 DIB 输出；简单 emoji、VS16、ZWJ family、CJK/Latin surrounding text、wrapping 和 missing-glyph fallback 均由 <code>tests/smoke/color_emoji_windows_smoke.ps1</code> 校验像素，截图 760×600。</sub>
    </td>
    <td width="50%" valign="top">
      <a href="../../examples/color_emoji_windows/color_emoji_windows.n"><code>examples/color_emoji_windows/color_emoji_windows.n</code></a><br>
      <sub>默认需要 DirectWrite/D2D；<code>NAXUI_WINDOWS_TEXT=gdi</code> 只保留 GDI 回退检查，不把单色输出计为 color evidence。D3D11 仍是整帧 DIB 纹理上传，不是 GPU glyph atlas。</sub>
    </td>
  </tr>
</table>

