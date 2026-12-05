# Native 打包、校验与签名

本文说明 NaxUI native 二进制的交付格式。当前支持 Linux x86_64、macOS arm64
和 Windows x86_64；每种产物都带版本、平台、后端和实际签名状态，不把
“可签名”、ad-hoc 签名或仅签名的二进制写成 Developer ID/公证产物。

## 1. 产物矩阵

| 主机 | 命令 | 归档 | 校验文件 |
| --- | --- | --- | --- |
| Linux x86_64 | `./scripts/package-native.sh` | `dist/naxui-native-<version>-linux-x86_64.tar.gz` | `<archive>.sha256` |
| macOS arm64 | `./scripts/package-native.sh` | `dist/naxui-native-<version>-macos-arm64.tar.gz` | `<archive>.sha256` |
| Windows x86_64 | `pwsh -NoProfile -File scripts/package-native.ps1` | `dist/naxui-native-<version>-windows-x86_64.zip` | `<archive>.sha256` |

Linux/macOS 脚本按宿主选择已有的 native 构建脚本；Windows 脚本调用
`scripts/build-native.ps1`。`NAXUI_PLATFORM` 可用于防止误标平台；值与宿主
不符时打包直接失败。版本从 `package.toml` 读取。

## 2. 构建前置条件

- Linux：沿用 [`linux-bringup.md`](linux-bringup.md) 的 pinned Nax、GTK3/X11/
  Cairo/EGL/Pango 运行库和编译器。
- macOS：Xcode command-line tools、Homebrew `cmake`/`libuv`，并运行
  `./scripts/bootstrap-nax.sh`；只支持 arm64。签名额外使用系统 `codesign`，
  公证使用 `xcrun notarytool`。
- Windows：MSYS2 UCRT64、Zig 0.14.1、Windows SDK 的 `Gdi32.Lib`，并运行
  `pwsh -File scripts/bootstrap-nax.ps1`；签名需要 Windows SDK 的
  `signtool.exe`。

完整 bring-up 环境分别见 [`linux-bringup.md`](linux-bringup.md)、
[`macos-bringup.md`](macos-bringup.md) 和
[`windows-bringup.md`](windows-bringup.md)。

## 3. 归档布局与 BUILD_INFO

三个平台的归档都包含一个同名的顶层目录：

```text
naxui-native-<version>-<platform>/
  naxui-native              # Windows 为 naxui-native.exe
  README.md
  DESIGN.md
  package.toml
  BUILD_INFO
```

`BUILD_INFO` 是纯文本键值文件。macOS 未配置 Developer ID 时默认生成 ad-hoc
签名，因此典型内容为：

```text
format: 1
version: 0.2.6
platform: macos-arm64
backend: macos-cocoa-metal-coregraphics
binary: naxui-native
signing: ad-hoc (not notarized)
```

`backend` 与二进制内的后端标记一致：Linux 是 `linux-gtk3`，macOS 是
`macos-cocoa-metal-coregraphics`，Windows 是 `windows-win32-gdi`。`signing`
的可能值只有以下几类：

| `signing` 前缀 | 含义 |
| --- | --- |
| `ad-hoc (not notarized)` | `codesign --options runtime --sign -` 和严格校验通过；没有 Developer ID 身份，也没有公证。 |
| `Developer ID signed (...)` | Developer ID `codesign --options runtime` 和严格校验通过；括号内说明公证是否执行、是否被 Apple 接受，以及 raw binary 无法 staple。 |
| `signed (signtool verify passed; RFC3161 timestamped via ...)` | Windows `signtool` 签名、RFC 3161 时间戳和 `signtool verify` 都通过。 |
| `skipped (...)` | 没有配置签名材料，且没有要求签名；括号内记录原因。 |
| `not-applicable (...)` | 仅 Linux 使用；Linux 不做 native code signing。 |

`verify-native-artifact.sh` 会拒绝不符合平台语义的签名声明。例如 Linux
产物不能声称已签名，Windows 产物不能在未签名时写 `signed`。

## 4. 校验命令

