# Native 打包、校验与签名

本文说明 NaxUI native 二进制的交付格式。当前支持 Linux x86_64、macOS arm64
和 Windows x86_64；每种产物都带版本、平台、后端和实际签名状态，不把
“可签名”写成“已签名”。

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
  `./scripts/bootstrap-nax.sh`；只支持 arm64。
- Windows：MSYS2 UCRT64、Zig 0.14.1、Windows SDK 的 `Gdi32.Lib`，并运行
  `pwsh -File scripts/bootstrap-nax.ps1`。

完整 bring-up 环境分别见 [`linux-bringup.md`](linux-bringup.md)、
[`macos-bringup.md`](macos-bringup.md) 和
[`windows-bringup.md`](windows-bringup.md)。

## 3. 归档布局

三个平台的归档都包含一个同名的顶层目录：

```text
naxui-native-<version>-<platform>/
  naxui-native              # Windows 为 naxui-native.exe
  README.md
  DESIGN.md
  package.toml
  BUILD_INFO
```

`BUILD_INFO` 是纯文本键值文件：

```text
format: 1
version: 0.2.6
platform: macos-arm64
backend: macos-cocoa-metal-coregraphics
binary: naxui-native
signing: skipped (NAXUI_MACOS_SIGNING_IDENTITY not configured)
```

`backend` 与二进制内的后端标记一致：Linux 是 `linux-gtk3`，macOS 是
`macos-cocoa-metal-coregraphics`，Windows 是 `windows-win32-gdi`。`signing` 只有
在以 `signed` 开头时才表示签名命令和校验都成功；`skipped` 表示没有配置签名，
`not-applicable` 只用于 Linux。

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

仓库内的 `scripts/verify-native-artifact.sh` 会同时校验 checksum、归档布局、
`BUILD_INFO` 字段、文件名和二进制后端标记：

```bash
./scripts/verify-native-artifact.sh dist/naxui-native-0.2.6-macos-arm64.tar.gz
```

## 5. 签名开关

通用变量：

- `NAXUI_REQUIRE_SIGNING=1`：要求签名；平台没有可用签名身份/工具时打包失败。
  Linux 没有 native code signing，因此在 Linux 上设置它会直接失败。

macOS：

- `NAXUI_MACOS_SIGNING_IDENTITY`：`codesign --sign` 使用的身份，例如
  `Developer ID Application: Example (TEAMID)`。
- `NAXUI_MACOS_CODESIGN`：可选，指定 `codesign` 可执行文件；默认从 `PATH` 查找。

设置身份后，脚本执行 `codesign --force --sign`，再用
`codesign --verify --strict` 验证；任一步失败都不会产出归档。成功时
`BUILD_INFO` 记录 `signed (...)`，同时明确 `notarization not performed`。
未设置身份且未要求签名时记录
`skipped (NAXUI_MACOS_SIGNING_IDENTITY not configured)`。

Windows：

- `NAXUI_WINDOWS_SIGNING_CERT`：`.pfx` 证书路径；设置后才会尝试签名。
- `NAXUI_WINDOWS_SIGNING_PASSWORD`：可选证书密码。
- `NAXUI_WINDOWS_SIGNTOOL`：可选，指定 `signtool.exe`；否则从 `PATH` 或
  Windows Kits 目录查找。
- `NAXUI_WINDOWS_SIGNING_TIMESTAMP_URL`：可选 RFC 3161 时间戳服务；
  设置时使用 `/tr <url> /td SHA256`，不设置则记录 `no timestamp`。

脚本执行 `signtool sign /fd SHA256`，再执行 `signtool verify /pa /v`。签名
或验证失败时打包失败。未设置证书且未要求签名时记录
`skipped (NAXUI_WINDOWS_SIGNING_CERT not configured)`。Windows 脚本不会把
只有证书路径但缺少 `signtool` 的情况降级成 `skipped`。

示例（macOS 本机）：

```bash
NAXUI_REQUIRE_SIGNING=1 \
NAXUI_MACOS_SIGNING_IDENTITY="Developer ID Application: Example (TEAMID)" \
./scripts/package-native.sh
```

示例（Windows PowerShell）：

```powershell
$env:NAXUI_REQUIRE_SIGNING = '1'
$env:NAXUI_WINDOWS_SIGNING_CERT = 'C:\certs\naxui.pfx'
$env:NAXUI_WINDOWS_SIGNING_PASSWORD = $env:CERT_PASSWORD
pwsh -NoProfile -File scripts/package-native.ps1
```

## 6. Release workflow

`.github/workflows/release.yml` 支持 `workflow_dispatch` 和 `v*` tag。它分别在
Ubuntu、macOS 和 Windows runner 上构建并打包三个平台，逐个校验归档和
SHA-256，再上传为 GitHub Actions artifacts；最终 `verify` job 会重新下载三份
产物并再次校验。工作流不创建 GitHub Release，也不包含证书导入或公证步骤。

CI 默认没有签名证书，因此三个 job 的 `BUILD_INFO` 都应为 `signing: skipped`。
如果 runner 上显式配置了对应签名变量，脚本会真实签名并在 `BUILD_INFO` 记录
`signed`；否则不会声称 CI 产物已签名。

## 7. 诚实限制

- macOS 交付的是 raw binary + tar.gz；配置身份时才会 `codesign`，未配置时
  `BUILD_INFO` 明确记录 `skipped`。它不是 `.app` bundle、DMG 或 notarized
  distribution，也没有 Hardened Runtime entitlements、公证或 Stapling。
- Windows 交付的是 zip，不是 MSI/MSIX 安装器；未设置时间戳时签名没有可信
  时间戳，代码签名证书有效期之外的行为由验证方承担。
- Linux 不做 native code signing；checksum 只证明归档完整性，不证明发布者身份。
- 没有安装器、自动更新、增量更新或通用 Linux 包格式（deb/rpm/AppImage）。
- 所有构建仍是各平台原生构建：macOS 只支持 arm64，Linux 和 Windows 只支持
  x86_64；Windows 打包必须在 Windows 主机或 Windows CI 上执行。
- 脚本会规范化归档布局和元数据，但 pinned Nax 编译链目前不保证二进制字节级
  可复现；同一源码和工具链重复构建的 `naxui-native` 可能不同（已观察到
  Mach-O `LC_UUID` 和二进制哈希变化）。每次产物仍应使用同目录的 `.sha256`
  校验对应归档，不能把不同构建的 checksum 当成同一二进制。
