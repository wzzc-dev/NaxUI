# Linux Wayland AT-SPI 验证（2026-12-12）

## 结论

在 `main` 的 `51cc266a3aef78d3c4105c3e1038e9b5d390c14b` 上，客户端被强制
使用 `GDK_BACKEND=wayland`，并移除 `DISPLAY`；在 Xvfb 内启动的 Weston 13
Wayland compositor 中，真实 AT-SPI D-Bus 客户端读取到了 NaxUI 语义树：

- `entry` name=`名字`，value=`你好 42`
- `push button` name=`提交`，暴露 `click`
- `click` 执行后 status 从 `你好 41` 变为 `你好 42`
- `AtkComponent.grabFocus()` 使 entry 进入 `FOCUSED`
- `AtkText::setCaretOffset`、`setSelection`、`addSelection`、
  `removeSelection`、`getNSelections`、`getSelection` 的真实写读回全部 PASS
- Weston compositor framebuffer 非空，且与空 compositor 截图不同

Smoke 退出码为 `0`。

另一次独立 native 目录 + 强制重建复验见
[`docs/evidence/linux-wayland-atspi-clean-20261212/`](../linux-wayland-atspi-clean-20261212/README.md)，
用于排除构建缓存/前缀混用造成的语义树缺失噪声。

## 环境

- Ubuntu 24.04.3 LTS，Linux 6.8.0-147-generic，x86_64
- NaxUI main：`51cc266a3aef78d3c4105c3e1038e9b5d390c14b`
- Pinned Nax：`weekly.2026.50` / `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`
  （`nax v0.7.4`）
- Weston 13.0.0，X11 backend + pixman + kiosk shell
- GTK 3.24.41、ATK 2.52.0、AT-SPI 2.52.0
- `python3-pyatspi` 与 AT-SPI D-Bus launcher

本机系统 Python 没有可直接导入的 pyatspi；本轮使用解包前缀，并通过
`NAXUI_PYATSPI_PATH` 指向 `dist-packages`。CI 安装 `python3-pyatspi` 时
不需要该变量。GTK 开发头文件同样使用了本机解包前缀的
`PKG_CONFIG_PATH`；CI 安装 `libgtk-3-dev`/`libatk1.0-dev` 后可直接运行。

## 复现

```bash
NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR=docs/evidence/linux-wayland-atspi-20261212 \
  ./tests/smoke/wayland_atspi_smoke.sh
```

本地没有系统 pyatspi 时：

```bash
NAXUI_PYATSPI_PATH=/path/to/unpacked/usr/lib/python3/dist-packages \
NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR=docs/evidence/linux-wayland-atspi-20261212 \
  ./tests/smoke/wayland_atspi_smoke.sh
```

脚本实际执行的核心流程：

1. 用 `scripts/build-native.sh` 构建链接真实 ATK bridge 的
   `tests/native_a11y_guest/native_a11y_guest.n`。
2. 在 `xvfb-run` + `dbus-run-session` 中启动 Weston 13。
3. 在 `env -u DISPLAY` 下运行 guest，等待日志出现
   `GTK3 + GtkGLArea window backend (wayland-...)`。
4. 通过 `org.a11y.Bus.GetAddress` 取得 accessibility bus。
5. 用 pyatspi 读取树、调用 `click`、`grabFocus`，并执行 `AtkText` 写侧。
6. 从 Xvfb root drawable 捕获 Weston 的实际 compositor 输出为 PNG。

## 关键输出

```text
atspi: app='native_a11y_guest' frame='NaxUI A11y Runtime Probe'
atspi-tree:   panel name='NaxUI Linux a11y' text='NaxUI Linux a11y' value=0.0
atspi-tree:     status bar name='你好 41' text='你好 41' value=0.0
atspi-tree:     entry name='名字' text='你好 42' actions=['click'] value=0.0
atspi-tree:     push button name='提交' text='提交' actions=['click'] value=0.0
atspi: invoke name='提交' returned=True
atspi: action-result before='你好 41' after='你好 42'
atspi: PASS
atspi-focus-action: PASS
atspi-write: PASS
native: GTK3 + GtkGLArea window backend (wayland-...)
wayland-atspi-smoke compositor=weston backend=x11-renderer=pixman shell=kiosk client-backend=wayland
wayland-atspi-smoke screenshot=capture=1000x800 distinct=864 bytes=9231
exit_status=0
```

## 边界

- 这是 AT-SPI `AtkAction`/`AtkComponent`/`AtkText` 路径的真实 Wayland
  客户端验证，不是物理 Wayland seat 的键盘事件注入。`xdotool` 面向 X11，
  不能证明 Wayland 客户端的物理键盘路径。
- Weston 使用嵌套 X11 backend，不能替代真实桌面 Wayland session、多显示器
  和物理输入设备矩阵。
- 系统级 Fcitx5 安装状态、其他屏幕阅读器和发行版差异仍未覆盖；
  Fcitx5 本地解包环境已另行验证（`docs/evidence/linux-fcitx5-ime-20261212/`）。
- 顶层 frame 下的 `Close` 等节点来自 GTK 标准窗口装饰，不是 Nax 控件。
- `A connection to the bus can't be made` 在进程 teardown 阶段、所有 PASS
  之后出现；它来自 ATK/AT-SPI bridge 在 D-Bus 会话结束时的清理，不是断言
  失败。分开的 stderr 日志为空，stdout 完整保留。

## 文件

- `wayland-atspi.stdout.log` / `wayland-atspi.stderr.log`：完整分离输出
- `wayland-atspi-tree.log`：AT-SPI 树与 `click` action
- `wayland-atspi-focus.log`：`AtkComponent.grabFocus()` 与 FOCUSED
- `wayland-atspi-text-write.log`：`AtkText` caret/selection 写侧
- `wayland-atspi-native.log`：真实 Wayland 后端和渲染日志
- `wayland-atspi-weston.log`：Weston compositor 日志
- `wayland-atspi-bus-address` / `wayland-atspi-bus.err`：accessibility bus
- `wayland-atspi.png`：Weston 输出截图
- `wayland-atspi-build.log`：ATK guest 构建日志
- `exit-status.txt`：退出码
