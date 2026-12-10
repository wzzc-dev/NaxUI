# NaxUI 设计札记

这份文档记录 0.2 / 0.2.1 / 0.2.2 / 0.2.3 / 0.2.4 / 0.2.5 / 0.2.6 版本为什么这样切分，以及哪些地方是刻意留下的扩展点。

## 1. 先让节点树成为 Nax 的值

Nax 的 `struct` 默认是值语义，`new` 才显式分配堆对象。GUI 框架如果强迫用户维护一棵长期存活的引用树，就会很快遇到别名、生命周期和“谁负责销毁”的问题。NaxUI 的选择是：

- `node_t` 是普通 `struct`，字段包含 `[node_t] children`；
- 所有修饰符都是 `fn node_t.xxx(self, ...):node_t`，返回新值；
- 视图函数每次返回一棵完整的新树，旧树交给 GC；
- 只有 signal/state 这类需要跨渲染共享的对象使用 `ref<T>`。

这与 Nax 的语法气质一致：类型前置、没有隐藏的 builder、没有 `this` 生命周期。`with_children([...])` 就是数组字面量，事件就是闭包，读起来像在写数据而不是配置框架。

## 2. 为什么是 immediate mode，而不是保留树 + diff

NSGo 的“组件只运行一次、signal 只更新读取它的部分”适合超大界面，但需要更复杂的依赖追踪和节点身份管理。NaxUI 0.2 优先验证一条更短的路：

1. 事件到达；
2. 执行事件闭包，更新 signal/普通 struct；
3. 重新执行视图函数，得到新树；
4. 重新布局、重绘。

优点：

- 行为可预测，测试只需比较树/布局；
- 没有 diff 算法，也没有“组件是否应该重跑”的心智负担；
- Nax `.n` 有 GC，重建小树的成本可以接受。

缺点：

- 大树会重复布局/绘制；
- 输入焦点、光标、动画需要额外的身份保持（例如 `node_t.key` 和路径）。

NaxUI 0.2.1 已经用稳定下标路径保持交互身份：Web 在根片段替换后按 `data-path` 恢复输入焦点、光标和选区，Native 用焦点路径在 `box_t` 树中画焦点框，并把按键/IME/鼠标转换成同一套 `input_event`。还没有做的是局部 diff、动画状态保持和按路径的增量更新；`signal_t<T>` 的 subscriber 列表留作这些工作的插入点。

## 3. 事件是 union，不是字符串 switch

Nax 支持 tagged union 与 `match ... is T v ->` 绑定。NaxUI 把点击、输入、状态变化建模为：

```nax
type event_t = union {
    click_ev_t click
    input_ev_t input
    change_ev_t change
    select_value_ev_t select_value
    range_value_ev_t range_value
    toggle_ev_t toggle
    scroll_ev_t scroll
}
```

这比 `{type: string, payload: any}` 更贴近 Nax：编译器能检查分支，新增事件类型时 `match` 会强制更新。Web 把表单字符串解析成 `event_t`，Native 把 X11 键盘/滚轮/拖动事件转换成同一套 `event_t`，headless 直接构造它。`scroll_ev_t` 带像素增量，供滚动容器更新 `scroll_y`；`range_value_ev_t` 承载 slider 的量化整数，`select_value_ev_t` 承载 radio/select/tree 的扁平索引，`toggle_ev_t` 承载 tree disclosure 的 path/index/expanded 组合。

## 4. canvas_t 是后端的唯一契约

核心绘制不直接调用 Cairo，而是面向：

```nax
type canvas_t = interface {
    fn clear(...)
    fn rect(...)
    fn stroke(...)
    fn line(...)
    fn text(...)
    fn image(...)
    fn svg(...)
    fn push_clip(...)
    fn pop_clip()
}
```

九个原语足够画出当前组件，`push_clip`/`pop_clip` 让滚动视口裁剪不泄漏到后端实现里。`native.surface_t`、`gpu.surface_t` 把它们转发给各自的 C shim，测试里的 `fake_canvas_t` 只计数。未来加终端后端，不需要改 `core.paint`。文本批处理是后端内部细节：Native 在 select 弹层和 floating overlay surface 边界调用 `nu_flush_text`，macOS 将已排队 glyph 落到软件帧缓冲，Linux GL 立即绘制当前 shape/image/text 批次，Cairo、Windows DirectWrite/D2D 和 GDI 回退本身已顺序绘制；这不增加 `canvas_t` 公共原语。

### 4.1 SVG：受限图形子集，不是 XML/CSS 浏览器

SVG 是布局树中的普通值节点，不是保留的对象，也不是第二个 DOM。`ui.svg(markup)` /
`ui.svg_file(path)` 在构造 `node_t` 时把受限源解析成 `svg_doc_t`，节点同时保存
viewBox、约分后的 intrinsic 比例、shape 记录、可诊断 warning 和供后端消费的
canonical 命令流。尺寸仍走 `.w()` / `.h()` / `.size()` / `.fill()` 等既有修饰符；
只设置一轴时按 viewBox 比例推导另一轴。`node_t.svg_error()`、
`svg_warnings()`、`svg_ignored_count()` 暴露解析结果，不通过异常或平台对象泄漏状态。

**精确语法子集**

- 元素：`svg`、`g`、`rect`、`circle`、`line`、`polyline`、`polygon`、`path`。
  `rect` 只有直角；`rx` / `ry` 不实现并记录 ignored warning。`g` 只继承并叠加
  绘制属性和 uniform transform。其他几何、text、image、use、filter、mask、
  gradient、pattern、marker、动画、nested `svg` 等均忽略并记录，或在 active
  content 列表时拒绝整份文档。
- path：只有绝对 `M`、`L`、`C`、`Q`、`Z`，允许同一命令后重复坐标组。相对命令、
  `A/H/V/S/T` 等未列入命令、缺失起始 `M`、空 `d` 都 fail closed。
- 数值：有限十进制数，支持可选符号和小数；分隔符为空白或逗号。不支持
  `e/E` 指数记法、单位、百分比、`calc()` 或其他 CSS 值语法。
- viewBox 与 transform：支持 `viewBox`；无 viewBox 时读取根 `width` / `height`，
  缺失时回退 240×160。transform 只接受可组合的 `translate(x[, y])` 与正数
  uniform `scale(s[, s])`；`rotate`、`skew`、非 uniform scale、非正 scale 和累计
  超限的缩放/平移拒绝整份文档。
- 绘制：`fill`、`stroke`、`stroke-width`、`fill-opacity`、`stroke-opacity`、
  `opacity`。颜色只接受 `none`、`transparent`、`black`、`white`、`red`、
  `green`、`blue`、`gray`/`grey`、`#RGB`、`#RRGGBB`。默认 fill 黑色、
  stroke 无、stroke-width 1；负 stroke-width 是错误，0 关闭描边。
- 属性白名单按元素检查。未使用但无害的 `xmlns`、`id`、`class`、aria/role、
  `preserveAspectRatio` 等不会被悄悄当成已实现能力，而是计入 ignored warning。

**canonical 命令流**

解析器先按 transform 烘焙所有 shape 坐标，再把结果写成有界换行文本：

```text
NAXSVG 1 <view_x> <view_y> <view_w> <view_h>
SHP
FILL <enabled> <r> <g> <b> <a>
STROKE <enabled> <r> <g> <b> <a>
WIDTH <stroke_width>
D M ... L ... C ... Q ... Z ...
END
...
DONE
```

`D` 只含解析器生成的绝对 path 命令和有限数字，因此后端不需要再解释 XML、颜色名或
transform，也不会得到用户原文。Web 不复用这个命令流做 JavaScript 绘制，而是从同一
shape 记录重建 inline `<svg><path .../></svg>`；wrapper 固定布局盒并 `overflow:hidden`，
inline SVG 使用 `viewBox` + `preserveAspectRatio="xMidYMid meet"`。所有文本、错误和
属性都经过 HTML escape，不跟随 `href`/`src`，不发出网络请求。

**后端矩阵**

| 后端 | 行为 |
| --- | --- |
| macOS arm64 native | `nu_svg` 把 `D` 解析为 `CGPath`，保存 graphics state、裁剪到布局盒、按 `meet` 缩放居中，再执行真实 `CGContextFillPath` / `CGContextStrokePath` |
| Web | 输出受限解析结果重写的真实 inline SVG；布局盒负责裁剪，`preserveAspectRatio` 负责等比例居中 |
| Linux/Windows native、GPU/Cairo、portable | `nu_svg` / `nu_gpu_svg` 显式返回 0；core 绘制 `SVG unsupported by backend` placeholder，不伪造矩形或成功状态 |

**安全与资源边界**

- 不执行 script，不实现 CSS cascade / inline style，不跟随 href、xlink:href 或 src，
  不读取外部 URL，不展开 XML entity，不解析 DOCTYPE。
- source 上限 256 KiB；嵌套 16；shape 256；总 path 段 8192；单 path 2048 段；
  polyline/polygon 256 点；单元素属性 32；单数值绝对值 1,000,000；warning 缓冲
  9000 字符。文件 loader 在读取前和解析时都检查大小。
- 未知元素、未知属性、nested active content、坏标签、坏数字、坏颜色、未闭合根、
  shape 内再嵌 shape/group 和超限输入都不会进入绘制流。

**语义边界与 provenance**

group `opacity` 通过逐 shape 的 fill/stroke alpha 近似，不是隔离透明组的合成缓冲；
重叠 fill/stroke 的视觉结果不保证与浏览器 group compositing 相同。实现没有 vendored
SVG 引擎或 rasterizer：Nax 解析器、canonical 流和 macOS CoreGraphics 桥接都在本仓库，
CoreGraphics/AppKit 使用系统框架。没有 text、rounded rect、CSS、gradients、filters、
masks、clipPath、patterns、markers、images/use、animation、fonts、external assets、
nested svg 或 `preserveAspectRatio` 变体，也没有与任意浏览器 SVG 的视觉等价声明。

证据包括 `tests/svg/svg.n` 的 17 个 core/安全/边界用例、Playwright 三引擎
`tests/web/e2e/svg.spec.js`（2 个用例 × 3 引擎），以及 `tests/smoke/svg_macos_smoke.sh`
生成的真实 Aqua 窗口截图和 geometry/raster log。hosted CI 对 Linux/Windows native
只验证显式 unsupported marker，对 macOS 验证 arm64 Mach-O、`NAXSVG` 和 CoreGraphics
symbol；Aqua 截图仍是本机 macOS 证据。

### 4.2 表单控件的值语义

第二波控件沿用同一条规则：公共 API 只产生 `node_t` 值，控件状态字段是 `value`、`checked`、`expanded`、`tree_selected`、`min_value`/`max_value`/`step`，以及 select 的 `selected_indices`/`multi`/`search_enabled`，回调是节点上的 `changes`/`selects`/`multi_selects`/`ranges`/`toggles` 数组。没有 retained widget 对象，也没有隐藏 DOM 或原生控件 wrapper。

- `ui.radio_group` 在构造时夹紧索引并生成带扁平 `value` 的 `RADIO` 子节点；`.selected(index)` 只保留一个 checked 项，`.on_select` 递归挂到组和子项，`.on_change` 只在选中事件上发出。`.item_disabled(index, true)` 跳过该项；组内由 `tab_stop` 字段维护唯一 Tab stop，选中项或首个可用项持有 `tabindex=0`，其余为 `-1`。`radio_group_step_index`/`radio_group_edge_index` 与 Native/Web 键盘共用同一套循环、跳过 disabled 和 Home/End 语义。
- `ui.switch` 的 checked 是输入值；Native 点击或焦点态 Space/Enter 发出 `change`，Web 用真实 checkbox + `role="switch"`。
- `ui.slider` 的构造、点击定位、拖动和键盘都经过 `quantize_range`，因此视图拿到的永远是整数 step 值。Native 用 `nu_event_*` 的 drag 事件更新连续拖动；Web 用原生 range input 并转发 `range` 事件。
- `ui.select_menu` 因 Nax 保留字 `select` 而改名，但语义是 combobox。普通单选路径保持既有行为：Native 弹层是 NaxUI 绘制和命中的真实 overlay，选项索引直接成为 `select_value_ev_t.value`；Web 是真实 `<select>` + `<option>`。`.searchable(true)` 只在该节点上启用搜索，`select_matches` 做大小写不敏感 substring 过滤并返回原始索引；`select_cursor_step`/`select_cursor_edge` 让 Native 和测试共用过滤后的光标移动。Web 搜索路径使用 combobox/listbox、`aria-expanded`/`aria-controls`/`aria-activedescendant` 和每项 `aria-selected`，不再输出普通 `<select>`。
- `ui.multi_select_menu(options, selected_indices)` 仍是单个 `SELECT` 节点，`multi=true`，状态是受控的 `selected_indices`。`normalize_multi_indices` 丢弃重复/越界值并稳定排序；`multi_toggle_ev_t` 只发出 `multi_selects` 回调，不隐藏修改状态。Native 绘制 checkbox 行，click/Space 切换、Enter 确认关闭；Web listbox 带 `aria-multiselectable="true"` 和每项 `aria-selected`。重复打开依赖调用方把回调结果写回 signal，因此状态语义与 Native/Web 一致。
- `ui.tree_node` 只是 `node_t` 的公开包装，`ui.tree` 在构造时递归分配扁平索引和 `tree_depth`。展开/收起只影响可见子节点，`tree_steps` 返回当前可见的路径/深度/选中/禁用/expanded 快照，供 Native 键盘、Web 初始 tabindex 和测试共用；不复制隐藏 DOM，也不维护第二棵状态树。

Native 的 select 弹层需要在同一帧内遮住之前的文本。macOS Metal 文本走队列，GL 文本也按批次绘制；两者都通过 `nu_flush_text()` 在弹层背景前落地已排队内容。Cairo 立即绘制，Windows DirectWrite/D2D 与 GDI 回退也顺序绘制，因此不需要额外 flush。搜索/多选路径把弹层内的 `select_query`、过滤后的 `select_cursor` 和 open-select 路径保存在 native window 的瞬时 interaction state 中；它们不是第二棵控件状态树，选择仍通过 `select_value_ev_t`/`multi_toggle_ev_t` 回到视图 signal。这个实现是平台绘制细节，不改变 `canvas_t`。

## 5. 布局为什么先实现 flex 子集

0.1 的 column/row 只解决“能验证”的场景：卡片、按钮行、表单、列表。0.2 参考 MyGo 的布局能力，补上了最常用的 flex 子集：主轴 `grow`/`shrink`/`basis`、尺寸 `min_*`/`max_*`、交叉轴 `fill`/`stretch`；0.2.1 再补 row wrap、grid 和滚动容器，0.2.2 把 `rows` 纳入输入框的固有高度，让多行输入走同一套两阶段布局。

