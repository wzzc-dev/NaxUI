# NaxUI 运行时更新器

本文描述 `scripts/naxui-update.sh` 的实际能力。它是一个**可执行的 POSIX
运行时更新器**，不是后台自动更新服务、delta 补丁系统或安装器内自动更新器。
更新过程由操作者或调用方显式执行 `check`、`stage`、`apply`、`rollback` 和
`status`；不会自行轮询、重启应用或替换正在运行的目标。

## 1. 支持范围与安装布局

当前实现覆盖 macOS arm64 和 Linux x86_64 的 POSIX shell 路径，要求：

- `bash`、`jq`、`python3`、`curl`、`tar` 和 `sha256sum` 或 `shasum`；
- OpenSSL 3+，需要 `pkeyutl -rawin` 支持 Ed25519；macOS 上可用 Homebrew
  `openssl@3`，也可通过 `NAXUI_OPENSSL` 指定二进制路径；
- 目标必须已经存在，且是普通目录（例如 `NaxUI.app`）或普通文件；替换前
  应用必须停止。

状态目录默认值：

| 平台 | 默认状态目录 |
| --- | --- |
| macOS | `~/Library/Application Support/NaxUI/updater` |
| Linux | `${XDG_STATE_HOME:-~/.local/state}/naxui/updater` |

可以用 `--state-dir <dir>` 覆盖。目录权限为 `700`，运行时结构如下：

```text
<state-dir>/
  keyring/
    release-a.pem
    release-b.pem
  staging/
    next/
      artifact.tar.gz
      manifest.json
      metadata.json
      payload/
  backups/
    <backup-id>/
      metadata.json
      payload/
  state.json
```

`state.json` 记录规范化 target、当前版本、backup queue 和最近一次
apply/rollback；`staging/next` 是已验证但尚未安装的候选；`backups` 保存
目录或单文件的上一版本。备份只有在成功回滚后才会被消费，应用成功不会自动
删除最近一次备份。

## 2. 清单和签名

更新器复用现有 [`update-manifest.schema.json`](update-manifest.schema.json)
和 `make-update-manifest.sh`/`verify-update-manifest.sh` 的约定：

- schema 版本为 `1`；
- 每个 artifact 使用 `platform`、`arch`、`kind`、`archive.path`、
  可选 `archive.url`、`size` 和 `sha256`；
- 运行时只接受 `kind: "tar.gz"`；
- 签名对象为 `algorithm: "ed25519"`、`keyId` 和 base64 `value`；
- 签名输入是删除 `signature` 后的 canonical JSON（`jq -cS`），字节和
  现有生成器完全一致。

运行时更新器始终要求签名，不提供 unsigned 的生产模式。验证顺序为 schema、
平台/架构唯一匹配、版本格式、签名、大小和 SHA-256。未知 `keyId`、缺少
keyring 文件、keyring 中不是公钥、签名 base64 非法、签名长度不是 64 字节
或 Ed25519 验证失败都直接拒绝，不会降级到未验证内容。

keyring 是目录，每个文件名为 `<keyId>.pem`，内容必须是 Ed25519 **公钥**
PEM。可以同时放置多个 key，manifest 的 `keyId` 只选择对应文件。仓库和状态
keyring 都不应包含私钥；私钥只用于发布方生成签名。

版本规则固定为稳定的 `MAJOR.MINOR.PATCH`：

- 拒绝 `v0.2.7`、`0.2.7-rc.1`、`0.2.7+build` 等非稳定格式；
- `check` 和 `stage` 拒绝比当前版本旧的清单；
- `apply` 再次检查 staged 版本严格大于当前版本，防止 staged 状态回放。

## 3. 命令

所有命令都从 manifest 读取平台、架构和版本；测试或非宿主环境可以显式传入
`--platform macos|linux` 和 `--arch arm64|x86_64`。

### check

