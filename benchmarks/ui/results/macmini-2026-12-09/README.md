# Mac mini UI 性能基准

2026 年 12 月 9 日，Apple M4 Mac mini（Mac16,10），16 GiB，macOS 26.5.2，外接 4K 60 Hz，逻辑分辨率 1920 × 1080。基线使用 NaxUI `0514f3d` 和仓库 `weekly.2026.49` 源码构建的 Nax（版本输出为 `v0.7.4`），优化版使用 Nax `weekly.2026.50`。MyGo 1.0.0-beta.7 和 GPUI 0.2.2 使用 MyGo 提交 `904a742` 的基准应用，工具链分别为 Go 1.27.3 和 Rust 1.100.1。

## 合入上游 `main` 后的复测

提交 `a12c10e` 基于上游 `99022da`，包含上游布局、桌面生命周期、无障碍和 Markdown 更新。北京时间 12 月 9 日 20:29，同一台 Mac mini 开始交错测量，三框架各跑三轮共 36 组。验证脚本用原始日志核对了逐轮数据与汇总，测量前后均确认桌面解锁。NaxUI 基线取自 `0514f3d` 的同机历史记录。[汇总](records/upstream-integration/benchmark/results.json) · [逐轮数据](records/upstream-integration/benchmark/samples.json) · [原始日志](records/upstream-integration/benchmark/run.log) · [显示状态](records/upstream-integration/benchmark/display-after.txt)

| 指标 | NaxUI 基线 | NaxUI 合入上游后 | MyGo | GPUI | 基线 ÷ 合入后 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 计数器启动，ms | 163.65 | 160.14 | 167.59 | 168.66 | 1.0× |
| 空闲 CPU，ms/s | 382.13 | 3.11 | 0.157 | 3.05 | 123.0× |
| 空闲物理内存，MiB | 102.49 | 35.22 | 33.72 | 32.49 | 2.9× |
| 列表 CPU/帧，ms | 34.71 | 5.85 | 2.08 | 2.83 | 5.9× |
| 仪表盘 CPU/帧，ms | 91.34 | 8.61 | 6.22 | 12.08 | 10.6× |
| 长文 CPU/帧，ms | 1,273.62 | 8.11 | 2.78 | 3.61 | 157.1× |

| 场景 | p99 帧间隔，ms（NaxUI / MyGo / GPUI） | 峰值物理内存，MiB（NaxUI / MyGo / GPUI） |
| --- | ---: | ---: |
| 列表 | 30.79 / 17.21 / 18.44 | 142.80 / 117.45 / 97.58 |
| 仪表盘 | 34.81 / 17.64 / 17.21 | 240.36 / 127.89 / 116.77 |
| 长文 | 19.56 / 17.74 / 22.30 | 150.69 / 124.55 / 107.30 |

NaxUI 在 Metal 命令完成后记录帧时间，MyGo 和 GPUI 使用各自的渲染回调。[测量口径](../../README.md)

使用 Nax `weekly.2026.50` 通过 18 套共 243 项单测，包含 13 项 Markdown 测试。断行对照、8 帧背景像素对照、协程唤醒和原生协议验证也通过。进程内窗口烟测覆盖计数器的输入法与文本输入、多窗口、提示和覆盖层。[单测](records/upstream-integration/verification/unit.log) · [断行](records/upstream-integration/verification/wrap-native.log) · [背景像素对照](records/upstream-integration/verification/background.log) · [协程唤醒](records/upstream-integration/verification/idle-wake.log) · [进程内验证](records/upstream-integration/verification/in-process.log) · [原生协议](records/upstream-integration/verification/protocols.log)

## 首次提交的三方复测

北京时间 12 月 9 日 15:20 开始，三个框架交错完成 36 组测量。桌面在测量前后均解锁，刷新率约 60 Hz。下表为三轮中位数，验证脚本已用原始日志核对逐轮数据和汇总。记录中的实现补丁对应基于 `0514f3d` 的首次提交 `e0516db`。[汇总](records/pr-candidate/results.json) · [逐轮数据](records/pr-candidate/samples.json) · [原始日志](records/pr-candidate/run.log) · [实现补丁](records/pr-candidate/implementation.diff.gz) · [显示状态](records/pr-candidate/display-after.txt)

