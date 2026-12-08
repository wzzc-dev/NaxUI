# Linux 原生 GTK + Orca 屏幕阅读器审计

本文记录 2026-12-08 在 Ubuntu 24.04.3 LTS x86_64 主机
`10.213.35.61` 上，用真实 Orca 46.1、AT-SPI/ATK 和
speech-dispatcher/espeak-ng 对 NaxUI native GTK3 示例做的端到端审计。
主证据是实际运行的 native 窗口、XTest 键盘事件、Orca 的
`SPEECH OUTPUT`、speech-dispatcher 音频写入、写入 ALSA 文件的非静音
波形和窗口截图；AX/AT-SPI dump、DOM 和 CI 编译只作为辅助证据。

## 1. 结论

本轮确实捕获到了真实 Orca 语音，但**不是完整屏幕阅读器通过**。
`counter`、`form`、`overlay` 的焦点发布和多数朗读已经工作，仍有四组
真实产品失败：

- `Space` 不激活 focused Reset、checkbox 或 switch；`Enter` 可以。
  `Fruit picks` 多选弹层中的 `Space` 也没有把 Banana 从 `0,2` 改为
  `0,1,2`。
- `overlay` 中已关闭的 modal dialog 仍出现在初始 AT-SPI 树里；
  `Popover` 及其弹出面板映射为 `ATK_ROLE_UNKNOWN`。
- toast 可以打开，但 Orca 没有朗读 `Draft saved.`。
- `widgets` 的 Tab 不产生 focused 控件；`tablist`、table、row、cell、
  list、listitem 等映射为 `ATK_ROLE_UNKNOWN`，Orca 把整棵大树拼成
  一段朗读。

已通过的真实路径包括：counter 的 Tab/Enter/entry；form 的 radio
roving arrow、switch Enter、slider 标签和值、普通/可搜索 select、
tree；overlay 的 dialog open/focus/Tab/Escape 恢复和全部按钮朗读。
此前记录的 slider 裸值、select 不朗读 Banana 已在本轮修复并通过。

## 2. 真实前提与 rootless 安装

主机信息：

```text
Ubuntu 24.04.3 LTS
Linux 6.8.0-147-generic x86_64
Python 3.12.3
D-Bus Message Bus Daemon 1.14.10
```

Orca/speech 栈没有安装到系统 `/usr`，而是用 `apt-get download` +
`dpkg-deb -x` 解包到本地前缀：

```text
Orca                         46.1-1ubuntu1
speech-dispatcher            0.12.0~rc2-2build3
speech-dispatcher-espeak-ng  0.12.0~rc2-2build3
espeak-ng                    1.51+dfsg-12build1
espeak-ng-data               1.51+dfsg-12build1
python3-pyatspi              2.46.1-1
python3-speechd              0.12.0~rc2-2build3
at-spi2-core (host)          2.52.0-1build1
libgtk-3-dev (build root)    3.24.41-4ubuntu1.3
```

本次使用的前缀和 sysroot：

```text
NAXUI_ORCA_PREFIX=/tmp/naxui-orca-prefix.6EvQRj
NAXUI_ORCA_SYSROOT=/tmp/naxui-orca-rt/root
```

包名清单在
[`scripts/orca-audit-packages.txt`](../scripts/orca-audit-packages.txt)。
下面的步骤不需要 root，也不修改系统 `/usr`：

```bash
PREFIX=/tmp/naxui-orca-prefix
SYSROOT=/tmp/naxui-orca-rt/root
PKGS=/tmp/naxui-orca-debs
ROOT="$(pwd)"

mkdir -p "$PREFIX" "$SYSROOT" "$PKGS"
(
  cd "$PKGS"
  xargs -n1 apt-get download < "$ROOT/scripts/orca-audit-packages.txt"
)
for deb in "$PKGS"/*.deb; do
  dpkg-deb -x "$deb" "$PREFIX"
  dpkg-deb -x "$deb" "$SYSROOT"
done
```

清单同时包含运行包和 GTK/ATK 开发头文件；`PREFIX` 提供 Orca 运行时，
`SYSROOT` 只用于 `pkg-config` 和编译 native guest。`at-spi2-core`、
Xvfb、`dbus-run-session`、Openbox、`xdotool` 等主机工具不来自这个
前缀。