实现仍然是确定性的两阶段布局：

1. `measure` 计算自然尺寸，并按 min/max 夹紧；
2. `arrange` 先累加主轴基础尺寸和 `gap`；基础尺寸优先使用 `basis`（未设置时用自然尺寸），有剩余空间时按 `grow` 权重分配并尊重 `max`，空间不足时按 `shrink` 权重收缩但不低于 `min`；
3. row wrap 按父内容宽度分行；grid 按固定列数计算单元矩形；交叉轴按 `align_t` 定位，`fill`/`stretch` 撑满父内容；
4. 滚动容器对子节点应用 `-scroll_y`，paint 与 hit-test 都使用同一裁剪矩形，避免滚出视口的节点仍能点中。

Web 端把同一组约束翻译成内联 `flex-grow`/`flex-shrink`/`flex-basis`/`min-*`/`max-*`/`align-self`/`flex-wrap`/`grid-template-columns`，让两个后端的意图保持一致。文本换行按 UTF-8 字符做贪心切分，CJK 不会因为按字节切而出现乱码。

虚拟列表沿用同一个即时模式：调用方传入当前 `scroll_y`，`ui.virtual_list` 在每次视图重建时只物化可见窗口加少量 overscan，行位置按全局 index 与 item height 计算，Native 和 Web 都复用已有滚动裁剪。新增的 aspect/absolute/sibling z-index/四边 sticky/横向与双轴滚动/baseline 也沿用同一棵值树和两阶段布局，不引入 retained layout 对象。

### 5.1 布局原语与 MyGo 能力对照

`aspect`、absolute、sibling z-index、sticky、按轴嵌套滚动、scrollbar 和 baseline 的精确规则如下：

- `node_t.aspect(width_ratio, height_ratio)` 使用正整数比例。显式 `.w()`/`.h()` 优先于比例；只设置一轴时推导另一轴；两轴都显式时 aspect 是 no-op。两轴都未设置时，column/card 的已知内容宽度、row 的已知内容高度、`fill`/`stretch` 的父内容尺寸、grid 的最终单元宽度或 absolute inset 可提供已知轴。推导后再应用 min/max；夹紧可能使实际比例偏离输入比例。支持 column/card、row、row wrap、grid、overlay 非 floating 流和 absolute 子节点；Native 与 Web 的 column/row/grid 测试使用相同数值断言。
- `.z(int)` 只在同一父节点的兄弟间建立显式层级：较高 z 后绘制、后命中，z 相同保持原始子节点索引，负值合法并先绘制；父背景仍先于所有子节点。absolute 子节点参与同一 sibling 排序；`floating`/layer/overlay 仍在普通兄弟和 absolute 之后绘制/命中。该实现不是完整 CSS stacking context，不隔离祖先 context，也不处理 3D/transform、opacity/filter context 或跨祖先层级。
- `.absolute(x, y)` 和 `.absolute_inset(top, right, bottom, left)`（`-1` 为 auto）从最近祖先的 padding box 定位。NaxUI 盒模型没有 CSS border 宽度，所以当前 padding box 原点与父盒原点一致、尺寸与父盒一致；滚动容器中的 absolute 子节点会随 `scroll_y`/`scroll_x` 平移。absolute 节点退出正常主轴流，后续兄弟不预留尺寸；绘制和命中与同父普通兄弟一起按 sibling z 排序，不自动取得 overlay `floating` 的顶层语义。Web 在最近祖先输出 `position:relative`，避免 absolute 子节点错误相对更外层祖先定位。
- `.sticky(int)` 是 `.sticky_top(int)` 的兼容别名；显式修饰符为 `.sticky_top/bottom/left/right(int)`。sticky 只作用于对应滚动容器的直接子节点：top/bottom 需要纵向容器（`.scroll()` 或 `.scroll_both()`），left/right 需要横向容器（`.scroll_x()` 或 `.scroll_both()`）。自然位置未越过 sticky 线时保持自然位置；top/left 越过 `viewport_start + offset` 后固定，bottom/right 越过对侧线后固定，并在内容末端夹紧到 `content_end - child_size`。每个轴最多一个方向；同轴多次设置时最后一次 setter 确定性生效（如 top 后 bottom 则 bottom 生效）。paint、hit 和 box geometry 使用同一个调整后的位置；Web 输出对应的 `position:sticky` 边。嵌套 sticky、sticky 子节点独立滚动和任意祖先 overflow 的 CSS sticky 未实现。
- 轴向滚动的共享语义是“焦点/指针路径下最深的匹配轴可滚动节点优先”。`.scroll()` 只启用纵向，`.scroll_x()` 只启用横向，`.scroll_both()` 同时启用两轴；`scroll_to()`/`scroll_x_to()` 分别保持既有 `scroll_y`/`scroll_x` 偏移语义。Native `scroll_chain_y_at`/`scroll_chain_x_at` 处理 pointer wheel，`scroll_chain_for_focus` 处理键盘焦点，`scroll_limit_at`/`scroll_limit_x_at` 计算边界；容器只消费当前轴实际可应用的 delta，剩余部分传给父容器，两条轴互不混用。横向 delta 和 Shift+wheel 进入最近的横向链，纵向 delta 进入最近的纵向链。Web wheel handler 从 `[data-scroll]`/`[data-scroll-x]` 开始向祖先构造同序轴链，`on_scroll`/`on_scroll_x` 分别接收实际应用量；`scroll_to`、滚动恢复、根滚动和虚拟列表路径保持不变。
- 键盘 delta 由 core 的 `scroll_key_delta`/`scroll_steps_for_key` 定义：`Left`/`Right` 每步 40px 并进入横向链，`Up`/`Down` 每步 40px 并进入纵向链，`PageUp`/`PageDown` 使用对应轴 `viewport - 40`（最低 40px）；`Home`/`End` 优先从最深纵向容器到边界，只有没有纵向链时才对横向容器执行。`scroll_chain_for_focus` 跳过 hidden/disabled 与 `limit <= 0` 的容器；Native 对 slider/select/tree-item 让出按键，editable 焦点不再进入滚动链；Web 对 `input`/`textarea`/`select`/`contenteditable`/range/tree 让出默认行为。Native 与 Web 的按轴分段消费、边界和纵向根回退由 core 单测、Aqua smoke 与 Playwright 三引擎覆盖。
- Native scrollbar 是 core 布局几何的一部分，而不是独立 overlay：`scroll_extent_in_box`/`scroll_viewport_in_box` 从实际布局盒计算 extent 和 viewport，`scrollbar_geometry_node`/`scrollbar_x_geometry_node` 复用 `scrollbar_thumb_h`/`scrollbar_thumb_y` 生成纵向右 track 与横向底 track/thumb 矩形，paint、hover、drag、track page 和 hit-test 都使用同一 geometry 规则。纵向 overflow 容器在右侧保留 10px strip，横向容器在底部保留 10px strip，`scroll_both()` 同时保留两条并预留右下角角落；子内容裁剪和子节点命中排除 visible strips，track/thumb hit 在普通子节点之后加入，floating/select/tooltip 仍按既有后置层顺序处理。thumb 拖动以按下点相对 track 的位移映射回对应轴偏移，点击 track 以 viewport 为页进量并夹紧。
- Scrollbar 边界与证据：Native 自绘纵向 `.scroll()`/`.scroll_both()` 与横向 `.scroll_x()`/`.scroll_both()` track/thumb，但不包含通用 CSS scrollbar 主题、惯性/回弹、无限滚动或 OS 原生外观；Web 使用浏览器原生 overflow scrollbar，不共享 Native 绘制。macOS arm64 Aqua/Metal 有真实横向/纵向 hover、拖动、track 页进、hit 阻断、wheel 与键盘 smoke 截图；Linux/Windows 共享 Native/core 路径并通过 CI 编译，但本次没有可交互的 X11/GTK 或 Windows 桌面会话，因此不宣称 GUI parity。
- baseline 通过 `set_text_metrics` 注入 selector `0=width`、`1=ascent`、`2=descent`。`align_t.BASELINE` 只用于 row/row wrap；Web 输出 `align-items:baseline`。macOS 使用 CoreText `CTLineGetTypographicBounds`，Linux 使用 Pango logical extents，Windows 优先使用 DirectWrite `IDWriteTextLayout` metrics，失败回退 GDI `TEXTMETRICW`；portable shim 返回 `-1`。没有 metrics 的行回退到 START，绝不用常量比例或猜测的 line-height 冒充真实 baseline。当前 Aqua 证据只证明 macOS CoreText；Windows color-emoji smoke 经过真实 DirectWrite text layout/metrics，但独立交互式 baseline 证据仍只在 macOS；Linux/Windows 的其余度量覆盖仍是 backend 代码和 CI 编译路径。

下表只按 MyGo 的布局能力名对照，不声称 API 兼容：

| 能力 | NaxUI 当前实现 | 证据与剩余 gap |
| --- | --- | --- |
| aspect | `.aspect(w, h)`，两轴显式优先，推导后夹紧 | core/Web 数值测试；夹紧会破坏严格比例，未支持任意浮点比例 |
| z-index/stacking | `.z(int)`，同一父节点兄弟的显式、稳定层级；negative 合法，floating/layer 仍最后 | Native/Core/Web 正/负/零 z、同 z 顺序、嵌套父节点、absolute 与真实重叠命中；不是完整 CSS stacking context |
| absolute/attach | `.absolute(x, y)`、`.absolute_inset(...)`，最近祖先 padding box | out-of-flow、命中、裁剪、Web relative parent 测试；absolute 参与同父 sibling z 排序 |
| baseline | row/row wrap 的真实 ascent/descent baseline | macOS CoreText 运行时证据；Linux/Windows backend 代码和 CI 编译，portable fail closed |
| sticky | `.sticky()` 兼容 top；`.sticky_top/bottom/left/right()`，仅匹配轴滚动容器的直接子节点 | Native/Web 四边、单轴/双轴、越线固定、末端夹紧、裁剪和键盘路由；同轴最后 setter 生效；嵌套 sticky 未实现 |
| nested scroll | 纵向 `scroll` 与横向 `scroll_x` 各自 inner→outer；`scroll_both` 两轴；wheel/keyboard 按轴 chain | core/Native/Web 最深层路由、分段消费、边界、Shift/横向 delta 与纵向根回退；Aqua smoke + Playwright 三引擎 |
| scrollbar | Native 纵向 + 横向 track/thumb、拖动/页进/hover、双轴角落与 hit strip；Web 原生 overflow | macOS Aqua 真实双轴交互；Linux/Windows 仅共享代码/CI 编译，不声明 GUI parity |

### 5.1.1 方向解析、受限 transform 与 transition

方向不是每个绘制分支各自猜一次，而是在布局/序列化/a11y 前对整棵树做一次值语义解析：

1. `resolve_directions` 从根开始以 LTR 为默认，节点显式 `.direction(...)` 覆盖继承值，子树继承最近的显式值，离开子树后恢复祖先方向。解析结果写入 `resolved_direction`，布局、裁剪、命中、焦点、Web `dir` 和 Native a11y 都读取它。
2. `.text_direction(...)` 独立解析为 `resolved_text_direction`；未设置时等于布局方向，设置后只改变该文本节点的测量、换行、start/end 对齐、caret/selection 和绘制，不镜像兄弟布局。文本仍使用真实后端 metrics；方向解析不会把 UTF-8 文本改写成反转字符串。
3. 逻辑 padding/margin 在布局前映射为 left/right。`padding_start/end` 只覆盖 `.pad()/.pad_xy()` 中对应的一个物理侧，`.margin_start/end` 在 RTL 交换左右；`inset_start/end` 只覆盖 `absolute_inset` 同一物理侧，另一侧保持显式物理值。这样物理 API 和逻辑 API 可以同时存在，且没有“后写整个 shorthand”式覆盖。
4. row 主轴、row wrap 的行内排列、grid 的列填充和 column/row/text 的逻辑 start/end 对齐共用这个方向值。absolute inset、滚动跟随、裁剪、hit 和 focus chain 仍读取布局后的同一几何，不在 draw 阶段单独翻转。

受限 transform 是在布局完成后叠加的视觉层，而不是新的布局输入：

- 只公开 `translate`、正数 `scale_centered` 和有限 `rotate_centered`。固定组合顺序为 translate → centered scale → centered rotate；布局盒、兄弟占位和 sibling z 顺序不变。scale 夹紧到 `[0.01,100]`，rotate 夹紧到 `[-3600,3600]` 度；NaN/非法 scale fail closed 到 identity，NaN rotate 到 0。
- `resolved_transform`/`hit_transform` 使用同一变换参数生成命中逆变换、AABB、裁剪 quad 和 a11y bounds；旋转在纯 Nax hit 数学中量化为整度，Web 保留 CSS 的小数角度，macOS 保留 CoreGraphics 浮点 CTM，这是文档化的视觉差异而不是像素 parity 承诺。
- Web 用固定顺序 CSS `transform` 和 `transform-origin:center`；macOS 用 CoreGraphics CTM 与变换后的裁剪 quad；文本继续走真实文本绘制路径，不用 bitmap/伪文本。无共享变换路径的 Linux GTK/X11、Windows DIB 和 portable 返回 `nu_transform_supported()==0`，绘制保持 identity、命中保持同一坐标空间，明确 fail-closed，不伪造“看起来动但点不到”的节点。
- transform 不创建新的 stacking context、3D/透视、任意矩阵、skew 或独立 transform-origin；popover/modal/toast 的现有 sibling layer 顺序和裁剪边界仍是唯一层级规则。

transition 也是显式值语义：

- `transition_t` 记录 duration/easing 与 background、foreground、border、opacity、transform 开关；只有显式 `.transition(...)` 的节点参与，普通控件不默认动。
- `transition_tree(previous, next, at_ms)` 按 sibling index/kind 匹配节点，以 `previous` 在 `at_ms` 的当前视觉值作为起点，目标是 `next` 的状态值。状态树仍是唯一真源；快速更新会从当前插值值重新出发，不保留旧动画，也不创建宿主 timer。数值/颜色插值由已有 `ui.clock`/motion clock 驱动，Native 在动画期间继续按当前逻辑状态处理输入。
- Web 只序列化 CSS transition；`prefers-reduced-motion: reduce` 下关闭 transition 并立即显示目标。Native 从平台 motion setting 调用 `ui.set_motion_reduced`，reduced motion 时 `transition_tree` 直接返回目标树。结束值精确等于状态目标值，不依赖浮点累加或 DOM retention。
- 未实现任意 CSS transition-property 列表、delay、per-property duration、spring/keyframe timeline 或布局尺寸动画；这些边界不改变现有 overlay/scroll/form 事件和焦点契约。

### 5.2 富文本 runs：值语义、真实 advance 与显式回退

