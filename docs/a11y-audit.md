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

---

# macOS VoiceOver 审计（2026-12-08）

本节记录 macOS arm64 native Cocoa 示例在真实 Aqua 桌面会话中的
VoiceOver 审计。它与上面的 Linux Orca 审计相互独立；没有把 public
AX tree、internal NaxUI JSON 或 Web DOM 当作 VoiceOver 语音通过。

## 1. 结论

本轮确实启动了 VoiceOver，并通过
`osascript -e 'tell application "VoiceOver" to get content of last phrase'`
抓到了实际 last phrase。但**这不是完整的 VoiceOver 通过**，而是明确的
exposure failure：

- **Internal NaxUI semantic tree：可读且完整。** `counter`、`form`、
  `overlays` 的 `SMOKE a11y` JSON 和 `a11y-native` Cocoa direct query
  包含按钮、checkbox、textbox、radio、switch、slider、combobox、treeitem、
  dialog 与 toast 等 role/state，focus 也能在 Tab/方向键/Enter/Space/Escape
  后变化。
- **Public AX surface：大部分交互控件不可读。** `orca computer
  get-app-state` 看到的通常是 window、container group、标题文本、进度文本
  和 window buttons。focused element 通常是 `container group`。counter
  的按钮、checkbox 和两个 entry，以及 form 的 radio、switch、slider 和
  第一个 `Fruit` combobox，均没有出现在 public AX 输出里。
- **Actual VoiceOver speech：没有朗读 focused control 的 name/role/value/state。**
  录到的 phrases 只有窗口标题、`group group`、`空的 group`、短暂
  `“<app>”未响应` 或与本示例无关的 Orca UI 文本。没有任何一条实际语音
  包含 `−1`、`+1`、`Reset`、`已完成`、`你的名字`、`Alpha`、`Volume`、
  `Fruit`、`Leaf A`、`Save dialog` 或 `Cancel dialog`。
- **只有窗口标题路径可以单独标为通过。** 实际短语包括
  `NaxUI Native Counter 窗口`、`NaxUI Form Widgets 窗口` 和
  `NaxUI Overlays 窗口`。这不能外推为控件级通过。
- **select 键盘交互未通过。** 在 `Fruit` 上发送 Space/Enter/Down 后，
  internal JSON 仍为 `value=Apple`；因此本审计只记录“可聚焦和 public
  state exposure”，不声称普通 select 的键盘选择通过。
- **Popover 与 toast announcement 未覆盖。** Popover 没有在本次证据
  中打开；toast 虽打开过，但随后应用失去焦点，后续 phrases 属于 Orca
  UI，不能作为 NaxUI toast 朗读证据。
- **Safari + VoiceOver 未审计。** 这是 Web 路径的明确未覆盖项，不是
  Playwright 或 DOM/ARIA 检查可以替代的 VoiceOver 通过。

换句话说：**AX tree readable 与 VoiceOver announced correctly 是两列
不同事实。** 本节的 internal/public AX 结果只作为 supporting evidence；
VoiceOver 结论只看 `voiceover-speech.log` 中的实际 last phrase。当前
结论是 native 控件级 VoiceOver exposure FAIL，而不是 PASS。

## 2. 环境、版本与权限

审计日期为 2026-12-08，主机与读屏器版本如下：

```text
host_model=Mac16,10
chip=Apple M4
memory=16 GB
os=macOS 26.3
os_build=25D125
kernel=Darwin 25.3.0 arm64
session=Aqua (current logged-in user)
voiceover_app=/System/Library/CoreServices/VoiceOver.app
voiceover_version=10
voiceover_build=993
```

初始运行遇到 macOS 自动化 consent prompt：
`Orca Agents.app 想访问其他 App 的数据`。该弹窗没有被脚本点击或绕过。
Owner 选择推荐路径并完成授权后，System Events 键盘事件和 VoiceOver
last-phrase 查询可用；此后捕获了 counter、form 和 overlays 的真实 native
窗口证据。随后本次 worker 收到停止继续 live 测试的指令，因此没有继续
补跑 popover、toast 后段或 Safari；这些项保持 uncovered。

## 3. 复现与证据路径

提交的紧凑证据根目录：
[`docs/evidence/macos-voiceover/2026-12-08/`](evidence/macos-voiceover/2026-12-08/)。
其中 `README.md` 说明每个 artifact 的边界，`environment.txt` 记录主机和
VoiceOver 版本。三个 native 场景分别有：

