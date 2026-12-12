# Native 打包、安装器与更新清单

本文说明 NaxUI native 二进制的归档、安装器和更新清单交付。当前支持 Linux
x86_64、macOS arm64 和 Windows x86_64。原有 tar.gz/zip + SHA-256 + 平台签名
语义保持不变；新增的安装器和更新清单是独立产物，不替代、也不弱化原来的归档。

这里所说的“签名”只指产物中可验证的签名状态。ad-hoc、自签测试证书、未签名
和 Developer ID/Apple 公证是四种不同状态，文档和 `BUILD_INFO` 不会互相替代。

## 1. 产物矩阵

所有 checksum 文件都使用 `sha256sum`/`shasum` 可读取的
`<sha256>  <filename>` 格式。版本统一来自 `package.toml`。

| 宿主 | 命令 | 产物 | 签名状态（默认） | 验证 |
| --- | --- | --- | --- | --- |
| Linux x86_64 | `./scripts/package-native.sh` | `dist/naxui-native-<version>-linux-x86_64.tar.gz` + `.sha256` | `not-applicable (Linux packages are unsigned; SHA-256 only)` | `verify-native-artifact.sh` |
| Linux x86_64 | `./scripts/package-linux-packages.sh` | `dist/naxui_<version>_amd64.deb`、`dist/naxui-<version>-1.x86_64.rpm` + `.sha256` | 未签名的 deb/rpm，只有 SHA-256 | 包内容检查、安装与 Xvfb smoke |
| macOS arm64 | `./scripts/package-native.sh` | `dist/naxui-native-<version>-macos-arm64.tar.gz` + `.sha256` | `ad-hoc (not notarized)`；有 Developer ID/公证凭据时才升级 | `verify-native-artifact.sh`、`codesign --verify --strict` |
| macOS arm64 | `./scripts/package-macos-app.sh` | `dist/NaxUI.app`、`dist/naxui-<version>-macos-arm64.dmg`、`.dmg.sha256`、`dist/naxui-<version>-macos-arm64.BUILD_INFO` | app/bundle 默认 ad-hoc；Developer ID/公证按第 4 节 | DMG 挂载、Applications symlink、bundle strict codesign |
| Windows x86_64 | `pwsh -NoProfile -File scripts/package-native.ps1` | `dist/naxui-native-<version>-windows-x86_64.zip` + `.sha256` | `skipped (NAXUI_WINDOWS_SIGNING_CERT not configured)` 或真实 `signtool` 签名 | zip 布局、SHA-256、Authenticode |
| Windows x86_64 | `pwsh -NoProfile -File scripts/package-windows-installer.ps1` | `dist/naxui-<version>-windows-x86_64-setup.exe` + `.sha256`、`.INFO` | 默认 unsigned；配置证书时用同一 signtool 证书签安装器 | 静默安装、版本/hash、native smoke、静默卸载 |
| 汇总 | `./scripts/make-update-manifest.sh`、`./scripts/verify-update-manifest.sh` | 每个归档一个 `*.json` 更新清单 | 默认 unsigned；提供临时/发布 Ed25519 key 时可签名 | schema、size、SHA-256、签名与平台/架构匹配 |

目录布局示例（`<version>` 以当前 `package.toml` 为准）：

```text
dist/
  naxui-native-<version>-linux-x86_64.tar.gz
  naxui-native-<version>-linux-x86_64.tar.gz.sha256
  naxui_<version>_amd64.deb
  naxui_<version>_amd64.deb.sha256
  naxui-<version>-1.x86_64.rpm
  naxui-<version>-1.x86_64.rpm.sha256
  naxui-native-<version>-macos-arm64.tar.gz
  naxui-native-<version>-macos-arm64.tar.gz.sha256
  NaxUI.app/
  naxui-<version>-macos-arm64.dmg
  naxui-<version>-macos-arm64.dmg.sha256
  naxui-<version>-macos-arm64.BUILD_INFO
  naxui-native-<version>-windows-x86_64.zip
  naxui-native-<version>-windows-x86_64.zip.sha256
  naxui-<version>-windows-x86_64-setup.exe
  naxui-<version>-windows-x86_64-setup.exe.sha256
  naxui-<version>-windows-x86_64-setup.INFO
```

