# Web 增量 DOM patch 验证（2026-12-12）

基线：`main` / `51cc266`，只修改 `web/html/html.n` 与
`tests/web/e2e/web.spec.js`。测试二进制从 HEAD 临时快照构建，未包含工作区
其他未提交改动。

## 改动

- `render_root` 给动态 `<style>` 加 `data-naxui-dynamic="1"`，响应更新时原地
  复用并清理重复样式标签。
- `send()` 不再执行 `root.outerHTML = responseHtml`。新增
  `applyRenderedHtml()`：结构兼容时按节点原地同步文本、属性、表单状态，并保留
  hover/rating/toast 的运行时绑定；结构不兼容时回退整树替换。
- patch 成功时保留真实滚动位置；只有服务端显式下发 `data-scroll-y/x` 时才设置
  滚动偏移，避免异步响应把触摸惯性滚动回退到旧快照。
- `window.__naxuiPatchStats` 暴露 `patched/fallback/lastMode`，E2E 用它断言是否
  真正走了原地更新。

## 验证命令

```bash
NAXUI_WEB_BIN_DIR=/tmp/naxui-dompatch-bins.vywVWL \
  npx playwright test tests/web/e2e/web.spec.js --project=chromium --reporter=list

NAXUI_WEB_BIN_DIR=/tmp/naxui-dompatch-bins.vywVWL \
  npx playwright test tests/web/e2e/web.spec.js --project=firefox --reporter=list

# WebKit 需要本机解包的 libevent 运行库；其余依赖由 Playwright 自带。
LD_LIBRARY_PATH=/tmp/libevent-local/root/usr/lib/x86_64-linux-gnu \
NAXUI_WEB_BIN_DIR=/tmp/naxui-dompatch-bins.vywVWL \
  npx playwright test tests/web/e2e/web.spec.js --project=webkit --reporter=list

cd /tmp/naxui-dompatch-src.sdcvrj
NAX_ROOT=/home/chuang/Code/NaxUI/.toolchain/nax-src \
  bash scripts/test-nax.sh tests/tests.n
```

## 结果

| 目标 | 结果 | 证据 |
|---|---|---|
| Chromium | **17/17 passed** | `chromium.log` |
| Firefox | **16 passed / 1 skipped / 0 failed** | `firefox.log` |
| WebKit | **16 passed / 1 skipped / 0 failed** | `webkit.log` |
| Nax `tests/tests.n` | **43/43 passed**（HEAD 快照 + 本次两文件，不含文本测量缓存改动） | 命令输出 |

合计 49 passed / 2 skipped / 0 failed。两个 skip 都是仅 Chromium 执行的
safe-area override 用例。

## 全量 Web 回归

在同一个 HEAD 快照上构建 17 个 Web fixture 后，运行仓库全部 Playwright spec：

| 目标 | 结果 | 证据 |
|---|---|---|
| Chromium | **78/78 passed** | `full-chromium-firefox.log` |
| Firefox | **77 passed / 1 skipped / 0 failed** | `full-chromium-firefox.log` |
| WebKit | **77 passed / 1 skipped / 0 failed** | `full-webkit.log` |

全量合计 **232 passed / 2 skipped / 0 failed**。两个 skip 都是仅 Chromium
执行的 mobile safe-area override 用例。

2026-12-12 在本轮最终组合树（文本测量缓存 + 增量 DOM patch + alignment 断言
修正）上又以单次三引擎调用复跑同一命令，结果一致：**234 例 / 232 passed /
2 skipped / 0 failed**（Chromium 78/78、Firefox 77+1、WebKit 77+1），原始日志
为 `full-all-engines-combined.log`。

复现命令：

```bash
cd /tmp/naxui-dompatch-src.sdcvrj
NAX_ROOT=/home/chuang/Code/NaxUI/.toolchain/nax-src \
NAXUI_WEB_BIN_DIR=/tmp/naxui-dompatch-full-bins \
  bash scripts/test-web-e2e.sh --project=chromium --project=firefox

NAX_ROOT=/home/chuang/Code/NaxUI/.toolchain/nax-src \
NAXUI_WEB_BIN_DIR=/tmp/naxui-dompatch-full-bins \
NAXUI_WEB_E2E_SKIP_BUILD=1 \
LD_LIBRARY_PATH=/tmp/libevent-local/root/usr/lib/x86_64-linux-gnu \
  bash scripts/test-web-e2e.sh --project=webkit
```

新增的三个断言用例：

- `render updates patch compatible trees without replacing the root`
- `render updates fall back on shape changes without style accumulation`
- `render updates preserve uncontrolled scroll positions`

## 边界

- WebKit 首次启动缺少系统 `libevent-2.1.so.7`；本机从 Ubuntu 包解出该运行库并
  通过 `LD_LIBRARY_PATH` 注入后重跑。失败现场保留在
  `webkit-before-local-deps.log`，用于区分环境问题与页面逻辑问题。
- 本轮的形状变化仍回退 `outerHTML`。同日后续的 keyed diff 已让带稳定
  `data-key` 的直接子节点在重排/插入/删除时复用原 DOM 节点，证据见
  [`../web-keyed-diff-20261212/`](../web-keyed-diff-20261212/README.md)；
  无 key、重复 key 或单侧完全无 key 的结构变化仍会回退。
