# Fcitx5 IME 在 layout/paint 整树缓存后的复验（2026-12-12）

在 `main` / `51cc266` 加未提交的文本测量与 layout/paint 整树缓存改动后，
重新构建 `native_counter` 并用真实 Fcitx5 5.1.7 + libpinyin 驱动 GTK3
`textbox`，确认共享 core 缓存没有破坏 native IME、提交或 AT-SPI 回读。

## 命令

```bash
NAXUI_FCITX5_PREFIX=/tmp/fcitx5-local/root \
NAXUI_FCITX5_PATCHED_LIB_DIR=/tmp/fcitx5-local/patched-libime:/tmp/fcitx5-local/patched \
NAXUI_FCITX5_ARTIFACT_DIR=docs/evidence/linux-fcitx5-ime-post-cache-20261212 \
  ./tests/smoke/fcitx5_ime_smoke.sh
```

## 结果

- 退出码 `0`，`fcitx5-smoke.stderr.log` 为 0 字节。
- 真实 preedit：`n` → `ni` → `ni h` → `ni ha` → `ni hao`。
- 候选选择后只提交一次：`commit text=你好 bytes=6`。
- AT-SPI `textbox` 回读 `value:"你好"`，commit 后 native 进程存活。
- 真实窗口截图与 AT-SPI JSON 均在本目录。

边界：本机没有系统 Fcitx5，使用 `/tmp/fcitx5-local/root` 的 Ubuntu noble
解包前缀；这不是系统安装或物理 Wayland seat 证据。CI 的
`linux-runtime-b` 使用系统包复跑同一 smoke。

## 文件

- `fcitx5-smoke.stdout.log` / `fcitx5-smoke.stderr.log` / `exit-status.txt`
- `fcitx5-native.log` / `fcitx5-daemon.log` / `fcitx5-selected-im.txt`
- `fcitx5-a11y.json`
- `fcitx5-preedit.png` / `fcitx5-preedit-screen.png` / `fcitx5-commit.png`