## 2. 构建前置条件

- Linux：pinned Nax、GTK3/X11/Cairo/EGL/Pango 运行库和编译器；deb/rpm 还需要
  `dpkg-deb`、`rpmbuild`、`cpio` 和 `sha256sum`。Ubuntu CI 使用
  `dpkg-dev rpm cpio`。
- macOS：Xcode command-line tools、Homebrew `cmake`/`libuv`，运行
  `./scripts/bootstrap-nax.sh`；只支持 arm64。app/DMG 使用系统
  `codesign`、`hdiutil`、`iconutil` 和 `sips`。
- Windows：MSYS2 UCRT64、Zig 0.14.1、PowerShell 和 Windows SDK。NSIS
  安装器需要 `makensis`；CI 通过 `choco install nsis -y` 安装。签名需要
  Windows SDK 的 `signtool.exe`。
- 更新清单：`jq`、`openssl`；Ed25519 只在临时目录生成测试 key，仓库不包含
  私钥。

完整 bring-up 环境见 [`linux-bringup.md`](linux-bringup.md)、
[`macos-bringup.md`](macos-bringup.md) 和
[`windows-bringup.md`](windows-bringup.md)。

## 3. 原有归档、BUILD_INFO 与校验

`scripts/package-native.sh` 和 `scripts/package-native.ps1` 仍生成原来的
Linux/macOS tar.gz 或 Windows zip。归档包含一个同名顶层目录：

```text
naxui-native-<version>-<platform>/
  naxui-native              # Windows 为 naxui-native.exe
  README.md
  DESIGN.md
  package.toml
  BUILD_INFO
```

`BUILD_INFO` 的关键字段是 `format`、`version`、`platform`、`backend`、
`binary` 和 `signing`。签名值只使用以下前缀：

| `signing` 前缀 | 含义 |
| --- | --- |
| `ad-hoc (not notarized)` | macOS `codesign --options runtime --sign -` 成功，严格校验通过；没有 Developer ID，没有公证。 |
| `Developer ID signed (...)` | 真实的 Developer ID Application 签名通过；括号内记录公证是否执行、结果如何，以及 raw binary 是否无法 staple。 |
| `signed (signtool verify passed; RFC3161 timestamped via ...)` | Windows `signtool sign`、RFC 3161 时间戳和 `signtool verify /pa` 均通过。 |
| `skipped (...)` | 未配置签名材料且未要求签名；括号内必须记录缺失的变量。 |
| `not-applicable (...)` | 仅 Linux 原归档使用；Linux native 不做代码签名，SHA-256 只证明完整性。 |

校验命令保持原样：

```bash
cd dist
sha256sum -c naxui-native-<version>-linux-x86_64.tar.gz.sha256
shasum -a 256 -c naxui-native-<version>-macos-arm64.tar.gz.sha256
```

```powershell
$archive = 'dist\naxui-native-<version>-windows-x86_64.zip'
$expected = ((Get-Content "$archive.sha256" -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $expected) { throw 'checksum mismatch' }
```

`scripts/verify-native-artifact.sh` 会校验 checksum、归档布局、`BUILD_INFO`
字段、文件名、后端标记和平台签名语义。在 Darwin 上还会解压 macOS 二进制并
执行 `codesign --verify --strict`，核对 `Signature=adhoc` 或
`Authority=Developer ID Application:` 及 hardened runtime。

## 4. macOS .app 与 DMG

```bash
NAXUI_PACKAGE_SKIP_BUILD=1 ./scripts/package-macos-app.sh
```

脚本从已有的 `build-macos/native_counter` 生成 `dist/NaxUI.app`，布局为：

```text
NaxUI.app/
  Contents/
    Info.plist
    MacOS/naxui-native
    PkgInfo
    Resources/
      BUILD_INFO
      naxui.icns
      Documentation/
        README.md
        DESIGN.md
        packaging.md
        LICENSE
        package.toml
```