校验文件使用通用的 `<sha256>  <filename>` 格式。Linux：

```bash
cd dist
sha256sum -c naxui-native-0.2.6-linux-x86_64.tar.gz.sha256
```

macOS 可以用系统自带的 `shasum`：

```bash
cd dist
shasum -a 256 -c naxui-native-0.2.6-macos-arm64.tar.gz.sha256
```

Windows PowerShell：

```powershell
$archive = 'dist\naxui-native-0.2.6-windows-x86_64.zip'
$expected = ((Get-Content "$archive.sha256" -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $expected) { throw "checksum mismatch" }
```

仓库内的 `scripts/verify-native-artifact.sh` 会校验 checksum、归档布局、
`BUILD_INFO` 字段、文件名、二进制后端标记和平台签名语义。在 Darwin 上，
它还会解压 macOS 二进制并执行 `codesign --verify --strict`，再核对
`Signature=adhoc`/`Developer ID Application` 与 hardened runtime 标记：

```bash
./scripts/verify-native-artifact.sh dist/naxui-native-0.2.6-macos-arm64.tar.gz
```

Linux 主机无法执行 Apple `codesign`，所以 release 的 Linux 汇总校验只检查
归档契约；macOS 上传前的 job 会在 Darwin 上执行完整签名校验。

## 5. 签名开关

### 通用开关

- `NAXUI_REQUIRE_SIGNING=1`：要求该平台满足发布级签名条件；缺失身份、工具或
  公证凭据时打包失败，不产出归档。macOS 还要求公证凭据；Windows 要求证书、
  `signtool` 和可用的时间戳服务。Linux 没有 native code signing，因此直接失败。
- `NAXUI_PACKAGE_SKIP_BUILD=1`：复用已有构建产物，供签名/打包自测使用；不会
  跳过签名或校验。

### macOS：默认 ad-hoc

未设置 `NAXUI_MACOS_SIGNING_IDENTITY` 且未要求发布级签名时，脚本执行：

```bash
codesign --force --options runtime --sign - <binary>
codesign --verify --strict --verbose=2 <binary>
```

`BUILD_INFO` 记录 `signing: ad-hoc (not notarized)`。ad-hoc 签名保证二进制
携带 hardened runtime 的签名结构，但它不是 Developer ID 签名，也不能通过
Gatekeeper 的发布者身份验证。设置 `NAXUI_MACOS_ADHOC=0` 可显式关闭 ad-hoc
路径，此时未配置身份的打包记录 `skipped`。

### macOS：Developer ID 与公证

- `NAXUI_MACOS_SIGNING_IDENTITY`：钥匙串中的
  `Developer ID Application: ...` 身份。脚本使用
  `codesign --force --sign <identity> --options runtime --timestamp`，随后
  `codesign --verify --strict`，并检查签名的
  `Authority=Developer ID Application:`。自签或其他身份不会被打成
  Developer ID。
- `NAXUI_MACOS_CODESIGN`：可选，覆盖 `codesign` 可执行文件。
- `NAXUI_MACOS_NOTARYTOOL`：可选，覆盖 `notarytool` 命令；默认依次查找
  `notarytool` 和 `xcrun notarytool`。

公证凭据三选一：

| 模式 | 变量 |
| --- | --- |
| Keychain profile | `NAXUI_MACOS_NOTARY_PROFILE`，可选 `NAXUI_MACOS_NOTARY_KEYCHAIN` 指定 keychain 路径。 |
| App Store Connect API key | `NAXUI_MACOS_NOTARY_KEY_PATH`、`NAXUI_MACOS_NOTARY_KEY_ID`，Team key 另需 `NAXUI_MACOS_NOTARY_ISSUER_ID`。 |
| Apple ID | `NAXUI_MACOS_NOTARY_APPLE_ID`、`NAXUI_MACOS_NOTARY_TEAM_ID`、`NAXUI_MACOS_NOTARY_PASSWORD`（app-specific password）。 |

签名后脚本在临时目录构造仅含已签名二进制的 zip，执行
`xcrun notarytool submit <zip> --wait`；只有输出 `status: Accepted` 才继续
生成最终 tar.gz。`BUILD_INFO` 会记录
`Developer ID signed (... notarization Accepted ... not stapled)`。

