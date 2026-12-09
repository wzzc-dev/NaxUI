# Windows bring-up 记录

本文记录 2026-12-05 在 Windows 11 x86_64 上实际执行过的 NaxUI 验证。
macOS、Wayland、WebKitGTK 和 Linux 上的行为不能从本文的 Windows 结果推断。

## 1. 验证主机与环境

| 项 | 值 |
| --- | --- |
| 主机 | `LAPTOP-9MQ4MLTN` |
| 系统 | Windows 11 Pro `10.0.26300` x86_64 |
| 用户会话 | 构建 shell 在 Session 0；真实桌面是 Console Session 1 |
| Nax tag | `weekly.2026.49` |
| Nax commit | `ec02d4607d78cb9099b9c92d40aa69c2ace251dc` |
| Nax 编译器 | `.toolchain/git-src/build-release/nax.exe`（本机固定 commit checkout） |
| Nax 版本 | `nax v0.7.4 - release build 2026-12-05` |
| Nax Windows runtime | `.toolchain/git-src/lib/windows_amd64/libruntime.a` |
| Zig | `0.14.1` |
| MSYS2 UCRT64 | GCC `16.2.0` (Rev7)，CMake `4.5.1`，Ninja `1.13.2`，Git `2.56.1` |
| MSVC Build Tools | `cl 19.44.35228`（只用于额外语法编译检查，不参与最终链接） |
| Windows SDK | `10.0.26100.0`，提供 `Gdi32.Lib` |
| 仓库 | `wzzc-dev/NaxUI`，分支 `naxui-win-native-p1`，基于 `aed7ed8` |
| Windows Web/WebView2 证据 | 分支 `naxui-win-webview-p1`，基线 `aed7ed8c` |

最终产物是 Nax 自带内部 COFF linker 直接写出的原生 x86_64 Windows PE，
输入是 GNU ABI 的 `.obj` 和 GDI import library。没有使用 WSL、Linux runner 或
Linux 交叉编译产物来证明 Windows GUI 可用。D3D11、DXGI、IMM32、OLEACC 和
d3dcompiler 都通过运行时 `LoadLibraryW`/COM 接口使用，因此链接输入仍只需要
`gdi32.lib`。

`scripts/bootstrap-nax.ps1` 的默认目录是 `.toolchain/nax-src`；本机证据复用了
已有的固定 commit checkout `.toolchain/git-src`，两者是同一个
`ec02d4607d78cb9099b9c92d40aa69c2ace251dc` 构建，脚本参数 `-NaxSrc` 可以显式
指向任一目录。

## 2. 工具链安装与复现

主机的 MSYS2 安装在 `C:\msys64`，UCRT64 环境提供 GCC/CMake/Ninja/Git。
可以从零安装：

```powershell
winget install --id MSYS2.MSYS2 -e
# 在 MSYS2 UCRT64 shell 中：
pacman -S --needed `
  mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-binutils `
  mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-ninja git tar curl
```

Zig 使用官方 0.14.1 Windows zip；`scripts/bootstrap-nax.ps1 -InstallZig` 会下载
并校验它，也可以自行安装后放进 `PATH`：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap-nax.ps1 -InstallZig
```

`scripts/bootstrap-nax.ps1` 的固定输入：

- tag `weekly.2026.49`，commit `ec02d4607d78cb9099b9c92d40aa69c2ace251dc`；
- 如果 `.toolchain/nax-weekly.2026.49.tar.gz` 的 SHA-256 等于 Linux 侧已验证的
  `14b10b92f134ef87df7f8e6fc03fee5f10a62ea046e17186e4a37350b1a56787`，直接解压复用；
- 否则 `git clone --depth 1 --branch weekly.2026.49` 并校验 `git rev-parse HEAD`
  等于上面的 commit；
- 用 `cmake/windows-amd64-toolchain.cmake` + Zig 编译
  `lib/windows_amd64/libruntime.a`；
- 用 MSYS2 UCRT64 GCC + CMake/Ninja 编译 `build-release/nax.exe`，
  固定 `-DBUILD_TESTING=OFF -DNAX_BUILD_NLS=OFF -DNAX_BUILD_NPKG=OFF`。

本次主机的实际执行路径是第一种：复用固定 commit 的 checkout，并重新构建出
`nax v0.7.4`。脚本是幂等的，已有匹配 checkout 和产物时会直接复用。

注意：`nax.exe` 依赖 MSYS2 UCRT64 的运行时 DLL，所以调用 Nax 时需要把
`C:\msys64\ucrt64\bin` 放进 `PATH`；仓库里的 PowerShell 脚本已经自动处理。
生成的 `native_counter.exe` 自身不依赖 MSYS2，可在普通 Windows 会话直接运行。
本机没有 `pwsh`，下面的命令都用 `powershell.exe`；CI 使用 GitHub runner 自带的
`pwsh`。

## 3. 从 checkout 根目录执行

```powershell
$env:NAX_SRC = 'C:\Users\chuang\orca\workspaces\NaxUI\naxui-windows-bringup\.toolchain\git-src'
$env:ZIG = 'C:\Users\chuang\orca\workspaces\NaxUI\naxui-windows-bringup\.toolchain\zigwheel\ziglang\zig.exe'

powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\test-nax.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-native.ps1

# 无桌面也可运行的快照验证（CI 路径）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\native_smoke.ps1