`Info.plist` 的真实字段包括：显示名/bundle 名 `NaxUI`、identifier
`dev.naxui.desktop`、版本来自 `package.toml`、最低系统版本 `13.0`、
`NSHighResolutionCapable=true`、分类
`public.app-category.developer-tools` 和可执行文件 `naxui-native`。

### 签名与公证

- 默认：如果 `NAXUI_MACOS_SIGNING_IDENTITY` 未设置且
  `NAXUI_REQUIRE_SIGNING` 不是 1，脚本对可执行文件和整个 bundle 执行
  `codesign --options runtime --sign -`，然后 `codesign --verify --strict`。
  `BUILD_INFO`/外部 manifest 记录 `ad-hoc (not notarized)`。ad-hoc 不是
  Developer ID，不是 Apple 公证。
- 设置 `NAXUI_MACOS_SIGNING_IDENTITY`：脚本用真实身份执行 hardened runtime +
  timestamp 签名，并检查输出中存在
  `Authority=Developer ID Application:`；否则失败，不会只因为“签名命令
  退出 0”就写成 Developer ID。
- 配置公证凭据时：先完成最终 app 签名，构造仅含 app 的 zip，执行
  `notarytool submit ... --wait`；只有 `status: Accepted` 才继续。随后
  `stapler staple`/`validate` 应用到 `.app` bundle。外部 BUILD_INFO 记录
  notarization submission 和 stapling 的真实结果。
- DMG 容器不做“已公证/已 staple”声明。脚本在 app 已签名/公证后创建 DMG，
  但 DMG 本身不单独提交 Apple 公证，也不单独 staple；外部 manifest 明确
  记录 `dmg_notarization` 和 `dmg_stapling`。
- `NAXUI_REQUIRE_SIGNING=1` 时，必须有 Developer ID 身份和公证凭据；任一缺失
  都 fail-closed，且 trap 删除 app、DMG、checksum 和外部 BUILD_INFO。

ad-hoc 或未签名 bundle 的 `BUILD_INFO` 可能把公证状态写成
`deferred to external packaging manifest`，因为签名状态必须在写入
`BUILD_INFO` 后重新 seal；外部 `dist/naxui-<version>-macos-arm64.BUILD_INFO`
才是最终状态。测试会用最终外部 manifest 核对，不把它误读成已公证。

### DMG

脚本创建确定性卷名（默认 `NaxUI <version>`）、`Applications -> /Applications`
symlink 和 UDZO DMG，然后：

1. `hdiutil verify` 校验 DMG；
2. 以只读方式挂载到临时目录；
3. 检查 `NaxUI.app`、可执行文件和 Applications symlink；
4. 在挂载的 app 上再次执行 `codesign --verify --strict`；
5. 写入 `.dmg.sha256` 并立即校验。

测试命令：

```bash
./scripts/test-macos-app-bundle.sh
```

该测试在 Darwin arm64 构建 ad-hoc app/DMG，挂载并检查卷名、symlink 和
codesign；随后覆盖“缺少 Developer ID”和“缺少公证凭据”的 fail-closed 路径，
并确认不残留 DMG/app。当前构建 Mac 没有 Developer ID 身份，因此本机成功
路径只能是 ad-hoc。

## 5. Linux deb 与 rpm

```bash
./scripts/package-linux-packages.sh
```

版本取自 `package.toml`，包名为 `naxui`，架构取自宿主（当前仅支持 Linux
x86_64；deb 使用 `dpkg --print-architecture`，rpm 使用 `rpm --eval '%{_arch}'`）。
两个包都安装：

```text
/opt/naxui/naxui-native
/usr/bin/naxui -> /opt/naxui/naxui-native
/usr/share/applications/naxui.desktop
/usr/share/icons/hicolor/512x512/apps/naxui.png
/usr/share/doc/naxui/{README.md,DESIGN.md,packaging.md,LICENSE,package.toml,BUILD_INFO,copyright}
```

`packaging/naxui.desktop` 指向 `/usr/bin/naxui`；图标来自仓库自己的
`packaging/naxui-icon.svg` 和生成的 PNG，不使用外部素材。deb 和 rpm 各自有
`.sha256`，并在生成后检查包名、版本、架构、文件清单、symlink 和嵌入二进制
的 SHA-256。

CI 安装验证：