```bash
./scripts/naxui-update.sh check \
  --manifest https://updates.example.invalid/naxui/update-0.2.7-macos-arm64.json \
  --current-version 0.2.6 \
  --keyring "$HOME/Library/Application Support/NaxUI/updater/keyring"
```

也接受本地路径和 `file://` URL。成功时输出确定性的
`status=up-to-date` 或 `status=update-available`；发现降级时输出
`status=downgrade-rejected` 并退出 1。`check` 只读取/验证清单和签名，不会
下载或解包 artifact。

### stage

```bash
./scripts/naxui-update.sh stage \
  --manifest https://updates.example.invalid/naxui/update-0.2.7-macos-arm64.json \
  --target "/Applications/NaxUI.app" \
  --current-version 0.2.6 \
  --keyring "$HOME/Library/Application Support/NaxUI/updater/keyring"
```

`stage` 会下载 artifact（或读取本地 `--artifact`），验证 manifest 签名、
manifest 记录的大小和 SHA-256，再安全解包到
`<state-dir>/staging/.tmp.<pid>...`，最后原子地替换
`<state-dir>/staging/next`。成功输出 `status=staged` 和 metadata，绝不修改
现有 target。远端 manifest 必须包含 `archive.url` 或显式 `--artifact`；
本地 manifest 默认从 manifest 同目录的 `archive.path` basename 读取。

`--artifact` 只替换内容来源，manifest 的签名、大小和 SHA-256 仍然生效，
不能用一个不同文件绕过验证。

### apply

```bash
./scripts/naxui-update.sh apply \
  --state-dir "$HOME/Library/Application Support/NaxUI/updater" \
  --keyring "$HOME/Library/Application Support/NaxUI/updater/keyring"
```

`apply` 在目标旁边创建工作副本，重新验证 staged artifact、payload tree
digest 和 manifest 签名，随后：

1. 为当前 target 建立 backup；
2. 原子交换（macOS `renamex_np(RENAME_SWAP)`，Linux
   `renameat2(RENAME_EXCHANGE)`）或使用两次 rename 的可恢复 fallback；
3. 更新 `state.json`；失败时恢复旧 target；
4. 只在状态写入成功后删除 held old payload 和 staging。

目录 target 和单文件 target 都支持；目录 target 的归档必须只有一个顶层
目录，单文件 target 的归档必须只有一个顶层普通文件。应用运行时要先退出，
再执行 `apply`。若程序需要“stage now / apply at next launch”，应在启动阶段
执行 `stage`，退出旧进程后执行 `apply`；当前没有常驻 watcher、launch helper
或自动重启。

### rollback

```bash
./scripts/naxui-update.sh rollback \
  --state-dir "$HOME/Library/Application Support/NaxUI/updater"
```

`rollback` 选择 backup queue 最后一项，验证 backup metadata 和 payload tree
digest，再原子恢复。tamper 过的 backup 会在替换 target 前失败，当前 target
保持不变。成功回滚后该 backup 被消费，状态记录最近一次 rollback；再次
rollback 需要另一个 backup entry。

### status

```bash
./scripts/naxui-update.sh status --state-dir "$HOME/Library/Application Support/NaxUI/updater"
```

输出 `status=not-initialized`、`ready` 或 `staged`，以及 `stateDir`、
`target`、`currentVersion`、`stagedVersion`、`lastBackupVersion` 和
最近 backup 路径。没有状态目录时不会创建它。

## 4. 网络、大小和归档安全

- HTTPS 始终使用证书验证和 TLS 1.2+；`curl` 最多跟随 5 次重定向，并限制
  连接/总超时和内容大小。没有关闭证书校验的运行时选项。
- `http://` 只有在 `--allow-insecure-http` 且 host 为 loopback
  (`127.0.0.1`、`localhost` 或 `[::1]`) 时才允许，用于本地测试服务器；
  生产路径不会静默降级。
- manifest 默认最大 1 MiB；archive 默认最大 256 MiB；解包内容默认最大
  512 MiB；entries 默认最多 20000。可分别用
  `--max-manifest-bytes`、`--max-archive-bytes`、`--max-extracted-bytes`、
  `--max-entries` 调整。