raw binary + tar.gz 不是 `.app`/`.dmg`/`.pkg`，`stapler` 无法给它附加票据；
因此这里只表示 Apple notary service 接受了该二进制，不声称已 stapling。

以下情况 fail-closed，不产出归档：

- `NAXUI_REQUIRE_SIGNING=1` 但没有 Developer ID 身份；
- 配置了身份，但要求签名时没有公证凭据；
- 公证凭据不完整、混用多种模式，或 `notarytool` 不可用；
- `codesign`、`Authority` 检查、`codesign --verify --strict` 任一失败；
- notarytool 非零退出或最终状态不是 `Accepted`。

配置身份但显式不要求发布级签名、且没有公证凭据时，脚本仍会真实执行
Developer ID 签名并记录
`Developer ID signed (... notarization skipped ...)`，不会写成已公证。

示例（macOS 本机）：

```bash
NAXUI_REQUIRE_SIGNING=1 \
NAXUI_MACOS_SIGNING_IDENTITY="Developer ID Application: Example (TEAMID)" \
NAXUI_MACOS_NOTARY_PROFILE="naxui-notary" \
./scripts/package-native.sh
```

### Windows：signtool

- `NAXUI_WINDOWS_SIGNING_CERT`：`.pfx` 证书路径；设置后才会尝试签名。
- `NAXUI_WINDOWS_SIGNING_PASSWORD`：可选 `.pfx` 密码。
- `NAXUI_WINDOWS_SIGNTOOL`：可选，指定 `signtool.exe`；否则从 `PATH` 或
  Windows Kits 目录查找。
- `NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL`：RFC 3161 时间戳服务；未设置时默认
  `http://timestamp.digicert.com`。

设置证书后，脚本执行 `signtool sign /fd SHA256 /tr <url> /td SHA256`，再执行
`signtool verify /pa /v /tw`。签名或验证失败时不会生成 zip。未设置证书且
未要求签名时记录
`skipped (NAXUI_WINDOWS_SIGNING_CERT not configured)`；只有签名和时间戳校验
均成功才记录 `signed (... RFC3161 timestamped ...)`。只有证书路径但缺少
`signtool`、证书不存在或时间戳失败都会直接报错，不会降级成 `skipped`。

示例（Windows PowerShell）：

```powershell
$env:NAXUI_REQUIRE_SIGNING = '1'
$env:NAXUI_WINDOWS_SIGNING_CERT = 'C:\certs\naxui.pfx'
$env:NAXUI_WINDOWS_SIGNING_PASSWORD = $env:CERT_PASSWORD
$env:NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL = 'http://timestamp.digicert.com'
pwsh -NoProfile -File scripts/package-native.ps1
```

## 6. 签名与打包自测

macOS 本机自测会构建一次二进制，然后复用构建产物覆盖 ad-hoc 成功路径和
两个 fail-closed 路径：

```bash
./scripts/test-native-signing.sh
```

脚本验证归档 checksum、布局、`BUILD_INFO`、解压后二进制的
`codesign --verify --strict` 和 hardened runtime；同时确认
`NAXUI_REQUIRE_SIGNING=1` 缺少身份或缺少公证凭据时退出非零且没有 tar.gz/checksum。

Windows runner 自测会创建临时自签 code-signing 证书，并在 20 秒上限内尝试用
`certutil` 把公共证书写入 `LocalMachine\Root`。随后脚本用真实 `signtool` 路径
对二进制签名、加 RFC 3161 时间戳，并执行 `signtool verify /pa /v /tw`。若 Root
信任可用，测试继续校验 zip、SHA-256、`BUILD_INFO`、Authenticode `Valid` 和
时间戳；若 hosted runner 在非交互环境中无法建立 Root 信任（权限拒绝、信任
提示或被终止），脚本记录 `certutil` 的确切结果，验证直接签名的签名结构和
RFC 3161 时间戳，并确认 `package-native.ps1` 仍会 fail-closed、不产出 zip。
`windows-latest` CI 已实测机器级 Root 导入可用，完整自签打包路径通过；fallback
仍保留给受权限或非交互信任提示限制的 Windows 主机。