```bash
./scripts/test-linux-packages.sh
```

该脚本在 Ubuntu 24.04 上分别安装 deb 和 rpm，检查 `/usr/bin/naxui` 解析路径、
安装后的 `package.toml` 版本，运行 `tests/smoke/native_smoke.sh`（Xvfb，
resize/expose 非空 framebuffer），然后卸载并确认没有残留。rpm 在 Ubuntu 上
使用 `rpm --initdb` 初始化 host RPM 数据库，并用 `--nodeps` 安装，因为
release 检查的是包内容和运行时 smoke，不是 Fedora/SUSE 的真实依赖求解。

## 6. Windows NSIS 安装器

```powershell
pwsh -NoProfile -File scripts/package-windows-installer.ps1
```

脚本复用现有 `package-native.ps1` 生成的 zip 载荷，因此安装器内的
`naxui-native.exe` 和 `BUILD_INFO` 与 zip 完全同源；安装器自身在
`NAXUI_WINDOWS_SIGNING_CERT` 配置时使用同一 signtool/RFC 3161 路径签名，
否则在 `.INFO` 中写 `unsigned` 或 `skipped`，不会把它标成可信发布者。

NSIS 产物是 per-user（`RequestExecutionLevel user`）安装器：

- 默认目录 `$LOCALAPPDATA\Programs\NaxUI`，支持 `/S` 静默安装和
  `/D=<directory>` 覆盖目录；
- 安装 `naxui-native.exe`、`BUILD_INFO` 和 `docs/` 下的 README、DESIGN、
  package.toml、LICENSE；
- 创建 Start menu 的 NaxUI 和 Uninstall NaxUI 快捷方式；
- 写入 HKCU uninstall 注册表项，提供 `Uninstall.exe` 和静默卸载；
- 输出 `naxui-<version>-windows-x86_64-setup.exe`、`.sha256` 和 `.INFO`。

Windows CI 会：

1. `choco install nsis -y`;
2. 构建/校验安装器和 `.INFO`；
3. 静默安装到临时目录；
4. 校验安装后的二进制 SHA-256、`BUILD_INFO`/`package.toml` 版本、文档、
   Start menu 快捷方式和 uninstall 注册表项；
5. 运行现有 `tests/smoke/native_smoke.ps1` 的无桌面快照；
6. 静默卸载并确认二进制、快捷方式和注册表项被删除。

hosted Windows runner 是 service session；这条测试证明安装器布局、静默路径、
版本和 headless native smoke，不证明交互式 D3D11/UIA/IME 窗口。

## 7. 更新清单与运行时更新器

更新清单本身仍是发布清单：它描述一个已存在的归档，供发布系统、验证器和
运行时更新器读取。`scripts/naxui-update.sh` 已经消费该清单实现 POSIX
运行时 `check`/`stage`/`apply`/`rollback`/`status`，但不是 delta、后台轮询
或自动重启系统；完整命令和两阶段语义见 [`updater.md`](updater.md)。

schema 位于 [`docs/update-manifest.schema.json`](update-manifest.schema.json)，
核心字段为：

```json
{
  "schemaVersion": 1,
  "version": "0.2.6",
  "artifacts": [
    {
      "platform": "macos",
      "arch": "arm64",
      "kind": "dmg",
      "archive": {
        "path": "naxui-0.2.6-macos-arm64.dmg",
        "url": "https://example.invalid/naxui-0.2.6-macos-arm64.dmg"
      },
      "size": 123456,
      "sha256": "<64 hex>"
    }
  ],
  "signature": {
    "algorithm": "ed25519",
    "keyId": "release-2026",
    "value": "<base64 Ed25519 signature>"
  }
}
```

`archive.path` 或 `archive.url` 至少需要一个；发布验证器允许 `signature`
可省略，但运行时更新器始终要求签名。签名覆盖删除 `signature` 后的 canonical
JSON（`jq -cS`，稳定键序）。

生成与验证：