- `counter/`：`app.log`, `controls.txt`, `public-ax.txt`,
  `voiceover-speech.log`, `internal-focus.tsv`, `initial.png`,
  `reset-enter.png`, `plus1-space.png`, `checkbox-space.png`
- `form/`：`app.log`, `controls.txt`, `public-ax.txt`,
  `voiceover-speech.log`, `internal-focus.tsv`, `initial.png`,
  `radio-right.png`, `switch-space.png`, `slider-right.png`,
  `tab-select.png`, `tree-down.png`
- `overlays/`：`app.log`, `controls.txt`, `public-ax.initial.txt`,
  `voiceover-speech.log`, `internal-focus.tsv`, `initial.png`,
  `modal-open.png`, `modal-tab-cancel.png`, `modal-escape.png`,
  `toast-open.png`

一个证据配对注意项：`counter/public-ax.txt` 来自独立 native run
（PID 90432、Cocoa window 25369），而 `counter/app.log` 记录的是
Cocoa window 25410；两者不是同一进程时间戳配对，仍可作为 counter
public AX 的 supporting snapshot。form 和 overlays 的 public AX window id
与各自 app.log 一致。详见
[`evidence/macos-voiceover/2026-12-08/README.md`](evidence/macos-voiceover/2026-12-08/README.md)。

所有 PNG 都是 `screencapture -x -o -l <cocoa-window-id>` 从真实 Cocoa
窗口抓取的 native 截图，带 title bar；不是浏览器截图。尺寸分别为
counter `960×1304`、form `1200×1904`、overlays `1640×1864`（Retina
scale 2）。

实际 capture 命令：

```bash
# 只读取 VoiceOver 最后一条真实语音；不是 AX dump
osascript -e 'tell application "VoiceOver" to get content of last phrase'

# 真实硬件按键事件（Tab / Shift-Tab / 方向键 / Space / Enter / Escape）
osascript -e 'tell application "System Events" to key code 48'
osascript -e 'tell application "System Events" to key code 48 using {shift down}'
osascript -e 'tell application "System Events" to key code 124'
osascript -e 'tell application "System Events" to key code 49'
osascript -e 'tell application "System Events" to key code 36'
osascript -e 'tell application "System Events" to key code 53'

# Public AX，和 VoiceOver 语音分开保存
orca computer get-app-state --app pid:<pid> --window-id <cocoa-window-id> --no-screenshot

# 真实 Cocoa 窗口截图
screencapture -x -o -l <cocoa-window-id> <artifact.png>
```

internal tree 和 app actions 来自 smoke 的 control file：

```bash
NAXUI_MACOS_CONTROL_FILE="$OUTDIR/controls.txt" \
  "$NAXUI_SMOKE_BIN" >"$OUTDIR/app.log" 2>&1
```

[`tests/smoke/voiceover_macos_audit.sh`](../tests/smoke/voiceover_macos_audit.sh)
提供同一流程的 bounded runner。
它在没有显式 `--live` 时只做环境与 artifact 说明，不会冒充通过；`--live`
才会依次启动 native app、System Events 键盘事件、VoiceOver last phrase、
public AX 和截图。脚本不会点击自动化授权弹窗。

当前 runner 的构建前提（需要先在目标 Aqua 主机执行）：

```bash
./scripts/build-native-macos.sh

NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/form_widgets_smoke" \
  ./scripts/build-native-macos.sh \
  examples/form_widgets/form_widgets.n build-macos/form_widgets

NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/overlays_smoke" \
  ./scripts/build-native-macos.sh \
  examples/overlays/overlays.n build-macos/overlays
```

## 4. 控制矩阵：internal tree、public AX、actual VoiceOver

矩阵中的 `internal` 是 NaxUI 自己发布的 JSON / Cocoa direct query；
`public AX` 是 `orca computer get-app-state` 的 public accessibility
surface；`VoiceOver` 只列实际 `last phrase`。`未覆盖` 表示本次证据没有
建立对应事实，不用推断补齐。