```powershell
pwsh -NoProfile -File scripts/build-native.ps1
pwsh -NoProfile -File scripts/test-windows-signing.ps1 -SkipBuild
```

自签证书只用于验证包装链路，不会被打成 Developer ID 或生产发布者身份；自签
但不受信任的签名不会被报告成可信的 `signed`。测试也不会把非交互 Root 信任
失败伪装成成功。
本机是 macOS，Windows 侧无法在本机执行：没有 `pwsh`，Homebrew `signtool`/
`certutil` 实际是 NSS 工具而非 Windows SDK，且本机不能生成 Windows PE
`native_counter.exe`。Windows 自测在 `windows-latest` CI 上运行。

## 7. Release workflow

`.github/workflows/release.yml` 支持 `workflow_dispatch` 和 `v*` tag。它分别在
Ubuntu、macOS 和 Windows runner 上构建并打包三个平台，逐个校验归档和
SHA-256，再上传为 GitHub Actions artifacts；最终 `verify` job 会重新下载三份
产物并再次校验。工作流不创建 GitHub Release。

仓库变量 `NAXUI_REQUIRE_SIGNING=1` 会让三个平台的打包强制满足发布级签名条件。
release workflow 会消费以下 secrets：

| 平台 | Secrets |
| --- | --- |
| macOS 证书 | `NAXUI_MACOS_SIGNING_CERT_P12_BASE64`、`NAXUI_MACOS_SIGNING_CERT_PASSWORD`，可选 `NAXUI_MACOS_SIGNING_IDENTITY`（缺省时从临时 keychain 派生 Developer ID 身份）。 |
| macOS 公证 | `NAXUI_MACOS_NOTARY_APPLE_ID`、`NAXUI_MACOS_NOTARY_TEAM_ID`、`NAXUI_MACOS_NOTARY_PASSWORD`。 |
| Windows | `NAXUI_WINDOWS_SIGNING_CERT_PFX_BASE64`、`NAXUI_WINDOWS_SIGNING_CERT_PASSWORD`。 |

两组 secrets（macOS 证书/公证、Windows 证书）全部存在时执行真实
Developer ID/公证或 signtool/时间戳签名。
macOS 无任何签名 secrets 时默认 ad-hoc；Windows 无证书时记录 `skipped`。
任何一组 secrets 只配置了一部分时 workflow 直接失败，不会静默降级。
CI 默认没有签名 secrets，因此 unsigned/ad-hoc 是允许的，除非
`NAXUI_REQUIRE_SIGNING=1`。

## 8. 诚实限制

- macOS 默认交付 ad-hoc 签名；它不是 Developer ID、不是 Apple 公证，也不
  证明发布者身份。
- 配置真实 Developer ID 和公证凭据后，`BUILD_INFO` 才会记录 Developer ID/
  notarization accepted；raw binary 无法 stapling，分发时 Gatekeeper 可能仍在
  在线检查票据。
- Windows 交付的是 zip，不是 MSI/MSIX 安装器；签名始终请求 RFC 3161
  时间戳，但验证方仍需检查证书信任链。
- Linux 不做 native code signing；checksum 只证明归档完整性，不证明发布者身份。
- 没有安装器、自动更新、增量更新或通用 Linux 包格式（deb/rpm/AppImage）。
- 所有构建仍是各平台原生构建：macOS 只支持 arm64，Linux 和 Windows 只支持
  x86_64；Windows 打包必须在 Windows 主机或 Windows CI 上执行。
- 脚本会规范化归档布局和元数据，但 pinned Nax 编译链目前不保证二进制字节级
  可复现；同一源码和工具链重复构建的 `naxui-native` 可能不同（已观察到
  Mach-O `LC_UUID` 和二进制哈希变化）。每次产物仍应使用同目录的 `.sha256`
  校验对应归档，不能把不同构建的 checksum 当成同一二进制。