## 3. 复现

脚本在 Xvfb + `dbus-run-session` 中启动 Openbox、speech-dispatcher 和
Orca，用 XTest 向真实窗口发送 Tab/Enter/Space/Escape/方向键，并用
pyatspi 读取 focus 状态。Orca 46.1 的 `otherOrcas()` 使用
`pgrep -u <uid> -x orca`；同一用户已有 Orca 时脚本会提前拒绝运行，
因此场景必须顺序执行。

本次实际命令：

```bash
NAXUI_ORCA_PREFIX=/tmp/naxui-orca-prefix.6EvQRj \
NAXUI_ORCA_SYSROOT=/tmp/naxui-orca-rt/root \
NAXUI_ORCA_SCENARIOS=counter,form,overlay \
NAXUI_ORCA_ARTIFACT_DIR=/tmp/naxui-audit-rebased-final \
./scripts/audit-linux-orca-a11y.sh
```

第二轮补齐当前 `overlays` 控件和 widgets 边界：

```bash
NAXUI_ORCA_PREFIX=/tmp/naxui-orca-prefix.6EvQRj \
NAXUI_ORCA_SYSROOT=/tmp/naxui-orca-rt/root \
NAXUI_ORCA_SCENARIOS=overlay,widgets \
NAXUI_ORCA_ARTIFACT_DIR=/tmp/naxui-audit-rebased-final \
./scripts/audit-linux-orca-a11y.sh
```

脚本内部每个场景执行：

```bash
xvfb-run -a -s "-screen 0 1280x1024x24" \
  dbus-run-session -- bash scripts/audit-linux-orca-a11y.sh --inner ...
```

speech-dispatcher 配置为 `AudioOutputMethod "alsa"`、
`AudioALSADevice "naxfile"`；ALSA file PCM 把原始 22050 Hz s16le
样本写入 `<artifact>/speech.raw`，脚本再包装成 `speech.wav`。这证明
语音不仅出现在 Orca 日志里，也确实进入了 speech-dispatcher 的音频
sink，而不是静音占位。

## 4. 控制矩阵与真实结果

### 4.1 Counter

| 项目 | 结果 |
| --- | --- |
| 初始 AT-SPI 树 | PASS：frame、panel、static、button、checkbox、entry、progress bar |
| Tab 顺序 | PASS：`−1`、`+1`、`Reset`、`已完成`、`你的名字`、备注 entry |
| AT-SPI focus | PASS：每个 Tab 位置都有唯一 focused 节点 |
| Orca 朗读 | PASS：frame、三个按钮、checkbox、两个 entry |
| `Enter` 激活 Reset | PASS：计数 `12 -> 0`，Orca 先朗读 `return` |
| `Enter` 切换 checkbox | PASS：`checked false -> true`，Orca 朗读 `checked` |
| `Space` 激活 Reset | **FAIL**：计数仍为 `12` |
| `Space` 切换 checkbox | **FAIL**：`checked` 仍为 false |
| entry 输入 | PASS：XTest 输入 `ada` 后 AX value=`ada` |
| multiline 输入 | PASS：XTest 输入 `hi` 后 AX value=`hi` |

关键语音：

```text
SPEECH OUTPUT: 'Screen reader on.'
SPEECH OUTPUT: 'NaxUI Native Counter frame.'
SPEECH OUTPUT: '−1 push button.'
SPEECH OUTPUT: 'Reset push button.'
SPEECH OUTPUT: '已完成 check box not checked.'
SPEECH OUTPUT: '你的名字 entry.'
SPEECH OUTPUT: '备注（支持多行、Ctrl+C/X/V） entry.'
```

音频：`55.190s`，`nonzero=873931`。

### 4.2 Form widgets

