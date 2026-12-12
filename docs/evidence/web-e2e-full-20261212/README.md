# NaxUI Web 全量三引擎 E2E（2026-12-12）

本目录记录 `main` 工作区在 `51cc266` 上的全量 Web 回归。它验证的是实际启动
17 个 Nax Web 服务器并由 Playwright 浏览器操作的路径，不是共享 core 测试或
静态 HTML 检查。

## 结果

```text
2 skipped
223 passed (8.0m)
```

- 用例总数：225
- 通过：223
- 跳过：2（仅 Chromium 执行的 mobile safe-area 用例在 Firefox/WebKit 跳过）
- 失败：0
- Chromium：75/75
- Firefox：74/75，另 1 个按引擎跳过
- WebKit：74/75，另 1 个按引擎跳过
- 新增 `tests/web/e2e/events.spec.js`：Chromium、Firefox、WebKit 均通过

## 环境

- 仓库：`/home/chuang/Code/NaxUI`
- HEAD：`51cc266a3aef78d3c4105c3e1038e9b5d390c14b`
- pinned Nax：`weekly.2026.50`，`nax v0.7.4 - release build 2026-12-12`
- Node：`v26.13.0`
- Playwright：`1.65.2`
- Ubuntu 24.04 x86_64；WebKit 使用本机已有的
  `/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu` 运行库。

## 复现命令

```bash
cd /home/chuang/Code/NaxUI
export LD_LIBRARY_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu:/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
export GST_PLUGIN_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
export NAXUI_WEB_BUILD_POOL=4
export NAXUI_WEB_BIN_DIR=/tmp/naxui-web-e2e-current
./scripts/test-web-e2e.sh
```

构建阶段耗时 683 秒，Playwright 阶段 8.0 分钟。`full.log` 是当时完整的
stdout/stderr；进程退出状态为 0。脚本没有自己打印 `runner_exit` 字段，
因此以进程退出码和 Playwright 汇总为准，不能把日志中缺失的字段当成失败。

## 覆盖与限制

- 覆盖认证/CSRF、表单控件、键盘与触控、overlay/popover/toast、tooltip、
  Markdown 安全子集、SVG、rich editor、emoji、RTL/transform、布局原语、
  滚动、移动视口和 PWA。
- Playwright WebKit 是 WebKit 引擎验证，不等同真实 Safari；真实 Safari
  仍未验证。
- 这次运行使用本机 WebKit 依赖目录，CI 的标准安装路径由
  `.github/workflows/web.yml` 提供。
- 截图只保留新增事件传播用例的引擎截图；其余截图在
  `test-results/screenshots/`，属于运行产物，不作为本证据目录的稳定输入。