# 真实桌面上的 D3D11 窗口 / 截图 / 输入 / IME / MSAA / resize 验证
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\smoke\native_smoke.ps1 -Interactive -RequireD3D
```

`scripts/build-native.ps1` 会：

1. 用 `zig cc -target x86_64-windows-gnu` 编译 `native/win32.c`、`native/image.c`
   和 `native/platform.c`；
2. 用 `zig c++ -target x86_64-windows-gnu -fno-exceptions -fno-rtti` 编译
   `native/windows_text.cpp`，生成 `windows_text.obj`；
3. 复用或从已安装 Windows SDK 复制 `Gdi32.Lib`、`ComDlg32.Lib` 和
   `Shell32.Lib` 到空格无关的 `.toolchain/sdk/`；
4. 调用 `nax build --target windows_amd64`，把四个 `.obj`、import libraries 和
   `examples/native_counter/native_counter.n` 链接成 `build-win/native_counter.exe`；
5. 在 `build-win/run/native_counter.exe` 留一份便于直接运行的副本，并继续构建
   `desktop.exe`、`desktop_shell.exe`、`multiwindow.exe` 和
   `color_emoji_windows.exe`。

本机曾观察到 `zig` 缓存警告让脚本以非零状态结束、但已经打印 `built ...exe` 的情况；
判断构建是否成功应以 `build-win/native_counter.exe` 的时间戳和非零大小为准。

## 4. D3D11/DXGI 渲染路径

`native/win32.c` 继续实现现有 `nu_*` primitive 边界，没有另建 UI 模型。共享的
`core/paint.n` 先把整棵 NaxUI 节点树（包括矩形、圆角、线段和文字）绘制到
32bpp top-down DIB；Windows 后端再把这个真实帧上传到 GPU 并 present。文本优先
走 `native/windows_text.cpp` 的 DirectWrite/D2D color-glyph 路径写入 DIB；
DirectWrite/D2D 初始化或绘制失败时回退 GDI `TextOutW`。这不是 glyph atlas，
但屏幕上的文字确实经过 D3D11 纹理上传和全屏 GPU pass。

初始化顺序：

1. `D3D11CreateDevice` 先尝试 `D3D_DRIVER_TYPE_HARDWARE`，失败后尝试
   `D3D_DRIVER_TYPE_WARP`；feature level 依次请求 `11_0`、`10_1`、`10_0`。
2. 从 `ID3D11Device` 查 `IDXGIDevice` → `IDXGIAdapter` → `IDXGIFactory2`，用
   `CreateSwapChainForHwnd` 创建 `DXGI_SWAP_EFFECT_FLIP_DISCARD` swap chain：
   `DXGI_FORMAT_B8G8R8A8_UNORM`、`BufferCount = 2`、`DXGI_SCALING_STRETCH`、
   `DXGI_ALPHA_MODE_IGNORE`。
3. flip-model 创建失败时再尝试 legacy bitblt
   `DXGI_SWAP_EFFECT_DISCARD`；再失败才关闭 D3D11 并回退 GDI/DIB。
4. 运行时从 `d3dcompiler_47.dll`/`d3dcompiler_43.dll`/`d3dcompiler.dll` 取
   `D3DCompile`，编译全屏 triangle-strip 的 VS/PS，创建 point/clamp sampler 和
   solid/no-cull rasterizer。
5. 创建动态 `B8G8R8A8_UNORM` frame texture（`D3D11_USAGE_DYNAMIC`、
   `D3D11_BIND_SHADER_RESOURCE`、`CPUAccessFlags = WRITE`）和 SRV。

每帧 `nu_present` 在 D3D11 后端调用 `d3d_present`：按 DIB 行宽和 texture
`RowPitch` 拷贝整帧，`Unmap` 后清空 RTV、设置 viewport、采样 frame texture、
`Draw(4)`，最后 `Present(1, 0)`。`WM_PAINT` 和 `nu_present` 都走同一条路径。

### 为什么使用 flip-model

本机是远程/间接显示环境。用最小独立探针验证过：legacy
`DXGI_SWAP_EFFECT_DISCARD` 在本机每次 `Present` 都返回
`DXGI_STATUS_OCCLUDED`（`0x087A0001`），窗口一直不显示内容；同一设备改用
`DXGI_SWAP_EFFECT_FLIP_DISCARD` 后 `Present` 返回 `S_OK`，画面正常。探针源码
只放在 gitignored 的 `.toolchain/d3dmin.c`，不进入仓库。因此正式实现优先
flip-model，并保留 bitblt 作为兼容回退。

present 结果的处理是 fail-closed 的：

| 状态 | 处理 |
| --- | --- |
| flip-model `Present` 返回 `DXGI_STATUS_OCCLUDED` | 视为窗口隐藏/最小化，保留 GPU 后端，不声称失败；`WM_SHOWWINDOW`/`WM_ACTIVATEAPP` 会重新 invalidate 并重绘 |
| flip-model `Present` 返回其他失败 HRESULT | 释放 D3D11；非强制模式回退 GDI，强制模式失败关闭 |
| legacy bitblt `Present` 返回 `DXGI_STATUS_OCCLUDED` | 视为真实 present 失败（画面从未到达窗口），释放并回退或失败关闭 |
| `D3D11CreateDevice`、swap chain、pipeline、texture/RTV 创建失败 | 回退 GDI；`NAXUI_WINDOWS_BACKEND=d3d11` 时直接返回 0，不创建 GDI 窗口 |
| 初始化成功后 present 持续失败 | 释放 GPU 后端；`NAXUI_WINDOWS_BACKEND=d3d11` 时事件循环退出，不静默回退 |

失败诊断会写到 stderr，包括设备类型、HRESULT 和
`no GDI fallback`。后端名称不是启动时写死的：`native/win32.c` 的
`nu_win32_active_backend_name()` 返回当前活动路径，`native/platform.c` 的
`nu_backend_name()` 在 Windows 上转调它。

可观察的后端标记：

- 窗口标题后缀 `[windows-d3d11]`、`[windows-d3d11-warp]` 或
  `[windows-win32-gdi]`；
- 窗口属性 `NaxUIBackend`，值为同一后端名；
- `native_counter` 副标题读取 `native.backend_name()`；
- PE 内保留上述 marker 字符串和 fail-closed 诊断，供 CI 静态断言。

环境变量：

- `NAXUI_WINDOWS_BACKEND=d3d11`：要求 D3D11，任何初始化/present 失败都失败关闭；
- `NAXUI_WINDOWS_BACKEND=gdi`：跳过 D3D11，强制 GDI/DIB；
- `NAXUI_WINDOWS_TEXT=gdi`：跳过 DirectWrite/D2D 文本路径，强制 GDI `TextOutW`
  回退；该模式只用于回退检查，不能当作 color emoji 证据；
- `NAXUI_TEST_HOOKS=1`：启用确定性 IME `WM_COPYDATA` 测试钩子；
- `NAXUI_D3D_FAIL_INIT=1`：仅测试钩子开启时注入 D3D11 初始化失败；
- `NAXUI_TRACE_IME=1`：打印 IME/preedit 测试钩子诊断。

resize 路径：`WM_SIZE` 更新窗口尺寸、resize DIB、清空裁剪区、推入事件 7；
`native.n` 重新 `layout_root`/`hit_test`/`publish_a11y` 并置 dirty。
D3D11 present 检测到尺寸变化时调用 `ResizeBuffers(0, w, h, UNKNOWN, 0)`，
重建 RTV 和 frame texture，然后重绘。`WM_SHOWWINDOW`/`WM_ACTIVATEAPP` 推入
事件 8，`native.n` 把它当作 dirty/redraw 处理。

## 5. IMM32 preedit 与提交

preedit 不再是空实现。`native/win32.c` 动态加载 `imm32.dll`，取
`ImmGetContext`、`ImmReleaseContext`、`ImmGetCompositionStringW`、
`ImmSetCompositionWindow` 和 `ImmSetCandidateWindow`，处理：

- `WM_IME_STARTCOMPOSITION`：清空旧 preedit，标记组合开始并重绘；
- `WM_IME_COMPOSITION` + `GCS_COMPSTR`：用 `ImmGetCompositionStringW` 读取 marked
  text 和 `GCS_CURSORPOS`，转成 UTF-8 写入 `g_preedit_text`/`g_preedit_caret`，重绘；
- `WM_IME_COMPOSITION` + `GCS_RESULTSTR`：读取最终宽字符结果，推入 text 事件 4，
  同时清空 preedit；`WM_CHAR` 在短暂窗口内被抑制，避免重复提交；
- `WM_IME_ENDCOMPOSITION`：清空 preedit 并重绘；
- `WM_IME_CHAR`：消费，不再重复走 `WM_CHAR`。

`nu_set_ime_spot` 记录输入框客户区坐标；`ime_update_spot` 用
`ImmSetCompositionWindow`（`CFS_POINT`）和 `ImmSetCandidateWindow`
（`CFS_CANDIDATEPOS`）把组合/候选窗口定位到该点，`rcArea` 是映射到屏幕的客户区。
core 的文本输入路径已经能接收 event 4 的 UTF-8 文本，输入框和 a11y value 会同步更新。

确定性测试钩子只在 `NAXUI_TEST_HOOKS=1` 时启用，通过 `WM_COPYDATA` 传入：

- `0x4e415850`：4 字节 caret + UTF-8 marked text，模拟 preedit；
- `0x4e415843`：UTF-8 committed text，模拟最终提交。

`native_smoke.ps1 -Interactive` 用这两个钩子证明 marked text 和 committed text
都会改变真实窗口像素，并让 MSAA value 变成 `NaxUI你好`。这不是完整的真实 IME
引擎测试：它验证了 IMM32 消息处理、preedit 绘制和提交流程，但不能替代在有
真实中文输入法的交互桌面里手工输入。若远程会话不能稳定驱动真实 IME，这一边界
必须保持显式；CI 服务会话不运行这些步骤。

## 6. MSAA/UI Automation 桥接

`WM_GETOBJECT` + `OBJID_CLIENT` 现在返回真实的 `IAccessible`：

- `native.n` 在每次布局后调用 `publish_a11y`，把
  `ui.a11y_json_with_bounds(node, box)` 传给 `nu_set_a11y_json`；
- `native/win32.c` 解析该 JSON 成 `nu_a11y_node_t` 树，用自定义
  `IAccessible` vtable 暴露 child count、child、role、name、value、description、
  state、default action 和 location；
- `WM_GETOBJECT` 用 `LresultFromObject(IID_IAccessible, ...)` 把 root provider
  交给 `oleacc`；`native/win32.c` 通过 `oleacc.dll` 动态取该 API。
- `IAccessible` 的 `accLocation` 仍返回窗口矩形；UIA 侧已有逐节点 bounds（见 6.1）。

`core/core.n` 的 a11y JSON 现在为 `INPUT` 节点填 `value: self.text`，因此输入框
的 MSAA `accValue` 会反映 IME 提交后的文本。角色映射包括：
`button`→`ROLE_SYSTEM_PUSHBUTTON`、`checkbox`→`ROLE_SYSTEM_CHECKBUTTON`、
`textbox/input`→`ROLE_SYSTEM_TEXT`、`text`→`ROLE_SYSTEM_STATICTEXT`、
`progressbar`→`ROLE_SYSTEM_PROGRESSBAR`、`list`/`grid`/`status` 等。

真实进程验证使用 `AccessibleObjectFromWindow(hwnd, OBJID_CLIENT)` 查询
`oleacc`，确认 root 有 8 个 child、`textbox(42)` 出现 2 次、`progressbar(48)`
出现 1 次，并在 IME 提交后读到 value 以 `你好` 结尾：

```text
PASS msaa root children=8 textbox(42)=2 progressbar(48)=1
PASS msaa value after ime commit=<NaxUI你好>
```

上述 MSAA `OBJID_CLIENT` 路径继续保留；同一棵 a11y 树现在另有一个真实的
`UIAutomationCore` provider（见 6.1）。它不是“完整 UIA 覆盖”：已实现
TextPattern/ITextRangeProvider（仅 textbox/edit，单选区）、Toggle（仅
checkbox）、RangeValue（仅 progressbar，以及带 `rangeValue` 的 slider）和真实
UIA 事件；仍不支持 word/paragraph 文本单位、多选区或完整 AutomationPeer。
真实 NVDA 无人值守 E2E 已通过（见 6.4）：NVDA 会播报窗口标题、文本框
name/value、按钮名、复选框状态和进度值。

### 6.1 真实 UI AutomationCore provider

`native/win32.c` 动态加载 `UIAutomationCore.dll`，手写 COM vtable，没有给
MinGW/Zig 链接行增加 `UIAutomationCore.lib`；构建仍只链接
`native/lib/win32/gnu/win32.obj`、`platform.obj` 和 `.toolchain/sdk/gdi32.lib`。
`native.n` 在每次布局后把带逐节点 bounds 的 `a11y_json_with_bounds` 传给
`nu_set_a11y_json`。

- `WM_GETOBJECT` 对 `OBJID_CLIENT` 仍走 `IAccessible` +
  `LresultFromObject(IID_IAccessible, ...)`，MSAA 不回归；对
  `UiaRootObjectId`（`-25`）走 `UiaReturnRawElementProvider`，返回 root
  fragment provider。
- provider 实现 `IRawElementProviderSimple`、`IRawElementProviderFragment`、
  `IRawElementProviderFragmentRoot`、`IInvokeProvider`、`IValueProvider`、
  `ITextProvider`/`ITextRangeProvider`、`IToggleProvider` 和
  `IRangeValueProvider`。`GetPatternProvider` 只对真正能支持的控件返回接口，
  其它控件返回 `NULL`/unsupported，不伪造 pattern。
- root + child 暴露 ControlType、Name、Value（适用控件）、BoundingRectangle、
  IsEnabled、IsKeyboardFocusable、IsControlElement/IsContentElement、
  AutomationId(=path)、ClassName(`NaxUIWin32`)、FrameworkId(`NaxUI`)、
  ProcessId、NativeWindowHandle（仅 root）以及 parent/next/previous/first/last
  child 导航；runtime id 由 `UiaAppendRuntimeId` + path 哈希组成。
- 可点击 `button` 实现 InvokePattern：`Invoke` 在节点中心 post
  `WM_LBUTTONDOWN`/`WM_LBUTTONUP`，复用真实点击链路；`textbox/input/
  progressbar` 实现只读 ValuePattern（`SetValue` 返回 `E_ACCESSDENIED`）。
  不能诚实实现的 pattern 由 `GetPatternProvider` 返回 NULL。
- `textbox/input` 实现 TextPattern 和 ITextRangeProvider：`DocumentRange` 的
  `GetText` 与 ValuePattern 一致；支持 document/character/line 的 `Move`、
  `MoveEndpointByUnit`、`ExpandToEnclosingUnit`、`FindText`，以及
  `GetSelection`/`Select` 的单选区。选区来自 `native.n` 每轮通过
  `nu_set_a11y_selection(focus, anchor, caret)` 传入的真实焦点/anchor/caret，
  `SupportedTextSelection` 为 `Single`。word/paragraph 文本单位和多选区没有
  实现，对应 `Move`/`ExpandToEnclosingUnit` 返回失败，不伪装成功。
- `checkbox` 实现 TogglePattern：`ToggleState` 映射 a11y 树的 `checked`，
  `Toggle` 通过真实点击/事件链路翻转状态。示例新增“已完成”复选框，因此
  Off→On、属性和结构变化都可以由真实 UIA 客户端验证。
- `progressbar`（以及带 `rangeValue` 的 `slider`）实现 RangeValuePattern：
  `Minimum`/`Maximum`/`Value`/`IsReadOnly` 来自 a11y 模型，`SetValue` 先
  clamp 到 `[min,max]`，再通过 `event_push_range_value`（队列 code 9）异步
  交给 app 的 `on_range`。示例进度条为 0..100；ValuePattern 仍只读，但 app
  更新后会读到同一数值，这一 pattern overlap 在 probe 中显式断言。
- 逐节点 bounds 来自 `box_at_path` 布局矩形，再用 `ClientToScreen` 转屏幕坐标；
  root bounds 是客户区。MSAA 的 `accLocation` 仍返回窗口矩形，UIA 才有逐节点矩形。
- `nu_set_a11y_json` 解析新树后比较前后树，只在真实变化时发出
  `UiaRaiseStructureChangedEvent`（`ChildrenInvalidated`/`ChildRemoved`）和
  Name/Value/ToggleState/RangeValue 属性变化；`native.n` 的 focus/anchor/caret
  变化发出 `UIA_AutomationFocusChangedEventId` 和 TextSelectionChanged；
  Invoke 与文本变化分别发 Invoke/TextChanged。这些事件由真实 UIA 事件客户端
  验证（6.3），真实 NVDA 也已消费这些事件并播报控件（6.4）。
- UIA 事件 sender 由 bounded event-provider cache 持有到
  `UiaRaiseAutomationEvent` 完成异步分发；不再释放临时 child provider。
  `HasKeyboardFocus` 跟随 app 的 focus ring，按钮/复选框/进度条也可聚焦，
  因而 NVDA 接受 fragment FocusChanged 并播报对应控件。

真实 UIA 客户端 probe 是 `tests/smoke/native_uia_probe.ps1`，使用系统内置
`UIAutomationClient`/`UIAutomationTypes`（不是 MSAA/oleacc）。`-RequireUIA`
时缺少 UIA 客户端/窗口/root 直接失败；默认 interactive 路径只在 precondition
不可用时显式 SKIP，真实断言失败仍然失败。

### 6.2 Session 1 真实 UIA probe 输出

在同一台 Windows 11 Console Session 1 上运行
`native_uia_probe.ps1 -DriveInput -RequireUIA`（probe 自己启动
`native_counter.exe`，点击输入框、输入 `NaxUI`、经 `NAXUI_TEST_HOOKS`
提交 `你好`，再读 ValuePattern/TextPattern、切换复选框、设置 RangeValue，
并 Invoke `+1`）：

```text
uia root framework=<NaxUI> class=<NaxUIWin32> name=<NaxUI Native Counter [windows-d3d11]> controlType=<ControlType.Window>
uia root children=8
PASS uia root children=8 (>=8)
  [0] type=<ControlType.Text> name=<NaxUI · Native> ...
  [2] type=<ControlType.Group> ...
  [3] type=<ControlType.Edit> ...
  [7] type=<ControlType.ProgressBar> ...
