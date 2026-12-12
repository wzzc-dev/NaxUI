# Web keyed 增量 DOM diff 验证（2026-12-12）

基线：`main` / `51cc266` 加上前一轮未提交的文本测量缓存与增量 DOM
patch。本轮只修改 `web/html/html.n` 与 `tests/web/e2e/web.spec.js`，测试
二进制由当前工作树重新构建的 17 个 Web fixture 生成，未另开提交。

## 改动

- `data-key` 统一由 `data_attrs_base()` 输出，所有带 `.named()` 的节点
  都会序列化稳定 key，不再只覆盖通用容器分支。
- `patchChildren()` 在新旧直接子树都有 key 时进入 `patchKeyedChildren()`：
  按 key 复用原 DOM 节点，通过 `insertBefore()` 调整顺序，插入新 key 时
  `importNode()`，删除只移除消失的 key；重复 key、单侧完全无 key 或无法
  安全配对时仍回退 `outerHTML`。
- 未 key 的兄弟节点继续按位置配对；有 key 与无 key 子节点混排时，无 key
  序列必须保持数量与节点类型一致，否则 fail-closed 回退。
- 复用节点意味着 keyed reorder/insert/delete 保留节点身份、focus、真实
  scroll 位置和 hover/rating/toast 运行时绑定。
- `window.__naxuiPatchStats` 继续暴露 `patched/fallback/lastMode`，测试用它
  断言 keyed 场景没有退化为整树替换。

核心实现位于 `web/html/html.n` 的
`childReconcileInfo()` / `patchKeyedChildren()` / `patchChildren()`。

## 新增断言

- 8 项 keyed 列表整体旋转后顺序与文本正确，所有原节点身份保持，patch
  `fallback=0`。
- 中间插入新 key 后 8 个原节点身份保持；随后删除另一个 key，插入节点身份
  仍保持，删除节点消失，patch `fallback=0`。
- keyed reorder 时焦点仍在原来的 `keyed-item-beta` 按钮上，容器 scrollTop
  保持 10，节点身份不变。
- 原有 root/style identity、形状变化回退、无服务端控制时滚动保持和
  input/caret/rich-editor selection 断言继续通过。

## 验证命令

```bash
cd /home/chuang/Code/NaxUI
LD_LIBRARY_PATH=/tmp/libevent-local/root/usr/lib/x86_64-linux-gnu:/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu \
GST_PLUGIN_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0 \
NAX_ROOT=/home/chuang/Code/NaxUI/.toolchain/nax-src \
NAXUI_WEB_BUILD_POOL=4 \
NAXUI_WEB_BIN_DIR=/tmp/naxui-keyed-final-bins-20261212 \
  bash scripts/test-web-e2e.sh \
    --project=chromium --project=firefox --project=webkit
```

构建阶段重建 17 个 Web target（679 秒），Playwright 单次运行 243 个
engine-case，8.4 分钟完成。

## 结果

| 目标 | 结果 | 证据 |
|---|---|---|
| Chromium | **81/81 passed** | `full-all-engines.log` |
| Firefox | **80 passed / 1 skipped / 0 failed** | `full-all-engines.log` |
| WebKit | **80 passed / 1 skipped / 0 failed** | `full-all-engines.log` |
| 全量合计 | **241 passed / 2 skipped / 0 failed** | `full-all-engines.log` |
| keyed 定向三例 | Chromium、Firefox、WebKit 各 **3/3 passed** | `targeted-*.log` |
| DOM patch 回归六例 | Chromium **6/6 passed** | `patch-regression-chromium.log` |

两个 skip 都是仅 Chromium 执行的 mobile safe-area override 用例；
`web.spec.js` 在三引擎分别为 Chromium 20/20、Firefox 19+1、WebKit 19+1。

## 布局/绘制缓存后的集成复验

在 `core/layout.n` / `core/paint.n` 的整树缓存改动完成后，重新构建全部
17 个 Web target 并再次运行三引擎，确认 keyed DOM diff 没有因共享 core
缓存而回归。构建阶段耗时 694 秒，Playwright 单次运行 243 个 engine-case，
8.4 分钟完成；结果仍为 **241 passed / 2 skipped / 0 failed**，
Chromium 81/81、Firefox 80+1、WebKit 80+1。原始日志为
`full-all-engines-post-cache.log`。

```bash
cd /home/chuang/Code/NaxUI
LD_LIBRARY_PATH=/tmp/libevent-local/root/usr/lib/x86_64-linux-gnu:/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu \
GST_PLUGIN_PATH=/tmp/naxui-webkit-deps/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0 \
NAXUI_WEB_BUILD_POOL=4 \
NAXUI_WEB_BIN_DIR=/tmp/naxui-final-web-bins/r2-20261212 \
  ./scripts/test-web-e2e.sh
```

## 边界

- keyed diff 只覆盖同一父节点下的直接子节点；匹配到的父节点会递归处理
  更深层 keyed 子节点。
- 无 key、重复 key、或新旧一侧完全无 key 的结构变化仍回退整树替换，
  未做通用最长公共子序列；这是明确的 fail-closed 边界。
- Playwright WebKit 不是真实 Safari；本轮验证的是 DOM 行为，不是浏览器
  版本矩阵。