富文本没有引入 retained editor，也没有新增 `canvas_t` 方法；该接口在 SVG 之后仍保持既有的九个原语。`text_run_t` 是普通 `struct`，保存 `text`、`is_bold`、`is_italic`、可选 `font_size`、literal color 或 theme token；`ui.text_run` 和链式 builder 都返回值。`ui.rich_text(runs)` 把 run 数组复制进新的 `node_t`，并把 `rich_plain_text(runs)` 同时写入 `node_t.text`。因此 `ui.text` 仍是原来的 `TEXT` 节点，现有 plain text ABI/行为不变；`RICH_TEXT` 只复用已有 plain projection 供 accessibility、默认 label 和 hit-test 使用。

布局不能使用旧的 bold-only 文本度量，因为旧签名无法表达 italic。`core` 因此增加一个独立的 `rich_text_metrics_fn_t`（selector `0=width`、`1=ascent`、`2=descent`）；Native 在布局前安装 `nu_measure_text_styled`，macOS 走 CoreText 的 italic font descriptor，Linux 走 Pango style，Windows 优先走 DirectWrite italic text format，失败回退 GDI italic font。`wrap_rich_text` 按 run 收集 UTF-8 codepoint，每个 codepoint 用带 run 样式的真实 advance 累计；显式 `\n` 结束一行（包括空行），空格作为 `pre-wrap` 内容保留并计入 advance。换行是 greedy codepoint-boundary，不按字符数、字节数或固定列宽切分。每行高度是行内最大字号乘 `14/10`，因此段落仍保持既有 `1.4` line-height；start/center/end 使用同一行宽计算 x，`BASELINE` 仍只作为 row/row wrap 的交叉轴对齐。

绘制时 `paint_alpha` 逐段累加 x，并通过额外的 `rich_text_draw_fn_t` 传入 `(x, y, text, size, bold, italic, color, alpha)`。这个 hook 不扩展现有 `canvas_t`；Native 的 `nu_text_styled` 把 italic 传给 CoreText/Pango/Cairo/DirectWrite/GDI 的字体选择。某个后端没有安装 hook，或 hook 返回 0 时，paint 明确回退到 legacy `canvas_t.text`：size、bold 和 foreground 仍可保留，但 italic 无法表达，因此调用 `note_rich_text_style_loss()`，由 `rich_text_style_loss_count()` 暴露累计次数，`reset_rich_text_style_loss()` 清零。portable 和未接 hook 的 headless/自定义 canvas 不会被描述为真实 italic 渲染。

Web 不经过 core 的贪婪换行，而是把同一棵 run 树序列化为 `.nax-rich-text` div + 每 run 一个转义后的 semantic `<span>`；容器 `white-space:pre-wrap`、`line-height:1.4` 和 `text-align` 保持段落语义，span 分别输出 bold、italic、`font-size`、`var(--nax-color-*)` 或 `rgb(...)`。浏览器使用自身真实字体度量换行，因此 Web 与 Native 的断行位置不承诺逐像素一致，但样式和 plain projection 同源。

证据边界：单元测试覆盖 value semantics、token/literal color、style boundary wrapping、explicit/empty lines、pre-wrap spaces、mixed-size metrics、line-height、alignment、styled hook 参数、fallback/style-loss、a11y/plain projection、Web spans 和 legacy `ui.text`；Playwright 三引擎验证 Web semantic spans、computed styles、explicit newlines 和 visual wrapping；`tests/smoke/rich_text_macos_smoke.sh` 用真实 Aqua/Metal 窗口与截图验证 macOS 运行时。Linux/Windows 的 styled 路径由 CI 编译/static 覆盖，当前没有独立交互式 rich GUI 证据。该 primitive 本身仍不包含 editor、selection/caret，也不解析 Markdown/HTML（安全 Markdown 显示另见 §5.4，由独立的 `ui.markdown` 节点工厂提供）；不支持 bidi overhaul、remote font、underline/link/background、per-run paragraph alignment，也不做 combining mark/emoji ZWJ grapheme-cluster shaping；可编辑值另见 §5.3，两者不共享 retained editor 状态。

### 5.3 可编辑富文本：受控值模型与真实输入路径

`ui.rich_editor` 没有把 `ui.rich_text` 升级成 retained editor。两者是不同节点和不同值边界：

- `RICH_TEXT` + `[text_run_t]` 仍是只读 paragraph primitive；它不接受 anchor/caret、不派发 editor change，也不会因 editor 改动而改变 plain text ABI。
- `RICH_EDITOR` + `rich_editor_t { runs, anchor, caret }` 是独立可编辑值。`runs`、`anchor` 和 `caret` 都是普通值；caret/anchor 是 plain projection 中的 UTF-8 byte offset，允许 anchor 大于 caret 表示反向选择。构造、反序列化、布局和每次 edit 都规范化 selection，并夹到真实 UTF-8 codepoint boundary。

规范化是序列化的前提。`rich_editor_merge_runs` 先丢弃空 run，再只合并相邻且 `bold/italic/font_size/color_set/token/r/g/b/a` 完整 tuple 相同的 run；任何 style 边界都保留。`rich_editor_normalize` 在合并后的 plain projection 上夹紧 anchor/caret，因此非法负值、越过末尾或落在 UTF-8 中间字节的值都会得到确定结果。空文档是 `runs=[]`、anchor=0、caret=0 的合法值。

编辑操作全部是 `rich_editor_t -> rich_editor_t` 纯函数：insert/replace selection、Backspace/Delete、跨 run 删除、Enter/newline、左右移动、Shift 扩展、Home/End、上下行、select-all、cut 和 plain-text paste。左右/删除按 UTF-8 codepoint boundary 移动，CJK 与 emoji 不会被 byte 切断；没有选区时 Backspace/Delete 删除 caret 前/后的一个 codepoint，有选区时使用方向无关的 min/max range。输入文本继承插入点之前的 run style；替换选区时继承 selection start 的 run style。

样式操作也必须保持值语义。selection 样式先在 start/end 两端拆分 run，再对相交 run 应用 bold、italic、size、literal color 或 theme token，最后合并相邻同 style run；anchor/caret 不变。没有选区时采用确定性“当前 run”规则：caret > 0 取包含 caret-1 的 run，caret == 0 取第一个 run，文档末尾取最后一个 run；空文档没有 run，样式操作原值返回。实现不保存 pending-style；下一次输入从当前 run 继承样式。这一规则由 `tests/rich_editor/rich_editor.n` 的 caret 边界用例固定，而不是依赖平台 DOM selection。

canonical serialization 是 ASCII-only 的 `rte1|anchor|caret|count|...`：每个 run 写 bold、italic、size、color_set、token、RGBA 和 UTF-8 text hex。反序列化严格校验字段数量、整数范围、token/color 范围和 hex UTF-8；坏输入返回空值 fail closed，不尝试猜测或局部恢复。round-trip 测试固定了 run 合并、style 边界和合法 selection。

Web 必须保留真实浏览器编辑路径。`RICH_EDITOR` 输出语义 `<div class="nax-rich-editor" role="textbox" aria-multiline="true" contenteditable="true">`，label、hint、placeholder 走 `aria-label`/`aria-description`/`aria-placeholder`；每个 run 是 escaped semantic `<span>`，带真实 font-weight/font-style/font-size/color。typing、方向键、Shift+方向、Home/End、全选、Backspace/Delete、Enter 和 IME composition 都由浏览器输入/选区路径触发；客户端把 DOM selection 转成 UTF-8 byte anchor/caret 和 canonical editor value，经既有 `data-path` 事件通道回服务端。服务端重新执行 view 后，客户端按 path 快照恢复 selection；页面不保存第二份隐藏正文模型。重新渲染丢失 selection 时回退到服务器 `data-anchor`/`data-caret`。

paste 只接受 `text/plain`，客户端先 `preventDefault`，不会把 clipboard HTML 插入 DOM；文本随后由服务端 renderer 统一 escape。editor 本身不解析 Markdown/HTML，也不接受富 HTML paste、脚本/事件注入或不安全 DOM 导入；显示 Markdown 是独立的 `ui.markdown` 节点工厂（见 §5.4）。Playwright 在 Chromium/Firefox/WebKit 使用真实服务器、真实键盘选择和 toolbar 按钮验证 typed text、跨 run bold、italic/color/size computed style、空文本、换行、placeholder 与 textbox/ARIA；粘贴用例还断言 HTML 标签不进入 DOM 且脚本没有执行。

Native 复用既有 input 的焦点路径、window anchor/caret、`NSTextInputClient`/IMM/GtkIMContext preedit/commit、clipboard 和键盘路由，而不是新建第二套 editor 循环。`native.n` 用同一个 `rich_editor_layout`/`rich_editor_caret_at` 把点击和行内 x 映射到 byte offset，方向/Home/End/Shift 扩展、Backspace/Delete/Enter/select-all/copy/cut/paste 都通过纯函数更新 root value 后 rebuild。Native a11y 发布 textbox/multiline/value 和 UTF-16 selection start/length；smoke 用真实 Cocoa accessibility tree 检查 value 与 selection，不声称 VoiceOver 通过。

证据边界：`tests/rich_editor/rich_editor.n` 的 16 个用例覆盖空值、canonical merge、reverse selection、跨 run 删除、newline/空行、样式拆分/合并、caret-only 规则、CJK/emoji byte 移动、Home/End、copy/cut/paste、serialization、a11y 和 styled layout/caret；Web Playwright 三引擎 `tests/web/e2e/rich-editor.spec.js` 12/12 覆盖真实输入与按钮样式；`tests/smoke/rich_editor_macos_smoke.sh` 在 macOS arm64 Aqua/Metal 真实窗口中覆盖输入、CJK/emoji、Enter、跨样式选择、bold/italic/color/size、Backspace/Delete、copy/cut/paste plain text、IME commit、空文本、focus/blur、a11y selection 和截图。Linux/Windows 只有共享 core + CI 编译/static marker，不能据此声称独立 GUI parity；editor 本身不解析 Markdown/HTML（显示 Markdown 见 §5.4），不接受富 HTML paste、图片/表格、collaboration、完整 bidi、远程字体、arbitrary CSS 或真实 VoiceOver/NVDA 审计。

### 5.4 安全 Markdown 显示：封闭解析、fail-closed URL 与复用现有节点

`ui.markdown(source)` 不是通用 Markdown/HTML 引擎，也不新增 retained 渲染器。它把输入按换行切分，递归构造现有 `COLUMN`/`ROW`/`TEXT`/`RICH_TEXT` 节点，并在节点上写入 `markdown_role`/`markdown_level`/`markdown_ordered`/`markdown_start` 供布局、绘制、Web 序列化和 a11y 共享。文档根是 `COLUMN`，标题/段落是 `RICH_TEXT`，列表 marker 是 `TEXT`，块引用/列表是 `COLUMN`/`ROW`，因此不改变 rich text editor、plain text、滚动、主题或既有 canvas 原语。

解析器是手写的封闭子集：ATX 标题 1–6（0–3 前导空格、有内容时 `#` 后必须有空格、可选闭合 `#`）、段落、无序 `-`/`*`/`+`、有序数字 `.`/`)`、按缩进嵌套的列表、嵌套 `>` 引用、三反引号或 `~~~` fenced code、单反引号 inline code、`**`/`__` bold、`*`/`_` italic、`[label](dest)` 和 ASCII 标点反斜杠转义。空输入返回空文档；块/行内递归深度分别 cap 32/16；未闭合 fence 将剩余内容全部作为字面 code；畸形 marker 原样保留，不 panic、不猜测修复。raw HTML 不被解析，始终作为文本 run 进入后续 escape。

URL 策略是安全边界而不是渲染细节。`markdown_link_allowed` 同时用于解析和 Web 双重校验：仅允许 `https://`、`http://`（大小写不敏感）、非空 `mailto:`、`/`、`./`、`../`、`#`；拒绝 `//`、空或超过 4096 字节、控制字符/空白/反斜杠、未知或畸形 scheme，以及 `javascript:`/`data:`/`vbscript:`/`file:`。unsafe 链接不生成 anchor，只保留已解析的 label runs；Web serializer 对手工构造的 unsafe run 也再次校验，fail-closed。

Web 输出只使用 semantic Markdown 标签：`<article>`、`<h1>`–`<h6>`、`<p>`、`<blockquote>`、`<ul>/<ol>/<li>`、`<pre><code>`、`<code>/<strong>/<em>` 和白名单 `<a rel="noopener noreferrer">`。文本、code、href 均经过既有 escape；不输出 raw HTML、script、事件属性或外部资源。Native 只做 display-only 布局/绘制，复用 rich text metrics、滚动与主题；链接没有点击/导航。macOS arm64 真实 Aqua/Metal 窗口截图与 a11y heading 证据在 `docs/screenshots/readme/native-markdown.png` 和 `docs/evidence/markdown/`。

证据边界：`tests/markdown/markdown.n` 13/13 覆盖空文本、标题级别、列表/引用嵌套、未闭合 fence、畸形 marker、长文本、raw HTML/XSS、危险 scheme、Web semantic DOM 和 plain/rich/editor 契约；`tests/web/e2e/markdown.spec.js` 4 个用例 × Chromium/Firefox/WebKit = 12/12 验证 semantic DOM、escape、URL 白名单和长文本；`tests/smoke/markdown_macos_smoke.sh` 生成真实 macOS Aqua/Metal 截图。Linux/Windows 只有共享 core + CI ELF/PE/static marker 证据，不能声称 GUI parity 或 native 链接运行。

明确不支持：raw HTML、HTML entity 解码、tables、images、autolinks、reference links、task lists、setext headings、horizontal rules、CommonMark soft/hard line-break 语义（段落内换行按字面换行保留）、syntax highlighting、footnotes、math、arbitrary CSS/scripts、native 链接激活/导航和 grapheme-cluster 重构；富文本 editor 仍不接受 Markdown/HTML paste。

### 5.5 控件广度 wave 1：共享值语义、布局与绘制

accordion、avatar、badge、breadcrumbs、segmented、stepper、rating 和 skeleton 没有新增 retained widget、隐藏 DOM 或第二套状态树。它们仍是普通 `node_t` 值，复用 `value`/`checked`/`expanded`/`disabled`、`min_value`/`max_value`/`step` 和既有 `on_toggle`/`on_select`/`on_range` 回调；颜色、字号、间距、圆角与状态色统一走 `theme_t` token。warning badge 和 rating 星使用新增的 `warning` token（Web 为 `--nax-color-warning`），而不是硬编码只为浅色主题工作的 amber。