uia descendants=14
PASS uia textbox Edit present count=2
PASS uia ProgressBar present count=1
PASS uia +1 button present rect=...
PASS uia textbox ValuePattern=<NaxUI你好> codepoints=004E00610078005500494F60597D
PASS uia TextPattern DocumentRange.GetText=<NaxUI你好> matches ValuePattern
PASS uia TextPattern SupportedTextSelection=Single
PASS uia TextPattern Move(Document,+1) collapsed document range
PASS uia TextPattern ExpandToEnclosingUnit(Document) restored full text
PASS uia TextPattern GetSelection count=1
PASS uia TextPattern multiline text=<ab\ncd>
PASS uia TextPattern line endpoint navigation covered first line
PASS uia TextPattern character endpoint navigation selected cd
PASS uia TogglePattern present state=<Off>
PASS uia TogglePattern Off -> On
PASS uia RangeValuePattern min=0 max=100 value=25
PASS uia RangeValuePattern SetValue(70) applied value=70
PASS uia ProgressBar ValuePattern follows SetValue=<70>
uia counter before=<12>
PASS uia +1 InvokePattern.Invoke returned
PASS uia InvokePattern counter 12 -> 13
```

probe 退出码为 0（`SUMMARY PASS` 在 transcript 停止后打印，不在上面日志里）；
`native_smoke.ps1 -Interactive -RequireUIA` 汇总输出为 `SUMMARY PASS`。

限制：TextPattern 没有 word/paragraph 文本单位和多选区；`GetSelection` 是
app 的单一 focus/anchor/caret 选区；RangeValue 的 `SetValue` 是异步的并 clamp
到示例的 0..100；ValuePattern 仍只读；Invoke 是合成鼠标消息而不是
AutomationPeer；逐节点 bounds 是布局矩形而非文本行/字形精确 bounds。真实
NVDA 无人值守播报结果见 6.4，已通过。

### 6.3 Session 1 UIA 事件客户端

`tests/smoke/native_uia_events.ps1 -RequireEvents` 使用系统内置的
`UIAutomationClient`/`UIAutomationTypes`，向真实的 `NaxUIWin32` 窗口注册
Subtree 级 StructureChanged、PropertyChanged、Invoke、TextChanged 和
TextSelectionChanged 处理器，然后在同一 Session 1 桌面上驱动：

- `WM_CHAR` 文本输入；
- `RangeValuePattern.SetValue(63)`；
- `+1` 按钮的 `InvokePattern.Invoke()`；
- 复选框的 `TogglePattern.Toggle()`；
- TextPattern range 的 `Select()`；
- 窗口 resize 后恢复。

实际 transcript（`evidence/uia_events.transcript.txt`）记录到 28 个事件：

```text
EVENT AutomationElementIdentifiers.NameProperty count=7
EVENT InvokePatternIdentifiers.InvokedEvent count=1
EVENT RangeValuePatternIdentifiers.ValueProperty count=2
EVENT StructureChanged:ChildRemoved count=1
EVENT StructureChanged:ChildrenInvalidated count=2
EVENT TextPatternIdentifiers.TextChangedEvent count=3
EVENT TextPatternIdentifiers.TextSelectionChangedEvent count=5
EVENT TogglePatternIdentifiers.ToggleStateProperty count=4
EVENT ValuePatternIdentifiers.ValueProperty count=3
```

六类必需事件（StructureChanged、PropertyChanged、Invoke、TextChanged/
ValueProperty、Toggle、RangeValue）全部非零，脚本退出码 0。这个客户端是
自动化 fallback；它不是屏幕阅读器，不能替代 6.4 的 SR E2E 结果。

### 6.4 NVDA 屏幕阅读器 E2E（通过）

本节是可复现的 NVDA runbook 和本轮真实结果。NVDA `2026.3` 安装在
`C:\Program Files\NVDA\nvda.exe`；脚本在 Session 1 无人值守启动它、打开
Speech Viewer，并从 `nvda.log`/Speech Viewer 读取真实语音。命令示例（`$Repo`
替换为 checkout 根目录；`-OutLog` 必须与内层 `-LogFile` 不同）：

```powershell
$Repo = 'C:\Users\chuang\code\NaxUI'
$env:NAX_SRC = Join-Path $Repo '.toolchain\git-src'
$env:NAX_ROOT = (Resolve-Path $env:NAX_SRC).Path
$env:ZIG = Join-Path $Repo '.toolchain\zigwheel\ziglang\zig.exe'
$env:PATH = 'C:\msys64\ucrt64\bin;' + $env:PATH
powershell.exe -NoProfile -File scripts\build-native.ps1
powershell.exe -NoProfile -File tests\smoke\session1_exec.ps1 `
  -Script tests\smoke\nvda_sr_e2e.ps1 `
  -OutLog "$Repo\evidence\nvda_sr.transcript.txt" `
  -WorkingDirectory $Repo `
  -ScriptArgs " -Exe $Repo\build-win\native_counter.exe -WorkDir $Repo\evidence\nvda-e2e -LogFile $Repo\evidence\nvda_sr.log"