- 只接受 `tar.gz`。解包前和写入过程中检查绝对路径、`..` 逃逸、Windows
  drive/backslash 路径、硬链接、设备/FIFO、重复成员和超限内容。
- 归档 symlink 只能在 payload 根内使用相对目标；指向 payload 外部的
  symlink 被拒绝。目录 payload 允许 `.app` framework 内部的相对 symlink。
- manifest 中的字符串只作为路径/URL 数据处理，不会执行其中的任何命令；
  所有 shell 参数都通过数组/显式变量传递，不经过 `eval`。

## 5. 失败与清理语义

- 大小、SHA-256、签名、版本、平台/架构、archive 拓扑或路径检查失败时，
  旧 target 不写入；临时 staging 由退出 trap 清理。
- `apply` 在备份或交换阶段失败时恢复旧 target；状态写入失败也会尝试交换
  恢复旧 payload。
- 失败的 staging 不会留下 `staging/next` 候选；之后的 `stage` 会替换
  staging candidate。状态目录中的 `.tmp.*` 和 `.state.json.tmp.*` 会在下一次
  操作时清理。
- 备份 payload 在 rollback 前再次验证 tree digest；手工修改、损坏或
  replay 的 backup 不会覆盖当前 target。
- 如果进程在原子交换和状态写入之间被强制杀死，staging/backup 仍需人工
  审计；该窗口没有后台 supervisor 自动完成事务。这里没有“随时可中断的
  两阶段数据库事务”承诺。

## 6. 测试和证据

POSIX 测试在 macOS arm64 上真实执行，Linux CI 执行同一脚本：

```bash
./tests/updater/test-naxui-update.sh
./scripts/test-update-manifest.sh
bash -n scripts/naxui-update.sh tests/updater/test-naxui-update.sh
python3 -m py_compile scripts/naxui_update_archive.py
```

`tests/updater/test-naxui-update.sh` 使用临时 Ed25519 私钥生成 fixture
tar.gz、manifest 和 keyring，记录实际命令、退出码与 evidence log。覆盖：

- 本地 manifest、`file://` manifest、loopback HTTP check/stage；
- keyring 多 key（`release-a`/`release-b`）选择；
- 目录和单文件的 stage、apply、backup、rollback；
- manifest version/签名 tamper、缺签名、私钥误放 keyring；
- artifact size/SHA-256 tamper、降级、pre-release/build 版本；
- path traversal、绝对路径、symlink 逃逸、hardlink、超大解包内容；
- apply payload tamper 和 backup tamper 的 fail-closed；
- `.app` 内部相对 symlink 保留。

本机结果记录在
`test-results/updater/naxui-update-posix-<os>-<arch>.log`。Linux CI 上传
`test-results/updater/` artifact；macOS CI 同样上传该目录和本机证据。

## 7. 明确未完成和平台边界

- **Windows**：没有实现 `naxui-update.ps1`。POSIX 脚本在
  `MINGW/MSYS/CYGWIN` 明确报错；Windows 应用更新需要原生 PowerShell
  helper 和独立的 CI 运行证据，交由 Win Bot 处理。Windows 的
  `windows-x86_64` CI 只继续验证既有构建/安装器，不声称 updater 已通过。
- 没有 delta 补丁、后台轮询/调度、自动重启、launch helper 或应用内更新 UI。
- 没有公钥发布/轮换/吊销服务；keyring 是本地目录，撤销策略由发布方和
  操作者负责。
- 没有 macOS Developer ID/Apple 公证绑定校验；运行时验证的是更新 manifest
  的 Ed25519 签名和 SHA-256，不替代 app bundle 的代码签名/公证。
- Linux 只提供 POSIX shell 路径；deb/rpm 安装器内不会自动调用 updater。
- 没有对 Windows zip/NSIS、macOS DMG/deb/rpm 的运行时 apply 路径；这些
  格式仍由现有打包/安装流程处理。