- **accordion**：`accordion(items, expanded_index)` 把每项拆成 `ACCORDION_ITEM` 行、可聚焦的 `ACCORDION_HEADER` 和 body；`expanded_index = -1` 表示全收起，点击已展开 header 会回到 `-1`。布局只为展开项安排 body，收起 body 高度为 0；header 的 chevron、hover/press 和 focus ring 走共享 paint 状态。Up/Down 在 header 间循环，Home/End 到首尾，Enter/Space 切换；Web header 是真实 `<button>` + `aria-expanded`，展开 body 是 `role="region"` + `aria-labelledby` 且收起时 `hidden`。
- **avatar**：initials 版本使用真实文本测量居中，绘制时按 `min(w,h)` 做圆形 clip，状态点以 `s/4`（最低 6px）定位在右下角并留 1px card 色描边；1x/2x 下尺寸由同一几何比例决定。avatar 不进入 Tab/命中顺序，Web 是 `role="img"` + label，Native 发布同源 a11y label；状态点通过 `aria-description`/Native hint 暴露，未实现 bitmap/image avatar。
- **badge**：badge 和 badge_count 是 small pill，尺寸来自真实文本宽度加 padding，因此与 icon/文本混排时不改变父行基线；`badge_count` 超过 `max_count`（默认 99）输出 `99+`。badge 不可聚焦、不产生 hit target，不影响父控件命中；Web 输出 `role="status"` 且没有 `tabindex`。
- **breadcrumbs**：最后一项是当前项，保留 `checked` 且不挂 click；中间项是链接。布局和绘制都调用 `breadcrumb_visible_count`，用真实文本宽度从尾部保留可见项，空间不足时在开头绘制 `...` 和 `/` 分隔符，绝不横向溢出父盒；当前项至少保持可见。Web 输出 `<nav aria-label="Breadcrumb">`，当前项 `aria-current="page"` + `aria-disabled="true"` 且没有 `href`；Native 当前项加粗/下划线、`actionable=false`。
- **segmented**：`segmented(options, selected)` 只有一个 `tab_stop`，`segmented_active_index`/`segmented_step_index`/`segmented_edge_index` 统一处理选中项、disabled skip、循环和 Home/End。Left/Right 移动焦点并立即选择，Space/Enter 也走同一 selection 回调；选中块绘制 card 背景、边框、阴影、hover/press 和 focus ring。Web 是 `role="radiogroup"` + 每项 `role="radio"`/`aria-checked`/`tabindex=0|-1`/真实 `disabled`。
- **stepper**：`stepper(value, min, max, step)` 在构造和每次键盘/点击后都经过 `stepper_clamp_value`，步进先量化再夹紧，越界不发出回调。−/+ 按钮固定 28×28 px（≥ 24×24 命中区），到边界时视觉禁用但数值文本保持可读；Up/Down 一步、PageUp/PageDown 十步、Home/End 到边界。Web 是 `role="spinbutton"` + `aria-valuemin/max/now` 和两个真实按钮，Native 与 Web 共用同一夹紧 helper。
- **rating**：整数星，value 夹紧在 `1..max`；点击、Left/Right/Up/Down、Home/End 都更新同一 `value` 并立即重绘，边界夹紧，不实现半星。hover 预览不启动计时器：`paint_root_viewport_state` 携带 `rating_hover`/`rating_preview`，`paint_alpha` 递归时只对命中的 rating 子树传入 preview，离开后下一帧回落到当前 value；因此没有悬空 timer 或跨控件预览泄漏。Web 父容器是 `role="slider"` + `aria-valuemin/max/now`，星形 glyph 是 `aria-hidden`；Native 发布 slider label/value。
- **skeleton**：line/circle/rect 三种 variant 在构造时确定 radius 和尺寸；line 默认 12px 高，circle 取宽高较大值形成正圆，rect 使用 theme radius。paint 从共享 motion clock 读取 `at_ms % 1600` 的三角 wave 调整 alpha，不创建 timer；`set_motion_reduced(true)` 或 Web `prefers-reduced-motion: reduce` 下保持静态占位。skeleton 是 `aria-hidden`/presentation，不参与命中或 Tab。

布局和绘制仍然分平台共享：core/layout 对 accordion body、breadcrumb 可见数、segmented/stepper/rating 命中区负责同一套几何；core/paint 同时服务 Linux/Windows 共享 Native 绘制、macOS Metal 和 headless 测试；Web 只把同一棵值树序列化为语义 HTML/CSS。证据覆盖 core 9/9、Web ARIA 4/4、Playwright 三引擎 21/21 和 macOS Aqua/Metal smoke `SUMMARY PASS`，包括 accordion 展开、segmented 切换与 disabled skip、stepper 边界、rating hover/键盘、breadcrumb 当前项和 skeleton 不抢焦点。Linux/Windows 只有共享 core/CI 编译证据，不声称本轮 GUI parity 或读屏器通过。

本轮的明确边界：avatar 只有 initials，没有 image/bitmap 路径；breadcrumb 用“保留最后 N 项 + `...`”折叠，没有展开 overflow menu，分隔符是主题化 `/` 文本而不是任意节点；segmented/stepper/rating 是单轴整数模型，没有多选、连续拖动 rating、半星或小数 stepper；skeleton 只有 pulse，没有 shimmer 方向/渐变 API。

## 6. Native 为什么从 X11 + Cairo 走到 GTK3 + GtkGLArea

- 0.1 先选 X11 + Cairo，是因为目标环境已有运行库、Cairo 能直接输出 PNG、X11 事件循环足够验证点击/复选框/IME/重绘链路；
- 0.2.3 把窗口呈现换成 EGL/GLES2：`native/gl.c` 用 `eglCreateWindowSurface` 在同一个 X11 `Window` 上建 GLES2 surface，矩形/线段走与 `gpu/shim.c` 相同的批处理和 scissor 裁剪；
- X11 窗口、XIM/IME、`CLIPBOARD`、`_NAXUI_A11Y` 留在 `native/shim.c`，因此 GPU 化只替换绘制与 present，不改输入和平台服务；
- EGL/GLES2 通过 `dlopen` 加载，缺少 `libEGL.so.1`/`libGLESv2.so.2` 时自动回退 Cairo；`NAXUI_NATIVE=cairo` 可强制旧路径，方便 CI 和驱动排查。
- 0.2.4 把默认窗口后端换成 GTK3 + `GtkGLArea`：Wayland 已成为 Linux 桌面主路径，X11 窗口无法直接获得 Wayland 的输入法/剪贴板语义；
- GTK3 仍通过 `dlopen` 加载，`GtkGLArea` 持有 GL context，`native/gl.c` 只负责 VAO、桌面 GL/GLES2 着色器、矩形和文字批处理；GTK 负责窗口、present、键盘、`GtkIMContext` 与剪贴板；
- 旧路径没有被删除：`NAXUI_NATIVE=gl` 保持 X11 + EGL，`NAXUI_NATIVE=cairo` 保持 X11 + Cairo；GTK 初始化失败时自动回退 X11，便于缺少 GTK 的运行环境和驱动排查。

0.2.1 用 XIM/Xutf8LookupString 接收输入法提交的 UTF-8，编辑循环支持选区、Home/End/Delete、鼠标定位和滚轮；role/label/hint 会生成语义树 JSON 并发布到 `_NAXUI_A11Y`。0.2.2 把 XIM 升级为 `XIMPreeditCallbacks`：预编辑文本、下划线和候选框 spot 由 Nax 在光标处绘制，XIM 不接受回调时退回 `XIMPreeditNothing`；同时拥有 X11 `CLIPBOARD` 选择并处理 `SelectionRequest`/`SelectionNotify`，Ctrl+C/X/V 与 IME 提交共用一套 UTF-8 文本路径。

0.2.3 的窗口 GPU 路径先用 Cairo 把文字渲染到透明 RGBA 纹理，再作为全屏四边形叠加到 GPU 图形上；这样不需要每帧 readback，也保留了现有字体渲染。离屏 `gpu` 包仍走 pbuffer + readback + Cairo 文字 + PNG，两个后端共享同一套 `canvas_t`，窗口层和核心布局不需要知道 GPU 细节。

0.2.4 保留这套 GL 批处理，只把 context 的拥有者从 EGL surface 换成 `GtkGLArea`。桌面 OpenGL core profile 需要 VAO，且 GLSL 版本/精度限定符与 GLES2 不同，所以 `native/gl.c` 增加外部 context 模式、桌面着色器变体和延迟初始化；`GtkGLArea` 的 `render` 信号到来时才清屏、上传文字纹理并绘制。这样 Wayland 和 X11 只影响 GTK 的窗口实现，渲染路径不分叉。

0.2.5 把文本宽度从核心估算改成后端注入的真实度量。`core.core` 保留一条确定性的 fallback，同时暴露 `set_text_measure`；Native 在布局前注入 Pango advance，Web/headless 不注入，因此单元测试和 HTML 输出仍可复现。`wrap_text`、光标吸附和命中定位都调用同一个 `text_width`，不会出现“排版用真实字体、光标用估算字体”的错位。Native 的 Pango 绘制与度量共用 `native/text.c`，GTK GL 路径则把每个文本 run 渲染成小纹理并缓存，避免每帧上传整屏 RGBA。

0.2.6 原计划是 0.3.0 的 macOS/Windows 窗口与 GPU 后端，以及打包。维护者要求把 0.3.0 改成 0.2.6 后，这一轮只把能在当前 Linux 主机上验证和不能验证的部分分开：

- `native/platform.c` 记录编译期目标：Linux 是已运行的 `linux-gtk3`，macOS/Windows 在这一轮分别标成 `macos-metal-scaffold` / `windows-d3d11-scaffold` 且 `nu_backend_runtime_verified()` 为 0；`native.backend_name()`/`native.backend_verified()` 让调用方看到真实状态。（Windows 已在 2026-12-05 升级为下面所述的 `windows-win32-gdi`；macOS 已升级为 `macos-cocoa-metal-coregraphics`，见 `docs/macos-bringup.md`。）
- `native/portable.c` 把全部 `nu_*` ABI 落成无窗口脚手架，`scripts/build-portable.sh` 可以在没有 X11/Cairo/GTK/EGL 的环境里构建同一个示例。它验证的是 ABI 和构建边界，不是窗口能力。
- `scripts/package-native.sh` 在 Linux/macOS 上把二进制、README/DESIGN、`package.toml`、`BUILD_INFO` 打成 tar.gz，`scripts/package-native.ps1` 在 Windows 上生成 zip；两者都写出 SHA-256。macOS 默认 ad-hoc `codesign`，只有显式提供 Developer ID 和公证凭据时才执行真实签名与 `notarytool --wait`；Windows `signtool` 签名带 RFC 3161 时间戳。要求签名但材料不可用时 fail-closed，不产出归档。
- 在原始归档之外，0.2.6 增加真正的安装交付：`package-macos-app.sh` 生成可验证的 `NaxUI.app` 和带 `/Applications` symlink 的 DMG，`package-linux-packages.sh` 生成 deb/rpm，`package-windows-installer.ps1` 生成 per-user NSIS 安装器。`make-update-manifest.sh`/`verify-update-manifest.sh` 提供发布清单生成/验证；`naxui-update.sh` 在同一 schema/签名约定上增加 POSIX 运行时 `check`/`stage`/`apply`/`rollback`/`status`、keyring、受控 staging、backup 和原子/可恢复替换，不包含 delta、后台调度或 Windows updater。

没有在 Linux 上伪造 Cocoa/Metal 或 Win32/D3D11 实现：这两个后端必须在目标系统上编译、运行、截图和输入法测试，否则“支持”只是文字声明。随后 Windows 侧没有用 WSL/交叉编译充数，而是在 Windows 11 主机上用 `native/win32.c` 实现真实 Win32 窗口、D3D11/DXGI present 与 GDI/DIB 回退，并完成窗口、截图、点击/键盘和 resize 验证；2026-12-08 又在该主机上用 `native/windows_text.cpp` 接入 DirectWrite/D2D color-glyph 文本路径，仍保留 GDI 回退。macOS 侧同样没有用跨平台构建充数：在 macOS 26.3 arm64 主机上用 `native/macos.m` 实现 Cocoa + Metal present（CoreGraphics/CoreText 光栅与回退）、`NSTextInputClient` IME 和最小 `NSAccessibility` 桥接，并完成 Metal first-frame、真实窗口截图、点击、IME、键盘、resize、forced fallback 和关闭验证。2026-12-06 又把 macOS Metal 窗口文本升级为 CoreText 逐字形 R8 glyph atlas + textured quads：`nu_text` 只排队文本命令，字形按 `(font, size, weight, glyph)` 缓存并采用 shelf 装箱，Metal 只上传 atlas 脏矩形；非文字图元仍由 CoreGraphics 软件帧缓冲生成。`canvas_t`、`surface_t`、`nu_*` ABI 与 portable 构建已经把插入点固定下来，窗口层不需要改 `core`。

2026-12-08 增加颜色 emoji 路径，关键约束是不把 alpha-only R8 atlas 当作 color glyph 存储。`core` 先做合法 UTF-8 scalar 解码，再把简单 emoji、VS16、肤色修饰、ZWJ sequence、flag、keycap 和 subdivision tag 视为一个可换行、可定位、可计数的 text cluster；wrap、caret、`drop_last_char`、估算宽度和 missing-glyph fallback 共用这套边界，因此 ZWJ family 不会被拆成多个字形或破坏 surrounding UTF-8。macOS Metal 后端用 `CTFontGetSymbolicTraits(run_font) & kCTFontTraitColorGlyphs` 识别 CoreText color run，逐字形从 CoreText/Apple Color Emoji 光栅化 premultiplied RGBA，并缓存到有界（256 项）`MTLTexture`；普通字形继续进入 R8 atlas，color glyph 不进 atlas。color pipeline 使用独立 shader、vertex buffer、scissor batches 和 premultiplied alpha blending，因此黄色表情和 family emoji 保留平台颜色；缺字时回退平台 tofu/普通字形，不合成色块。Windows 后端在 `native/windows_text.cpp` 中动态加载 `dwrite.dll`/`d2d1.dll`，用 `IDWriteTextLayout` 和带 `D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT` 的 `ID2D1DCRenderTarget::DrawTextLayout` 把文本画入现有 32bpp DIB；D2D/DirectWrite 不可用或绘制失败时回退 GDI `TextOutW`。Web 保持普通 UTF-8 文本和浏览器字体路径，不注入 `<img>`/canvas/SVG；macOS CoreGraphics/headless 仍用 CoreText 软件绘制，颜色由平台字体提供。Linux GTK3/Pango/Cairo 窗口路径不经过 R8 atlas；它在首次文本布局前用 fontconfig `color=true` 枚举真实彩色字体，将 family 追加到 Pango fallback list，并用 64 px 😀 offscreen Pango/Cairo probe 检查饱和像素，公开 `native.color_emoji_state()` 的 `color`/`fallback`/`monochrome`/`unavailable` 状态。GDI 回退不保证 color emoji，可能单色或 tofu。Windows DirectWrite 证据只覆盖本机 smoke 场景，不构成 GUI parity、穷尽字体矩阵或未来版本保证；Linux/Windows 都不作 color parity 声明。验证覆盖 UTF-8 切片、ZWJ wrap、missing-glyph fallback、a11y/layout、Metal 首帧、颜色纹理自测、真实 Aqua 像素裁切、Linux Xvfb + Noto Color Emoji 的 `state=color`、截图和黄色连通域检查，以及 Windows DirectWrite/D2D 像素 smoke。