```

脚本使用隔离的 `--config-path` 和 `--disable-addons`，关闭欢迎/更新/统计，
打开 Speech Viewer；用真实 `SendInput` 点击/按键聚焦控件，文本通过 Unicode
`SendInput` 输入，再用 `NVDA+Tab` 报告当前焦点。脚本逐项断言标题、文本框
name/role/blank/value、三个按钮名、复选框 `已选中` 和进度值；任何一项没有
真实语音即 fail-closed 退出 1。本轮退出码为 0，`nvda.log` 的真实语音为：

```text
Speaking [LangChangeCommand ('zh_CN'), 'NaxUI Native Counter [windows-d3d11]', '窗口', CancellableSpeech (still valid)]
Speaking [LangChangeCommand ('zh_CN'), '你的名字', '编辑框', '只读', CancellableSpeech (still valid), '空白']
Speaking [LangChangeCommand ('zh_CN'), '你的名字', '编辑框', '已聚焦', '只读', 'Nax']
Speaking [LangChangeCommand ('zh_CN'), '−1', '按钮', CancellableSpeech (still valid)]
Speaking [LangChangeCommand ('zh_CN'), '+1', '按钮', CancellableSpeech (still valid)]
Speaking [LangChangeCommand ('zh_CN'), 'Reset', '按钮', CancellableSpeech (still valid)]
Speaking [LangChangeCommand ('zh_CN'), '已完成', '复选框', '已选中', CancellableSpeech (still valid)]
Speaking [LangChangeCommand ('zh_CN'), 'progressbar', '进度栏', '25%', CancellableSpeech (still valid)]
```

同一轮 UIA tree dump 中对应的焦点/状态节点为：

```text
uia-tree [8] type=<ControlType.CheckBox> name=<已完成> toggle=<Off> focused=<False> rect=113,397 79x29
uia-tree [9] type=<ControlType.Edit> name=<你的名字> value=<> focused=<False> rect=93,462 260x44
uia-tree [13] type=<ControlType.ProgressBar> name=<progressbar> value=<25> range=<0..100:25> focused=<False> rect=93,673 654x10
```

根因不是 NVDA 这一版拒绝 fragment provider，而是 provider 事件和焦点模型：

- 事件 raiser 曾把临时 child provider 传给 `UiaRaiseAutomationEvent` 后立即
  release；UIA/NVDA 在异步分发前只持有 weak sender，因此 FocusChanged、
  Selection、TextChanged 和 property 事件被丢弃。现在 event provider 由
  bounded cache 持有一个引用直到分发完成。
- 以前只有 editable 节点能进入 focus ring，按钮、复选框和进度条没有
  `HasKeyboardFocus`，NVDA 会忽略它们的 UIA focus event。现在 Tab/点击可聚焦
  这些控件，Enter/Space 触发动作，UIA/MSAA 的 `IsKeyboardFocusable` 同步更新。
- `INPUT` 的默认 accessible name 曾优先取可编辑 value，输入 `Nax` 后名称也变成
  `Nax`。现在 name 优先取显式 label、placeholder 或 key，value 保持独立。
- 测试脚本修正了窗口越界/进度条裁剪、UIA 坐标点击不稳定、ASCII
  `keybd_event` 不产生 `WM_CHAR` 等问题；复选框在 Tab fallback 后补发真实
  Space，进度角色按 NVDA 本地化输出断言为 `进度栏`。

手动复验步骤：在 Session 1 启动 `native_counter.exe`，启动 NVDA 并打开
Speech Viewer；用 Tab 或鼠标聚焦 `你的名字` 输入框，确认播报名称和输入值；
再聚焦 `已完成` 复选框和进度条，确认名称、勾选状态和 `25%`。把 Speech
Viewer 文本与 `nvda.log` 一起归档。该流程没有新增 NVDA add-on 或其他外部依赖。

## 7. 实际证据

“运行”表示进程真的启动并完成检查；“构建”表示只验证编译/链接；
“截图”表示对 `CopyFromScreen` 的真实窗口像素做哈希和颜色数检查；
“输入”表示窗口收到点击/键盘并触发重绘。

| 命令 | Windows 环境 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `powershell.exe -File scripts\test-nax.ps1` | Win11 原生进程 | `tests/tests.n` 42/42；`tests/alignment/alignment.n` 9/9；`tests/widgets/widgets.n` 7/7；`tests/visuals/visuals.n` 9/9；accessibility labels 1/1 | 运行 |
| `powershell.exe -File scripts\build-native.ps1` | Win11 + Zig + Nax 内部 COFF linker | 生成 x64 PE；含 D3D11/GDI/DirectWrite marker、UIA pattern/event marker 和 fail-closed 诊断；同时构建 `color_emoji_windows.exe` | 构建 |
| `native_counter.exe`（无桌面） | Win11 | 写出 `naxui-native.png`，PNG 480×620、1,191,178 字节 | 运行 + 截图 |
| `powershell.exe -File tests\smoke\native_smoke.ps1` | Win11，无桌面分支 | PASS，含 D3D11/GDI/UIA marker 和注入式 fail-closed 检查；GUI/IME/MSAA/真实 UIA tree 明确 SKIP | 运行 |
| `powershell.exe -File tests\smoke\color_emoji_windows_smoke.ps1` | Win11，无桌面分支 | PASS，DirectWrite/D2D color-glyph 与 GDI 回退两路 760×600 PNG；颜色区域像素和 missing-glyph 检查通过 | 运行 + 像素 |
| `powershell.exe -File tests\smoke\native_smoke.ps1 -Interactive -RequireD3D -RequireUIA` | Win11 Console Session 1 真实桌面 | D3D11 首帧、resize、点击、键盘、IME preedit/commit、MSAA、UIA probe、UIA event client、WM_CLOSE 全部 PASS | 窗口运行 + 截图 + 输入 + MSAA + UIA |
| `powershell.exe -File tests\smoke\native_uia_probe.ps1 -DriveInput -RequireUIA` | Win11 Console Session 1 真实桌面 | 8 children、Edit/ProgressBar/Button、TextPattern/TextRange、Toggle Off→On、RangeValue 0..100/SetValue(70)、Invoke `12 -> 13` 全部 PASS | 真实 UIA 客户端 |
| `powershell.exe -File tests\smoke\native_uia_events.ps1 -RequireEvents` | Win11 Console Session 1 真实桌面 | 28 个事件；StructureChanged/PropertyChanged/Invoke/TextChanged/Selection/Toggle/RangeValue 全部非零，退出 0 | 真实 UIA 事件客户端 |
| `powershell.exe -File tests\smoke\nvda_sr_e2e.ps1 ...` | Win11 Console Session 1 真实桌面 | NVDA 2026.3 无人值守播报窗口标题、textbox name/blank/value `Nax`、三个按钮、复选框 `已选中`、进度 `进度栏 25%`；退出 0 | 真实 NVDA + Speech Viewer/log |
| `.github/workflows/windows.yml` | `windows-latest` | 本机未运行 GitHub Actions；推送后的 CI 状态以 PR checks 为准 | CI |

Session 1 的实际输出（`native_smoke.ps1 -Interactive -RequireD3D -RequireUIA`）：

```text
PASS snapshot png bytes=1191178 size=480x620
PASS backend marker present: windows-d3d11
PASS backend marker present: windows-d3d11-warp
PASS backend marker present: windows-win32-gdi
PASS backend marker present: NAXUI_WINDOWS_BACKEND
PASS backend marker present: flip-model
PASS backend marker present: windows-uia
PASS backend marker present: UiaReturnRawElementProvider
PASS backend marker present: UIAutomationCore.dll
PASS uia loader marker present (UTF-16): UIAutomationCore.dll
PASS fail-closed diagnostic present: no GDI fallback
PASS fail-closed: NAXUI_WINDOWS_BACKEND=d3d11 refused the GDI fallback
PASS backend marker NaxUI Native Counter [windows-d3d11]
PASS gui render 502x676 colors=... shot=...\build-win\smoke\gui\shot_initial.png
PASS gui client screenshot 480x620 shot=...\build-win\smoke\gui\shot_initial_client.png
PASS gui keyboard changed framebuffer shot=...\build-win\smoke\gui\shot_keyboard.png
PASS ime preedit rendered marked text shot=...\build-win\smoke\gui\shot_preedit.png
PASS ime commit rendered text shot=...\build-win\smoke\gui\shot_commit.png
PASS uia tree/value/invoke verified log=...\build-win\smoke\gui\uia_probe.log
PASS uia events Invoke/Text/Selection/Structure/PropertyChanged verified log=...\build-win\smoke\gui\uia_events.log
PASS gui click changed framebuffer shot=...\build-win\smoke\gui\shot_click.png
PASS msaa root children=9 textbox(42)=2 progressbar(48)=1
PASS msaa value after ime commit=<NaxUI你好Nax>
PASS gui resize 620x420 repainted shot=...\build-win\smoke\gui\shot_resize.png
PASS gui WM_CLOSE exited the event loop
SUMMARY PASS
```

这里的 `uia` 行由 `native_uia_probe.ps1` 输出：root FrameworkId=`NaxUI`、8 个
child、2 个 Edit、1 个 ProgressBar、`+1` button、ValuePattern=`NaxUI你好`、
TextPattern/TextRange、Toggle 和 RangeValue 断言，以及 Invoke `12 -> 13`；
完整 probe 输出见 6.2 和 `build-win/smoke/gui/uia_probe.log`。随后的事件客户端
会再输入 `Nax` 并切换复选框，所以 smoke 的 MSAA 快照会看到 9 个 child 和
`NaxUI你好Nax`。`colors` 会随窗口背后可见的桌面背景略有波动；smoke 只要求
`unique > 50`。

GDI 回退另外在 Session 1 用 `NAXUI_WINDOWS_BACKEND=gdi` 直接启动
`native_counter.exe` 验证：窗口标题为 `[windows-win32-gdi]`，stderr 为
`native: NAXUI_WINDOWS_BACKEND=gdi selected; D3D11 not attempted`，进程持续运行
并写出快照。加上前面的注入式 fail-closed 和 D3D11 present 结果，这说明 D3D11
是真实活动路径，且初始化失败时有可用的软件回退。

截图路径（都在 gitignored 的构建目录，可由上面的 smoke 重新生成）：

- 初始窗口：`build-win/smoke/gui/shot_initial.png`（502×676 含边框，客户区 480×620）
- 初始客户区：`build-win/smoke/gui/shot_initial_client.png`（480×620，不含桌面）
- 键盘输入：`build-win/smoke/gui/shot_keyboard.png`（输入框出现 `NaxUI`）
- 点击后：`build-win/smoke/gui/shot_click.png`（UIA Invoke 先 12→13，随后原始点击 13→14）
- IME preedit：`build-win/smoke/gui/shot_preedit.png`（marked text `你好`）
- IME 提交：`build-win/smoke/gui/shot_commit.png`（`NaxUI你好`）
- resize 后：`build-win/smoke/gui/shot_resize.png`（620×420，重新布局）
- 无桌面快照：`build-win/smoke/snapshot/naxui-native.png` 与 `build-win/run/naxui-native.png`

仓库内附一张真实窗口客户区截图：`docs/windows-bringup-window.png`。它由
Session 1 的 `native_counter.exe` 通过 `CopyFromScreen` 截取 480×620 客户区，
窗口副标题显示 `windows-d3d11`。flip-model 表面由 DWM 合成，
`PrintWindow`/`BitBlt` 不能可靠抓取，所以 GUI 截图必须用屏幕拷贝。

### 关于 Session 0 的 GUI 验证

本 worker 的 shell 在 Windows Session 0，直接调用
`WTSQueryUserToken(1)` 会得到错误 1314（缺少 SeTcbPrivilege），无法在 Console
Session 1 启动窗口。实际做法是：

1. 用 `sessionlaunch.exe`（本地小工具，`WTSQueryUserToken` +
   `CreateProcessAsUserW`，`lpDesktop = "winsta0\\default"`）启动 PowerShell；
2. 把该命令注册成 SYSTEM 计划任务 `NaxUISmoke1`，
   执行 `schtasks /Run /TN NaxUISmoke1`；
3. 在 Session 1 的真实桌面运行 `native_smoke.ps1 -Interactive -RequireD3D`，
   用 `CopyFromScreen` 截图、`SendMessage` 点击/键盘、`SetWindowPos` resize；
4. 读取 `.toolchain/session1-smoke.log`，结束后删除临时计划任务。

这不是 WSL 或 Linux 跨构建：所有二进制和 GUI 调用都发生在 Windows 本机。
CI 服务会话没有可见桌面，所以 `.github/workflows/windows.yml` 只运行无桌面
快照分支，不声称做过窗口截图或输入验证。

## 8. Nax 测试

`scripts/test-nax.ps1` 在 Windows 上直接编译并运行两个测试文件：

```text
== tests/tests.n ==
All 41 tests passed.
== tests/alignment/alignment.n ==
All 9 tests passed.
```

测试文件仍保持拆分：pinned Nax 编译器对单个测试闭包有 255 个 SSA 变量上限，
与 Linux 侧 `scripts/test-nax.sh` 的原因一致。没有削弱或删除任何 Linux 测试。

## 9. CI

新增独立的 `.github/workflows/windows.yml`，与 `linux.yml` 并行、互不替代：

- `windows-latest` + MSYS2 UCRT64（GCC/CMake/Ninja/Git）+ Zig 0.14.1；
- 复用 `scripts/bootstrap-nax.ps1` 构建固定 Nax；
- 运行两个 Nax 测试套件；
- 构建 Windows 原生后端和 `native_counter.exe`；
- 运行 `tests/smoke/native_smoke.ps1` 的无桌面快照分支；
- 断言输出是非空 PE，含 `windows-d3d11`、`windows-d3d11-warp`、
  `windows-win32-gdi`、`NAXUI_WINDOWS_BACKEND`、`flip-model` 和
  `no GDI fallback` marker，以及 `windows-uia`、
  `UiaReturnRawElementProvider`、`UIAutomationCore.dll`（ASCII/UTF-16）
  静态 provider marker；还检查 `ITextProvider`、`ITextRangeProvider`、
  `IToggleProvider`、`IRangeValueProvider`、`UiaRaiseAutomationEvent` 和
  `UiaRaiseStructureChangedEvent` 的静态 marker。
- 运行 `tests/smoke/color_emoji_windows_smoke.ps1`，要求 DirectWrite/D2D
  诊断、完整 760×600 PNG、各颜色区域像素和 `NAXUI_WINDOWS_TEXT=gdi` 回退；
  同时静态检查 `directwrite-d2d-color`、`D2D1CreateFactory`、
  `DWriteCreateFactory`、`D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT` 和
  `using GDI text fallback` marker。

CI 是服务会话，不跑 `-Interactive`，因此 CI 的绿勾只代表构建、无桌面渲染和
静态 marker，**不代表** D3D11 present、IME、MSAA、真实 UIA tree、UIA 事件
客户端或屏幕阅读器。`native_uia_probe.ps1`、`native_uia_events.ps1` 和
`nvda_sr_e2e.ps1` 都不在 CI 中运行；真实 UIA/SR 证据以本文第 6.2–6.4、7 节的
Console Session 1 桌面结果为准；工作流里也显式打印了这一限制。

## 10. 已知限制与交接

- D3D11 路径是“DirectWrite/D2D 或 GDI 文本写入 DIB → 整帧 GPU 纹理上传 →
  flip-model present”，不是 glyph atlas、逐图元 GPU 批处理或 GPU 文本
  shaping；没有动画和图片管线。
- IME 已接 IMM32 composition/result/spot/candidate；确定性钩子能证明 preedit
  和 commit，但真实中文输入法仍建议在交互桌面手工复验。`WM_IME_CHAR` 被消费，
  依赖 `GCS_RESULTSTR` 提供最终文本。
- Windows a11y 同时提供真实 MSAA `IAccessible` 和真实 `UIAutomationCore`
  fragment provider（Invoke/Value、TextPattern/ITextRangeProvider、Toggle、
  RangeValue、逐节点 bounds），并发出 Focus/Invoke/Text/Selection/Structure/
  Name/Value/ToggleState/RangeValue 事件。
- UIA 的已知限制：TextPattern 只支持 document/character/line 和单选区，
  没有 word/paragraph、多选区或 AutomationPeer；RangeValue 的 `SetValue`
  异步且示例 clamp 到 0..100；ValuePattern 仍只读；Invoke 是合成鼠标消息；
  bounds 是布局矩形而不是文本行/字形精确矩形。
- NVDA `2026.3` 在 Session 1 无人值守播报窗口标题、textbox name/blank/value、
  按钮名、复选框 `已选中` 和进度 `进度栏 25%`；`nvda_sr_e2e.ps1` 退出 0。
  根因是 UIA event sender 生命周期和缺失的 app focus model，修复见 6.4；
  UIA 事件客户端（6.3）仍是快速自动化 regression fallback。
- `windows-latest` CI 只验证构建 + 无桌面 PNG + marker；真实窗口/截图/输入是
  另一条桌面会话验证，不能由 CI 绿勾替代；CI 也不运行真实 UIA 事件客户端或
  屏幕阅读器。
- legacy bitblt swap chain 在本机可能持续 `DXGI_STATUS_OCCLUDED`；正式路径已
  优先 flip-model。远程/间接显示驱动的行为可能随主机不同，需以实际
  `windows-d3d11` 标题和截图确认。
- macOS 已在独立目标机验证 Cocoa + CoreGraphics 窗口，不能从本轮 Windows 结果
  推断；Windows Web 与 WebView2 已在本轮验证，macOS 的 WKWebView 载体另在
  macOS 26.3 arm64 验证，见 `docs/macos-bringup.md` 第 8 节。Windows 的改动
  没有触碰 Linux C shim、Linux 测试或 `linux.yml`。

## 11. Windows Web backend evidence (2026-12-05)

This section supersedes the earlier rows that said Windows Web/WebView were
unverified.  The Windows Web target is a pure Nax `std/http` server: it does
not use the Linux GTK/WebKitGTK shim.  `scripts/build-web.sh` still rejects
Windows by design; `scripts/build-web.ps1` is the Windows x86_64 entry point.
That script also compiles `web/win32_entropy.c` with Zig and links it into each
Web binary.  The shim is needed because latest `web/web.n` generates session
tokens with `libc.getentropy`, which the pinned Nax Windows runtime does not
provide; it implements `getentropy` with `BCryptGenRandom`.  Linux and macOS
continue to use their native libc implementations.

Host and toolchain:

| Item | Value |
| --- | --- |
| Host | `LAPTOP-9MQ4MLTN`, Windows 11 Pro `10.0.26300` x86_64 |
| Sessions | worker shell in Session 0; real console desktop is Console Session 1 |
| Pinned Nax | `weekly.2026.49`, commit `ec02d4607d78cb9099b9c92d40aa69c2ace251dc`, `nax v0.7.4` |
| Zig / MSYS2 | Zig `0.14.1`; MSYS2 UCRT64 GCC `16.2.0` |
| Node / npm | Node `v24.16.0`, npm `11.13.0` |
| Browser | installed Microsoft Edge `158.0.4370.45` |
| Test driver | `@playwright/test 1.65.2`, installed with `npm ci` |
| Windows SDK | `10.0.26100.0` present locally; the WebView2 host no longer links `Ole32.Lib` |

Reproducible commands:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test-nax.ps1

powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source examples/web_counter/web_counter.n -Output build-win/web/web_counter.exe
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source examples/todo/todo.n -Output build-win/web/todo.exe
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source tests/web_scroll/web_scroll.n -Output build-win/web/web_scroll.exe
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-web.ps1 `
  -Source tests/web_e2e/web_e2e.n -Output build-win/web/web_e2e.exe

powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/web_smoke.ps1
npm ci
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/web_browser_smoke.ps1
```

Actual evidence on this host:

| Check | Observed result | Evidence type |
| --- | --- | --- |
| `scripts/test-nax.ps1` | `tests/tests.n` 42/42; `tests/alignment/alignment.n` 9/9; `tests/widgets/widgets.n` 7/7; `tests/visuals/visuals.n` 9/9; accessibility labels 1/1 | run |
| `scripts/build-web.ps1` × 4 | `web_counter.exe` 1,645,568 B; `todo.exe` 1,684,992 B; `web_scroll.exe` 1,592,320 B; `web_e2e.exe` 1,767,936 B | build |
| `tests/smoke/web_smoke.ps1` | health 200; single `Content-Type: text/html; charset=utf-8`; one `HttpOnly; SameSite=Lax` `naxui_session` cookie; `data-scroll` and scroll listener present; `scroll-total 0`; POST `0→40`; negative delta `40→50` with the same cookie jar | real local HTTP server |
| `tests/smoke/web_browser_smoke.ps1` | Playwright `edge-real` 5/5 passed in 15.9 s: counter click/reset/controlled input/focus/caret/centering; todo checked/add/remove/labels; disabled/checkbox/scroll/a11y/multiline/alignment; independent sessions/reload/expiry; 390x844 mobile viewport | installed Edge, headless, real Nax servers |

The Edge project uses `channel: "msedge"` and the installed browser, so no
Playwright browser bundle is downloaded.  The smoke fails closed with exit code
2 and the exact missing prerequisite when Node, Playwright (`npm ci`) or Edge
is absent.  Committed screenshots:

- `docs/screenshots/web/edge-real-windows-counter.png`
- `docs/screenshots/web/edge-real-windows-fixture.png`

Honest limits: only the installed Edge channel is exercised on Windows; the
Chromium/Firefox/WebKit matrix remains Linux CI work.  a11y is verified as DOM
roles/ARIA attributes, not with NVDA/VoiceOver.  The smoke runs in Session 0
with headless Edge, so it is a real browser but not a visible interactive
window; the native window evidence below is separate.

## 12. Windows WebView2 carrier (2026-12-05)

`webview/win32.c` is a real WebView2 COM backend in C mode
(`CINTERFACE`/`COBJMACROS`).  It loads the pinned
`Microsoft.Web.WebView2 1.0.4370.26` `WebView2Loader.dll` at runtime, calls
`CreateCoreWebView2EnvironmentWithOptions`, creates an
`ICoreWebView2Controller` on a `NaxUIWebView2` Win32 window, injects the
`window.naxui.post`/`receive` bridge through
`AddScriptToExecuteOnDocumentCreated`, and dispatches
`WebMessageReceived` into a bounded native queue.  The Linux GTK/WebKitGTK
`webview/shim.c` path is unchanged; only additive wrappers expose
`diagnostic`, `ready`, `last_eval` and `window_visible` on the shared
`naxui.webview` API.

Build and smoke:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build-webview.ps1

# CI/service-session probe: PASS only if a real controller/window can be made;
# otherwise prints SKIP + the exact runtime diagnostic and exits 0 with
# -AllowUnverifiedRuntime.
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/webview_smoke.ps1 -AllowUnverifiedRuntime
```

