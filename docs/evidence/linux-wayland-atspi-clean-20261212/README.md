# Linux Wayland AT-SPI 独立重建复验（2026-12-12）

## 结论

在 `main` / `51cc266a3aef78d3c4105c3e1038e9b5d390c14b` 上，用独立
`NAXUI_LINUX_NATIVE_DIR`、`NAXUI_FORCE_REBUILD=1` 和干净的
`PKG_CONFIG_PATH` 重新编译 GTK3/ATK guest 后，Wayland AT-SPI smoke
退出码 `0`，stderr 为 0 字节。

AT-SPI 树读到 NaxUI 的 `panel`、`status bar`、`entry` 和
`push button`；`提交` 的 `click` 将状态从 `你好 41` 更新为 `你好 42`，
`grabFocus()` 将 entry 置为 `FOCUSED`，`AtkText` 的 caret、多选区、重叠
合并、按索引删除和空范围拒绝全部 PASS。Weston 输出截图非空且不同于空
compositor。

这次复验用于排除先前一次复核中“语义节点缺失”的构建缓存/前缀混用
噪声；真实树结果与 `docs/evidence/linux-wayland-atspi-20261212/` 一致。

## 命令

```bash
export PKG_CONFIG_PATH=/tmp/naxui-gtk-dev/root/usr/lib/x86_64-linux-gnu/pkgconfig
export PYTHONPATH=/tmp/naxui-pyatspi/root/usr/lib/python3/dist-packages
unset PKG_CONFIG_SYSROOT_DIR
unset LD_LIBRARY_PATH
export NAXUI_FORCE_REBUILD=1
export NAXUI_LINUX_NATIVE_DIR="$(mktemp -d /tmp/naxui-wayland-native.XXXXXX)"
export NAXUI_WAYLAND_ATSPI_ARTIFACT_DIR="$(mktemp -d /tmp/naxui-wayland-atspi.XXXXXX)"
bash tests/smoke/wayland_atspi_smoke.sh
```

第一次运行强制编译了 `atspi.o`、`shim.o`、`gl.o`、`image.o`、`text.o`
和 `platform.o`；随后在同一个隔离 native 目录上关闭
`NAXUI_FORCE_REBUILD` 复跑，捕获完整 stdout/stderr 与退出码。

## 环境

- Ubuntu 24.04 x86_64，Xvfb + D-Bus session
- Weston 13，X11 backend、pixman renderer、kiosk shell
- GTK 3.24.41、ATK 2.52.0、AT-SPI 2.52.0
- rootless GTK 开发前缀 `/tmp/naxui-gtk-dev/root`
- pyatspi 前缀 `/tmp/naxui-pyatspi/root/usr/lib/python3/dist-packages`
- 未设置 `PKG_CONFIG_SYSROOT_DIR`，避免把 `.pc` 路径重定位到错误的 root

## 关键输出

```text
atspi-tree:   panel name='NaxUI Linux a11y' text='NaxUI Linux a11y' value=0.0
atspi-tree:     status bar name='你好 41' text='你好 41' value=0.0
atspi-tree:     entry name='名字' text='你好 42' actions=['click'] value=0.0
atspi-tree:     push button name='提交' text='提交' actions=['click'] value=0.0
atspi: action-result before='你好 41' after='你好 42'
atspi: PASS
atspi-focus-action: PASS
atspi-write: PASS
native: GTK3 + GtkGLArea window backend (wayland-...)
wayland-atspi-smoke screenshot=capture=1000x800 distinct=864 bytes=9231
```

## 边界

- 这是 Weston 嵌套 X11 backend 下的真实 Wayland 客户端，不是物理
  Wayland seat、物理键盘注入或桌面 Wayland session。
- `A connection to the bus can't be made` 出现在全部 PASS 和最终摘要之后，
  是 ATK/AT-SPI bridge 在 D-Bus 会话清理阶段的消息；stderr 文件为空，
  退出码为 `0`。
- 不把本证据外推到其他读屏器、系统级 Fcitx5 安装或其他发行版。

## 文件

- `wayland-atspi-force-build.log`：强制编译六个 native 对象和链接 guest
- `wayland-atspi-clean.stdout.log` / `wayland-atspi-clean.stderr.log`：复跑完整输出
- `wayland-atspi-tree.log`：AT-SPI 树、value 和 `click` action
- `wayland-atspi-focus.log`：`grabFocus()` / `FOCUSED`
- `wayland-atspi-text-write.log`：`AtkText` caret 与多选区写侧
- `wayland-atspi-native.log`：真实 Wayland 后端日志
- `wayland-atspi-weston.log`：Weston compositor 日志
- `wayland-atspi.png`：compositor 输出截图
- `exit-status.txt`：`0`