Linux 状态语义是显式的：`color` 只在 offscreen probe 找到饱和像素后返回，选中了彩色字体但 probe 失败的路径保留 `fallback`，fontconfig 找不到彩色字体时返回 `monochrome`，Pango 不可加载时返回 `unavailable`；未知状态不会被描述成 color。`native.color_emoji_font()`/`font_path()` 返回实际 family/fontconfig file 供证据记录。Noto Color Emoji 2.047 把 U+1F468 ZWJ U+1F469 ZWJ U+1F467 ZWJ U+1F466 映射到 glyph02113，其 CBDT 位图全为灰度像素（opaque 像素 `r=g=b`，saturated=0），所以该版本 family 显示为灰色占位，不能据此推断 Pango 路径丢色；简单 😀 的颜色由窗口截图和像素检查证明。

这不是最终形态。跨平台桌面后端还需要 Windows GPU 文本/WebView、Linux/Windows glyph atlas、macOS 非文字图元 GPU 化、AT-SPI/UI Automation 屏幕阅读器和更完整的 GPU 管线；macOS Cocoa public AX 在 2026-12-09 已用真实 VoiceOver 验证 counter/form/widgets 的控件级朗读，并在 overlay 场景验证 modal/popover role/state/focus 与 toast live-region 公告；segmented、Safari/Web VoiceOver 与其他 macOS/VoiceOver 版本仍待覆盖。`canvas_t`、`surface_t` 与 `text_measure_fn_t` 是这些工作的插入点。

### 6.1 交付层：归档、安装器与更新清单

交付层的第一原则是**不替换、不弱化原有归档语义**。tar.gz/zip 仍是原始二进制交付，继续包含 README/DESIGN/`package.toml`/`BUILD_INFO` 和 SHA-256；macOS raw binary 的 ad-hoc/Developer ID/notarytool 路径、Windows `signtool`/RFC 3161 路径以及 `NAXUI_REQUIRE_SIGNING=1` 的 fail-closed 行为都保留。安装器是额外格式，不是新的签名捷径。

macOS `.app` 由现有 `build-macos/native_counter` 复制到 `Contents/MacOS/naxui-native`；`Info.plist` 的 bundle id、版本、最低系统版本、高分辨率标志和分类来自脚本参数或 `package.toml`。bundle 默认 ad-hoc 签名并启用 hardened runtime；只有配置 Developer ID 时才检查 `Authority=Developer ID Application:`，只有配置 notarytool 凭据时才提交/等待 `Accepted` 并 staple app。DMG 使用确定性卷名和 `/Applications` symlink，构建后挂载并再次执行 `codesign --verify --strict`。所有状态写入 bundle 内和外部 `BUILD_INFO`：ad-hoc 不会被写成 Developer ID，DMG 容器也不冒充已单独公证/staple。

Linux deb/rpm 采用同一 rootfs：`/opt/naxui/naxui-native` 是真实二进制，`/usr/bin/naxui` 是指向它的 symlink，desktop entry 和项目自有图标安装到标准目录，版本/架构来自宿主和 `package.toml`；两个包各有 `.sha256`，CI 会安装并运行 Xvfb smoke。Windows NSIS 是 per-user 安装器，默认装到 `%LOCALAPPDATA%\Programs\NaxUI`，支持 `/S`/`/D=`、Start menu、uninstaller 和 HKCU 卸载项；没有证书时明确写 unsigned/skipped，不借用自签测试证书冒充发布签名。

更新清单是发布方和运行时 updater 共用的签名契约：一个 JSON 描述 version/platform/arch/archive path 或 URL/size/SHA-256，Ed25519 签名覆盖删除 `signature` 后的 canonical JSON。`verify-update-manifest.sh` 的 `--require-signature` 对缺 key、缺签名或验证失败 fail-closed；`naxui-update.sh` 始终要求签名，并按 manifest 的 keyId 从本地多 key keyring 选择公钥。运行时路径还实现了稳定 semver 比较、HTTPS/本地 manifest、size/SHA-256、tar.gz 安全解包、目录/单文件 staging、backup、apply、rollback 和 status，目标必须显式 stage 后 apply；没有后台调度、delta、Windows updater、撤销列表或公钥分发，不能被描述成自动更新服务。

release workflow 仍然由 `workflow_dispatch` 或 `v*` tag 手动/标签触发；普通 PR 只构建并验证安装器，不接触 release secrets。CI 的 Linux 包安装、Windows 静默安装和 macOS ad-hoc DMG 都是可复现证据，但 hosted Windows service session 不证明交互式窗口，构建 Mac 没有 Developer ID，Fedora/SUSE 依赖求解也未在本轮验证。

## 7. Web 为什么先做服务端 HTML

服务端渲染让框架在没有浏览器、没有 Node、没有打包器的环境里也能验证：

- `GET /` 返回完整页面；
- `POST /event` 接收路径和值，返回根片段；
- 事件委托让替换根节点后仍然可用，输入使用逐键 `input` 事件而不是只在 `change`/Enter 时提交；
- 替换后按 `data-path` 恢复焦点，并把 `selectionStart` 写回新输入框；
- `std/http` 和 `std/net.url` 都是 Nax 标准库，没有额外依赖。

0.2.1 已把 WebView 适配器放回本仓库（`webview/shim.c` + `webview/webview.n`）：Linux 下用 `dlopen` 加载 GTK3/WebKitGTK 4.1，`run_html` 直接注入 `web.html` 的序列化结果，避免 HTTP 往返；导航和单向 `eval` 已打通。0.2.2 通过 WebKit user content manager 注册 `naxui` 消息通道，页面 `window.naxui.post()` 进入 native 消息队列，native `webview.post()` 反向触发页面 `naxui-message` 事件；`pump` 让测试或宿主循环可以非阻塞推进 GTK 事件。

### 7.1 Mobile Web/PWA 架构与边界

Mobile/PWA 是 Web target 的窄视口外壳，不是新的 native 后端。服务端仍把同一棵
`node_t` 序列化为 HTML；移动端只增加 viewport/安全区/触控 CSS 和 PWA 元数据，
不复制布局逻辑，也不在浏览器里维护第二份状态。

- **布局与输入**：`html.html` 固定输出
  `width=device-width, initial-scale=1, viewport-fit=cover`；body 的四周 padding
  使用 `max(16px|32px, env(safe-area-inset-*))`，因此在无 notch 的桌面和移动
  视口保持原值，在带安全区的设备上只扩大需要的边。`100dvh` 作为 `100vh` 之后的
  回退，不替换旧值。`max-width:480px` 或 `pointer:coarse` 下把主要控件的
  `min-height` 提升到 44 px；移动断点继续把固定宽度根节点/卡片夹到容器宽度。
  这些规则由真实 Playwright 浏览器在 390×844 下验证，包含
  `page.touchscreen.tap()`、Chromium CDP touch 拖动滚动和
  `Emulation.setSafeAreaInsetsOverride`。
- **PWA 元数据**：HTML head 同时输出 manifest、`theme-color`、Apple
  standalone/status-bar/title meta、192 px favicon 和 180 px Apple touch icon。
  `/manifest.webmanifest` 与 `/service-worker.js` 由 `web/web.n` 的真实 HTTP
  路由返回；图标通过受限 `/asset?path=` 白名单读取 `packaging/icons/`。manifest
  使用 `display: standalone`、`scope`/`start_url: /`，192/512 图标均为真实 PNG。
- **Service worker 的 fail-closed 选择**：worker 只做 `skipWaiting()` 和
  `clients.claim()`，`fetch` listener 是空实现，不调用 `respondWith`、不写
  `caches`、不缓存页面或事件响应。原因是本框架的会话 Cookie、CSRF meta、
  `POST /event`、登录/登出和 reset 都是服务端权威；缓存 HTML 或事件响应会在
  离线/多标签页场景中复活旧 CSRF token 或旧认证页面。当前 PWA 基础只提供
  可安装元数据和文件路由，不提供 offline claim；断网时直接走网络失败。
  `/service-worker.js` 使用 `Cache-Control: no-cache` 和
  `Service-Worker-Allowed: /`，页面脚本把注册状态暴露为
  `window.__naxuiPwa.status` 供自动化断言；非 secure context 明确进入
  `insecure-context`，不伪装注册成功。
- **桌面不变**：所有触控命中规则只在 `max-width:480px` 或 `pointer:coarse`
  生效；safe-area 的 `max()` 在普通桌面 inset=0 时回到原 32 px/16 px；PWA head
  和 manifest 是附加元数据。现有 1000×900 Playwright 测试继续覆盖桌面行为。
- **原生移动 blocker**：pinned Nax `v0.7.4` (`weekly.2026.50`) 的 target
  registry 只有 `linux_amd64`、`linux_arm64`、`linux_riscv64`、`darwin_amd64`、
  `darwin_arm64`、`windows_amd64`；`--target ios_arm64` 和
  `--target android_arm64` 都以精确的 `Invalid target` 失败，
  `BUILD_OS=ios` 被 `only support compiles to os linux/darwin/windows` 拒绝，
  且工具链没有 `lib/ios_*`/`lib/android_*` runtime 或 sysroot。因此没有
  UIKit/Android UI、原生输入/IME、mobile GPU、商店打包或原生 App 路径；
  `tests/smoke/mobile_native_blocker.sh` 在每次 Web E2E 前真实执行这些检查。

### 7.2 WebView typed IPC 与受控 host boundary

WebView 的页面边界不再以“字符串进、字符串出”作为唯一契约，而是在保留旧
carrier 的前提下增加一个 schema 驱动的 typed layer。`webview/schema.json`
同时生成 C method table、页面 client JS 和 `.d.ts`；生成器
`webview/tools/generate.mjs` 不依赖网络，CI 重新生成并比较
`webview/generated/`。client 只对 schema 中存在的方法/事件工作，通过
固定 envelope（request/response/event）和稳定 id 传输 JSON，不使用方法名
拼接、`eval` 或 `Function` dispatch；超限、非法 id、未知方法、重复/迟到
response 和超时都由 client 或 native 返回明确错误。

共享实现位于 `webview/bridge.c`，三个平台 backend 只负责把消息交给它并执行
平台能力。Policy 是显式 JSON，包含 navigation scheme/origin、external
scheme、download root/origin/maxBytes、print root、drop root、permission
allow/deny 和 custom protocol scheme/root。没有 policy 或 policy 校验失败时
相关操作默认拒绝；候选 policy 校验成功后才原子替换旧 policy。URL 解析要求
absolute hierarchical URL，拒绝 `javascript:`/`data:`/`file:`/backslash、
origin suffix spoof 和非 allowlist scheme；external 默认关闭，target=_blank
走 external policy 而不是静默放行。

路径边界以 approved root 为唯一 authority。download/print 只接受 safe
filename；drop/protocol 对路径做 percent-decode、`..` 检查、realpath 和
root containment，symlink 跳出 root 一律拒绝。drop/path 拒绝会排队
`bridge.error`/`PATH_REJECTED`，download/print 拒绝返回显式 code；permission
请求在 policy 缺失时返回 `deny`，不会静默 grant。队列上限为 64 项，pending
request 记录上限 256 项，每侧订阅上限 32 项，消息上限固定 65536 bytes；
队列满时按 oldest-first 丢弃并记录 dropped counter，调用方仍应设置 request
timeout。

macOS arm64 的 matching-host Aqua smoke 真实执行了 typed request/response、
host callback、双向 events、subscribe/unsubscribe、navigation allow/deny、
download allow/deny/cancel、permission allow/deny/absent、`print.pdf`、
custom protocol、dropped files 和截图；证据在
`docs/evidence/webview-ipc/macos/`。Windows/Linux 共享同一 bridge，Windows
backend 已交叉编译/链接，Linux 的 typed IPC/navigation 共享路径已编译；本轮
没有真实 Windows/Linux GUI parity 声明。`print.dialog` 是交互式路径，自动
smoke 未调用；Linux native download/print/protocol 方法仍是显式
`UNSUPPORTED_PLATFORM`（Windows 的 `download.start` 同样明确 unsupported），
不把共享编译结果写成平台运行时证据。

## 8. 0.2.x 对 MyGo 的参照

MyGo 在 Linux 上的原生后端使用 GTK 3、`GtkGLArea`、OpenGL 和 Pango，能力完整但也把窗口、GPU、字体和输入法的平台细节带进框架。NaxUI 先用 X11 + EGL/GLES2 验证 GPU 加速，0.2.4 再把默认窗口后端切到 GTK3 + `GtkGLArea` + `GtkIMContext`，同时覆盖 X11 和 Wayland，并保留旧路径作为回退。无头 CI 继续用 Cairo image surface 输出 PNG，并参照 MyGo 把 WebKitGTK WebView 留在仓库内。

从 MyGo 借来的方向是“视图是状态的函数”、flex/grid 布局、受控输入、select/radio/switch/slider/tree、WebView 和可访问性语义；0.2.5/0.2.6 先实现其中能在 Nax 值语义和多种后端上保持一致的部分。布局侧的 aspect/absolute/sticky/嵌套滚动/baseline 完成度与剩余 gap 见 §5.1；这些名称只用于能力对照，不代表与 MyGo API 或完整 CSS 语义兼容。macOS Metal 已实现 glyph atlas，Linux/Windows 原生窗口仍是软件文字路径；Native 的表单控件是自己绘制而不是平台原生控件，Linux 仍缺 slider 连续拖动事件；Web 已覆盖这些控件的语义 HTML 和核心键盘路径，但仍缺完整桌面读屏器审计。

### 8.1 桌面服务与多窗口生命周期

`desktop/model/model.n` 把菜单定义为纯 Nax 值：`menu_item_t` 有稳定 `id`、`label`、
`accelerator`、`normal/checkbox/radio/separator/submenu` 类型、`checked`、
`disabled`、children 和 Nax callback。平台菜单对象是短生命周期的 native 资源，
不能安全保存 Nax 闭包，因此模型安装时只序列化值（depth、kind、稳定 ID、token、
状态、accelerator），把回调登记在进程内的 Nax callback 表。native 侧选中菜单项时
只投递事件码 `11` 和 token；`native.run` 重建视图后调用对应 callback。回调 token
在菜单替换时失效，避免旧菜单操作新视图。