| 项目 | 结果 |
| --- | --- |
| 10 次 Tab | PASS：Alpha、Notifications、Volume、Fruit、Search fruit、Fruit picks、Root、Leaf A、Leaf B、回绕 Alpha |
| radio 初始状态 | PASS：Alpha=selected；Orca 朗读 `Alpha.` + `selected radio button` |
| radio Right 两次 | PASS：Alpha -> Bravo -> Charlie，状态行和朗读同步 |
| switch `Enter` | PASS：`switch=on`，Orca 朗读 `pressed` |
| switch `Space` | **FAIL**：`switch` 仍为 off |
| slider Right | PASS：AX `slider=45`，value=`45` |
| slider 朗读 | PASS：同时出现裸值 `45` 和 `Volume slider 45.` |
| select Enter/Down/Enter | PASS：AX value `Apple -> Banana`，Orca 朗读 `Banana.` |
| 可搜索 select | PASS：输入 `ban` 后 Enter 选中 Banana（AX value/state） |
| 多选 select | **FAIL**：`Fruit picks` 的 Down/Space/Enter 没有把状态从 `0,2` 改成 `0,1,2` |
| tree Down | PASS：Root -> Leaf A，AX `selected=True` |
| tree 朗读 | PASS：Root/expanded、Leaf A/collapsed 分开朗读 |

关键语音：

```text
SPEECH OUTPUT: 'Plan panel.'
SPEECH OUTPUT: 'Alpha.'
SPEECH OUTPUT: 'selected radio button'
SPEECH OUTPUT: 'Bravo.'
SPEECH OUTPUT: 'Charlie.'
SPEECH OUTPUT: 'Notifications toggle button not pressed.'
SPEECH OUTPUT: 'Volume slider 40.'
SPEECH OUTPUT: '45'
SPEECH OUTPUT: 'Volume slider 45.'
SPEECH OUTPUT: 'Fruit combo box.'
SPEECH OUTPUT: 'Banana.'
SPEECH OUTPUT: 'Files tree'
SPEECH OUTPUT: 'Root.'
SPEECH OUTPUT: 'expanded.'
SPEECH OUTPUT: 'Leaf A.'
SPEECH OUTPUT: 'collapsed.'
```

音频：`104.114s`，`nonzero=1446402`。

### 4.3 Overlay/dialog/toast

| 项目 | 结果 |
| --- | --- |
| Tab 顺序/回绕 | PASS：Open dialog、Show toast、Burst 4 toasts、Toggle queue、Open menu、Scrolled menu、Edge menu、回绕 Open dialog |
| Enter 打开 dialog | PASS：JSON `state modal=open`；focus 进入 `Save dialog` |
| dialog Tab | PASS：Save dialog -> Cancel dialog |
| Escape 关闭 dialog | PASS：JSON `state modal=closed`；focus 回到 `Open dialog` |
| dialog 朗读 | PASS：Open dialog、Save dialog、Cancel dialog |
| Enter 打开 toast | PASS：JSON `state toast=open` |
| toast 朗读 | **FAIL**：没有 `Draft saved.` |
| 已关闭 toast 的树暴露 | PASS：初始树没有 `Draft saved` 节点 |
| 已关闭 dialog 的树暴露 | **FAIL**：初始树仍有 `role='unknown' name='Overlay lab dialog'` |
| Popover role | **FAIL**：`role='unknown' name='Popover'`；Scrolled/Edge menu panel 也是 unknown |

关键语音：

```text
SPEECH OUTPUT: 'Open dialog push button.'
SPEECH OUTPUT: 'Show toast push button.'
SPEECH OUTPUT: 'Burst 4 toasts push button.'
SPEECH OUTPUT: 'Toggle queue push button.'
SPEECH OUTPUT: 'Open menu push button.'
SPEECH OUTPUT: 'Scrolled menu push button.'
SPEECH OUTPUT: 'Edge menu push button.'
SPEECH OUTPUT: 'Save dialog push button.'
SPEECH OUTPUT: 'Cancel dialog push button.'
```

音频：`268.264s`，`nonzero=4595422`。

### 4.4 Widgets 边界（不是 PASS）

widgets 的完整 AT-SPI 树确实被抓到；Orca 也启动了并朗读了 frame 和
整棵树的拼接文本。但控件导航和语义都失败：

```text
focus-initial  PASS  tree captured
widgets-tab    FAIL  focused_count=0 after Tab
widgets-roles  FAIL  tablist/table/list nodes map to ATK_ROLE_UNKNOWN
orca-speech-startup  PASS  Screen reader on.
orca-speech-widgets-frame  PASS  NaxUI Widgets frame.
speech-audio   PASS  .../widgets/speech.wav
```

