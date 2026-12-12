# Linux 物理 Wayland seat / DRM 探针（2026-12-12）

## 结论

本机无法取得物理 Wayland seat 或物理键盘注入证据。尝试直接启动
Weston 13 的 DRM backend 在 `fatal: failed to create compositor backend`
处 fail-closed；读取 `/dev/input/event1` 和打开 `/dev/dri/card0` 均
`Permission denied`。因此本轮没有把嵌套 Weston 或 X11 `xdotool` 的结果
冒充物理 seat 证据。

## 精确阻塞

```text
[libseat/backend/seatd.c:64] Could not connect to socket /run/seatd.sock: No such file or directory
[libseat/libseat.c:76] Backend 'seatd' failed to open seat, skipping
[libseat/libseat.c:76] Backend 'logind' failed to open seat, skipping
[common/terminal.c:162] Could not open target tty: Permission denied
[seatd/seat.c:222] Could open device: client is not active
[seatd/client.c:238] Could not open device: Operation not permitted
no drm device found
fatal: failed to create compositor backend
```

```text
dd: failed to open '/dev/input/event1': Permission denied
sh: cannot open /dev/dri/card0: Permission denied
```

环境原因：

- 当前 uid=1000，不在 `video`/`input` 组，且 `sudo` 需要密码；
- 当前登录 session 是 `tty1`，`Active=no`，没有可转交的 active logind
  DRM/seat 会话；
- `/dev/dri/card0` 由宿主的虚拟 DRM 设备持有，`/dev/input/event*` 只有
  root/input 组可读；
- 没有 `seatd.sock`，libseat 的 seatd/logind 后端都无法取得设备授权。

## 已有替代证据的边界

已有 `docs/evidence/linux-wayland-atspi-20261212/` 证明真实 Wayland
客户端（Weston 13 嵌套 X11 backend + pixman）的 AT-SPI
tree/action/grabFocus/AtkText 路径；这不能替代：

- 物理 DRM/GPU Wayland compositor；
- 物理键盘/鼠标输入到 Wayland 客户端；
- 真实桌面 Wayland session、多显示器和 mixed-DPI。

同样，`xdotool` 只驱动 X11/XTest，不能证明 Wayland 物理 seat 的键盘路径。

## 复现命令

```bash
mkdir -p /tmp/naxui-wayland-drm-probe/runtime
chmod 700 /tmp/naxui-wayland-drm-probe/runtime
XDG_RUNTIME_DIR=/tmp/naxui-wayland-drm-probe/runtime \
  timeout 8s weston --backend=drm --idle-time=0 \
    --log=/tmp/naxui-wayland-drm-probe/weston-drm.log
```

需要在有 active logind seat、`video`/`input` 权限（或 root/seatd）的
物理桌面上重新执行，才能把该阻塞项转为真实证据。

## 文件

- `weston-drm.log`：Weston DRM backend 完整失败日志
- `exit-status.txt`：Weston 退出码 `1`
- `environment.txt`：uid、设备节点、logind session/seat
- `device-permission.txt`：`/dev/input` 与 `/dev/dri` 的真实权限错误