The interactive window path must run on the logged-in console desktop because
the worker shell is Session 0.  `tests/smoke/session1_exec.ps1` creates a
one-shot SYSTEM scheduled task, uses `WTSQueryUserToken` +
`CreateProcessAsUserW` with `lpDesktop = "winsta0\default"`, and returns the
child exit code.  It is test infrastructure only.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/session1_exec.ps1 `
  -Script tests/smoke/webview_smoke.ps1 -OutLog build-win/smoke/webview/session1.log `
  -ScriptArgs "-Interactive -LogFile C:\...\build-win\smoke\webview\interactive.log"
```

Actual evidence from the Session 1 desktop:

| Check | Observed result |
| --- | --- |
| Loader/runtime diagnostic | `WebView2 runtime 158.0.4370.45 via WebView2Loader.dll` |
| Window | `ready=true visible=true`; top-level class `NaxUIWebView2` |
| Page → native | `hello from page` |
| JS evaluation | `eval:42` round trip; `ExecuteScript` result JSON `42` |
| Native → page | `ack:native -> page` round trip |
| Screenshot | client area 936×661, 32,418 B PNG, 103 sampled colors: `docs/windows-webview2-window.png` |

`docs/windows-webview2-window.png` is a real `CopyFromScreen` capture of the
WebView2 client area, not a mock or a Playwright page.  The 640×480 logical
window appears as 936×661 physical client pixels because the desktop is at
150% DPI and the capture helper is DPI-aware.

Runtime boundary and diagnostics:

- If `WebView2Loader.dll` is missing, the diagnostics say to copy it from the
  pinned NuGet `build/native/x64` directory (or add that directory to `PATH`).
- If the Evergreen runtime is missing, the probe prints the loader's version
  lookup failure and asks for Microsoft Edge WebView2 Runtime.
- In Session 0 the runtime loads but controller creation can fail with
  `HRESULT=0x80070578` (`ERROR_INVALID_WINDOW_HANDLE`); the smoke reports
  `SUMMARY SKIP ... controller/window unverified`, not PASS.
- The SDK header needs `EventToken.h`; the repo vendors a minimal
  `webview/win32_compat/EventToken.h` so the build does not depend on an
  optional MSYS2 header package.  `CoInitializeEx` and `CoTaskMemFree` are
  loaded from `ole32.dll` at runtime, so the build needs no Windows SDK import
  library either.

Honest limits: the host uses the installed Evergreen WebView2 runtime; it does
not pin or bundle a runtime.  There is no DevTools or IME bridge.  The backend
does implement typed IPC, navigation filtering, new-window routing,
`WindowCloseRequested`, permission handling and controlled
`DownloadStarting` interception through the shared bridge, but direct
`download.start` remains explicitly `UNSUPPORTED_PLATFORM` on Windows.  CI
runs only the unverified-runtime probe because GitHub's service session has no
visible desktop; the PASS above is Session 1 desktop evidence.  Linux
WebKitGTK behavior is not revalidated by this work.

### 12.1 Typed IPC and controlled host boundary (2026-12-09)

`webview/win32.c` links the same `webview/bridge.c` as macOS and Linux.  The
shared schema (`webview/schema.json`) generates the C method/event tables,
browser client JS and `.d.ts`; the client uses JSON envelopes with stable ids
and does not dispatch methods through string concatenation or `eval`.
`webview.ps1` builds `bridge.c` and `win32.c` together, and the Windows CI job
repeats strict Zig cross-target compile/link probes for both translation units
and checks generated output reproducibility.

The WebView2 path applies the same fail-closed policy to navigation,
external/new-window URLs, downloads, permission requests, print requests,
custom protocol paths and dropped paths.  The navigation allowlist compares
the parsed origin exactly; `javascript:`/`data:`/`file:`/backslash URLs and
unknown schemes are denied.  Dropped paths are realpath-checked against the
approved root, including reparse points.  Permission policy absent from JSON
means deny.  `download.start` is not exposed on this platform because the
WebView2 download object does not provide a portable, synchronous way to
choose a destination before `DownloadStarting`; the controlled event path
still enforces origin/root/max-size policy when the page initiates a download.
The explicit `UNSUPPORTED_PLATFORM` error is preferable to pretending a
destination policy exists.

This work does not claim a Windows GUI runtime PASS: the CI runner is a
service session and the local host could not exercise a visible WebView2
window.  The reproducible `scripts/build-webview.ps1`,
`tests/smoke/webview_smoke.ps1 -AllowUnverifiedRuntime`, strict Zig compile/link
probes and PE marker checks are the actual evidence.  The pinned WebView2
NuGet package is downloaded from `globalcdn.nuget.org` and verified against
SHA-256
`1C0DACAC84B70109B3FD42F90C53A0BA942ABC3A87590D7A4E0CCD86E4A06CF4`;
hash mismatch fails closed.  `print.dialog` is wired to the WebView2 print
UI, while the automated smoke does not invoke that interactive path.

## 13. Win32 desktop services (2026-12-07)

This addendum records the Windows-side disposition for the new
`naxui.desktop` module. It is deliberately narrower than the macOS Aqua
evidence: the dispatch worker can cross-compile and inspect the Win32 PE, but
it cannot run an interactive Win32 window, so this section does not claim a
menu, dialog, or global-hotkey runtime PASS.

### 13.1 Implementation

`native/win32.c` implements the same `nu_desktop_*` ABI used by macOS and
Linux. The Nax side serializes the menu value model; Windows maps stable
tokens to `WM_COMMAND` IDs and dispatches them back through event code `11`.

- `set_menu_bar` builds a real `HMENU` with the standard App menu
  (`About`/`Quit`) and Edit menu (`Cut`/`Copy`/`Paste`/`Select All`), then
  appends the custom model. `set_context_menu` and `WM_RBUTTONUP` use
  `TrackPopupMenu`; submenu, separator, checked/disabled state and displayed
  accelerators are real Win32 menu state.
- `open_file`/`save_file` use `GetOpenFileNameW`/`GetSaveFileNameW` with the
  owner window and native filters. `message` dynamically loads
  `TaskDialogIndirect` from comctl32; standard button sets fall back to
  `MessageBoxW` only when TaskDialog is unavailable. A custom button set
  without TaskDialog returns `-1` and an explicit blocker rather than printing
  a console-only dialog.
- `RegisterHotKey`/`UnregisterHotKey` are tied to the native window handle;
  `WM_HOTKEY` pushes event code `11` with the callback token. The Carbon
  equivalent is covered by the macOS smoke, but Windows registration and
  callback lifetime are not interactively exercised on this host.
- Notifications are explicitly unsupported:
  `nu_desktop_supported(NOTIFICATION)` returns `0`, and the blocker says that
  Win32 toasts require a packaged app identity plus WinRT/AppUserModelID
  integration. No `notify-send`/PowerShell/console fallback is used.

### 13.2 Build and CI evidence

Reproduction commands:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\test-nax.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-native.ps1
```