实际 focus probe：

```text
atspi-focus: app='widgets-app' frame='NaxUI Widgets'
atspi-focus: focused_count=0 names=[]
```

Orca focus-manager 在这个示例中只到 frame 和 `panel: 'group'`，没有
进入任何控件，并把整棵 tree 的文本拼成一次朗读：

```text
SPEECH OUTPUT: 'NaxUI Widgets frame.'
SPEECH OUTPUT: 'group panel.'
SPEECH OUTPUT: 'Switching tabs rebuilds ... Virtual row 10.'
```

完整树和 probe 日志在
[`widgets-atspi-tree.log`](a11y-evidence/widgets-atspi-tree.log)、
[`widgets-tab-probe.log`](a11y-evidence/widgets-tab-probe.log)。
“Orca 能启动并产生语音”不等于 widgets 控件可用。

音频：`51.037s`，`nonzero=915610`。

## 5. 焦点 bug、修复和证明

之前的调查看到 Orca 反复输出 `Locus of focus is None`，原因是 native
accessibility JSON 只有角色/标签/状态，从不发布焦点路径；AT-SPI 因此
没有 `ATK_STATE_FOCUSED` 或 `state-change:focused`。本轮修复：

- `core/core.n`：`a11y_node_t` 增加 `focused`；`a11y_tree_focused`、
  `a11y_json_focused`、`a11y_json_with_bounds_focused` 按 path 标记
  当前焦点；旧的非 focused API 继续输出 `"focused":false`。
- `native/native.n`：`publish_a11y` 接收 `next_focus`/`w.state.focus`，
  native view 的 rebuild/relayout 发布真实焦点。
- `native/atspi.c`：解析 `focused`，在 state set 中加入
  `ATK_STATE_FOCUSED`，并在焦点变为 true 时发出一次
  `state-change: focused` 信号；为避免
  `atk_object_notify_state_change(..., FOCUSED, ...)` 的 segfault，
  未使用该调用。name/role/checked/selected/expanded/enabled 通知改为
  只在值变化时发出。
- `native/atspi.c`：用语义 parent override 修正 AT-SPI parent/index，
  解决 Orca 日志中的 `has index -1 ; parent ... has 1 children`。
- `tests/tests.n`：覆盖 `a11y_tree_focused`、`a11y_json_focused` 和
  `a11y_json_with_bounds_focused` 的 focused 序列化。

修复后的真实 Orca 日志不再只有 None：

```text
FOCUS MANAGER: Changing locus of focus from None to [frame: 'NaxUI Native Counter']. Notify: True
FOCUS MANAGER: Changing locus of focus from [panel: 'group'] to [push button: '−1']. Notify: True
FOCUS MANAGER: Changing locus of focus from [check box: '已完成'] to [entry: '你的名字']. Notify: True
FOCUS MANAGER: Changing locus of focus from [tree item: 'Root'] to [tree item: 'Leaf A']. Notify: True
FOCUS MANAGER: Changing locus of focus from [push button: 'Open dialog'] to [push button: 'Save dialog']. Notify: True
```

对应摘录在
[`focus-locus.log`](a11y-evidence/focus-locus.log)。widgets 仍只到
`frame`/`panel: 'group'`，说明该示例的控件没有进入同一条焦点发布路径，
这是本轮保留的边界失败。

## 6. 语音与音频证据

Orca 的 speech log 是真实 `SPEECH OUTPUT`，不是 AT-SPI dump：

- [`counter-speech.log`](a11y-evidence/counter-speech.log)：counter 的
  Orca speech；OGG 为
  [`counter-speech.ogg`](a11y-evidence/counter-speech.ogg)。
- [`form-speech.log`](a11y-evidence/form-speech.log)：form widgets 的
  Orca speech；OGG 为
  [`form-speech.ogg`](a11y-evidence/form-speech.ogg)。
- [`overlay-speech.log`](a11y-evidence/overlay-speech.log)：dialog、
  popover 和 toast 的 Orca speech；OGG 为
  [`overlay-speech.ogg`](a11y-evidence/overlay-speech.ogg)。