公开 API 是 `menu_bar`、`context_menu`、`set_menu_bar`、`set_context_menu`、
`popup_context_menu`、`open_file`/`save_file`、`message`、
`notification.show`、`hotkey.register`/`unregister`、8.1.2 的桌面 shell API，
以及对应的 `*_supported()`/`*_blocker()`。平台不支持或身份/权限不足时返回
`false`、空路径、`-1` 或显式 blocker；没有 console-only 对话框，也没有把
unsupported 伪装成成功。桌面菜单、对话框和全局快捷键继续按 key/focused 窗口
工作；native 窗口生命周期已扩展为多窗口单线程事件循环，新增 window id 路由，
现有 click/close/IME/scroll/resize/focus 编码不变。

| 平台 | 菜单 | 文件/消息对话框 | 通知 | 全局快捷键 |
| --- | --- | --- | --- | --- |
| macOS arm64 | 真实 `NSMenu`/`NSMenuItem`；App/Edit 标准角色、custom、嵌套 submenu、separator、checkbox/radio 和 Command accelerator；右键与显式 popup | 主线程 `NSOpenPanel`/`NSSavePanel`/`NSAlert` | `UNUserNotificationCenter` 路径，但 raw 非 bundle 二进制没有身份，返回 unsupported 并 fail-closed | Carbon `RegisterEventHotKey`/`UnregisterEventHotKey` |
| Windows x86_64 | Win32 `HMENU` 菜单栏/右键菜单、accelerator table | `GetOpenFileNameW`/`GetSaveFileNameW`、`TaskDialogIndirect`（受限按钮集回退 `MessageBoxW`） | 明确 unsupported：需要 packaged app identity 和 WinRT/AppUserModelID toast | `RegisterHotKey`/`UnregisterHotKey` |
| Linux x86_64 | GTK shim 明确 unsupported | GTK3 file chooser/message dialog（需要打开的 GTK 窗口） | 明确 unsupported：没有 `org.freedesktop.Notifications`/portal 客户端 | X11 `XGrabKey`；Wayland 明确 blocked（需要 XDG Desktop Portal GlobalShortcuts） |
| Web/portable | unsupported | unsupported | unsupported | unsupported |

macOS 的 Aqua smoke 证明真实菜单栏、右键 popup 截图、嵌套/checkbox/context
callback、三种 panel/alert 和 hotkey 注册/注销；它不合成右键菜单选择，因此
真实右键选择和物理 `Cmd+Shift+K` 的剩余验证写在
[`docs/macos-bringup.md`](docs/macos-bringup.md) 的手册 runbook 中。Windows/Linux
CI 只做构建和静态 marker，不声称交互式 GUI 运行时。通知和 Wayland 的精确
blocker 见对应 bring-up 文档。

#### 8.1.1 多窗口 API 与状态模型

公开规格是值语义的 `window_spec_t { title, width, height, view: fn(): ui.node_t }`。
`native.run_windows([window_spec_t])` 和等价的 `run_all` 按数组下标创建真实 OS
窗口，id 为 `[0, 15]` 内稳定下标；`window_title/width/height(id)` 提供 id 到
title/size 的查询映射。`native.close_window(id)`、`focus_window(id)`、
`window_count()`、`window_exists(id)` 和显式 `quit()` 管理生命周期。
`native.run(title,w,h,view)` 保留为兼容包装，严格等价于一个 id 0 的 window spec。

每窗口状态包括 view closure、root tree、layout box、hits、focus/focus_editable、
anchor/caret、scroll_y、open_select/select_cursor、drag_slider、
active_modal/modal_return_focus、hover chain、pointer 坐标/inside、pointer/focus
tooltip session、dirty、was_animating、size 和 title。view 回调
每窗口每帧单独求值；signal 或 overlay 状态只属于该窗口。事件循环只 poll 一次，
`nu_event_window()` 返回事件所属 id，路由规则是：

| 事件 | 目标 |
| --- | --- |
| key/text/paste | key window |
| click (1)/scroll (5)/pointer-move (16)/pointer-leave (17)/pointer-blur (18) | 事件命中的窗口；click 同时成为 key window |
| close/resize/redraw/range/select/desktop/deep-link (14)/drag/drag-end | 事件所属窗口 |
| quit（编码 15） | 无窗口，显式终止事件循环 |
| 未知编码 | 丢弃 |

关闭一个窗口只移除该窗口状态和 OS 窗口；只要还有窗口就继续循环。最后一个窗口关闭
后退出，`run_windows` 返回成功；安装了托盘时最后一个窗口只隐藏，显式 Quit 事件
才终止进程。backend 的通用 ABI 是 `nu_window_open/close/focus/count/exists/
select/title/width/height`、`nu_event_window` 和 `nu_quit`；Nax 在绘制/呈现每个
窗口前调用 `nu_select_window(id)`，避免共用目标覆盖其他窗口。

| 平台 | 多窗口实现与诚实证据 |
| --- | --- |
| macOS arm64 | 真实每窗口 `NSWindow`/view/delegate 表，共享 Metal device/pipelines 但每窗口独立 layer/texture/backing surface；Aqua smoke 打开两个真实 Cocoa 窗口，验证独立状态、截图、close-one 和 last-close |
| Windows x86_64 | 每窗口 HWND、DIB 和 D3D11 swap chain；WndProc 通过 HWND 映射并显式携带 window id；CI 构建/PE marker 通过，无交互式 Windows 运行证据 |
| Linux x86_64 | id 0 的真实 GTK/X11 单窗口路径保留；id > 0 因 `native/gl.c` 全局 GLCanvas/EGL/texture cache 明确 fail-closed，不伪造窗口 |
| portable | 相同 ABI 全部返回失败并打印精确无 backend blocker |

多窗口纯模型测试在 `tests/multiwindow/multiwindow.n`，覆盖独立状态、事件路由、
close-one/last-close、背景 close 不抢 key、focus 切换、每窗口 scroll/modal/select
以及 `native.run` 的 id 0 兼容语义。真实 GUI 证据只来自 macOS Aqua；Windows/Linux
CI 只证明构建和 backend marker，不声称 GUI parity。托盘、深链接、最近文档和
start-at-login 的桌面 shell 契约见 8.1.2。

#### 8.1.2 桌面 shell 服务与事件目标

托盘、深链接、最近文档和 start-at-login 保持值语义并且不向平台对象泄漏 Nax
callback。`desktop/desktop.n` 暴露 `tray_supported/blocker`、
`set_tray([menu_item_t])`、`clear_tray`、`tray_active`、
`tray_show_window(id)`/`tray_hide_window(id)`/`tray_focus_window(id)`、
`tray_quit`；`deep_link_supported/blocker`、`take_deep_link`、`on_deep_link`、
`handle_deep_link_event`、`last_deep_link`；`recent_documents_supported/blocker`、
`note_recent_document(path)`、`recent_documents`、`clear_recent_documents`；以及
`start_at_login_supported/blocker/enabled`、`set_start_at_login(bool)`。
对应 C ABI 在 `native/platform.h` 中为 `nu_desktop_*`，所有后端都必须实现。

托盘菜单复用 `menu_item_t` 序列化格式，普通项仍只投递桌面事件码 `11`。平台
托盘的 Show/Hide/Quit 使用保留 tag `-1/-2/-3`；`set_tray` 安装真实
`NSStatusItem` 或 Win32 `Shell_NotifyIconW`，`clear_tray` 删除平台对象。显式
Show/Hide/Focus 接收 window id，缺失窗口返回失败而不是回退到 id 0。macOS 安装
托盘后最后一个窗口的 close 只 `orderOut:`，tray Quit 投递事件码 `15`，Nax 循环
显式退出；无托盘时保留原 close-last-window 行为。Windows 使用 message-only
callback window 和 `HMENU`，`NIM_DELETE` 清理图标。

冷启动深链接在首个 view 构建前进入有界队列，`take_deep_link()` 消费第一条并保留
其余 URL；运行中深链接同时投递事件码 `14`。目标策略是：若存在窗口，聚焦当前
focused window id 并只重建该窗口；若没有窗口，target 为 `-1`、URL 留在队列，
下一次窗口首帧消费。这样既不把 URL 发给不存在的 view，也不覆盖另一个窗口的
focus/modal 状态。macOS `.app` 的 `Info.plist` 写入 `CFBundleURLTypes` 的
`naxui` scheme，`application:openURLs:` 处理冷启动和运行中 URL；raw 非 bundle
二进制没有 LaunchServices identity，`deep_link_supported()` 返回 false 和精确
`.app`/`CFBundleIdentifier` blocker。

macOS recent documents 使用 `NSDocumentController`，只在真实文件被 store 接受后
返回成功，列表按最近优先、去重、上限 12；`clear_recent_documents()` 清空系统
store。start-at-login 首选 `SMAppService.mainAppService`，不可用或未达到 Enabled
时使用带 bundle executable 的 per-user LaunchAgent；enable/disable 幂等，并报告
实际状态和 blocker。Windows/Linux 的 deep-link、recent-documents、start-at-login
以及 Linux 的托盘均 fail-closed，blocker 精确说明缺失的 registry/desktop-file/
AppIndicator/GtkRecentManager/XDG autostart 集成；Windows tray 已实现
`Shell_NotifyIconW`，但当前只有编译/PE/static marker 证据。

纯模型测试是 `tests/desktop_shell/desktop_shell.n`（7/7），覆盖 URL 规范化/有界
take、callback 保留、recent 去重/顺序/上限、tray tag、菜单替换后 callback 和
start-at-login 状态迁移。真实 Aqua 证据由
`tests/smoke/desktop_shell_macos_smoke.sh` 生成：同一 PID 的 cold/running URL、
隐藏窗口重新显示、recent-document round-trip、login toggle/cleanup、真实
`NSStatusItem`/菜单截图、close-keeps-alive 和 tray Quit。Windows/Linux CI 只做
构建和 static marker，不声称交互式托盘/URL/recent/login runtime parity。

#### 8.1.3 桌面应用生命周期：文档、单实例、quit-cancel 与 relaunch

文档层是 NaxUI 自有模型，不继承 `NSDocument`。`document_model` 定义
`.naxdoc` 格式、校验、dirty/close/quit 决策和 relaunch plan；
`documents` 提供进程内 registry、stable id、window id 和真实文件 I/O；
`handoff_model` 定义单实例消息编解码、长度上限、坏路径/URL 拒绝和超时文本。
平台 delegate 只负责把 OS 事件送入这些状态机和 Nax 事件队列。

`.naxdoc` v1 是 UTF-8 JSON：

```json
{"version":1,"title":"title","body":"body"}
```

格式常量在 `desktop/document_model/document_model.n`：`MAX_DOCUMENT_BYTES=4 MiB`、
`MAX_TITLE_BYTES=512`、`MAX_BODY_BYTES=3 MiB`、`MAX_PATH_BYTES=4096`。version、类型、
UTF-8、title 控制字节、body 控制字节、路径绝对性和 `.naxdoc` 扩展名都显式校验。
打开失败返回 blocker 且不替换当前文档；保存用同目录临时文件、平台 flush 和
`rename`（POSIX 为 `fsync`，Windows 为 CRT `_commit`），失败删除临时文件并保留
原 bytes。Save As 成功后才更新 path/title/dirty；
recent 只在真实 backend 接受后由 `note_recent_document` 记录，不能把内存列表当作
系统 store。

公开文档 API 是 `document_new/open/save/save_as/close/discard_and_close/
save_and_close/is_dirty/title/path/body`、`documents_for_window`、
`document_window`、`dirty_count_for_window`、`documents_recent`。`close` 的
`CANCEL/SAVE/DISCARD` 分别保持、写盘成功后关闭、明确丢弃后关闭；clean 文档直接
关闭。未命名 Save 返回 `needs_path=true`，Nax 层走 Save As。关闭最后一个窗口仍
由现有 tray 语义决定隐藏或退出，document registry 不改变 tray/多窗口契约。

单实例 ABI 是 `nu_desktop_single_instance_supported/blocker/start/state` 和
`nu_desktop_single_instance_handoff`，Nax façade 在 `desktop/desktop.n`。
身份优先 bundle id，raw binary 使用 `realpath` 可执行文件路径；lock/socket 名称
包含 uid 和身份哈希，默认写入
`~/Library/Application Support/NaxUI/SingleInstance/`，不可写时落用户临时目录。
主实例用 `flock(LOCK_EX | LOCK_NB)` 判定，只有持锁后清理 stale socket；socket
权限 0600。协议是 `NAXUI-HANDOFF/1` + `OPEN_FILE`/`OPEN_URL`/`ACTIVATE`，
消息上限 8192 B，connect 500 ms，ACK 1500 ms。secondary 收到 OK 才 exit 0；
拒绝、不可达、超时、坏 ACK 都返回 `error_message` 类精确 blocker，不静默丢请求。
主实例先在冷启动参数中捕获文件/URL，再在首个 view build 前交付；运行中请求先聚焦
或恢复窗口，没有窗口时创建窗口后交付。handoff 只传递校验过的路径/URL，不执行
对端命令。

quit-cancel 的 ABI 是 `nu_desktop_set_quit_guard/quit_guard_armed/quit_request/
quit_pending/quit_allow/quit_cancel_pending`；Nax 层在 dirty 文档非空时 arm。
macOS delegate 在 `applicationShouldTerminate:` 返回 `NSTerminateCancel`，投递事件
码 `22`，Nax 显示 Save/Discard/Cancel；Cancel 保持进程，Save 成功或 Discard 后
`quit_allow` 才允许真正退出，保存失败保持文档。Cmd-Q、Dock Quit、菜单 Quit 和
无 tray 的最后窗口 close 共用该路径。`SIGKILL`/系统强制退出不可拦截，未保存内容
只在当前运行内有保护，不做崩溃恢复。

`nu_desktop_relaunch` 由 detached helper 先等待旧 PID 退出，再通过 `open -na` 启动
同一 `.app`（或直接 exec raw executable）；dirty guard 未解除时 fail-closed。
Nax 侧 `relaunch_arguments_with_document` 保留当前文档参数。模型测试覆盖旧 PID
仍运行→WAIT、旧 PID 消失→START、超时→TIMEOUT、坏 executable/参数→INVALID。
测试断言旧 PID 消失后出现新 PID 和新窗口，而不是用 fork 同时留下两个主实例。

macOS Dock menu 通过 `nu_desktop_dock_menu_supported/blocker` 与
`nu_desktop_set_menu(NU_DESKTOP_MENU_DOCK, ...)` 安装真实
`applicationDockMenu:`。`menu_item_t` 的 stable id/token 和桌面事件码 `11` 复用
菜单/按钮路径；示例包含 New Document、Open…、运行时 Open Recent、Relaunch 和
Quit，不替代 tray。

