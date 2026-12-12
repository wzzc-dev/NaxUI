# Linux AT-SPI AtkText 多选区写侧验证（2026-12-12）

本目录保存真实 GTK3 + AT-SPI 运行时上的 `AtkText` 多选区写侧证据。
测试通过 pyatspi 调用 `setSelection`、`addSelection`、`removeSelection`
并从同一个可访问对象读回 `getNSelections` / `getSelection`，不是共享
core 静态检查或接口存在性检查。

## 环境

- NaxUI：`main`，HEAD `0fa6e7efedf12d96ab5b1895b71caac0fc8a173d`
- Nax：pinned `weekly.2026.50`，
  commit `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`，`nax v0.7.4`
- Ubuntu 24.04 x86_64，Xvfb + `dbus-run-session` +
  `at-spi-bus-launcher`
- rootless GTK3/ATK 开发前缀：`/tmp/naxui-orca-rt/root`
- pyatspi 前缀：`/tmp/naxui-pyatspi/root/usr/lib/python3/dist-packages`

## 实现范围

`native/atspi.c` 为 AtkText 保存最多 16 个 UTF-8 字节范围选区：

- `addSelection` 追加合法范围；重叠范围合并，相邻但不重叠的范围保留为
  两个独立选区，空范围和容量耗尽 fail-closed 返回 `FALSE`。
- `setSelection` 支持替换任意合法索引，未涉及的选区保留。
- `removeSelection` 支持删除任意合法索引；删空后 caret 落到文本末尾。
- `getNSelections` 和 `getSelection(index)` 返回实际多选区状态。
- native 事件循环回写单范围时，如果该范围正好匹配已有选区，则保留整个
  多选区，避免 AT-SPI 写侧状态被立即冲掉。
- ATK 字符偏移与 Nax 的 UTF-8 字节偏移之间做边界对齐和 clamp，不会把
  多字节字符切成半个选区。

`tests/smoke/atspi_text_write_probe.py` 新增两选区追加、重叠合并、按索引
删除、空范围拒绝和原 caret clamp 的运行时断言。

## 复现命令

```bash
export PKG_CONFIG_PATH=/tmp/naxui-orca-rt/root/usr/lib/x86_64-linux-gnu/pkgconfig
export PKG_CONFIG_SYSROOT_DIR=/tmp/naxui-orca-rt/root
export PYTHONPATH=/tmp/naxui-pyatspi/root/usr/lib/python3/dist-packages
export NAXUI_FORCE_REBUILD=1
export NAXUI_LINUX_NATIVE_DIR="$(mktemp -d)"
export NAXUI_BUILD_SUPPORT_BINARIES=0
export NAXUI_ATSPI_ARTIFACT_DIR="$PWD/docs/evidence/linux-atspi-multiselect-20261212"
bash tests/smoke/atspi_smoke.sh
```

完整环境变量和实际临时目录记录在 `command.txt`；两次真实运行的分离
stdout/stderr 分别为 `atspi-smoke.stdout.log` 和
`atspi-smoke.stderr.log`，还有第一次合并输出 `atspi-smoke.log`。

## 实际结果

`atspi-text-write.log`：

```text
atspi-write: role='entry' name='名字' text='你好 42' chars=5
atspi-write: setCaretOffset caret=2
atspi-write: setSelection caret=3 n_selections=1 start=1 end=3 selected='好 '
atspi-write: reverse caret=1 n_selections=1 start=1 end=3 selected='好 '
atspi-write: multi-seed n_selections=1 ranges=[(0, 1)]
atspi-write: addSelection n_selections=2 ranges=[(0, 1), (2, 3)] selected=['你', ' ']
atspi-write: addSelection-overlap n_selections=1 ranges=[(0, 3)] selected=['你好 ']
atspi-write: removeSelection n_selections=1 ranges=[(2, 3)] selected=[' ']
atspi-write: addSelection-empty n_selections=1 ranges=[(2, 3)]
atspi-write: clamped caret=5 n_selections=0
atspi-write: PASS
```

验证点：

- `setSelection(0, 0, 1)` 后 `addSelection(2, 3)` 得到两个独立选区
  `[(0, 1), (2, 3)]`，分别选中 `你` 和空格。
- `addSelection(0, 3)` 与两个选区重叠，合并为 `[(0, 3)]`，选中
  `你好 `。
- 删除索引 0 后只保留 `[(2, 3)]`；空范围 `addSelection(3, 3)` 返回
  `FALSE` 且不改变选区。
- 越界 `setCaretOffset(99)` clamp 到字符偏移 5 并清空选区，与此前
  `你好🙂B` 的 emoji/UTF-8 边界用例一致。
- 原有反向选区、caret 移动和 `text-selection-changed` 信号用例仍在同一次
  smoke 中 `PASS`。

真实运行退出码记录在 `exit-status.txt`：`0`。`atspi-smoke.stderr.log`
只有 pinned Nax 链接 `acosw.S.o` 的 GNU-stack warning；stdout 末尾的
`A connection to the bus can't be made` 来自 D-Bus session 结束后的
GTK 进程 teardown，发生在本 probe 已输出 `PASS` 且 `atspi-smoke.sh`
返回 0 之后，不是断言失败。

## 编译检查

`compile-check.log` 记录使用 `-Wall -Wextra -Werror` 编译
`native/atspi.c` 的结果：`compile-clean=yes status=0`。

## 文件

- `command.txt`：实际命令、环境变量、Nax/NaxUI pin 和临时 native 目录。
- `exit-status.txt`：真实 smoke 退出码。
- `atspi-smoke.stdout.log`、`atspi-smoke.stderr.log`：分离的完整输出。
- `atspi-smoke.log`：第一次真实运行的合并输出。
- `atspi-text-write.log`：多选区写侧 probe 原始输出。
- `atspi-tree.log`、`atspi-native.png`：同一 smoke 的 AT-SPI 树和窗口截图。
- `atspi-selection.log`、`atspi-selection-native.log`：原有反向选区、
  clamp、inactive 和信号证据。
- `compile-check.log`：`-Werror` 编译检查。

## 边界

- 本目录记录的是 Ubuntu 24.04 x86_64 + Xvfb + D-Bus/AT-SPI + GTK3/ATK
  现场；物理 seat、系统级 Fcitx5 安装状态和其他读屏器仍未覆盖（Fcitx5
  本地解包环境已另行验证）。Wayland 客户端的同类
  `setCaretOffset`/`setSelection`/`addSelection`/`removeSelection` 写侧
  已在后续 [`linux-wayland-atspi-20261212`](../linux-wayland-atspi-20261212/README.md)
  中以 Weston 13 + `GDK_BACKEND=wayland` 真实复跑并通过。
- 多选区固定上限 16；超过上限的追加按 fail-closed 返回 `FALSE`，未单独
  构造容量压力用例。
- 相邻但不重叠的范围按当前产品语义保留为两个选区，不强制合并。
- `README.md`、`docs/platform-support.md`、`docs/production-readiness.md`
  和 `docs/linux-bringup.md` 的 `addSelection`/多选区描述已同步为本证据的
  实际写侧能力；不再保留“仍返回 FALSE”的旧描述。
