# Linux 屏幕阅读器覆盖矩阵（2026-12-12）

## 结论

本机可用的 GUI 屏幕阅读器只有 GNOME Orca 46.1。其他候选没有安装，也没有
root 权限在本轮安装或运行；因此“其他读屏器”仍未取得真实朗读证据。本文件只
记录可复现的 availability/blocker，不把 Orca 或 pyatspi 的结果外推到其他
读屏器。

## 实测 availability

```text
/usr/bin/orca: /usr/bin/orca   (Orca 46.1)
accerciser: missing
fenrir: missing
brltty: missing
emacspeak: missing
speech-dispatcher 0.12.0~rc2
espeak-ng 1.51
```

说明：

- Accerciser 是 AT-SPI 检查器，不是屏幕阅读器；即使安装也不能替代朗读证据。
- Fenrir 是控制台读屏器，BRLTTY 是盲文显示驱动，Emacspeak 面向 Emacs；
  它们与 NaxUI 的 GUI/AT-SPI 路径不是同一类消费者。
- 当前 uid=1000，`sudo` 需要密码，无法在本机安装 `accerciser` 等包。

## 已完成的真实消费者证据

- GNOME Orca 46.1 + speech-dispatcher + espeak-ng：counter 29/29、form 63/63、
  overlay/widgets 均 `status=pass`。证据在
  `docs/evidence/linux-orca-counter-form-20261212/`、
  `docs/evidence/linux-overlay-ax/` 和 `docs/a11y-audit.md`。
- 独立 pyatspi/AT-SPI 客户端：X11/Xvfb 与 Weston 13 Wayland 客户端均验证
  tree/action/grabFocus/AtkText。证据在
  `docs/evidence/linux-atspi-write-20261212/`、
  `docs/evidence/linux-atspi-multiselect-20261212/` 和
  `docs/evidence/linux-wayland-atspi-20261212/`。

## 补齐条件

需要在有 root/包管理权限的真实桌面或 CI 镜像中安装第二个 GUI 读屏器
（或至少一个独立 AT-SPI 消费者），按 Orca 相同的真实语音/AT-SPI 流程复跑：

```bash
./scripts/audit-linux-orca-a11y.sh
```

如果第二个消费者只读取 AT-SPI 树而没有语音输出，只能作为“第二消费者”
证据，不能写成“第二个读屏器已朗读通过”。