```bash
./scripts/make-update-manifest.sh \
  --file dist/naxui-0.2.6-macos-arm64.dmg \
  --platform macos --arch arm64 --kind dmg \
  --path naxui-0.2.6-macos-arm64.dmg \
  --out dist/update-naxui-0.2.6-macos-arm64.dmg.json

./scripts/verify-update-manifest.sh \
  --manifest dist/update-naxui-0.2.6-macos-arm64.dmg.json \
  --file dist/naxui-0.2.6-macos-arm64.dmg \
  --platform macos --arch arm64 --kind dmg
```

签名测试用临时 key（绝不提交私钥）：

```bash
key="$(mktemp)"
pub="$(mktemp)"
openssl genpkey -algorithm ED25519 -out "$key"
openssl pkey -in "$key" -pubout -out "$pub"
./scripts/make-update-manifest.sh \
  --file dist/naxui-0.2.6-macos-arm64.dmg \
  --platform macos --arch arm64 --kind dmg \
  --path naxui-0.2.6-macos-arm64.dmg \
  --key "$key" --key-id local-test \
  --out dist/update-signed.json
./scripts/verify-update-manifest.sh \
  --manifest dist/update-signed.json \
  --file dist/naxui-0.2.6-macos-arm64.dmg \
  --platform macos --arch arm64 --kind dmg \
  --public-key "$pub" --require-signature
rm -f "$key" "$pub" dist/update-signed.json
```

`./scripts/test-update-manifest.sh` 覆盖：签名成功、大小 tamper、同大小
SHA-256 tamper、错误 platform/arch、unsigned 但 `--require-signature`、
缺 public key、无效签名和缺 key id。验证器 fail-closed 的行为包括：

- manifest/归档不存在、schema 不匹配、错误 platform/arch、kind 不匹配；
- `archive.path` basename 与本地文件不一致、size 或 SHA-256 不匹配；
- `--require-signature` 但无签名/public key，或签名对象不完整/不是 Ed25519；
- 签名 base64 解码失败或 Ed25519 验证失败。

运行时更新器额外的 fail-closed 规则、keyring 多 key 选择、稳定 semver
（拒绝 pre-release/build metadata 和降级）、HTTPS 证书校验/超时/重定向/
大小限制、tar.gz 路径/traversal/symlink/hardlink 检查、staging、apply
backup/rollback 和 Windows blocker 见 [`updater.md`](updater.md)。本轮没有
实现：公钥分发/信任根、key 轮换/吊销、delta 补丁、后台调度、自动重启或
Windows updater。

## 8. 本地测试与 CI

本机 macOS arm64 可运行：

```bash
./scripts/test-native-signing.sh
./scripts/test-macos-app-bundle.sh
./scripts/test-update-manifest.sh
./tests/updater/test-naxui-update.sh
bash -n scripts/package-macos-app.sh \
  scripts/package-linux-packages.sh \
  scripts/make-update-manifest.sh \
  scripts/verify-update-manifest.sh \
  scripts/naxui-update.sh \
  tests/updater/test-naxui-update.sh
```

Linux 和 Windows 的安装器测试需要在对应 CI runner 执行：

```bash
./scripts/test-linux-packages.sh          # Linux x86_64
pwsh -NoProfile -File scripts/test-windows-installer.ps1  # Windows
```

普通 PR 的四个 workflow：

| Workflow | 新增覆盖 |
| --- | --- |
| `linux.yml` | 构建 deb/rpm，校验包内容/checksum，安装 deb/rpm 并在 Xvfb 下运行 native smoke；运行与 macOS 相同的 POSIX updater shell 测试并上传 `test-results/updater/`。 |
| `macos.yml` | ad-hoc app/DMG 构建、挂载、Applications symlink、卷名、strict codesign；缺少身份/公证凭据 fail-closed；运行 POSIX updater 测试并上传 `test-results/updater/`。 |
| `windows.yml` | NSIS 构建、静默安装到临时目录、版本/hash/文档/快捷方式检查、native smoke、静默卸载。 |
| `web.yml` | 原有 browser-e2e，不受 packaging 改动影响。 |

普通 PR 没有签名 secrets：Linux 包 unsigned，macOS app 只能 ad-hoc，Windows
安装器 unsigned/skipped。签名只在显式配置 credentials 后执行，CI 不会把
ad-hoc 或 unsigned 写成 Developer ID/公证。