| 指标 | MyGo | GPUI | NaxUI 基线 | NaxUI 本批 | NaxUI 基线 ÷ 本批 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 计数器启动，ms | 168.26 | 169.92 | 163.65 | 157.77 | 1.04× |
| 计数器空闲 CPU，ms/s | 0.189 | 3.17 | 382.13 | 3.21 | **119.1×** |
| 计数器物理内存，MiB | 33.75 | 32.30 | 102.49 | 34.84 | 2.94× |
| 列表 CPU/帧，ms | 2.10 | 2.86 | 34.71 | 3.93 | 8.84× |
| 仪表盘 CPU/帧，ms | 6.28 | 11.67 | 91.34 | 8.07 | 11.32× |
| 长文 CPU/帧，ms | 2.77 | 3.64 | 1,273.62 | 7.93 | **160.6×** |

| 动态场景 | MyGo p99，ms | GPUI p99，ms | NaxUI p99，ms | NaxUI 计时帧/秒 | 峰值物理内存，MiB（MyGo / GPUI / NaxUI） |
| --- | ---: | ---: | ---: | ---: | ---: |
| 列表 | 17.21 | 18.61 | 18.42 | 60.53 | 116.69 / 97.28 / 128.35 |
| 仪表盘 | 17.59 | 16.70 | 21.23 | 60.59 | 128.06 / 109.25 / 142.08 |
| 长文 | 17.75 | 22.36 | 19.40 | 60.54 | 124.42 / 107.05 / 144.41 |

三套应用都维持约 60 帧每秒。NaxUI 的长文 CPU/帧仍为 MyGo 的 2.86 倍、GPUI 的 2.18 倍。列表 CPU/帧、空闲 CPU 和动态峰值内存也还有差距。帧间隔来自应用侧的计时标记，NaxUI 使用 Metal 命令完成时间，MyGo 和 GPUI 使用渲染回调时间。[测量口径](../../README.md)

## 首次提交的回归验证

Mac mini 使用 Nax `weekly.2026.50` 通过 13 套共 180 项单测、2,440 组原生断行对照和 5 个共享路径回退用例。背景探针检查了 8 帧的 Core Graphics 参考位图与 Metal 纹理，包含裁剪、重复背景和 600 格动态背景。[单测](records/pr-verification/unit.log) · [断行](records/pr-verification/wrap-native.log) · [背景像素对照](records/pr-verification/background.log)

后台信号、同线程协程唤醒、计数器、多窗口、提示和覆盖层通过进程内检查。原生协议自检覆盖输入法、无障碍、Metal、字形和 Emoji，也验证了 portable 构建。系统级按键、WindowServer 窗口截图及 Linux 和 Windows 实机回归仍待验证。[唤醒](records/pr-verification/idle-wake.log) · [进程内检查](records/pr-verification/in-process.log) · [原生协议](records/pr-verification/protocols.log) · [Portable 构建](records/pr-verification/portable.log)

仓库的 `macos_snapshot` 用例生成的 480 × 620 离屏 PNG 与 `0514f3d` 逐字节一致。本批分别用仓库原有的 `weekly.2026.49` 源码构建和 `weekly.2026.50` 生成，两个工具链结果一致。`baseline` 入口也从干净工作树重放了计数器场景，历史两组 A/B 实现补丁都能应用到 `0514f3d`。另用原始日志复核了 39 份已归档的基准汇总。[离屏快照](records/pr-verification/snapshot.log) · [基线复跑](records/baseline-replay/run.log) · [A/B 补丁](records/pr-verification/historical-patches.log) · [归档复核](records/pr-verification/archived-results.log)

## 12:35 的阶段结果

北京时间 12 月 9 日 12:35 开始，三套应用交错完成 36 组测量。动态场景预热 20 帧、采集 120 帧，计数器空闲测量 5 秒。前后都确认桌面解锁，CVDisplayLink 约 60 Hz。下表为三轮中位数。[汇总](records/optimized-final/results.json) · [逐轮数据](records/optimized-final/samples.json) · [原始日志](records/optimized-final/run.log) · [实现差异](records/optimized-final/implementation.diff.gz)

