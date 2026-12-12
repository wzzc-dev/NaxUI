# Linux AT-SPI caret/selection 写侧验证（2026-12-12）

本目录保存真实 GTK3 + AT-SPI 的写侧 smoke 证据。测试使用 pinned
`weekly.2026.49` / `ec02d4607d78cb9099b9c92d40aa69c2ace251dc`（Nax
v0.7.4），在 Xvfb + D-Bus + AT-SPI bridge 中运行，不使用共享 core
测试冒充平台 GUI 证据。

复现命令（rootless GTK/AT-SPI 前缀）：

```bash
export PKG_CONFIG_PATH=/tmp/naxui-gtk-dev/root/usr/lib/x86_64-linux-gnu/pkgconfig
export PYTHONPATH=/tmp/naxui-pyatspi/root/usr/lib/python3/dist-packages
export NAXUI_LINUX_NATIVE_DIR=/tmp/naxui-atspi-native.BbAhq3
export NAXUI_BUILD_SUPPORT_BINARIES=0
export NAXUI_ATSPI_ARTIFACT_DIR="$PWD/docs/evidence/linux-atspi-write-20261212"
bash tests/smoke/atspi_smoke.sh
```

实际输出：

```text
atspi-write: role='entry' name='名字' text='你好 42' chars=5
atspi-write: setCaretOffset caret=2
atspi-write: setSelection caret=3 n_selections=1 start=1 end=3 selected='好 '
atspi-write: reverse caret=1 n_selections=1 start=1 end=3 selected='好 '
atspi-write: clamped caret=5 n_selections=0
atspi-write: PASS
atspi-selection: reverse caret=1 n_selections=1 start=1 end=4 selected='好🙂B'
atspi-selection: clamped-empty caret=4 n_selections=0
atspi-selection: clamped-full caret=4 n_selections=1 start=0 end=4 selected='你好🙂B'
atspi-selection: inactive caret=4 n_selections=0
atspi-selection: signals caret-moved=[4] selection-changed=2
atspi-selection: PASS
```

验证点：

- `AtkText::setCaretOffset` 写入 UTF-8 文本后，ATK 读取偏移为 Unicode
  字符偏移（`你好 42` 为 5 个字符）。
- `setSelection(0, 1, 3)` 与反向 `setSelection(3, 1)` 都保留反向选区方向，
  但 ATK 的 `getSelection` 合法地返回 `start=1,end=3`。
- 越界 caret 夹紧到文本末尾；空选区/全选/失活状态和
  `text-caret-moved`/`text-selection-changed` 信号均验证。
- 多字节中文和 emoji `你好🙂B` 的字节偏移/字符偏移转换均通过。

文件：

- `atspi-smoke.log`：完整 smoke 输出（含 tree/action/写侧/selection）。
- `atspi-text-write.log`：写侧 probe 原始输出。
- `atspi-selection.log`、`atspi-selection-native.log`：反向选区、clamp、
  inactive 和信号证据。
- `atspi-tree.log`、`atspi-native.png`：AT-SPI 树与真实窗口截图。

边界：本目录只验证 Ubuntu 24.04 x86_64 + GTK3/AT-SPI + Orca 运行时前缀；
物理 seat 和其他 AT-SPI 版本仍未覆盖。Wayland 客户端的 tree/action/
grabFocus/AtkText 写侧已在后续
[`linux-wayland-atspi-20261212`](../linux-wayland-atspi-20261212/README.md)
中通过，不能把本轮 X11 证据外推为物理 Wayland seat 证据。
