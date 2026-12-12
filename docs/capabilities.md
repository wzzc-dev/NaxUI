# NaxUI 核心能力

> 本文档由 README 的「核心能力」章节下沉而来，README 只保留摘要与链接。
> 仓库根目录相对路径已加 `../` 前缀。

以下能力均在 `main` 的实现和测试/运行时 smoke 中有对应验证；平台边界见[平台支持](platform-support.md)和[已知限制](../README.md#无障碍与已知限制)。

## 核心与布局

- 值语义节点树、链式修饰符、泛型 `signal<T>`、`ref` 状态和闭包事件。
- `event_t` 覆盖点击、逐键输入、复选框变化、纵向 `scroll` 和独立横向 `scroll_x` 事件；`ui.dispatch`/`dispatch_focused`/`tap_at` 按稳定命中路径执行 capture → target → bubble，`on_click_capture`/`on_click_bubble` 与通用 `on_event_capture`/`on_event_bubble` 共享 `propagation_t.stop()` 拦截语义；无效路径 fail-closed，禁用节点自身不执行回调但仍可把事件送到子节点。
- 事件传播在 `tests/events/events.n` 覆盖顺序、target/ancestor 拦截、无效路径、禁用祖先、原生 tap 与 Web `data-click`；Linux GTK 与 X11 在 Xvfb 中用真实 `xdotool` 点击验证同一 capture/target/bubble 路径，证据见 [`evidence/linux-event-propagation-20261212/`](evidence/linux-event-propagation-20261212/README.md)。
- column/row、`grow`/`shrink`/`basis`、`min_*`/`max_*`、`stretch`、row wrap、grid、tabs/table、滚动容器、裁剪和命中测试。
- `ui.tabs` 的 tab strip 与活动 panel、`ui.table` 的 header/rows/columns、固定列宽/对齐和 row-click；虚拟列表按 `scroll_y` 只物化可见窗口加 overscan。
- 表单/交互控件：`ui.radio`/`ui.radio_group`、`ui.switch`、`ui.slider`、`ui.select_menu`/`ui.multi_select_menu` 和可组合的 `ui.tree_node`/`ui.tree`。它们共享 `value` 语义、禁用状态、焦点路径、原生命中/键盘路径和 Web ARIA；select 支持可搜索过滤和多选，radio group 使用 roving focus。
- 控件广度 wave 1：`ui.accordion`、`ui.avatar`、`ui.badge`/`ui.badge_count`、`ui.breadcrumbs`、`ui.segmented`、`ui.stepper`、`ui.rating` 和 `ui.skeleton`。它们继续使用 `node_t.value`/`checked`/`expanded` 与 `on_toggle`/`on_select`/`on_range` 回调，共享布局、绘制、命中、焦点、Native 键盘和 Web 语义 HTML；skeleton 与 avatar 状态点不进入焦点/命中。
- 单行/多行受控输入、光标与选区、焦点路径；Native 与 Web 共享同一套事件语义。
- 值语义可编辑富文本：`rich_editor_t`、UTF-8 byte caret/anchor、跨 run 编辑和样式切换；Native/Web 都有真实输入路径，`ui.rich_text` 仍保持只读 paragraph primitive。
- 安全 Markdown 显示子集：`ui.markdown(source)` 生成复用现有 `COLUMN`/`ROW`/`TEXT`/`RICH_TEXT` 的节点树，支持标题、段落、嵌套列表/引用、fenced code、行内 code、bold/italic 和白名单链接；raw HTML 只作文本，危险 scheme fail-closed，Web 输出 semantic escaped HTML，Native 为 display-only。
- Web 输出 `role=tablist/tab/tabpanel`、真实 `<table>`、`role=radiogroup/radio/switch/slider`、真实 `<select>`、`role=tree/treeitem/group`、accordion 的真实 `<button>` + `aria-expanded` + `region`、breadcrumb `nav` + `aria-current`、stepper `spinbutton`、badge `status`、avatar `img`、`aria-checked`/`aria-expanded`/`aria-selected`/`aria-valuemin/max/now` 和 `:focus-visible` 焦点样式，Native 发布同源的语义树。

## 方向、逻辑属性、受限 transform 与 transition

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
- **平台边界**：Linux GTK3+GtkGLArea、X11/EGL 和 Cairo 现在都使用与 hit 测试相同的 1e6 定点 affine，`nu_transform_supported()==1`；`tests/smoke/transform_linux_smoke.sh` 在 Xvfb 下对三种后端验证 translate、rotate、scale、嵌套 transform 和真实点击。Windows Win32/DIB 也已接入同一 1e6 定点 affine：`nu_transform_supported()==1`，rect/stroke/line/image/text 在非 identity CTM 下按逆变换逐像素采样，`push_clip` 保存局部矩形与当时 CTM；`tests/smoke/win_transform_smoke.c` 覆盖数值、嵌套与逆变换，`tests/smoke/transform_windows_smoke.ps1` 在 Windows CI 对 DIB 离屏快照做像素断言。Windows 仍没有交互式 GUI 点击/窗口截图证据，不声明完整 GUI parity；portable 仍是 identity/no-op，`nu_transform_supported()==0`。Linux GL 的旋转裁剪使用变换后的保守 AABB，不是精确旋转 clip；GL 文本仍按原字号光栅化成纹理，再由变换后的 quad 缩放/旋转，因此是纹理仿射采样而不是重新 shaping/hinting；Cairo 文本走 CTM，hinting 可能与未变换文本不同。Web 与 macOS 的文本 shaping、断行、字体和抗锯齿仍由各自真实后端决定。

## 布局原语（z-index / 四边 sticky / 横向与双轴滚动 / baseline）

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
- **Native Scrollbar**：纵向 `.scroll()`/`.scroll_both()` 容器在右侧绘制 10px track/thumb，横向 `.scroll_x()`/`.scroll_both()` 容器在底部绘制 10px track/thumb；`scroll_both()` 预留右下角并把两条 strip 从内容裁剪和子节点命中中排除。横向、纵向 thumb 都可拖动，点击 track 按页进，hover 与 drag 使用不同高亮；绘制和命中共用同一套 scrollbar geometry。select popup、tooltip 与 floating overlay 保持既有后置命中/绘制顺序。真实交互证据在 macOS arm64 Aqua/Metal：`tests/smoke/scroll_interaction_macos_smoke.sh`、`tests/smoke/layout_maturity_macos_smoke.sh` 和 [`native-layout-maturity.png`](../docs/screenshots/readme/native-layout-maturity.png)。Linux/Windows 走同一 Native 代码并由 CI 编译/共享 core 测试覆盖；本次没有可交互的 Linux/Windows GUI 会话，因此不声明 parity。
- **Scrollbar 边界**：Native 自绘纵向与横向 overflow track/thumb，但不实现通用 CSS scrollbar 主题、惯性/回弹、无限滚动或 OS 原生 scrollbar 外观。Web 继续使用浏览器原生 overflow scrollbar，其 wheel/键盘路由与 Native 保持同一消费语义，但不共享 Native 的 track/thumb 绘制。scrollbar strip 是 overlay 式绘制/命中排除，不会把 scrollbar 当作内容布局列或行。
- **Baseline**：`align_t.BASELINE` 只在 row 和 row wrap 的交叉轴生效，Web 输出 `align-items:baseline`；column、grid 和其他容器没有 baseline 语义。Core 通过 `set_text_metrics` 注入 selector `0=width`、`1=ascent`、`2=descent` 的真实后端度量，`text_ascent`/`text_descent` 直接使用这些值。macOS CoreText `CTLineGetTypographicBounds`、Linux Pango logical extents、Windows DirectWrite `IDWriteTextLayout` metrics（失败回退 GDI `TEXTMETRICW`）提供真实 ascent/descent；portable shim 返回 `-1` 并 fail closed。某一行没有可用度量时，该行按 START 回退，不使用常量比例或猜测的 line-height 偏移。当前真实 Native 运行时证据是 macOS CoreText；Windows color-emoji smoke 也实际经过 DirectWrite text layout 和 metrics，但独立的 Interactive baseline 运行证据仍以 macOS 为准。

## SVG 渲染子集（macOS native / Web）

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

## 富文本 runs（rich text）

`ui.rich_text([text_run_t])` 把同一段落中的多个 run 保存为普通值，`text_run_t` 也是普通 struct；`.bold()`、`.italic()`、`.size()`、`.fg()` 和 `.token()` 都返回新的 run，不修改原值。`ui.text` 仍是原来的单字符串文本节点，rich text 不新增 `canvas_t` 方法；`canvas_t` 保持既有的十三个原语（基础绘制、clip、transform 和 affine），现有 plain text 调用和 C ABI 不改变。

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

## 可编辑富文本（rich editor）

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
- **序列化**：`ui.rich_editor_serialize` 先规范化，再输出 ASCII-only canonical form `rte2|anchor|caret|count|bold,italic,size,color_set,token,r,g,b,a,code,link_set,link_hex,text_hex...`；link 与 text 都按 UTF-8 byte 编码为 hex，因此 `|` 不会破坏字段边界。`ui.rich_editor_deserialize` 同时接受 legacy `rte1`（不含 code/link，默认 false/空）和 `rte2`，校验字段数量、整数范围、颜色/token/code/link 标志以及 link hex 一致性；格式错误、负 size/count、token 越界（仅 0–18 合法）或颜色越界返回空编辑器 fail closed。round-trip 保留 style 边界、code、link href 及合法范围内的 caret/anchor。
- **布局与命中**：`ui.rich_editor_layout` 复用 styled metrics，记录每条视觉行的 plain byte start/end；`ui.rich_editor_caret_point` 和 `ui.rich_editor_caret_at` 把 caret、点击和选区映射到同一组 UTF-8 codepoint boundary。显式 `\n` 产生空行，长行按真实 advance 贪心换行；`node_t` 的 `.font/.fg/.w/.h/.fill/.label/.placeholder/.hint` 沿用既有修饰符。
- **Web 真实编辑路径**：`.nax-rich-editor` 输出 `role="textbox"`、`aria-multiline="true"`、`aria-label`、`aria-placeholder`/`aria-description` 和 `contenteditable="true"`，每个 run 是转义后的 semantic `<span>`。浏览器原生 typing、方向键、Shift+方向、Home/End、全选、Backspace/Delete 和 Enter 都进入真实编辑路径；每次 input/selection 变化把 canonical value 和 UTF-8 anchor/caret 回传服务端。服务器重渲染后按 `data-path` 快照恢复 selection；页面不保存另一份正文模型。paste 只读取 `text/plain`，先 `preventDefault`，再插入已转义文本，不会把粘贴内容当 HTML 解析。
- **Native 真实编辑路径**：复用现有 input 的焦点、anchor/caret、键盘、鼠标和 IME preedit/commit 路径。Cocoa/Metal 真实窗口 smoke 覆盖输入、跨 run 选择和样式、方向/Home/End/Shift、Backspace/Delete/Enter、全选、copy/cut/paste plain text、IME commit、空文本、focus/blur 和 screenshot；点击/拖动以同一 styled layout 的 caret hit-test 更新 selection。
- **无障碍**：Native 将 editor 发布为 `AXTextArea`/textbox，带 label、multiline、value 和 UTF-16 selection start/length；Web 输出 textbox/multiline/label/placeholder/value DOM 语义。两者都没有 VoiceOver/NVDA 实机读屏通过声明，Web 只验证 Playwright DOM/ARIA，Native 只验证 Cocoa accessibility tree。
- **证据与边界**：核心 `tests/rich_editor/rich_editor.n` **18/18**；Playwright 三引擎 `tests/web/e2e/rich-editor.spec.js` **15/15**，覆盖 typed text、跨 run 选择、bold/italic/color/size computed style、空文本、换行和 label/ARIA；macOS arm64 `tests/smoke/rich_editor_macos_smoke.sh` 生成 [真实窗口截图](../docs/screenshots/readme/native-rich-editor.png)，日志/controls/PNG/BMP stats 在 `build-macos/smoke/rich_editor/`。Linux/Windows 只有共享 core + CI 编译/static marker 证据，没有独立 GUI parity 或截图。editor 本身不解析 Markdown/HTML（显示 Markdown 见下一节「安全 Markdown 显示」），也不接受富 HTML paste、图片/表格嵌入、collaboration、完整 bidi、远程字体、arbitrary CSS 或 per-run paragraph alignment；纯文本 paste 是刻意边界。`ui.rich_text` 仍是只读 paragraph primitive，上述 editor 能力不会改变它的行为或 ABI。

## 安全 Markdown 显示（display-only）

`ui.markdown(source)` 把受限 Markdown 子集解析成现有值语义节点树：文档是普通 `COLUMN`，标题/段落/行内 code 复用 `RICH_TEXT` 与 `text_run_t`，块引用/列表复用 `COLUMN`/`ROW`，没有新增 HTML/脚本节点或第二套渲染栈。空文本返回空文档；解析深度上限 32，超限部分按字面文本输出。

```nax
ui.markdown('# Notes\n\nA **bold** and *italic* `code` [link](https://example.com).\n\n- one\n  - nested\n\n> quoted')
```

- **支持的块级语法**：ATX 标题 `#`…`######`（0–3 个前导空格、有内容时 `#` 后必须有空格、可选的闭合 `#`）；段落；无序列表 `-`/`*`/`+`；有序列表数字 `.`/`)`；按缩进嵌套的列表；`>` 嵌套引用；三反引号或 `~~~` fenced code。未闭合 fence 把剩余内容全部作为字面 code，不生成 HTML。
- **支持的行内语法**：单反引号 inline code；`**`/`__` bold；`*`/`_` italic；`[label](destination)` 链接；ASCII 标点的反斜杠转义。畸形或未闭合标记保持字面文本，不 panic。
- **链接是 fail-closed 白名单**：只允许 `https://`、`http://`（scheme 大小写不敏感）、非空 `mailto:`、`/` 开头的绝对路径、`./`、`../` 和 `#` fragment；拒绝 `//` protocol-relative、空或超过 4096 字节、含控制字符/空白/反斜杠、未知或畸形 scheme，以及 `javascript:`、`data:`、`vbscript:`、`file:` 等危险目标。危险链接只保留 label 文本；Web 端还会在序列化时再次校验，手工构造的 unsafe run 也不会变成 `<a href>`。
- **Web semantic HTML 与转义**：文档输出 `<article class="nax-markdown">`，标题/段落/引用/列表/code 分别输出 `<h1>`–`<h6>`、`<p>`、`<blockquote>`、`<ul>/<ol>/<li>`、`<pre><code>`，行内样式输出 `<code>/<strong>/<em>` 和安全 `<a rel="noopener noreferrer">`。所有文本、code block 与链接属性都经过 escape；raw HTML 只作为文本显示，不保留任意标签、脚本、事件属性或外部资源。链接 href 仅由白名单校验后的值写出。
- **Native 路径**：macOS arm64 使用真实 Aqua 窗口渲染，复用现有 rich text 布局、滚动、主题和 Metal 文本路径；截图见 [`docs/screenshots/readme/native-markdown.png`](../docs/screenshots/readme/native-markdown.png)，日志/controls、`initial.png` 与 `initial.stats.txt` 在 `docs/evidence/markdown/`。Native 链接是 display-only，不提供点击/导航；富文本 editor、文本布局、滚动和主题行为不变。
- **证据**：核心 `tests/markdown/markdown.n` **14/14** 覆盖空文本、标题级别、列表/引用嵌套、未闭合 fence、畸形标记、长文本、raw HTML/XSS、危险 scheme 和 plain/rich/editor 契约；Playwright `tests/web/e2e/markdown.spec.js` 在 Chromium/Firefox/WebKit **12/12**（4 个用例 × 3 引擎）验证 semantic DOM、转义、URL 白名单和长文本；`tests/smoke/markdown_macos_smoke.sh` 生成真实 Aqua/Metal 截图。
- **明确不支持**：raw HTML、HTML entity 解码、tables、images、autolinks、reference links、task lists、setext headings、horizontal rules、CommonMark soft/hard line-break 语义（段落内换行按字面换行保留）、syntax highlighting、footnotes、math、arbitrary CSS/scripts、native 链接激活/导航和 grapheme-cluster 重构。Linux/Windows 只有共享 core + CI 编译/static marker 证据，不声称 GUI parity 或链接运行。

## 表单与交互控件（第二波）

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

## 控件广度 wave 1（accordion / avatar / badge / breadcrumbs / segmented / stepper / rating / skeleton）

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

## Overlay 原语（Native/Web）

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
| Linux x86_64 | GTK `motion-notify-event`/`leave-notify-event` 在 GTK 多窗口 `0..15` 的每窗口事件路由上真实接通；X11 PointerMotion/Enter/Leave 保留 id 0 单窗口路径，X11/EGL 与 Cairo 对 id>0 精确 fail-closed；GTK 双窗口已有 Xvfb 运行证据，但 hover/tooltip 的独立交互式 Linux 证据仍未捕获 |

## 文本、输入与平台服务

- Native 文本编辑：IME 提交和 preedit、剪贴板、多行输入、Home/End/Delete、Shift/Ctrl+A、鼠标定位、滚轮滚动。
- Linux 默认使用 GTK `GtkIMContext`；X11 回退路径保留 XIM/Xutf8LookupString；已验证真实 IBus/libpinyin 中文输入。
- Windows 使用 IMM32 composition/result/spot/candidate，保留 MSAA `IAccessible` 回退/兼容路径，并提供真实 UIAutomationCore fragment provider。
- macOS 使用 Cocoa `NSTextInputClient`/`NSTextInputContext`，并提供最小 `NSAccessibilityElement` 桥接。
- **文本、布局与绘制缓存**：core 对 plain width、ascent/descent/cap height/cap offset 和 rich run metric 使用 512 槽直接映射缓存，键包含文本、字号、weight、selector 和 bold/italic；`set_text_measure`/`clear_text_measure`/`set_text_metrics`/`clear_text_metrics`/`set_rich_text_metrics`/`clear_rich_text_metrics` 会清空缓存，负值失败度量不入缓存。`core/layout.n` 另有 256 个 root 布局结果、256 个 measurement 和 512 个 arranged subtree 缓存，key 包含子树 fingerprint、约束、viewport、clip 和 direction；`core/paint.n` 有 128 槽根级有界 display-list 命令缓存，key 包含整树/盒/上下文 fingerprint，动画树 bypass，图像/SVG/rich/flush 以延迟命令重放；`layout_box_signature` 在 arrange 后固化子树签名，paint 直接复用而不再逐帧重建同一几何哈希。主题、字体和 hook revision 会整体失效；每帧仍需递归计算整树 fingerprint，尚未实现 signal 级路径脏标记。`ui.text_cache_stats()`、`ui.layout_cache_stats()` 和 `ui.paint_cache_stats()` 暴露命中/容量，`ui.reset_text_cache()`/`ui.reset_layout_cache()`/`ui.reset_paint_cache()` 可显式失效；所有缓存均为固定容量直接映射，冲突会覆盖旧项。
- Pango/CoreText/DirectWrite 字体度量；Linux 窗口 GPU 路径按文本/字号/颜色缓存 per-string 纹理，Windows 文本优先走 DirectWrite/D2D color-glyph 到 32bpp DIB，失败回退 GDI，D3D11 仍是整帧 DIB 纹理上传；macOS Metal 窗口的普通字形按 `(font, size, weight, glyph)` 缓存到 R8 glyph atlas，CoreText 标记为 color glyph 的字形则单独缓存 RGBA Metal texture；离屏 GPU 路径仍将文字用 Cairo 合成到 EGL/GLES2 输出。

## 颜色 emoji 与缺字回退

Nax 核心用 UTF-8 scalar 解码后的 grapheme cluster 识别 emoji run：简单 emoji、VS16、肤色修饰、ZWJ sequence、regional-indicator flag、keycap 和 subdivision tag 都不会在 wrap、caret、metric 或文本切片时被拆开。核心只负责 UTF-8/布局边界，不合成颜色；颜色由平台字体/渲染路径提供。

| 平台 | 颜色 emoji 路径与精确边界 |
| --- | --- |
| **Web** | emoji 保持普通 UTF-8 文本，经浏览器正常 `<div>`/文字排版与字体回退路径渲染；浏览器和宿主字体决定是否显示彩色以及 fallback 形状。NaxUI 不注入 `<img>`/canvas/SVG 假 emoji。Playwright 三引擎测试验证 DOM、ARIA、UTF-8 切片、ZWJ wrap 和 surrounding layout；Linux CI 安装 `fonts-noto-color-emoji`。 |
| **macOS Metal window** | CoreText 将 color glyph run 以 `kCTFontTraitColorGlyphs` 标出；逐字形按实际 bbox 由 CoreText/Apple Color Emoji 光栅化为 premultiplied RGBA，上传为独立 `MTLTexture`，使用独立 color pipeline、scissor batches 和 premultiplied alpha blending 绘制。R8 glyph atlas 不存颜色；真实 Aqua 截图与像素验证见 [<code>native-color-emoji.png</code>](../docs/screenshots/readme/native-color-emoji.png)。 |
| **macOS CoreGraphics/headless** | 同一 CoreText line 直接绘制到 RGBA surface，颜色由平台字体提供；协议自测用 offscreen 800×160 PNG 验证简单 emoji、ZWJ、非灰度像素量和 missing-glyph fallback。 |
| **Linux native** | GTK3/Pango/Cairo 窗口路径在首次文本布局前用 fontconfig `color=true` 探测真实彩色字体，将检测到的 family 追加到 Pango family fallback list；`native.color_emoji_state()` 在 64 px 😀 offscreen Pango/Cairo probe 找到饱和像素后返回 `color`，选中字体但 probe 失败时保留 `fallback`，fontconfig 没有彩色字体时返回 `monochrome`。真实 Xvfb + 本地解包 Noto Color Emoji 的窗口截图与黄色像素/连通域检查见 [<code>linux-color-emoji.png</code>](../docs/screenshots/linux/linux-color-emoji.png)；该 font 版本的 ZWJ family glyph 是灰度占位，family 颜色不作为通过条件。 |
| **Windows native** | 文本优先走 DirectWrite `IDWriteTextLayout` + Direct2D DC render target，使用 `D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT` 绘制到现有 32bpp DIB；初始化或绘制失败回退 GDI `TextOutW`。本机 Windows 11 `10.0.26300` 的 760×600 offscreen DIB smoke 验证简单 emoji、VS16、ZWJ family、CJK/Latin surrounding text、wrapping 的真实颜色像素，missing-glyph 区域不伪造彩色块；证据见 [<code>native-color-emoji-windows.png</code>](../docs/screenshots/windows/native-color-emoji-windows.png)。GDI 回退不保证颜色，字体缺失仍是平台 tofu/fallback；这不是 D3D11 GUI parity、穷尽字体矩阵或未来 Windows 版本保证。 |

缺字形时保留平台的 tofu/fallback glyph，并继续使用普通文本指标、换行和 accessibility label；测试不会把 fallback 区域计为 color run。

## 主题、动画与图片（v1）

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

## 后端与载体

- `naxui.native`：Linux GTK3 + `GtkGLArea`、Windows Win32 + D3D11/DXGI（GDI/DIB 回退，文本优先 DirectWrite/D2D color-glyph）、macOS Cocoa + Metal present（CoreText R8 glyph atlas 普通文本 + 独立 RGBA color-glyph texture path；CoreGraphics 非文字图元与回退）。
- `naxui.gpu`：EGL/GLES2 pbuffer 离屏渲染和 PNG 快照；缺少 EGL 时回退 Cairo。
- `naxui.headless`：不创建窗口或 DOM，直接输出节点树和布局盒，适合无头 CI 和界面审查。
- `naxui.web`：Nax `std/http` 服务端 HTML、逐键 input、滚动事件、焦点/光标恢复、独立会话、CSRF 与同源校验、PBKDF2 认证和磁盘持久化。普通与认证 session 默认监听 `127.0.0.1`，非 loopback 需显式设置 `NAXUI_WEB_BIND_ADDR` 并在启动日志中标注；HTML/session 响应带 CSP、`no-store`、XFO、Referrer-Policy、Permissions-Policy 和 `nosniff`。
- `naxui.webview`：Linux GTK3/WebKitGTK 4.1、Windows Win32/WebView2、macOS arm64 Cocoa/WKWebView；支持 HTML 注入、JS 执行、page ↔ native 双向消息，以及 schema 生成的 typed request/response、事件订阅和受控导航/下载/打印/权限/协议/拖放 host boundary。
- `naxui.portable`：保留全部 `nu_*` 符号的编译期脚手架；它不创建窗口，也不是可用的 native 后端。
- `naxui.desktop` / `naxui.desktop.model`：`menu_item_t`、菜单栏/右键菜单、native 文件/消息对话框、通知和全局快捷键 facade；菜单回调经事件码 `11` 回到同一个 immediate-mode 视图函数。

## 多窗口原生窗口

`naxui.native` 提供真实的多窗口生命周期，不只是描述性配置。窗口规格是值语义的
`window_spec_t { title, width, height, x, y, mode, borderless, view: fn(): ui.node_t }`；
`run_windows(specs)`
按输入顺序创建真实 OS 窗口，窗口 id 就是数组下标，范围为 `[0, 15]`，本次运行内稳定。
`run_all` 与 `run_windows` 等价；查询和生命周期 API 为
`close_window(id)`、`focus_window(id)`、`window_count()`、`window_exists(id)`、
`window_title(id)`、`window_width(id)`、`window_height(id)` 和显式 `quit()`。
`native.run(title, w, h, view)` 保留为单窗口兼容包装，始终使用 id 0。

窗口状态 API 为 `set_window_mode(id, window_mode_t)`、`window_mode(id)`、
`set_window_position(id, x, y)`、`window_position_known(id)`、`window_x(id)`、
`window_y(id)`、`set_window_borderless(id, bool)` 和 `window_borderless(id)`；
`window_mode_t` 为 `RESTORED`/`MAXIMIZED`/`MINIMIZED`/`FULLSCREEN`。
`window_spec_t` 的 `x/y/mode/borderless` 在创建后立即应用；任一项应用失败会关闭
已创建的窗口并让 `run_windows` 返回 `false`，不会静默忽略。`window_x/y` 返回
窗口管理器 frame 的根坐标（减去 `_NET_FRAME_EXTENTS`），在 X11 下与
`set_window_position` 的 frame 语义一致；位置更新是异步的，同一按键回调内读取
可能还是上一个窗口管理器坐标。

| 平台 | 窗口状态/位置/边框实现与证据 |
| --- | --- |
| **Linux GTK3** | `gtk_window_maximize/unmaximize/iconify/deiconify/fullscreen/unfullscreen/move/set_decorated`；`tests/smoke/window_state_linux_smoke.sh` 在 Xvfb + openbox 下真实发送 Home/Right/End/Up/Down/PageUp/PageDown，断言 `_NET_WM_STATE_MAXIMIZED_*`、`_NET_WM_STATE_FULLSCREEN`、`_NET_WM_STATE_HIDDEN`、几何 420x360/1024x749/1024x768、`_MOTIF_WM_HINTS` decorations 0/1，CI 运行该 smoke |
| **Linux X11/EGL** | `_NET_WM_STATE` ClientMessage、`XIconifyWindow`、`XMoveWindow`、`override_redirect`；同一 smoke 以 `NAXUI_SMOKE_BACKEND=x11` 运行并通过，X11 位置读取使用 `XTranslateCoordinates` + `_NET_FRAME_EXTENTS` |
| **macOS arm64** | `native/macos.m` 已实现 `nu_window_set_mode`（`zoom:`/`miniaturize:`/`toggleFullScreen:`）、`nu_window_set_position`（主屏幕 top-left 逻辑坐标 `setFrameOrigin:`）、`nu_window_set_borderless`（`NSWindowStyleMaskBorderless` 切换）与状态读取；全屏期间移动、borderless↔fullscreen 冲突组合显式返回失败。Linux 主机无 macOS 工具链，尚无 CI 编译或真实 Aqua smoke 证据 |
| **Windows x86_64** | `native/win32.c` 已实现 `ShowWindow(SW_RESTORE/SW_MAXIMIZE/SW_MINIMIZE)`、fullscreen 保存/恢复 `WINDOWPLACEMENT` 并 `WS_POPUP` + monitor rect、`SetWindowPos` 位置、`WS_POPUP`/`WS_OVERLAPPEDWINDOW` borderless 和 `WM_GETMINMAXINFO` 最小 client 尺寸；已用 Zig `x86_64-windows-gnu` 交叉编译到对象且 0 警告（2026-12-12），尚无 Windows 真机 GUI smoke |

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
| **Linux x86_64** | GTK3 + `GtkGLArea` 真实创建 id `0..15` 多窗口：`native/shim.c` 每窗口独立 window/GL area/IM context 与事件路由，`native/gl.c` 每窗口独立 GL surface/context、command queue、texture cache、VBO/program。`tests/smoke/multiwindow_linux_smoke.sh` 在 Xvfb 下打开两窗口、截图、关闭 A 后 B 像素分布不变、关闭 B 后进程退出 0；CI 断言正向 marker 并运行该 smoke。X11/EGL 与 Cairo 回退仍仅 id 0，id>0 打印精确后端诊断并 fail-closed |
| **portable/Web** | portable 的同名 ABI 全部 fail-closed 并打印精确原因；Web 不使用 native 窗口 API |

键盘事件在 `core/core.n` 的 `key_ev_t` 中携带 `shift/ctrl/alt/meta/repeat`。
Native 宿主只在焦点节点存在对应方向的 handler 时派发；keyup 必须匹配同一
keydown token，因此 IME 文本提交不会伪造 keyup。`meta` 表示平台 Meta 修饰键：
Linux 为 Super/Mod4，macOS 为 Command，Windows 为 Win 键；`ctrl` 只表示
Control。当前证据边界如下：

| 平台 | keydown/keyup | repeat | 运行时证据 |
| --- | --- | --- | --- |
| **Linux GTK/X11** | 两者均已接线 | 比较同一 keysym 的连续按下 | `tests/smoke/keyboard_linux_smoke.sh` 在 GTK 与 X11 下真实通过 |
| **macOS arm64** | `keyDown:`/`keyUp:` 已接线，物理键到逻辑 token 有匹配表 | `NSEvent.isARepeat` | 源码与 CI 编译检查；尚无独立 Aqua 键盘 smoke |
| **Windows x86_64** | `WM_KEYDOWN`/`WM_KEYUP` 已接线，虚拟键到逻辑 token 有匹配表 | `lParam` bit 30 | 源码与 CI 编译检查；尚无真实 GUI 键盘 smoke |

托盘、深链接、最近文档和 start-at-login 在下一节的桌面 shell 服务中提供；它们与
多窗口生命周期共用 window id 和桌面事件通道。

## Monitor、工作区与 DPI 枚举

`naxui.native` 暴露值语义的 monitor 查询，不把多屏信息硬编码进布局：

```nax
var count = native.monitor_count()
var primary = native.primary_monitor()
var home = native.window_monitor(0)
var scale = native.window_scale_milli(0)
for int index = 0; index < count; index += 1 {
    var info = native.monitor_info(index)
    if info.valid {
        println(fmt.sprintf(
            'monitor %d: %d,%d %dx%d work=%d,%d %dx%d scale=%d primary=%d',
            index, info.x, info.y, info.width, info.height,
            info.work_x, info.work_y, info.work_width, info.work_height,
            info.scale_milli, info.primary,
        ))
    }
}
```

契约：

- `monitor_count()` 返回可枚举的 monitor 数，最多 16；后端无法枚举时返回 `0`，
  调用方应 fail closed，而不是假设存在一块默认屏幕。
- `monitor_info(index)` 的几何是 top-left 坐标；GTK/macOS 当前是逻辑点，
  Win32 当前是 DPI-aware 物理像素，调用方用 `scale_milli` 换算。`work_*` 是
  排除平台可用 dock/taskbar 后的工作区；X11/XRandR 不暴露工作区 inset 时显式
  等于 monitor 矩形，不伪造任务栏。Windows per-monitor V2 与统一逻辑坐标仍是
  待完成项。
- `scale_milli` 是 scale × 1000（`1000`=1x、`1500`=1.5x、`2000`=2x）；
  `window_scale_milli(id)` 优先返回窗口实际 DPI/backing scale。
- 非法索引返回无效值；`primary_monitor()` 在无 monitor 时为 `-1`。窗口查询
  `window_monitor(id)` 在窗口不存在时为 `-1`。
- 该 API 只描述 monitor，不改变已有窗口布局；真正的 mixed-DPI 重排仍由视图
  根据 scale 自行处理。

| 平台 | 实现与证据 |
| --- | --- |
| **Linux GTK3** | 优先 `GdkDisplay/GdkMonitor`：逻辑 geometry、`gdk_monitor_get_workarea`、`gdk_monitor_get_scale_factor`、primary 和 `gdk_display_get_monitor_at_window`。`tests/smoke/monitor_linux_smoke.sh` 在 Xvfb 下真实通过 1x 与 `GDK_SCALE=2`：后者 geometry `640x512`、`scale_milli=2000`，换算回 `1280x1024` 物理屏幕 |
| **Linux X11/EGL/Cairo** | 通过 `dlopen("libXrandr.so.2")` lazy 加载 XRandR 1.5 `XRRGetMonitors`，没有硬链接依赖；窗口所属 monitor 用 root 坐标命中。同一 smoke 的 `x11-1x` 通过；工作区等于 monitor rectangle |
| **Windows x86_64** | `EnumDisplayMonitors`/`GetMonitorInfoW` 提供 geometry、work area、primary；lazy `Shcore!GetDpiForMonitor` 与 `user32!GetDpiForWindow` 提供 scale；`MonitorFromWindow` 定位窗口。已通过 Zig `x86_64-windows-gnu -std=c11 -Wall -Wextra -Werror` COFF 编译，尚无 Windows GUI 运行时证据；当前坐标仍为 DPI-aware 物理像素，per-monitor V2 与逻辑坐标转换未完成 |
| **macOS arm64** | `[NSScreen screens]` 枚举、`visibleFrame` 工作区、`backingScaleFactor`、`window.screen` 定位；坐标系转换成 primary 左上 origin。源码已写入，但当前 Linux 主机无 macOS 工具链与 Aqua，未编译、未运行 |
| **portable/Web** | portable 全部返回 `0/-1` fail-closed；Web 不使用 native monitor API |

证据：`docs/evidence/linux-monitor-20261212/`。边界是 Xvfb 只有一块屏幕，
`GDK_SCALE=2` 是模拟 scale 而非物理 HiDPI；真实多屏 hotplug、mixed-DPI 和
Windows/macOS 运行时仍未验证。

## 桌面服务

菜单是 Nax 值：`menu_item_t` 带稳定 `id`、`label`、`accelerator`、`normal/checkbox/radio/separator/submenu` 类型、`checked`、`disabled`、children 和 Nax callback；`menu_bar`、`context_menu`、`set_menu_bar`、`set_context_menu`、`popup_context_menu`、`menu_supported` 都由 `desktop/desktop.n` 暴露。选择菜单项只投递一个桌面事件码，不把回调指针塞进平台菜单；Nax 循环重建视图并更新 `signal`。

平台矩阵如下；“实现/构建”不等于交互式运行时证据。

| 平台 | 菜单 | 文件/消息对话框 | 通知 | 全局快捷键 |
| --- | --- | --- | --- | --- |
| **macOS arm64** | 真实 `NSMenu`/`NSMenuItem`：App/Edit、custom、nested submenu、separator、checkbox/radio、Command 快捷键；右键和显式 popup | 主线程真实 `NSOpenPanel`/`NSSavePanel`/`NSAlert` | 实现 `UNUserNotificationCenter` 路径；raw 非 bundle 二进制无 `CFBundleIdentifier`，`supported=false` 且 fail-closed；`.app` 身份、UserNotifications usage 与 authorization 尚未验证投递 | 真实 Carbon `RegisterEventHotKey` 注册/注销；自动化证明登记与进程内 callback，物理全局按键需按 bring-up runbook 手测 |
| **Windows x86_64** | Win32 `HMENU` 菜单栏/右键菜单、submenu、separator、checked/disabled 和 accelerator table；CI 仅构建/静态 marker，未做交互式 Win32 GUI 验证 | `GetOpenFileNameW`/`GetSaveFileNameW`、动态 `TaskDialogIndirect`，受限按钮集回退 `MessageBoxW`；未做交互式运行时验证 | 明确 unsupported：需要 packaged app identity 和 WinRT/AppUserModelID toast 集成 | 真实 `RegisterHotKey`/`UnregisterHotKey` 路径；未做交互式运行时验证 |
| **Linux x86_64** | 明确 unsupported：当前 GTK shim 不伪造菜单，返回 blocker | GTK3 file chooser/message dialog 在 GTK 窗口路径可用；当前 PR 仅编译，无线程化运行时证据 | 明确 unsupported：未实现 `org.freedesktop.Notifications` D-Bus/portal 客户端 | X11 `XGrabKey`/`XUngrabKey` 路径；Wayland 明确 blocked（需要 XDG Desktop Portal GlobalShortcuts）；CI 仅编译，无运行时证据 |
| **Web / portable** | unsupported，返回 `false` + blocker | unsupported，返回 `false`/`-1` + blocker | unsupported | unsupported |

macOS 的 Aqua smoke 会验证真实菜单栏、右键 `NSMenu` popup 截图、嵌套/checkbox/context callback、`NSOpenPanel`/`NSSavePanel`/`NSAlert` 取消/第二按钮、hotkey 注册/注销和 callback 生命周期。合成菜单选择不作为通过条件；真实右键和物理 `Cmd+Shift+K` 的手册步骤见 [`docs/macos-bringup.md`](../docs/macos-bringup.md)。

## 桌面 shell 服务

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
[`tests/smoke/desktop_shell_macos_smoke.sh`](../tests/smoke/desktop_shell_macos_smoke.sh)，
截图在 [`docs/screenshots/readme/native-tray-deeplinks.png`](../docs/screenshots/readme/native-tray-deeplinks.png)。
raw 非 bundle 二进制仍无通知/深链接/recent/start-at-login identity；`set_tray` 可走真实
`NSStatusItem`。

## 桌面应用生命周期

这一层把桌面 shell 推进到可交付应用所需的单实例、文件关联、文档、退出保护和进程内
relaunch。Nax 文档模型是 NaxUI 自有的值模型，不是 `NSDocument` 子类；macOS 仅把
最近文档写入系统 `NSDocumentController` store。

### 单实例与二次启动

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

### `.naxdoc` 文档格式与 Documents API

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

### quit-cancel 与 relaunch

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

### Dock menu 与平台矩阵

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
[`tests/smoke/desktop_lifecycle_macos_smoke.sh`](../tests/smoke/desktop_lifecycle_macos_smoke.sh)
生成，artifact 在 `build-macos/smoke/desktop_lifecycle/`，Dock menu 截图在
[`docs/screenshots/readme/native-desktop-lifecycle.png`](../docs/screenshots/readme/native-desktop-lifecycle.png)。
smoke 会打包并 `lsregister` `.app`，检查 document type/UTI/URL scheme；本机未安装
`duti`，因此没有修改或断言默认 `.naxdoc` handler，实际 blocker 写入 `summary.txt`。
`NAXUI_MACOS_AQUA_SMOKE=1 ./scripts/test-nax-macos.sh` 的纯 Nax 部分上次 macOS
macOS 实测为 **259/259**；2026-12-12 Linux pinned 全量为
`tests/tests.n` **67/67**、总计 **328/328**（含文本测量缓存 4 项、layout/arrange/paint 整树缓存 20 项、float 常量 2/2、fuzz 5/5、事件传播 15/15、select popup 可访问菜单回归），
尚未在 macOS 复跑。overlay 场景还在干净的 `build-macos/smoke/overlays-clean-2`
输出目录以独立 smoke 完成 full `SUMMARY PASS`，并生成了公开 AX 剪枝、
dialog/popover state 和 toast live-region 断言。此次没有把完整 Aqua driver
序列作为一个命令重新全绿，因此 lifecycle 证据仍以独立 smoke 为准。
Windows/Linux 的 CI 只做编译/静态检查，不冒充 GUI 运行时证据。

明确未交付：崩溃恢复、自动保存、文件锁/外部修改冲突检测、iCloud/
`NSDocument` 版本浏览、Windows/Linux 未验证的 GUI 路径、delta update、以及
未保存文档跨进程恢复。

## 工具链与交付

- `scripts/bootstrap-nax.sh` / `bootstrap-nax.ps1` 下载并校验固定 Nax tarball，生成运行时和编译器。
- `scripts/test-nax.sh` / `test-nax.ps1` / `test-nax-macos.sh` 运行核心、键盘、事件传播、rich text、markdown、rich editor、alignment、layout primitives、Web layout serializer、RTL/transform/transition、float 常量、widgets、控件广度 wave 1、Web 控件语义、overlays、tooltip、visuals、accessibility labels、desktop、multiwindow、desktop_shell、desktop_lifecycle、SVG 和 fuzz 测试；2026-12-13 Linux pinned 全量结果分别为 **67/67**、**8/8**、**15/15**、**15/15**、**14/14**、**18/18**、**9/9**、**21/21**、**2/2**、**13/13**、**2/2**、**26/26**、**13/13**、**8/8**、**20/20**、**10/10**、**12/12**、**1/1**、**4/4**、**7/7**、**7/7**、**14/14**、**17/17** 和 **5/5**（共 **328/328**）。
- `scripts/package-native.sh` / `package-native.ps1` 生成含 `naxui-native`、README、DESIGN、`package.toml` 和 `BUILD_INFO` 的归档，并写出 SHA-256。
- macOS 默认 ad-hoc `codesign`；只有提供 Developer ID/公证凭据时才执行真实签名和 `notarytool --wait`。Windows `signtool` 签名带 RFC 3161 时间戳。
- `scripts/package-macos-app.sh` 生成可运行 `NaxUI.app` 和带 Applications symlink 的 DMG；`scripts/package-linux-packages.sh` 生成 deb/rpm；`scripts/package-windows-installer.ps1` 生成 per-user NSIS 安装器。
- `scripts/naxui-update.sh` 提供 POSIX 运行时更新器：`check`、`stage`、`apply`、`rollback`、`status`；验证 manifest Ed25519 签名、keyring 多 key、size/SHA-256、稳定 semver、tar.gz 安全解包、staging、backup 和原子/可恢复替换。它不包含后台调度、delta 或 Windows updater；详见 [`docs/updater.md`](../docs/updater.md)。
- `scripts/make-update-manifest.sh` / `verify-update-manifest.sh` 保留为发布清单生成/验证器，与运行时 updater 使用同一 schema 和签名约定。

## 示例

- [`examples/web_counter/web_counter.n`](../examples/web_counter/web_counter.n)：服务端渲染的计数器、受控输入和逐键事件。
- [`examples/native_counter/native_counter.n`](../examples/native_counter/native_counter.n)：原生窗口、IME、多行输入、进度条和无头快照。
- [`examples/todo/todo_core.n`](../examples/todo/todo_core.n)：Todo 共享状态、视图和事件逻辑；Web 入口 [`todo.n`](../examples/todo/todo.n)，原生入口 [`native.n`](../examples/todo/native.n)。
- [`examples/showcase/showcase.n`](../examples/showcase/showcase.n)：Astryx dark 默认主题下的布局、控件和样式组合展示入口。
- [`examples/astryx_proto/desktop/desktop.n`](../examples/astryx_proto/desktop/desktop.n) / [`examples/astryx_proto/site/site.n`](../examples/astryx_proto/site/site.n)：111 个组件、11 个分组的 Astryx 组件目录；共享视图在 [`examples/astryx_proto/view/view.n`](../examples/astryx_proto/view/view.n)，Native 与 Web 使用同一组 `astryx_dark_tokens()`；[真实 X11 窗口截图](../docs/evidence/astryx/native-catalog-live.png)。
- [`examples/widgets/widgets.n`](../examples/widgets/widgets.n)：tabs、table、10,000 行虚拟列表和原生快照/窗口。
- [`examples/widgets_web/widgets_web.n`](../examples/widgets_web/widgets_web.n)：Web 端的语义 tabs、真实 table 和 scrollTop 虚拟列表。
- [`examples/form_widgets/form_widgets.n`](../examples/form_widgets/form_widgets.n)：radio/switch/slider/普通/搜索/多选 select/tree 的值语义 native 示例，包含快照和真实窗口入口；[真实 macOS 窗口截图](../docs/screenshots/readme/native-form-widgets.png)、[搜索过滤](../docs/screenshots/readme/native-form-widgets-search.png)、[无匹配空态](../docs/screenshots/readme/native-form-widgets-search-empty.png)、[多选](../docs/screenshots/readme/native-form-widgets-multi.png) 和 [radio roving focus](../docs/screenshots/readme/native-form-widgets-radio.png)。
- [`examples/controls_wave1/controls_wave1.n`](../examples/controls_wave1/controls_wave1.n)：8 个控件广度 wave 1 控件、键盘操作说明和状态回调；[真实 macOS Aqua/Metal 窗口截图](../docs/screenshots/readme/native-controls-wave1.png)，点击/键盘/hover/焦点证据和 11 张截图由 [`tests/smoke/controls_wave1_macos_smoke.sh`](../tests/smoke/controls_wave1_macos_smoke.sh) 写入 `build-macos/smoke/controls_wave1/`。
- [`examples/rtl_transform/rtl_transform.n`](../examples/rtl_transform/rtl_transform.n)：LTR/RTL 切换、逻辑 inset/padding、row/grid 镜像、start/end 文本对齐、translate/scale/rotate、变换后命中和显式 transition；真实 macOS Aqua/Metal 截图与键盘/点击证据在 [`docs/screenshots/readme/native-rtl-transform.png`](../docs/screenshots/readme/native-rtl-transform.png) 及同目录交互态，smoke 日志/controls/BMP stats 在 `build-macos/smoke/rtl_transform/`。
- [`examples/layout_primitives/layout_primitives.n`](../examples/layout_primitives/layout_primitives.n)：sibling z-index、四边 sticky、横向/双轴滚动、Native 横纵 scrollbar 和 CoreText baseline 的 native 示例；[真实 macOS 窗口截图](../docs/screenshots/readme/native-layout-maturity.png)，smoke 日志/controls/关键截图在 [`docs/evidence/layout-maturity/`](../docs/evidence/layout-maturity/)。
- [`examples/scroll_interaction/scroll_interaction.n`](../examples/scroll_interaction/scroll_interaction.n)：Native 自定义 track/thumb 拖动与页进、inner→outer→root 键盘滚动、输入/select/tree 保留自身按键语义；[真实 macOS Aqua 窗口截图](../docs/screenshots/readme/native-scroll-interaction.png)，日志、controls 与 PNG/BMP stats 写入 `build-macos/smoke/scroll_interaction/`。
- [`examples/svg/svg.n`](../examples/svg/svg.n)：受限 SVG 子集、viewBox meet、uniform transform、opacity 和真实 CoreGraphics 光栅；`--dump` 输出 canonical geometry，`--snapshot` 输出 PNG，真实 Aqua 截图由 [`tests/smoke/svg_macos_smoke.sh`](../tests/smoke/svg_macos_smoke.sh) 生成。
- [`examples/rich_text/rich_text.n`](../examples/rich_text/rich_text.n)：bold/italic/size/theme token/literal color 的值语义 runs；共享视图在 [`rich_text_core.n`](../examples/rich_text/rich_text_core.n)，native 入口为 [`native.n`](../examples/rich_text/native.n)，[真实 macOS 窗口截图](../docs/screenshots/readme/native-rich-text.png)。
- [`examples/rich_editor/rich_editor.n`](../examples/rich_editor/rich_editor.n)：受控 styled runs、caret/selection、跨 run 编辑和 bold/italic/color/size 工具栏；共享视图在 [`rich_editor_core.n`](../examples/rich_editor/rich_editor_core.n)，native 入口为 [`native.n`](../examples/rich_editor/native.n)，[真实 macOS 窗口截图](../docs/screenshots/readme/native-rich-editor.png)。
- [`examples/markdown/markdown.n`](../examples/markdown/markdown.n)：安全 Markdown 显示子集、nested lists/quotes、fenced code、raw HTML 转义、危险 link scheme fail-closed；共享 fixture 在 [`markdown_core.n`](../examples/markdown/markdown_core.n)，native 入口为 [`native.n`](../examples/markdown/native.n)，[真实 macOS 窗口截图](../docs/screenshots/readme/native-markdown.png)，证据在 [`docs/evidence/markdown/`](../docs/evidence/markdown/)。
- [`examples/color_emoji/color_emoji.n`](../examples/color_emoji/color_emoji.n)：简单 emoji、ZWJ family、surrounding text、wrapping 和 missing-glyph fallback，并输出 `native.color_emoji_state/font/font_path`；[真实 macOS Aqua 颜色 emoji 截图](../docs/screenshots/readme/native-color-emoji.png)，Linux Xvfb 证据 [linux-color-emoji.png](../docs/screenshots/linux/linux-color-emoji.png)。
- [`examples/color_emoji_windows/color_emoji_windows.n`](../examples/color_emoji_windows/color_emoji_windows.n)：Windows 本机 DirectWrite/D2D color-glyph 离屏 DIB 示例；[真实 Windows 11 颜色 emoji 截图](../docs/screenshots/windows/native-color-emoji-windows.png) 与 `tests/smoke/color_emoji_windows_smoke.ps1` 覆盖 simple/VS16/ZWJ/surrounding/wrapped/missing-glyph 像素。
- [`examples/overlays/overlays.n`](../examples/overlays/overlays.n)：pinned layer、modal focus trap、edge flip/clamp popover、滚动跟随、clipped trigger、toast 队列/replace-oldest 和 hover pause；真实窗口截图由 [`tests/smoke/overlays_macos_smoke.sh`](../tests/smoke/overlays_macos_smoke.sh) 生成。
- [`examples/tooltip/tooltip.n`](../examples/tooltip/tooltip.n)：button/input tooltip、fully clipped row、viewport-edge flip/clamp 和键盘焦点；native 入口为 [`native.n`](../examples/tooltip/native.n)，真实窗口截图由 [`tests/smoke/tooltip_macos_smoke.sh`](../tests/smoke/tooltip_macos_smoke.sh) 生成。
- [`examples/visuals/visuals.n`](../examples/visuals/visuals.n)：native 主题切换、动画和 PNG fixture；共享视图在 [`examples/visuals/view/view.n`](../examples/visuals/view/view.n)，Web 入口为 [`examples/visuals/web/web.n`](../examples/visuals/web/web.n)。
- [`examples/webview_bridge/webview_bridge.n`](../examples/webview_bridge/webview_bridge.n)：WebView page ↔ native 双向消息。
- [`examples/desktop/desktop.n`](../examples/desktop/desktop.n)：真实菜单栏/右键菜单、Open/Save/Message 对话框、通知按钮和 `CmdOrCtrl+Shift+K` 全局快捷键示例。
- [`examples/desktop_shell/desktop_shell.n`](../examples/desktop_shell/desktop_shell.n)：托盘状态/动作、deep-link 日志、recent-document add/clear/query 和 start-at-login toggle，并对 unsupported host 显示 blocker。
- [`examples/desktop_lifecycle/desktop_lifecycle.n`](../examples/desktop_lifecycle/desktop_lifecycle.n)：单实例 handoff、cold/running open-file/open-url、`.naxdoc` 编辑/Save/Save As/Close、dirty quit-cancel、relaunch 和真实 Dock menu；Aqua smoke 截图见 [`docs/screenshots/readme/native-desktop-lifecycle.png`](../docs/screenshots/readme/native-desktop-lifecycle.png)。