| 指标 | MyGo | GPUI | NaxUI 基线 | NaxUI 优化后 | NaxUI 改善 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 计数器启动，ms | 169.11 | 168.14 | 163.65 | 158.98 | 1.03× |
| 计数器空闲 CPU，ms/s | 0.154 | 3.10 | 382.13 | 3.20 | **119.3×** |
| 计数器物理内存，MiB | 33.72 | 32.14 | 102.49 | 40.31 | 2.54× |
| 列表 CPU/帧，ms | 2.13 | 2.85 | 34.71 | 4.77 | 7.28× |
| 仪表盘 CPU/帧，ms | 6.22 | 11.60 | 91.34 | 7.97 | 11.46× |
| 长文 CPU/帧，ms | 2.76 | 3.66 | 1,273.62 | 8.30 | **153.45×** |

| 动态场景 | MyGo p99，ms | GPUI p99，ms | NaxUI p99，ms | NaxUI 回调帧/秒 | NaxUI 峰值物理内存 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 列表 | 17.27 | 18.60 | 18.19 | 60.50 | 134.14 MiB |
| 仪表盘 | 17.42 | 16.69 | 21.29 | 60.65 | 148.33 MiB |
| 长文 | 17.74 | 22.44 | 18.98 | 60.29 | 188.00 MiB |

启动和空闲 CPU 已进入 GPUI 的量级。NaxUI 的列表、仪表盘和长文 CPU/帧分别为 MyGo 的 2.24、1.28 和 3.01 倍，长文峰值内存为 MyGo 的 1.52 倍、GPUI 的 1.75 倍。NaxUI、MyGo 和 GPUI 的可执行文件分别为 9.24、9.43 和 3.48 MiB，NaxUI 记录的是通过 ad-hoc 签名验证的默认链接产物。[默认链接器 issue](../../issues/nax-weekly-2026-50-darwin-strip.md)

NaxUI 按信号和窗口事件刷新，复用布局结果并按需构造命中树。Core Text 缓存塑形、候选宽度和断点，单行标签和换行布局共享度量。无障碍树按变化合并发布，交互触发优先更新。复用虚拟列表的重叠行、仪表盘节点和段落节点后，基准每帧更新对应的滚动量、数值、颜色和栏宽。

## 优化过程记录

| 运行 | 采样条件 | NaxUI 列表 / 仪表盘 / 长文 CPU/帧 |
| --- | --- | ---: |
| [weekly.2026.50 编译基线逻辑](records/weekly50-compat/results.json) | 解锁，1 轮、12 帧 | 35.36 / 92.15 / 1,280.98 ms |
| [按需重绘中间版](records/reactive/results.json) | 解锁，1 轮、36 帧 | 4.10 / 8.96 / 15.35 ms |
| [扩大原生塑形缓存](records/locked-week50-optimized-cache/naxui-locked.json) | 锁屏，3 轮、120 帧 | 7.20 / 8.03 / 7.94 ms |
| [Nax 整段断行结果缓存试验](records/cache-ab-cooperative/naxui.json) | 锁屏，3 轮、120 帧 | 8.35 / 54.33 / 8.62 ms |
| [独立原生候选宽度缓存](records/native-wrap-cache/naxui.json) | 锁屏，3 轮、120 帧 | 7.65 / 8.10 / 11.70 ms |
| [进入正式对照的框架版](records/optimized-aqua/results.json) | 解锁，3 轮、120 帧 | 6.42 / 7.73 / 8.06 ms |
| [保留列表行和节点](records/optimized-retained/results.json) | 解锁，3 轮、120 帧 | 5.44 / 8.10 / 8.31 ms |
| [12:35 的阶段结果](records/optimized-final/results.json) | 解锁，3 轮、120 帧 | 4.77 / 7.97 / 8.30 ms |
| [背景缓存和较小的顶点缓冲区](records/optimized-background/results.json) | 解锁，3 轮、120 帧 | 4.07 / 8.18 / 8.12 ms |

Nax 层为每组文本和宽度构造字符串键的试验增加了仪表盘的帧成本。生产实现把缓存放在原生文本后端，按用途限制短文本塑形、长文本塑形和断行度量缓存的占用。原型采样与生产实现的逐轮数据均可复核。

## 渲染与布局实验

基准按 A/B、B/A 的顺序交替各跑四轮。以下为每个版本的进程 CPU/帧中位数。

| 实验 | 场景 | 实验路径 | 对照 |
| --- | --- | ---: | ---: |
| Core Graphics 局部背景更新 | 仪表盘 | 6.65 ms | 6.70 ms |
| 固定尺寸文本行的专用布局 | 列表 | 3.28 ms | 3.26 ms |
| 固定尺寸文本行的专用布局 | 仪表盘 | 6.43 ms | 6.65 ms |