| 控件/路径 | Internal NaxUI semantic tree | Public AX readable | Actual VoiceOver last phrase | 判定 |
| --- | --- | --- | --- | --- |
| Window title（counter/form/overlays） | `NaxUI ...` title text 可读 | window + title text 可读 | `NaxUI Native Counter 窗口`, `NaxUI Form Widgets 窗口`, `NaxUI Overlays 窗口` | 标题 PASS；不延伸为控件 PASS |
| Text input（counter `你的名字` / `备注`） | textbox 可聚焦；输入后 value 出现 | 两个 textbox 均缺席；focused 是 `1 container group` | 没有 entry 名称/value 语音 | FAIL exposure |
| Button（counter `−1`/`+1`/`Reset`；overlay `Open dialog` 等） | button 可聚焦，Enter/Space 动作有 effect | counter/overlay initial 均无 button child；public AX 只有 window/group/title | 没有 button 名称；只有 `group group` 或标题 | FAIL exposure |
| Checkbox（`已完成`） | checkbox 可聚焦；Space/Enter 改变 checked | checkbox 缺席 | 没有 checkbox label/state 语音 | FAIL exposure |
| Radio group（`Plan`: Alpha/Bravo/Charlie） | radio 可聚焦；Right 改变 checked | radio group 缺席；public AX 无 radio | 没有 radio/selected 语音 | FAIL exposure |
| Switch（`Notifications`） | switch 可聚焦；Space 改变 checked | switch 缺席 | 没有 switch/name/state 语音 | FAIL exposure |
| Slider（`Volume`） | slider 可聚焦；Right `40 -> 45` | slider 缺席 | 没有 `Volume` 或 value 语音 | FAIL exposure |
| Select / combobox（`Fruit`, `Search fruit`, `Fruit picks`） | 三者均出现在 internal tree；`Fruit` 本次键盘 Space/Enter/Down 仍是 `Apple` | `Search fruit` 和 `Fruit picks` 可读；`Fruit` 缺席 | 没有 combo box label/value 语音 | 只记录 focus/state exposure；键盘 select 未通过 |
| Tree（`Files`: Root/Leaf A） | Root/Leaf A 可聚焦；Down 后 Leaf A `selected=true` | outline/row 可读；`Root` expanded、`Leaf A` selected | 没有 tree item 名称/selected 语音 | public AX 可读，但 VoiceOver FAIL |
| Modal/dialog（`Open dialog` -> `Save dialog`） | Enter 打开；Tab 到 `Cancel dialog`；Escape 关闭并回到 opener | 只捕获了 initial public AX；modal open 的 public AX 未单独捕获 | modal 打开/关闭只有标题或 `group 空的 group`；没有 Save/Cancel 名称 | 交互 internal PASS；Speech/AX 不通过 |
| Popover（`Open menu`/`Scrolled menu`/`Edge menu`） | 本次没有打开成功；后续 run 在打开前停止 | 未捕获 | 未捕获 | 未覆盖，不写 PASS |
| Toast（`Show toast` -> `Draft saved`） | control file 可聚焦 `Show toast` 并尝试打开；toast 打开截图存在 | 未单独捕获；后续应用失去焦点 | 后续 `Orca 已打开`、Orca dashboard 文本等不是 NaxUI evidence | 未覆盖/污染，不写 PASS |
| Tab/Shift-Tab focus cycle | counter form overlay 的 internal focus 连续变化 | focused public element 通常仍是 `container group` | Tab 主要重复标题或 `group group` | focus 动作可执行；VoiceOver focus announcement FAIL |
| Enter/Space/Escape actions | counter Reset、+1、checkbox；overlay dialog open/Tab/Escape；form switch/slider 等 internal effect 成立 | 不改变 public AX 稀疏结果 | 没有相应 action 名称或 state 语音 | internal interaction PASS；VoiceOver announcement FAIL |

### 4.1 Counter 实测 sequences

internal focus 顺序（`counter/internal-focus.tsv`）为：

```text
Tab -> −1 -> +1 -> Reset -> 已完成 -> 你的名字 -> 备注 -> wrap
```

动作结果：

```text
Enter on Reset        counter 12 -> 0
Space on +1           counter 0 -> 1
Space on checkbox     checked false -> true
Enter on checkbox     checked true -> false
```

public AX 只显示：

```text
0 standard window NaxUI Native Counter
  1 container group
    2 text 点击输入框，用输入法输入中文试试。
    3 text 进度
  4 close button
  5 full screen button
  6 minimize button
  7 text NaxUI Native Counter
The focused UI element is 1 container group.
```

actual VoiceOver phrases（原始值，包含短暂/无关项）：

```text
欢迎使用macOS。“旁白”已打开。
group group
NaxUI Native Counter 窗口
“native_counter”未响应
native_counter 准备就绪
```

没有任何一句包含 `−1`、`+1`、`Reset`、`已完成`、`你的名字` 或 `备注`。

### 4.2 Form widgets 实测 sequences

internal focus/state（`form/internal-focus.tsv`）：

