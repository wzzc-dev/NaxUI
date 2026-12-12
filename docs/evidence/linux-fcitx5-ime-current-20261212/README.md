# Linux Fcitx5 IME 当前树复验（2026-12-12）

在 `main` / `51cc266a3aef78d3c4105c3e1038e9b5d390c14b` 上，用本地解包的
Ubuntu noble Fcitx5 5.1.7 + libpinyin 对当前工作树重跑真实 GTK3 IME
smoke，退出码 `0`，stderr 为空。

关键结果：

```text
naxui-ime: preedit active=1 text=n caret=0
naxui-ime: preedit active=1 text=ni caret=0
naxui-ime: preedit active=1 text=ni h caret=0
naxui-ime: preedit active=1 text=ni ha caret=0
naxui-ime: preedit active=1 text=ni hao caret=0
naxui-ime: commit text=你好 bytes=6
fcitx5-ime: engine=pinyin ... value=你好
```

AT-SPI JSON 中 textbox `你的名字` 的 value 为 `你好` 且处于 focused 状态；
preedit 与 commit 截图均非空。`native/shim.c` 的 commit 回调不再同步调用
`gtk_im_context_reset()`，因此真实 Fcitx5 重入不会崩溃。

边界：使用本地解包前缀而非系统级安装；不是物理 Wayland seat 或物理
键盘注入。完整命令和运行说明见
[`docs/evidence/linux-fcitx5-ime-20261212/`](../linux-fcitx5-ime-20261212/README.md)。

文件：`fcitx5-smoke.stdout.log`、`fcitx5-native.log`、`fcitx5-a11y.json`、
`fcitx5-preedit.png`、`fcitx5-preedit-screen.png`、`fcitx5-commit.png`、
`exit-status.txt`。