| 平台 | 生命周期实现与证据 |
| --- | --- |
| macOS arm64 | 真实 POSIX lock + UNIX socket、`.app` document/UTI/URL 声明、cold/running open-file/open-url、`open -n` 同 PID、raw binary handoff、原子 `.naxdoc` round-trip、NSDocumentController recent、三选一 close、Dock/menu quit cancel/save、relaunch 新 PID/新窗口、真实 `applicationDockMenu:` 和 Aqua 截图 |
| Windows x86_64 | 只有编译/PE/static 检查；single-instance/relaunch/dock ABI 返回精确 blocker，要求 `.naxdoc` ProgID/安装器、per-user named pipe 或 `WM_COPYDATA`、AppUserModelID、`ICustomDestinationList`；没有 GUI parity 声明 |
| Linux x86_64 | 只有编译/static 检查；blocker 要求 desktop entry `%f`/`%u` 与默认 handler、运行实例 IPC、`GtkRecentManager`、XDG Actions 和 detached wait-then-exec helper；没有 GUI parity 声明 |
| portable/Web | 文档模型可共享；native 单实例/relaunch/Dock 全部 unsupported + blocker |

纯模型测试是 `tests/desktop_lifecycle/desktop_lifecycle.n`（14/14），macOS 真实
证据是 `tests/smoke/desktop_lifecycle_macos_smoke.sh`，artifact 默认写入
`build-macos/smoke/desktop_lifecycle/`，截图提交在
`docs/screenshots/readme/native-desktop-lifecycle.png`。Aqua smoke 通过
`lsregister` 注册并检查 `CFBundleDocumentTypes`、`UTExportedTypeDeclarations`、
`CFBundleURLTypes` 和 `mdls` UTI；本机无 `duti`，因此不改默认 handler，精确
blocker 写入 `summary.txt`。Windows/Linux CI 的构建 marker 不能替代 GUI 运行证据。

### 8.2 共享 overlay 原语

MyGo 的 layer/modal/popover/toast 能力被收敛成同一棵 `node_t` 值树中的节点，
而不是给每个后端加一套长期存活的窗口对象：

- `OVERLAY` 是 viewport 容器，非 floating 子节点按普通 column 流布局；
  `LAYER` 占满 viewport 并作为 floating 内容参与后置绘制/命中；
  `MODAL`/`POPOVER`/`TOAST_STACK` 都是带 `open` 与 callback 的值节点。
- `style.floating` 是唯一的层标记。`measure`/`arrange` 先处理非 floating 内容，
  再处理 floating 子节点；`paint_alpha` 和 `collect_hits` 使用同样的两趟顺序，
  `collect_floating_hits` 把 floating 子树追加到命中列表末尾，`hit_at` 的
  last-win 语义因此与绘制顺序一致。overlay/layer 根使用窗口 viewport，滚动
  内容仍由 `push_clip`/`hit_test_viewport` 裁剪；关闭的 modal/toast 子树既不
  绘制也不产生子命中目标。Native 在每个 floating surface 边界调用
  `flush_paint_text`，让后端已排队的 underlay glyph 先落盘；modal/popover/toast
  再绘制自己的不透明 surface，modal scrim 是覆盖整个 viewport 的首个层，
  因此不会出现 underlay 文本越过 panel 或 scrim alpha 二次混合。
- `ui.dialog` 是带标题的 modal；打开时 backdrop 由 NaxUI paint，初始焦点进入
  scope 内第一个可聚焦 hit，Tab/Shift+Tab 用 `next_focusable_in`/
  `previous_focusable_in` 在 scope 内循环。native 的 `settle_run_view` 在每次
  click/key/expiry 后重新计算 hit/focus，并在 modal 关闭时把焦点恢复到打开前
  的路径；Web 的 `modalReturnFocus` 保存 `data-path`/`data-key`，对 WebKit
  点击按钮不自动聚焦的行为使用点击目标路径作为 fallback。Native modal 仍是
  NaxUI 自绘层，不是 `NSModalPanel`/GTK dialog；Web 也没有使用
  `<dialog>.showModal()` 的 top-layer。
- popover 把 trigger 与 panel 放在同一个节点里，公开
  `popover_placement_t.AUTO/BOTTOM_* /TOP_*`、`.popover_flip(bool)` 和
  `.popover_margin(px)`。默认 `AUTO` 从 trigger 下方、按 `.placement` 的
  alignment 开始；每帧用实际 viewport 和 panel 测量做 collision：下方空间
  不足时尝试上方，上方不足时尝试下方，再在水平/垂直方向夹到默认 8 px 安全
  边距。显式 placement 仍参与同一 flip 决策；`.popover_flip(false)` 只夹紧
  不反向。trigger 在滚动容器里时，Native 的 arrange 会使用滚动裁剪后的
  trigger box 重新放置 panel，Web 在 scroll/resize 后根据真实
  trigger/panel rect 重定位；trigger 完全被裁剪/隐藏时 panel 不布局/不渲染。
  trigger 点击发 toggle，Escape/outside 发 dismiss，`on_open_change` 把
  expanded 状态写回视图 signal。Native 的 Enter/Space 从 focused trigger
  打开 popover，并把焦点移到 panel 内第一个可聚焦项；Escape/outside 关闭
  后把焦点还给 trigger。Web 的 `focusPopoverPath` 走同一语义，避免键盘
  打开后焦点仍停在 trigger 或落回 body。
- toast stack 的默认可见上限是 **3**；`.max_visible(n)` 改变上限，`n=0`
  表示不设上限。`.overflow_policy(REPLACE_OLDEST)` 是默认策略，会按 episode
  的 `started_at` dismiss 最旧项（相同时按树中顺序），并保证每个 episode
  `on_dismiss` 只触发一次；`.overflow_policy(QUEUE)` 保留超出项为 open 但
  不布局、不绘制、不产生 a11y/点击命中，也不调用 dismiss。Native 事件循环
  每轮执行 `enforce_toast_stacks` 和 `expire_toasts`，Web 在 GET/POST 时执行
  同样逻辑，并把剩余毫秒下发为浏览器 timer。`pause_on_hover` 默认开启：进入
  stack 或任一 toast 时记录 stack 内 toast 的暂停区间，离开后从
  `timeout - elapsed - paused_total` 继续；暂停状态按 native window/Web
  session scope 隔离。timeout 仍由共享 `ui.now_ms`/`ui.set_clock` 驱动。
  action/dismiss 都是普通 Nax callback，不把闭包指针塞进 DOM 或平台对象。
  `TOAST` 在 a11y JSON 中标记 `liveRegion`；macOS 在每次公开树重建时比较
  当前 live node 路径集合，只有新出现的路径发送
  `NSAccessibilityAnnouncementRequestedNotification`，因此打开时朗读一次，
  repaint 不重复，关闭/timeout 后节点从公开树移除，不残留也不再次公告。
- **未实现**：不支持按 key/level 的分组或合并，也不做跨窗口/跨会话队列协调；
  toast 的 `started_at` 是 episode 身份，若上层视图用同一个时间戳重新打开同路径
  episode，调用方仍需按语义区分新旧 episode。
- Web 层使用语义 markup：modal 是 `role="dialog"` + `aria-modal="true"`，
  popover trigger 是 `aria-haspopup="dialog"`/`aria-expanded`，panel 是 dialog，
  toast 按 level 输出 `role="status"` 或 `role="alert"` 加 `aria-live`/
  `aria-atomic`。layer/modal/popover/toast 的 CSS `z-index` 分别固定为
  30/80/70/90；inert layer 根使用 `pointer-events:none`，只有实际内容
  恢复 pointer event，避免满屏透明层挡住 underlay。popover wrapper 输出
  `data-popover-placement`/`data-popover-align`/`data-popover-gap`/
  `data-popover-margin` 和 `data-popover-flip`，浏览器用
  `getBoundingClientRect()`/`ResizeObserver`/scroll/resize 做与 core 等价的
  flip/clamp；trigger 被裁剪时给 panel 设置 `hidden` 和
  `data-panel-clipped="1"`。Web modal 是普通 NaxUI HTML 层，不是原生
  `<dialog>.showModal()`。

### 8.3 Hover/pointer-move 与 tooltip

- **事件模型**：`pointer_ev_t { path, x, y }` 是值语义结构；union 增加
  `pointer_move` / `hover_enter` / `hover_leave`，并保留 click 为独立语义。
  `pointer_move(path,x,y)`、`hover_enter(path,x,y)`、`hover_leave(path,x,y)` 是公开
  构造器。事件编码 12/13 继续是 drag-end/drag，14/15 保留给 desktop
  deep-link/quit，新增 16/17/18 分别表示 pointer-move/leave/blur，避免与既有
  multi-window ABI 冲突。
- **节点 API**：`.on_hover(fn() ...)`、`.on_leave(fn() ...)`、
  `.on_pointer_move(fn(int,int) ...)`、`.tooltip(string)`、`.tooltip_delay(ms)`。
  回调仍走 `ui.dispatch`/`node_t.fire`；disabled 节点不触发 hover/leave/move
  callback，但显式 tooltip 仍可作为 intentional 行为命中并显示。
- **路径链语义**：`hover_chain(hits,px,py)` 从裁剪后的 hit 列表选择最深的 top target，
  只收集它的祖先路径；`hover_transition(previous,next,x,y)` 计算公共前缀，先自底向上
  发 leave，再自顶向下发 enter。相同链上的移动不重复 enter/leave；child→parent
  只 leave child，parent 仍是公共祖先。pointer-move 对链中每个路径派发，坐标来自
  同一 hit viewport。命中沿用 scroll clip、floating 后置、隐藏 modal/toast、
  popover open 和 overlay/layer z-order。
- **后端路径**：macOS 每窗口 `NaxUIView` 安装
  `NSTrackingMouseMoved|NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect`
  跟踪区域，`updateTrackingAreas` 在 view 挂载/resize/open 后刷新，窗口
  `setAcceptsMouseMovedEvents:YES`；坐标经 `convertPoint` 转到 view 坐标。Windows
  对每个 HWND 在 button-independent `WM_MOUSEMOVE` 上发 pointer event，首次移动
  调用 `TrackMouseEvent(TME_LEAVE)`，`WM_MOUSELEAVE` 发 leave；队列只在相邻
  pointer-move 的 window_id 相同时合并坐标。Linux id 0 GTK 路径增加
  `motion-notify-event`/`leave-notify-event` 和 pointer-motion mask，X11 回退增加
  `PointerMotionMask`/Enter/Leave；id>0 仍按既有 GL 全局状态 fail-closed。Web
  在渲染节点上监听 `pointerenter`/`pointerleave`/`pointermove`，通过既有 Web 事件
  通道发送 ancestry previous/next；pointermove 在客户端 100 ms 合并，transition
  发送再做 20 ms 合并，避免快速鼠标洪泛服务端。
- **Tooltip 生命周期**：`tooltip_wait_ms` 默认 500 ms，`.tooltip_delay(0)` 可立即、
  负值归零；`tooltip_session_arm/tick` 使用 `now_ms()`，`ui.set_clock` /
  `freeze_clock` 可确定性推进。native 每窗口循环在绘制前 tick，16 ms poll 循环
  在延时到期时自然唤醒并重绘，不依赖键盘/点击。pointer tooltip 在 pointer leave、
  pointer down、scroll、Escape、modal dismissal、window blur/resign-key、trigger
  被裁剪/移除时清除；focusable trigger 的键盘焦点使用同一 session 延时显示，blur
  隐藏。隐藏或完全 clipped 的 trigger 不在 hit 列表，不显示 tooltip。
- **绘制与命中**：tooltip 不创建额外 window，也不是 OS tooltip；`paint_tooltip`
  在普通内容、focus、select popup 之后绘制，因此位于 floating overlay 最上层；
  bubble 由 `tooltip_layout` 锚定 trigger、横向 clamp 到 viewport、下方空间不足时
  翻到上方。它不进入 `hit_t`，所以不会拦截 click/hover/scroll。Web 输出固定定位
  `.nax-tooltip`，带 `role="tooltip"` 和 `aria-describedby`，`pointer-events:none`；
  scroll restore 通过 programmatic-scroll 标记避免误 dismissal。
- **证据边界**：macOS arm64 的 `tests/smoke/tooltip_macos_smoke.sh` 在真实
  Aqua/Metal 窗口验证 hover 延时、clipped trigger、scroll/pointer-down/blur、
  edge flip/clamp、键盘焦点和截图；Web 由 Playwright Chromium/Firefox/WebKit
  验证。Windows/Linux 的 mouse-move 代码路径已接通并由 CI 编译/static + 共享 core
  测试覆盖，但当前没有交互式 GUI 截图或 parity 声明。

popover placement 已走 viewport collision/flip/clamp 和滚动跟随，toast stack
已有默认上限 3、REPLACE_OLDEST/QUEUE、hover pause、once-only dismissal 和
公开 AX/live-region 公告；native modal 仍是 NaxUI 自绘层而不是
`NSModalPanel`/GTK dialog，Web 也没有 `<dialog>.showModal()` 的 top-layer。
macOS 真实 VoiceOver 证据覆盖 modal/popover 的开闭 role/state/focus 和两次
toast episode 各一次 `Draft saved` 朗读；Linux/Windows 的 overlay GUI/读屏
证据仍未建立。

## 9. 已知取舍