```text
Tab -> Alpha radio checked=true
Right -> Bravo radio checked=true
Tab -> Notifications switch checked=false
Space -> Notifications switch checked=false -> true
Tab -> Volume slider value=40
Right -> Volume slider value=40 -> 45
Tab -> Fruit combobox value=Apple
Space/Enter/Down -> Fruit combobox value=Apple（未改变）
Tab -> Search fruit combobox value=Apple
Tab -> Fruit picks combobox value=2 selected
Tab -> Root treeitem expanded=true
Down -> Leaf A treeitem selected=true
```

public AX 只暴露 state text、`Search fruit`、`Fruit picks`、outline rows
和 window buttons；`Plan` radio、`Notifications` switch、`Volume` slider
和 `Fruit` combobox 不在 public tree 中。focused public element 仍是
`1 container group`。

actual VoiceOver last phrase 只出现：

```text
NaxUI Form Widgets 窗口
group group
“form_widgets_smoke”未响应
```

没有任何一句包含 `Alpha`、`Bravo`、`Notifications`、`Volume`、`Fruit`、
`Search fruit`、`Fruit picks`、`Root` 或 `Leaf A`。

### 4.3 Overlays 实测 sequences

internal focus/action：

```text
Tab -> Open dialog
Enter -> Save dialog（modal=open）
Tab -> Cancel dialog
Escape -> Open dialog（modal=closed）
Tab -> Show toast
```

public AX initial 只有：

```text
0 standard window NaxUI Overlays
  1 container group
  2 close button
  3 full screen button
  4 minimize button
  5 text NaxUI Overlays
The focused UI element is 1 container group.
```

modal 打开时没有独立 public AX capture；不得用 internal dialog 节点代替
public/VoiceOver 证据。actual last phrase 在 modal 路径为：

```text
NaxUI Overlays 窗口
group 空的 group
“overlays_smoke”未响应
```

没有 `Open dialog`、`Save dialog` 或 `Cancel dialog` 的实际语音。

`tab-show-toast` 之后的 phrases 包含 `智能体仪表盘 工作中: ...`、
`Orca 已打开`、`已运行 ...`、Orca window/text 等；这些是应用失去焦点后
的 Orca UI 文本，明确排除，不计入 NaxUI toast evidence。Popover 没有
打开，故也不计。

## 5. 未覆盖项与失败清单

### 5.1 已确认的 exposure failure

- counter 的 button、checkbox、textbox 均没有 public AX child；focused
  public element 是 container group。
- form 的 radio、switch、slider 和首个 combobox 没有 public AX；只有
  `Search fruit`、`Fruit picks` 和 outline rows 可读。
- overlay initial public AX 没有 `Open dialog`、`Show toast` 等 button。
- actual VoiceOver 没有朗读任何 focused control 的 name/role/value/state。
- `Fruit` select 的 Space/Enter/Down 没有改变 `value=Apple`；不能声称
  select 键盘选择通过。

### 5.2 未覆盖项

- **Popover**：没有完成打开、public AX 或 VoiceOver phrase capture。
- **Toast announcement**：toast 打开截图存在，但应用失去焦点，后续
  phrases 属于 Orca UI；没有独立的 NaxUI toast speech evidence。
- **Modal public AX**：只捕获了 overlay initial public AX；modal open 的
  public AX 没有单独 artifact。
- **完整键盘矩阵**：在已捕获的 counter/form/overlays 证据后停止 live
  测试，未补跑所有 Shift-Tab/Escape/回绕分支。
- **Safari + VoiceOver**：没有启动 Safari 或做真实 VoiceOver Web path；
  Playwright/DOM/ARIA 不是替代证据。
- **其他 macOS 版本/VoiceOver 版本/显示器规模**：未审计。

### 5.3 已知根因线索（不是本轮修复）

`native/macos.m` 的 `nui_a11y_build_node()` 会为 child 通过
`nui_a11y_slice(parent, index, count)` 计算 frame；该 helper 把 parent
frame 做纵向切片，而不是使用 Nax 布局盒的真实 `(x,y,w,h)`。这很可能
造成 public AX 对子元素的位置/命中/hit-test 和 VoiceOver 的控件
exposure 异常，但本轮任务是审计，不是实现修复；没有在本 PR 修改后端。

## 6. 与 Linux Orca 审计的关系

- Linux Orca 部分见本文件开头的 Linux section；本轮没有改动或重跑
  Linux Orca，也没有把 Linux 的 speech 结果套用到 macOS。
- macOS 与 Linux 的工具链、accessibility bridge、speech backend 和
  session 都不同，不能把任一平台的短语或 pass 外推到另一平台。
- 本 PR 只新增 macOS 证据、docs/runbook 与边界更新；不放宽 Linux
  Orca 的既有失败项。
