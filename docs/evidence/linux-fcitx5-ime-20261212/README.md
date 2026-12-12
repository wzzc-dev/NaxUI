# Linux Fcitx5 真实中文 IME 验证（2026-12-12）

## 结论

在 `main` 的 `51cc266a3aef78d3c4105c3e1038e9b5d390c14b` 上，用真实
Fcitx5 5.1.7 + libpinyin 驱动 GTK3 NaxUI `textbox`：

- Fcitx5 产生真实 preedit：`n` → `ni` → `ni h` → `ni ha` → `ni hao`
- 选择候选 2 后，GTK IM commit 回调报告 `text=你好 bytes=6`
- native textbox 的 AT-SPI value 读回 `你好`
- commit 后进程仍存活，不再发生此前的 `Segmentation fault`
- smoke 退出码 `0`

## 根因修复

`native/shim.c` 的 `gtk_commit_cb()` 原先在 GTK commit 回调内同步调用
`gtk_im_context_reset(context)`。真实 Fcitx5 的 commit 路径会重入该
context，导致提交重复并最终在 `native_counter` 中段错误。修复方式是只
清空 NaxUI 自己的 preedit 状态并发出 commit 事件，不在回调内 reset
GTK context。修复后 `你好` 只提交一次，进程持续存活。

## 环境与复现边界

- Ubuntu 24.04.3 LTS，Linux 6.8.0-147-generic，x86_64
- NaxUI `main`：`51cc266a3aef78d3c4105c3e1038e9b5d390c14b`
- Pinned Nax：`weekly.2026.50` / `f19737caacc3a7aa270a74ae79ff0cd67fe79bce`
- 真实 Fcitx5 `5.1.7-1build3`、`fcitx5-frontend-gtk3`、libpinyin；
  Xvfb 1024x800，`dbus-run-session`，`GTK_IM_MODULE=fcitx`
- 本机没有系统 Fcitx5，因此本轮把 Ubuntu noble 包解包到
  `/tmp/fcitx5-local/root`，并对 `/tmp/lime`、`/tmp/fx5` 的 libime
  dictionary 绝对路径做了本地修正；这不是系统安装状态。
- CI 的 `linux-runtime-b` 直接安装系统包
  `fcitx5 fcitx5-frontend-gtk3 fcitx5-chinese-addons`，不依赖这些临时目录。

复现命令（本地解包前缀）：

```bash
NAXUI_FCITX5_PREFIX=/tmp/fcitx5-local/root \
NAXUI_FCITX5_PATCHED_LIB_DIR=/tmp/fcitx5-local/patched-libime:/tmp/fcitx5-local/patched \
NAXUI_FCITX5_ARTIFACT_DIR=docs/evidence/linux-fcitx5-ime-20261212 \
  ./tests/smoke/fcitx5_ime_smoke.sh
```

系统已安装 Fcitx5 的 CI/桌面环境只需：

```bash
NAXUI_FCITX5_ARTIFACT_DIR=docs/evidence/linux-fcitx5-ime-20261212 \
  ./tests/smoke/fcitx5_ime_smoke.sh
```

## 关键输出

```text
naxui-ime: preedit active=1 text=n caret=0
naxui-ime: preedit active=1 text=ni caret=0
naxui-ime: preedit active=1 text=ni h caret=0
naxui-ime: preedit active=1 text=ni ha caret=0
naxui-ime: preedit active=1 text=ni hao caret=0
naxui-ime: commit text=你好 bytes=6
fcitx5-ime: engine=pinyin preedit=... commit=... value=你好
exit_status=0
```

`fcitx5-smoke.stderr.log` 为空。stdout 后半段的
`A connection to the bus can't be made` 出现在所有 PASS 之后，来自
`dbus-run-session` 结束时 AT-SPI bridge 的 teardown，不是断言失败；
daemon 日志里的 `Get Signal No.: 15` 是 smoke 正常清理时发送的 SIGTERM。
portal/fusermount 噪声来自 Xvfb 会话尝试启动桌面 portal，与本测试无关。

## 文件

- `fcitx5-smoke.stdout.log` / `fcitx5-smoke.stderr.log`：完整分离输出
- `exit-status.txt`：退出码
- `fcitx5-native.log`：preedit/commit 真实日志
- `fcitx5-daemon.log`：Fcitx5 daemon 日志
- `fcitx5-selected-im.txt`：实际 engine `pinyin`
- `fcitx5-a11y.json`：提交后 textbox value
- `fcitx5-preedit.png`、`fcitx5-preedit-screen.png`、`fcitx5-commit.png`：
  真实窗口/屏幕截图