The build script now links `comdlg32.lib` and `shell32.lib` in addition to
`gdi32.lib` and builds `native_counter.exe`, `desktop.exe`,
`desktop_shell.exe` and `multiwindow.exe` under `build-win`. The Windows
workflow performs an MZ/PE check and asserts the static markers
`GetOpenFileNameW`, `GetSaveFileNameW`, `RegisterHotKey`, `TrackPopupMenu`,
`TaskDialogIndirect`, `Shell_NotifyIconW` and the fail-closed packaged-identity
notification/shell messages. It runs in a service session; it does not open an
interactive window, click a notification-area icon, right-click a menu, cancel
a file dialog, choose an alert button, register a physical hotkey, observe
`WM_HOTKEY`, or write a URL handler/login entry.

The cross-compilation syntax check used during development was:

```bash
zig cc -target x86_64-windows-gnu -O2 -Wall -Wextra -c native/win32.c -o /tmp/win32.obj
```

### 13.3 Honest limits

- Windows menu, file/message dialog and hotkey paths are implemented and
  build/static-marker checked, but this PR has no interactive Win32 runtime
  evidence. Treat the corresponding cells in the README matrix as
  implementation/build status, not as GUI runtime proof.
- Notifications remain unsupported without a packaged app identity and
  WinRT/AppUserModelID integration; a raw `desktop.exe` cannot deliver toasts.
- Tray support is implemented with `Shell_NotifyIconW`, but this scope has no
  interactive notification-area runtime evidence. Deep links, recent
  documents and start-at-login remain explicitly blocked; section 15 records
  the exact missing OS/packaging integration.

## 14. Windows multi-window foundation (2026-12-08)

This addendum records the Win32 disposition for `naxui.native` multi-window.
The checkout is based on `main` at
`f179a33352b20fe53f2fa562b277218bd5544771`. The Nax API is
`window_spec_t` + `run_windows`/`run_all`, `close_window(id)`,
`focus_window(id)`, `window_count()`, `window_exists/title/width/height(id)` and
`quit()`; ids are input indices in `[0,15]`, and `native.run` remains the id-0
single-window compatibility wrapper.

### 14.1 Implementation

`native/win32.c` now stores `nu_win32_window_t` contexts in `g_windows[16]`
instead of a single `HWND`, DIB, and D3D11 swap chain. Each context owns its
`HWND`, client size, DIB fallback, D3D11 device/swap chain/render target,
title, and backend state. `WM_NCCREATE` records the context through
`lpCreateParams`; subsequent messages map `HWND` back to the context and pass
an explicit window id into the event queue. Resize, paint, focus, key/text,
mouse, IME, scroll, close, and drag events therefore carry the originating
window rather than relying on mutable global selection. Closing one
`HWND` destroys only that context; the Nax loop exits after the last close.

Menu, file/message dialog, and hotkey paths continue to use the focused
window's `HWND` (`nui_focus_hwnd()`/`nui_focus_window_id()`). UI Automation is
still a process-level bridge: its published tree follows the focused or
last-rendered native context, so this PR does not claim independent UIA trees
for every simultaneous window. Per-window rendering and input routing are
implemented; cross-window UIA parity remains reduced behavior.

### 14.2 Build and CI evidence

The Windows build script now links both the existing examples and
`examples/multiwindow/multiwindow.n`:

```powershell
pwsh -NoProfile -File scripts/test-nax.ps1
pwsh -NoProfile -File scripts/build-native.ps1
```

This produces `build-win/multiwindow.exe` (and a run copy under
`build-win/run/`). The Windows workflow requires the file to be an MZ/PE image
and checks the ASCII markers `windows-d3d11`, `windows-win32-gdi`,
`NaxUI Multi-Window A`, `NaxUI Multi-Window B`, and
`run_windows supports at most 16 windows`. It does not run an interactive
Windows desktop or claim a Win32 multi-window runtime PASS.

The independent cross-compilation check used on the macOS host was:

```bash
zig cc -target x86_64-windows-gnu -O0 -Wall -Wextra -c native/win32.c \
  -o /tmp/naxui-win32-multiwindow.o
```

It exited 0 and produced an Intel amd64 COFF object. This is compile/static
evidence only.

### 14.3 Honest limits

- There is no interactive Windows multi-window runtime evidence in this PR;
  D3D11 resize/present, IMM32, MSAA/UIA, menus, dialogs, and hotkeys remain
  build/static or focused-window implementation claims until exercised on a
  real desktop.
- The process-level UIA tree does not prove two independent simultaneous
  accessible window trees; that is explicitly deferred.
- Tray is implemented and build/static-marker checked in section 15;
  deep-link, recent-document and start-at-login runtime paths remain
  fail-closed.

## 15. Windows desktop shell services (2026-12-08)

This addendum records the Win32 disposition for the `naxui.desktop` shell API.
The checkout is based on `origin/main` at
`702f5e3a3dae9ed92dbf4d1ef485c093084e2b2c`.

### 15.1 Implementation

- `set_tray` registers a message-only `NaxUITrayWindow`, creates a real popup
  `HMENU`, calls `Shell_NotifyIconW(NIM_ADD)` with `NOTIFYICON_VERSION_4`, and
  removes it on `clear_tray` with `Shell_NotifyIconW(NIM_DELETE)`. The tray
  menu contains Show, Hide, Quit and serialized Nax `menu_item_t` entries.
- Tray callbacks use the existing desktop event code `11`; Show/Hide/Quit use
  reserved command IDs. `tray_show/hide/focus(id)` reject a missing window id
  instead of falling back to id 0. `tray_quit` pushes event code `15`.
- With the icon installed, `WM_CLOSE` for the last window hides the `HWND` and
  keeps the process alive; closing any non-last window keeps the normal
  close-one-window behavior. `clear_tray` destroys the callback window/menu.
- Deep links, recent documents and start-at-login return `supported=0` with
  exact blockers because this raw Win32 binary has no URL registry/handoff,
  shell recent-store bridge, or tested per-user autostart disable/cleanup.

### 15.2 Build and static evidence

Reproduction:

```powershell
pwsh -NoProfile -File scripts/test-nax.ps1
pwsh -NoProfile -File scripts/build-native.ps1
```