- Native 文本宽度和 baseline ascent/descent 来自 CoreText/Pango/DirectWrite 真实后端 API（Windows 失败时回退 GDI），Web/headless 的文本宽度仍是估算值；Web baseline 由浏览器字体度量决定。跨后端比较文本布局时要预期几像素差异；portable 没有真实 metrics，baseline 回退 START；
- `ui.rich_text` 仍是只读 paragraph primitive，只覆盖 bold、italic、foreground color、theme token 和 size 的 flat runs；Native rich metrics 不合并 grapheme cluster，换行是 UTF-8 codepoint-boundary 的 greedy 结果，不承诺 Web 的 word-boundary 断行位置。它没有 selection/caret/编辑，也不解析 Markdown/HTML（安全 Markdown 显示是独立的 `ui.markdown` 节点工厂，见 §5.4）；没有 bidi overhaul、remote font、underline/link/background 或 per-run paragraph alignment。macOS arm64 有真实 Aqua 截图；Linux/Windows styled backend 已接通但本轮没有独立 rich GUI 截图；无 styled hook 的路径会记录 italic style loss，portable 不声称真实绘制；
- `ui.rich_editor` 是独立受控值，支持 styled runs 的 caret/selection、UTF-8 codepoint 编辑、跨 run 样式和 canonical serialization；但只接受 plain-text paste，editor 本身不解析 Markdown/HTML（显示 Markdown 见 §5.4），不接受富 HTML 导入、图片/表格嵌入、collaboration、完整 bidi、远程字体、arbitrary CSS 或 per-run paragraph alignment。Native 交互式证据只在 macOS arm64 Aqua/Metal（`tests/smoke/rich_editor_macos_smoke.sh`），Web 由 Playwright Chromium/Firefox/WebKit 验证真实 contenteditable 输入和样式；Linux/Windows 只有共享 core + CI 编译/static marker，不声称 GUI parity。Native/Web 的 a11y 只验证语义属性和 Cocoa tree/DOM，没有 VoiceOver/NVDA 实机通过声明；
- 安全 Markdown 显示是封闭子集，不是 CommonMark/HTML 引擎：只支持 ATX 标题 1–6、段落、`-`/`*`/`+` 与数字 `.`/`)` 列表及缩进嵌套、嵌套 `>` 引用、三反引号或 `~~~` fenced code、单反引号 inline code、`**`/`__` bold、`*`/`_` italic、`[label](dest)` 和 ASCII 标点反斜杠转义；URL 只允许 `https://`、`http://`、非空 `mailto:`、`/`、`./`、`../`、`#`，危险/畸形 scheme 与 `//` fail-closed。明确不支持 raw HTML、HTML entity 解码、tables、images、autolinks、reference links、task lists、setext headings、horizontal rules、CommonMark soft/hard line-break 语义（段落内换行按字面换行保留）、syntax highlighting、footnotes、math、arbitrary CSS/scripts、native 链接激活/导航和 grapheme-cluster 重构。macOS arm64 有真实 Aqua/Metal 截图；Linux/Windows 只有共享 core + CI ELF/PE/static marker，不声称 GUI parity 或 native 链接运行；Web 三引擎验证 semantic HTML、escape 和 URL 白名单；富文本 editor 仍不接受 Markdown/HTML paste；
- 控件广度 wave 1 的 accordion/avatar/badge/breadcrumbs/segmented/stepper/rating/skeleton 共用 core 值语义、布局、绘制、命中和 Native/Web 事件路径，但没有平台原生主题控件。avatar 只支持 initials；breadcrumb 没有 overflow menu；rating 只有整数星；stepper 只有整数 step；skeleton 只有 pulse。Native 交互式证据只在 macOS arm64 Aqua/Metal（`tests/smoke/controls_wave1_macos_smoke.sh`），Web 由 Playwright Chromium/Firefox/WebKit 覆盖，Linux/Windows 只证明共享 core/CI 编译，不声称 GUI parity；
- Native 已支持 IME 提交/preedit、剪贴板、多行输入、选区、Home/End/Delete、鼠标定位和滚轮；Web 输入逐键提交并在重渲染后恢复焦点、光标和选区；
- 布局已支持 `basis`、row wrap、grid、tabs、table、虚拟列表、纵向/横向/双轴滚动容器、aspect、absolute、sibling z-index、四边 direct-child sticky、按轴 wheel/键盘滚动链、Native 横纵自定义 scrollbar 和 row baseline；剩余 gap 是完整 CSS stacking context/transform context、嵌套 sticky 或任意祖先 overflow 的 CSS sticky、column/grid baseline、通用 CSS scrollbar 与惯性/回弹、Web 仍使用原生 overflow scrollbar，以及仍非完整 CSS flex/grid 语义。Native scrollbar 的真实交互证据只在 macOS arm64 Aqua，Linux/Windows 仅共享代码/CI 编译，不声称 GUI parity；
- 方向感知布局只实现 LTR/RTL 最近祖先继承、逻辑 start/end 边、row/row wrap/grid 主轴镜像和文本 start/end 对齐，不是完整 Unicode BiDi/CSS `unicode-bidi` 引擎；混合方向文本 shaping、bidi reordering 和完整 logical border/shadow 未实现。受限 transform 只有 translate/centered scale/centered rotate 的固定顺序，没有任意矩阵、skew、3D、独立 transform-origin、透视、祖先 context 或完整 stacking context；Linux/Windows/portable 当前是无变换路径的 identity fail-closed。Transition 只插值已存在的数值/颜色/token 与 transform，不动画布局尺寸，只有显式 `.transition()` 节点参与；真实交互证据只在 macOS arm64 Aqua 和 Playwright 三引擎，Linux/Windows 不声称 GUI parity；
- SVG 只支持 `svg/g/rect/circle/line/polyline/polygon/path M/L/C/Q/Z`、viewBox、translate/positive-uniform-scale、fill/stroke/stroke-width 和 basic opacity；Web 输出真实 inline SVG，macOS arm64 用 CoreGraphics `CGPath` 真实光栅，Linux/Windows native、GPU/Cairo 和 portable 明确 fail-closed。没有 text、rounded rect、CSS、gradients/filters/masks/clipPath/patterns、images/use、animation、fonts、external fetch、nested svg 或 `preserveAspectRatio` 变体；group opacity 是逐 shape alpha 近似而不是隔离组合成，不能声称与浏览器 SVG 视觉等价。Aqua 运行证据只在 macOS，Web 由 Playwright 三引擎验证受限子集；
- Native 已生成 role/label/hint/checked/expanded/selected/range/focused/liveRegion 语义树并发布 `_NAXUI_A11Y`，AT-SPI 已解析表单状态和真实焦点；Orca 46.1 在 Xvfb/Openbox 中完成了 counter/form/overlay 的端到端语音审计，slider 标签+值和 select Banana 朗读已通过，但 Linux 仍记录 Space/多选 toggle、隐藏 dialog、Popover ATK role、toast 朗读和 widgets ATK role/focus 失败；精确 blocker 是 `native/atspi.c::role_for_name` 缺 dialog/menu/menuitem/alert 映射且解析忽略 `liveRegion`，真实 Linux 复测需交给 NaxUI Bot/Linux host。macOS 26.3 Aqua 的 2026-12-09 复测则对 counter/form/widgets/overlays 四个 native 场景通过 public AX 递归、真实 VoiceOver 控件级 name/role/value/state、Space/Enter、Tab/Shift-Tab、roving focus、dialog/popover 开闭和 toast live-region 公告断言；segmented、Safari/Web VoiceOver 与其他版本仍未覆盖，边界见 `docs/a11y-audit.md`；Web 有对应 `aria-*` 和真实表单元素，但没有 NVDA/VoiceOver Web 实机审计；
- Linux 窗口 GPU 路径仍是 Pango + 每字符串纹理缓存（新增 fontconfig 彩色字体探测/选择和显式状态），Windows 文本路径走 DirectWrite/D2D color-glyph 或 GDI 回退写入 DIB、D3D11 仍是整帧纹路上传，离屏 GPU 后端仍是矩形/线段批处理 + Pango/Cairo 文字合成；macOS Metal 窗口普通文本已改为 CoreText 逐字形 R8 glyph atlas + textured quads，颜色 emoji 走独立 RGBA texture/cache/pipeline，圆角、描边等非文字图元仍由 CoreGraphics 软件帧缓冲生成；动画 v1 由 `node_t` 补间参数和时钟驱动 native redraw / Web CSS keyframes，图片由 ImageIO 或 vendored `stb_image` 解码并缓存；
- WebView 覆盖 Linux GTK3/WebKitGTK 4.1、Windows Win32/WebView2 和 macOS arm64 Cocoa/WKWebView，三者共享 `window.naxui.post`/`receive` 双向桥接；macOS WKWebView 已在 matching-host Aqua 会话验证，CI 只做构建/静态检查；
- macOS 已提供 Cocoa + Metal present、CoreText 逐字形 R8 glyph atlas 普通文本、独立 RGBA color-glyph 路径、CoreGraphics 非文字图元与强制回退、`NSTextInputClient` IME、Cocoa public AX 控件树、真实 bounds/frame、focus/value/layout 通知、toast announcement 和 WKWebView 载体，并在 macOS 26.3 arm64 验证；全 GPU 图元仍未实现，VoiceOver 的 counter/form/widgets/overlays 控件级复测已通过，包括 dialog/popover role/state/focus 与两次 toast live-region 朗读，但 segmented、Safari/Web 与其他版本仍未覆盖，不能外推为 full VoiceOver pass。Windows 已提供真实 Win32 窗口后端、DirectWrite/D2D color-glyph 文本路径、GDI/DIB 回退、D3D11/DXGI present 和 WebView2 载体，并在目标机完成 DirectWrite/D2D 像素 smoke 与既有窗口验证，但 GPU 文本/glyph atlas、D3D11 GUI 文本矩阵和更广泛字体/未来系统版本保证仍未实现；Linux color emoji 已接入 fontconfig `color=true` 探测/Pango family fallback、显式状态和 Xvfb 像素证据，但 Noto Color Emoji 2.047 的 ZWJ family 是字体内灰度占位；分别见 `docs/macos-bringup.md`、`docs/windows-bringup.md` 与 README 的平台边界；
- 表单控件没有平台原生主题/弹层：select 是 NaxUI 绘制的紧凑按钮/搜索输入 + option list，支持受控多选，但不支持异步/远程 options、fuzzy ranking、逐 option disabled 多选或虚拟化；slider 在 macOS/Windows 有连续拖动，Linux shim 只支持点击和键盘；tree 没有虚拟化、多选、typeahead 或拖放；radio group 的 NaxUI 自绘路径已有 roving focus 和 disabled skip；
- 桌面服务按 key/focused 窗口工作：macOS 有真实 NSMenu/panel/alert/Carbon hotkey、`NSStatusItem`、LaunchServices URL、NSDocumentController 和 SMAppService，Windows 有 Win32 menu/dialog/hotkey 与 `Shell_NotifyIconW` tray，Linux 有 GTK dialog/X11 hotkey；Linux GTK 菜单/通知、Windows 通知和 raw macOS 二进制通知均显式 unsupported，Wayland 全局快捷键 blocked。macOS desktop shell 有 Aqua 运行时证据；Windows tray 和 Linux/Windows 的其余 shell 服务只有编译/static marker 或精确 blocker，不声称 GUI parity。macOS 的自动化菜单选择不作为通过证据，真实右键和物理全局快捷键仍需 bring-up runbook 手测；
- overlay 复用单一值树和共享 hit/paint/focus 契约；popover 已支持 viewport collision、flip、8 px clamp、显式 placement、滚动跟随和键盘打开后的 panel 焦点转移/关闭回焦，toast stack 已支持默认上限 3、REPLACE_OLDEST/QUEUE、hover pause、剩余时间恢复、once-only dismissal 和 live-region 公告。仍未实现按 key/level 的 toast 分组/合并、OS 原生 modal/panel、Web `<dialog>.showModal()` top-layer、跨窗口/跨会话队列协调；macOS Aqua 的 overlay 交互和 VoiceOver 已通过，Windows/Linux 的 overlay GUI 仍只证明编译/static 与共享 core，不声称 parity；
- 状态在进程内，多用户 Web 会共享；生产需要 session/状态隔离；
- 没有并发渲染锁；Native 多窗口单线程，每窗口状态隔离但没有跨窗口同步/批处理；Web 由 `std/http` 协程调度；
- `signal_t<T>` 的订阅是同步调用，没有批处理/去重。
- 安装交付覆盖 macOS `.app`/DMG、Linux deb/rpm 和 Windows per-user NSIS，但没有 MSI/MSIX/AppImage；POSIX 运行时 updater 已实现 check/stage/apply/rollback/status，但没有 delta、后台调度、自动重启或 Windows updater；macOS 本机只有 ad-hoc，Linux rpm 在 Ubuntu 上以 `--nodeps` 验证且未做真实 Fedora/SUSE 依赖求解。

这些取舍在 0.2.6 是刻意选择：先把“Nax 写 UI 是什么样”跑通，再逐项替换成更复杂的实现。

## 10. 版本策略

当前版本线停留在 **0.2.x**。日常修复和兼容性增强只递增 patch 版本；原计划的 0.3.0 已按维护者要求拆入 0.2.5 / 0.2.6，不再发布 0.3.0。

## 11. 开发者 CLI：项目根的一层薄约定

新增的 `naxui-cli` 不是第二个 UI 框架，也不是 `/usr/bin/naxui` 应用二进制的
别名。它只把“新用户需要先读一整套仓库脚本”这件事收敛成项目根的几个稳定
命令；底层仍然调用同一个 pinned Nax、同一个 `scripts/build-native-*` 和
同一套测试 runner。

入口分成两个薄层：

- POSIX `bin/naxui-cli` 只负责定位 checkout、source
  `scripts/naxui_cli/*.sh` 并分派子命令；错误、TOML 读取、local dependency
  缓存、JSON 转义和进程树清理都在共享 shell helper 里；
- Windows `scripts/naxui-cli.ps1` 使用 PowerShell 原生路径、junction 和
  `taskkill /T`，不依赖 WSL/MSYS；它复用 `build-native.ps1` /
  `build-web.ps1`，并明确把交互式 GUI、snapshot 和 watch 留给真实桌面
  session 验证。

`init` 的模板放在 `templates/naxui-cli/`，由 CLI 复制并替换
`__PACKAGE_NAME__`、`__NAXUI_ROOT__`、`__NAXUI_VERSION__` 等占位符。这样
模板本身可以像普通源码一样被 review、构建和测试，而不是藏在超长 heredoc
里；`--force` 通过生成标记区分 CLI 文件和用户文件，未知文件永不删除。

pinned Nax 当前仍把 local dependency 解析到
`$HOME/.nax/package/sources/naxui@<version>`。CLI 在项目自己的
`.naxui/home` 下建立 symlink（Windows junction），只在构建/测试子进程中
覆盖 `HOME`/`USERPROFILE`。这是对当前 compiler 行为的封装，不是新的依赖
协议；全局缓存不会被改写。

`dev` 的默认值刻意是“构建并运行一次”，避免用户只敲 `naxui-cli dev` 就
意外进入无限监听。`--watch` 是轮询重建：每次变化先终止旧子进程、完整
重建、再重启；退出时清理进程树。文档和输出都使用“polling rebuild”，不把
它描述成 hot reload、增量编译或状态保持。`--snapshot` 只属于 native，
`--web` 复用现有 Web 构建脚本，不伪造 WebView 原生能力。

`doctor` 和 `test` 都采用 fail-closed：缺少 `nax`、坏 `package.toml`、
不可达 local dependency、无测试文件、失败的 Nax 测试或不支持的宿主都返回
非零；JSON 的 `ok`/`checks[]`/`blockers[]` 是 CI 可读契约。在 NaxUI
checkout 根，`test` 默认转发现有平台全套测试脚本，避免开发者 CLI 另起一套
漏测的 runner。

真实证据分平台记录：macOS arm64 在 Aqua/Metal 下构建并运行三个模板、
生成非空 PNG snapshot，并验证源码变化触发一次重建和清理；Linux 用 Xvfb
运行同一 full smoke；Windows hosted CI 只证明 init、doctor、test 和 native
PE 编译，不能证明交互式窗口、snapshot 或 watch。后三者必须由真实 Windows
桌面 session 或 Win Bot 主机验证，README 不会把 CI 编译和 shell 静态检查
写成 Windows GUI 已通过。