## 9. Release workflow

`.github/workflows/release.yml` 只由 `workflow_dispatch` 或 `v*` tag
触发，不会在普通 PR 自动运行。三个平台 job 继续构建并校验原有
tar.gz/zip；新增步骤构建并上传 DMG、deb/rpm、NSIS 安装器和外部
BUILD_INFO/INFO。`verify` job 下载全部 artifacts，重新校验 checksum、原有
native 归档、deb/rpm 元数据、DMG trailer、app 布局和 PE 安装器，然后生成
并验证每类产物的更新清单，最后上传 `update-manifests` artifact。推
`v*` tag 时，校验通过后同一 job 使用 `gh release` 创建或更新 GitHub
Release 并上传全部产物；`workflow_dispatch` 只上传 Actions artifacts。

release 签名 secrets：

| 用途 | Secrets |
| --- | --- |
| macOS 证书 | `NAXUI_MACOS_SIGNING_CERT_P12_BASE64`、`NAXUI_MACOS_SIGNING_CERT_PASSWORD`，可选 `NAXUI_MACOS_SIGNING_IDENTITY`（缺省时从临时 keychain 派生 Developer ID 身份）。 |
| macOS 公证 | `NAXUI_MACOS_NOTARY_APPLE_ID`、`NAXUI_MACOS_NOTARY_TEAM_ID`、`NAXUI_MACOS_NOTARY_PASSWORD`。 |
| Windows 安装器/zip | `NAXUI_WINDOWS_SIGNING_CERT_PFX_BASE64`、`NAXUI_WINDOWS_SIGNING_CERT_PASSWORD`。 |
| 更新清单（可选） | `NAXUI_UPDATE_ED25519_PRIVATE_KEY_BASE64`（PEM/base64）、`NAXUI_UPDATE_ED25519_KEY_ID`。 |

仓库变量：

- `NAXUI_REQUIRE_SIGNING=1`：原有 native 归档和 macOS app 必须满足 Developer
  ID/公证；Linux 没有 native code signing，因此直接失败。Windows 必须有
  cert/signtool/timestamp；安装器也必须签名。
- `NAXUI_REQUIRE_UPDATE_SIGNING=1`：release 汇总必须生成 Ed25519 签名清单；
  缺少更新 key secret 时 fail-closed。该变量和 native 签名要求相互独立。

macOS 无证书/公证 secrets 时使用 ad-hoc；Windows 无证书时记录
unsigned/skipped。任何一组 secrets 只配置一部分都会在配置步骤失败，不会
静默降级。私钥只出现在 `$RUNNER_TEMP`，release 上传的只有公钥和清单。

## 10. 诚实限制与已知阻塞

- 当前构建 Mac 没有 Developer ID 身份；本机 macOS 成功路径只能是 ad-hoc。
  本机不能声称 Developer ID 或 Apple 公证，只有 release 配置真实 secrets
  后才会记录这些状态。
- DMG 只包含已签名/已公证（若配置）的 app；DMG 容器本身不单独公证或 staple。
- Linux deb/rpm 不做 native code signing；SHA-256 是完整性校验，不是发布者
  身份。deb/rpm 在 Ubuntu CI 构建/安装验证，未在真实 Fedora/SUSE 主机做
  依赖求解和桌面安装验证。
- Windows 交付 NSIS per-user 安装器，不是 MSI/MSIX；默认 unsigned。CI 的
  service session 只验证静默安装和 headless native smoke，不证明交互式
  D3D11/UIA/IME 窗口。
- POSIX 运行时 updater 已实现显式 check/stage/apply/rollback/status，但
  没有 Windows updater、delta、后台调度、自动重启、撤销列表或公钥分发。
  没有 AppImage、Linux arm64、Windows arm64 或 macOS universal 产物。
- 所有构建仍是各平台原生构建；Windows 打包必须在 Windows 主机/CI 上执行。
- pinned Nax 编译链目前不保证二进制字节级可复现；同一源码/工具链重复构建
  的 `naxui-native` 可能不同。每次产物仍应使用同目录 `.sha256` 校验对应
  文件，不能把不同构建的 checksum 当成同一二进制。