The build produces `build-win/desktop_shell.exe`. The Windows workflow checks
that it is an MZ/PE image and contains `Shell_NotifyIconW`, the message-only
callback diagnostic, and the exact deep-link/recent/login blockers. It also
checks `desktop.exe` for the existing Win32 menu/dialog/hotkey markers.

Independent cross-compilation on this macOS host:

```bash
zig cc -target x86_64-windows-gnu -O0 -Wall -Wextra \
  -c native/win32.c -o /tmp/naxui-win32-check.o
```

It exited 0 and produced an Intel amd64 COFF object. Zig reported only
pre-existing unused-symbol warnings (`codepoint`, `utf8_char_width`,
`crc32_bytes`). This is compile/static evidence only.

### 15.3 Honest limits and blockers

- No interactive Windows host is available in this task. The tray icon,
  notification-area menu, `Shell_NotifyIconW` callback, last-window hide and
  cleanup are not claimed as a runtime PASS.
- Deep links require a registered `naxui:` URL handler plus a single-instance
  handoff (`WM_COPYDATA` or named IPC); neither is implemented.
- Recent documents require `SHAddToRecentDocs` and a real shell jump-list/
  recent-store integration; the current backend does not claim that store.
- Start-at-login requires a per-user `HKCU\Run` entry with a tested
  disable/cleanup path; no registry entry is written by this branch.

## 16. Windows DirectWrite/D2D color-glyph text path (2026-12-08)

This addendum supersedes the earlier statement that Windows text is always
GDI-rasterized. It is based on `origin/main`
`1154db708f1f32c823565960df9e1831ba04105a` and records a real DirectWrite/D2D
color-glyph path on the matching Windows host. The D3D11 present path is
unchanged: it still uploads the complete DIB as one frame texture.

### 16.1 Implementation

`native/windows_text.h` / `native/windows_text.cpp` add a small C++ text module
behind the existing C ABI. It dynamically loads `d2d1.dll` and `dwrite.dll`
(`D2D1CreateFactory` / `DWriteCreateFactory`) and creates a GDI-compatible
`ID2D1DCRenderTarget` bound to the backend's 32bpp top-down DIB. Text is laid
out with `IDWriteTextLayout` and drawn with
`ID2D1DCRenderTarget::DrawTextLayout` using
`D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT`; this is the flag that keeps Segoe
UI Emoji color glyphs instead of flattening them through GDI.

`native/win32.c` now tries the DirectWrite/D2D drawing path before its existing
GDI `TextOutW` path, and asks DirectWrite for width/ascent/descent before
falling back to `TEXTMETRICW`. `nu_close` releases the D2D/DirectWrite
interfaces and the dynamically loaded modules. The fallback is automatic when
the DLLs, factories, render target, text format/layout, or `EndDraw` fail.
`NAXUI_WINDOWS_TEXT=gdi` forces the fallback for diagnosis; that mode is never
accepted as color evidence.

The Windows build compiles the C++ module with
`zig c++ -target x86_64-windows-gnu -fno-exceptions -fno-rtti` and links
`native/lib/win32/gnu/windows_text.obj` into all native examples, including the
new `examples/color_emoji_windows/color_emoji_windows.n` snapshot example.
Plain text, CJK/Latin surrounding text, wrapping, caret/accessibility plain
text, and missing glyphs continue to use the same Nax tree and layout path.
Missing glyphs are left to the platform font; the backend does not synthesize
colored boxes.

### 16.2 Reproduction

```powershell
$env:NAX_SRC = '<pinned Nax checkout>'
$env:ZIG = '<zig 0.14.1>\zig.exe'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\build-native.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File tests\smoke\color_emoji_windows_smoke.ps1 `
  -Screenshot docs\screenshots\windows\native-color-emoji-windows.png
```

The smoke is fail-closed: it requires the DirectWrite/D2D diagnostic and a
complete 760×600 PNG, classifies the simple-emoji, VS16, ZWJ-family,
surrounding-text, wrapped-line, and missing-glyph crops, and separately runs
the `NAXUI_WINDOWS_TEXT=gdi` path only to prove that the fallback still works.
A GDI fallback image is never counted as color evidence.

### 16.3 Evidence on this host

| Item | Observed result |
| --- | --- |
| Host / OS | `LAPTOP-9MQ4MLTN`, Windows 11 Pro `10.0.26300` x86_64 |
| Session | Worker shell in Session 0; this is a real offscreen D2D DIB snapshot, not a D3D11 visible-window run |
| Text diagnostic | `native: Windows text path directwrite-d2d-color active (D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT)` |
| Evidence PNG | `docs/screenshots/windows/native-color-emoji-windows.png`, 760×600, 1,824,803 bytes, SHA-256 `98698FF572F4D7F23522D196F48C460EC2C532BAF806949CFE7A6C1D98E81511` |
| Simple / VS16 | `simple saturated=679 yellow=394`; `VS16 saturated=686 red=682` |
| ZWJ family / surrounding / wrapped | `ZWJ saturated=883 blue=133`; `surrounding saturated=632`; `wrapped saturated=500` |
| Missing glyph | `saturated=0`, no invented colored box |
| GDI fallback | `NAXUI_WINDOWS_TEXT=gdi selected; DirectWrite/D2D not attempted`, complete PNG, not counted as color evidence |

The screenshot and smoke logs are generated from the actual example binary;
the pixel crops are not a mock or a static marker assertion.

### 16.4 Honest limits

- This evidence proves a DirectWrite/D2D color-glyph path into the Windows DIB
  for the tested host and font set. It is not a claim of exhaustive emoji,
  VS16, ZWJ, skin-tone, flag, keycap, DPI, locale, font-fallback, or future
  Windows-version coverage.
- D3D11 still receives a complete DIB frame and has no GPU text shaping or
  glyph atlas. The visible interactive D3D11/IMM32/UIA evidence remains the
  separate Console Session 1 run described above.
- DirectWrite/D2D availability and color output depend on the installed
  `dwrite.dll`/`d2d1.dll` and Windows fonts. If they are unavailable, the
  backend falls back to GDI and may show monochrome/tofu; that is not color
  parity.
- CI runs the headless DirectWrite/D2D pixel smoke plus static markers in a
  service session. It does not claim an interactive D3D11 window, a real UIA
  client, NVDA, Narrator, or other screen-reader runtime from this job.

## 17. Desktop application lifecycle disposition (2026-12-09)

This branch adds the shared Nax document model, single-instance handoff ABI,
quit-cancel/relaunch ABI, and Dock/jump-list ABI. The Win32 backend implements
every new symbol so the Windows target links, but all GUI-dependent lifecycle
services fail closed instead of claiming an unverified implementation.

### 17.1 Build and static checks

`scripts/build-native.ps1` now builds `build-win/desktop_lifecycle.exe` from
`examples/desktop_lifecycle/desktop_lifecycle.n` together with the existing
desktop, desktop-shell, multiwindow, and color-emoji examples. The Windows CI
job checks:

- the output is an MZ/PE image;
- the binary contains the `NaxUI Document Lifecycle` marker;
- the binary contains the exact fail-closed strings for named-pipe/WM_COPYDATA
  handoff, packaged relaunch, and ICustomDestinationList jump lists.

`NAXUI-HANDOFF/1` is the tested pure handoff model and the macOS POSIX wire
header; Windows has no handoff transport, so that literal is not retained in
the fail-closed PE.

This is compile/static evidence only. The service-session Windows job does not
launch a file-associated GUI, click a jump list, register a default `.naxdoc`
handler, or claim a single-instance/relaunch runtime PASS.

### 17.2 Exact blockers

The new `nu_desktop_*` functions return `0` and the following blockers:

- single instance: Win32 handoff requires a per-user named pipe or WM_COPYDATA
  channel plus a registered `.naxdoc` ProgID/installer app identity; this raw
  Win32 build has neither registry registration nor an IPC primary/secondary
  handoff.
- relaunch: Win32 relaunch requires a packaged AppUserModelID and a detached
  helper that waits for the old PID before shell launch; this raw Win32 build
  has no packaged identity.
- Dock/jump list: Windows jump lists require ICustomDestinationList, a stable
  AppUserModelID, and shell GUI verification; this backend does not implement
  them.

The shared document model (`document_new/open/save/save_as/close`,
atomic `.naxdoc` writes, UTF-8 round-trip, dirty state, recent-backend
acceptance) is covered by `tests/desktop_lifecycle/desktop_lifecycle.n` and is
platform-independent. Atomic saves use `documents_sync.windows.n`, which calls
the Windows CRT `_commit` flush path instead of linking the POSIX `fsync`
symbol; this is compile/static and shared-model evidence, not a GUI lifecycle
claim. The Windows-specific recent-documents backend remains blocked on
`SHAddToRecentDocs` plus a verified shell recent-store/jump-list bridge. Do not
treat the parser/model tests as Windows file-association evidence.

### 17.3 Reproduction

```powershell
pwsh -NoProfile -File scripts\test-nax.ps1
pwsh -NoProfile -File scripts\build-native.ps1
```

Expected CI accounting: the shared Nax suites include
`tests/desktop_lifecycle/desktop_lifecycle.n` **14/14**; Windows adds only the
compile/PE/static-marker checks above. A real Win32 GUI lifecycle run remains
future work and must be performed on a logged-in console desktop with a
packaged installer, registered `.naxdoc` ProgID and `naxui:` URL handler,
named-pipe/WM_COPYDATA handoff, AppUserModelID, and jump-list implementation.