- [`widgets-speech.log`](a11y-evidence/widgets-speech.log)：widgets 启动
  和 frame/大树朗读；OGG 为
  [`widgets-speech.ogg`](a11y-evidence/widgets-speech.ogg)。

speech-dispatcher 日志同时显示音频样本确实送入音频 sink：

```text
speechd:    speak_queue Sending 5000 samples to audio.
speechd:    speak_queue Sent to audio.
```

完整写入日志在
[`counter-speechd-audio.log`](a11y-evidence/counter-speechd-audio.log)、
[`form-speechd-audio.log`](a11y-evidence/form-speechd-audio.log)、
[`overlay-speechd-audio.log`](a11y-evidence/overlay-speechd-audio.log)、
[`widgets-speechd-audio.log`](a11y-evidence/widgets-speechd-audio.log)。

最终音频统计：

```text
counter: samples=1216939 duration=55.190s min=-30309 max=30304 nonzero=873931
form:    samples=2295717 duration=104.114s min=-30308 max=30308 nonzero=1446402
overlay: samples=5915220 duration=268.264s min=-30309 max=30308 nonzero=4595422
widgets: samples=1125355 duration=51.037s min=-30308 max=30308 nonzero=915610
```

四份 `speech.wav` 的样本范围都约为 `[-30309, 30309]`，且 non-zero
样本远大于 0；不是静音文件。对应 `audio-stats` 文件也在
`docs/a11y-evidence/` 中。

## 7. 截图

- [`linux-orca-counter.png`](a11y-evidence/linux-orca-counter.png)
- [`linux-orca-form-widgets.png`](a11y-evidence/linux-orca-form-widgets.png)
- [`linux-orca-overlays.png`](a11y-evidence/linux-orca-overlays.png)
- [`linux-orca-widgets.png`](a11y-evidence/linux-orca-widgets.png)

这些是 Xvfb/Openbox 中的真实 native GTK3 窗口截图，不是 HTML/DOM
截图。

## 8. 边界

- 本轮运行在 Xvfb + Openbox 的模拟 X11 seat，不是物理桌面、Wayland
  session、硬件键盘或硬件音频设备；Orca 的语音被 speech-dispatcher
  写入 ALSA 文件，而不是从物理扬声器回放。
- 只验证了 Ubuntu 24.04 x86_64 + C.UTF-8 + Orca 46.1 +
  speech-dispatcher 0.12.0~rc2 + espeak-ng 1.51；其他 Orca/发行版/
  locale 未覆盖。
- AX/AT-SPI JSON、focus probe 和 `SPEECH OUTPUT` 是辅助证据；主证据是
  本轮 Orca 产生的语音、speech-dispatcher 音频写入和截图。反过来，
  widgets 的 AT-SPI 树完整但控制焦点失败，因此不能报告为通过。
- `Space` 激活、多选 toggle、隐藏 dialog、Popover ATK role、toast live
  announcement 和 widgets 的 ATK role/focus 是真实产品缺陷，本轮只记录，
  不把它们包装成通过。
- 没有修改 Windows/macOS 路径；没有验证 Web 读屏器（NVDA/VoiceOver）。

## 9. 证据索引

最终 artifacts 根目录：`/tmp/naxui-audit-rebased-final`（临时目录，不入库）。
提交的紧凑证据在 [`docs/a11y-evidence/`](a11y-evidence)：

- `counter-results.txt`, `form-results.txt`, `overlay-results.txt`,
  `widgets-results.txt`
- `counter-failures.txt`, `form-failures.txt`, `overlay-failures.txt`,
  `widgets-failures.txt`
- `counter-speech.log`, `form-speech.log`, `overlay-speech.log`,
  `widgets-speech.log`
- `counter-speech.ogg`, `form-speech.ogg`, `overlay-speech.ogg`,
  `widgets-speech.ogg`
- `counter-speechd-audio.log`, `form-speechd-audio.log`,
  `overlay-speechd-audio.log`, `widgets-speechd-audio.log`
- `counter-audio-stats.txt`, `form-audio-stats.txt`,
  `overlay-audio-stats.txt`, `widgets-audio-stats.txt`
- `focus-locus.log`
- `widgets-atspi-tree.log`, `widgets-tab-probe.log`
- 四张 `linux-orca-*.png` 截图