生产版复用未变化背景的栅格和纹理。背景有变化时重绘整张位图，固定尺寸文本行走通用行布局。A/B 目录记录每轮数据、日志和实现，用[复跑说明](../../README.md#reproduce-the-performance-and-correctness-probes)可重建对应工作树。[背景更新 A/B](records/background-ab/) · [文本行 A/B](records/layout-row-ab/)

Metal 矩形批绘的离屏探针比较了三个 600 格画面，结果与 Core Graphics 逐像素相同。原型以相对于 `e0516db` 生产路径的补丁归档，原生窗口的呈现和回退路径仍需验证。[原型补丁](records/render-validation/metal-background-batch.diff.gz) · [离屏日志](records/render-validation/background-batch.log)

## 解锁后的三方对照

三套应用共完成 36 组测量，每个框架的每个场景交错跑 3 轮。动态场景每轮预热 20 帧、采样 120 帧。计数器首帧后等待 5 秒，再采集 5 秒空闲数据。跑分前后均确认桌面处于解锁状态。

| 框架 | 计数器启动 | 空闲 CPU | 空闲物理内存 | 可执行文件 |
| --- | ---: | ---: | ---: | ---: |
| MyGo | 159.37 ms | 0.16 ms/s | 33.25 MiB | 9.43 MiB |
| GPUI | 170.26 ms | 3.11 ms/s | 31.89 MiB | 3.48 MiB |
| NaxUI | 163.65 ms | 382.13 ms/s | 102.49 MiB | 9.07 MiB |

| 动态场景 | MyGo CPU/帧 | GPUI CPU/帧 | NaxUI CPU/帧 | NaxUI 帧/秒 | NaxUI 100 倍目标 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 10 万行虚拟列表 | 2.29 ms | 2.84 ms | 34.71 ms | 19.20 | 0.347 ms/帧 |
| 600 格仪表盘 | 6.26 ms | 11.97 ms | 91.34 ms | 9.14 | 0.913 ms/帧 |
| 40 段动态换行 | 2.98 ms | 3.65 ms | 1,273.62 ms | 0.77 | 12.736 ms/帧 |

动态场景的 MyGo 和 GPUI 回调均接近 60 帧每秒。NaxUI 的列表、仪表盘和长文帧间隔 p99 分别为 55.44、116.15 和 1,469.80 ms。NaxUI 长文的 CPU/帧约为 MyGo 的 428 倍、GPUI 的 349 倍。最先值得尝试的动态目标是把这组长文降到约 12.74 ms CPU/帧。

这些数值是三轮中位数。CPU/帧按进程的用户态和系统态 CPU 时间计算。MyGo 和 GPUI 记录框架的渲染回调，NaxUI 在 Metal 提交完成后采样，帧间隔属于应用侧计时。GPUI 使用运行时 Metal 着色器。Apple `strip` 拒绝了 Nax Mach-O，NaxUI 体积按链接产物记录。[正式基准汇总](baseline-unlocked.json) · [36 组逐轮结果](samples-unlocked.json)

计时结束后逐一确认了三套应用的九个动态窗口。MyGo 的窗口外框为 800×632 点，GPUI 和 NaxUI 为 800×628 点。进程内 AppKit 检查确认三个仪表盘的内容区域均为 800×600 点、2× 缩放。SSH 会话无法读取窗口截图，本次画面核验覆盖窗口几何和渲染回调。

## 解锁后的空闲等待 A/B

计数器基线与空闲等待原型交错复跑 3 轮。每轮等待 2 秒、采样 3 秒，采样前后均确认桌面处于解锁状态。

| NaxUI 计数器 | 空闲 CPU | 物理内存 |
| --- | ---: | ---: |
| 基线 | 376.82 ms/s | 104.64 MiB |
| 空闲等待原型 | 1.59 ms/s | 40.88 MiB |

**空闲 CPU 降至同桌面基线的约 1/236.8。** 原型在静止计数器的空队列中阻塞等待 AppKit 事件。生产调度还需要把状态更新和下一项定时任务接入唤醒机制。[解锁后的逐轮数据](idle-unlocked.json) · [原型改动](../../experiments/idle-poll.diff)

## 锁屏时的计数器初测

每个框架交错跑 3 轮。每轮在首帧后等待 3 秒，再测量接下来的 3 秒。启动计时取应用的首帧标记与窗口服务器登记时间中较晚的一项。MyGo 和 GPUI 在锁屏时暂停了动态回调。

| 框架 | 启动中位数 | 空闲 CPU | 物理内存 | 可执行文件 |
| --- | ---: | ---: | ---: | ---: |
| MyGo | 181.78 ms | 0.38 ms/s | 32.56 MiB | 9.43 MiB |
| GPUI | 156.43 ms | 0.24 ms/s | 28.11 MiB | 3.48 MiB |
| NaxUI | 158.68 ms | 373.85 ms/s | 102.61 MiB | 9.07 MiB |

[锁屏计数器原始数据](counter-locked.json)

## 锁屏时的空闲等待原型

在独立工作树中把静止计数器的空队列轮询改为等待 AppKit 事件。交错 3 轮，每轮等待 2 秒、采集 3 秒。

| NaxUI 计数器 | CPU 中位数 | 物理内存中位数 |
| --- | ---: | ---: |
| 基线 | 375.48 ms/s | 100.24 MiB |
| 空闲等待原型 | 1.84 ms/s | 38.52 MiB |

**空闲 CPU 降至基线的约 1/204.5。** 单独运行的唤醒检查把进程内鼠标事件送到 `+` 按钮，计数器从 0 更新到 1。原型只测试静止计数器，生产事件循环还需处理协程唤醒、动画、光标闪烁、提示和其他定时工作。[逐轮数据](idle-probe.json) · [测量脚本](../../experiments/idle-probe.py) · [原型改动](../../experiments/idle-poll.diff)

## 锁屏时的 NaxUI 动态短测

每场景 1 轮，预热 5 帧，采集 12 帧。CPU 为进程在采样区间的用户态和系统态 CPU 时间。帧间隔来自 Metal 命令缓冲区完成后的计时标记。

| 场景 | CPU/帧 | 帧间隔 p50 | CPU/帧的 100 倍目标 |
| --- | ---: | ---: | ---: |
| 10 万行虚拟列表 | 34.59 ms | 53.03 ms | 0.35 ms |
| 600 格动态仪表盘 | 90.51 ms | 108.14 ms | 0.91 ms |
| 40 段动态换行 | 1,303.68 ms | 1,336.83 ms | 13.04 ms |

NaxUI 的三个动态场景触发了 16 KiB 无障碍 JSON 上限。日志确认 NaxUI 窗口内容为 800×600 点、Metal drawable 为 1600×1200 像素，仪表盘首帧提交了 600 条文本命令。[动态短测原始数据](naxui-locked.json)

## 文本断行

长文场景的 6 秒主线程采样中，`wrap_text_weighted` 出现在 2,219/2,344 个调用栈样本里，约 94.7%。现有代码每加入一个字形簇，就用 Core Text 测量新的行前缀。布局和绘制都调用这段逻辑。

独立探针沿用同一文本生成器、13 点系统字体和 40 段共 19,816 字符，在 20 个宽度上各跑 3 轮。计时范围是 40 段文本在一个宽度上的断行计算。

| 路径 | 耗时 | 与原断行位置不同的次数 |
| --- | ---: | ---: |
| 逐字符重新测量前缀 | 162.99 ms | 基准 |
| 复用 `CTTypesetter`，按宽度选择断点 | 0.23 ms | 72 / 2,400 |
| 复用 `CTTypesetter`，用原度量规则校验候选边界 | 6.38 ms | 0 / 2,400 |

准备 40 个 `CTTypesetter` 平均花费 5.37 ms，可在同一文本的多个宽度间复用。边界校验在这组英文样本中得到约 25.5 倍断行加速。完整帧还包含布局、绘制、提交和调度。生产路径需要验证中文、Emoji、组合字符、双向文本、字体回退、光标定位和选择位置。[断行原始数据](wrap-probe.json) · [探针源码](../../experiments/wrap-probe.c)

## 剩余差距

长文需要压缩候选边界的独立塑形次数，并控制高分屏下的峰值内存。列表已经复用行节点，布局和文本顶点仍按帧构建。仪表盘更新 600 个文本和背景，后台签名减少了常见矩形的整帧扫描，每个动态帧仍有布局、字形批处理和 Metal 提交成本。进一步对齐 MyGo 需要用相同工作负载分别验证增量布局、局部绘制和调度调整。

主线程调用栈、逐轮结果和复跑入口随报告保存。[基准运行说明](../../README.md)
