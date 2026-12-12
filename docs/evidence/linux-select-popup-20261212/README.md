# Linux select popup SIGSEGV 修复验证（2026-12-12）

## 症状

真实运行 `examples/form_widgets/form_widgets.n` 时，Tab 到 `Fruit`，
Enter 打开 select popup，再按 Down+Enter 会导致 SIGSEGV。旧崩溃栈位于
`core.a11y_node_t.with_select_popup` / `core.a11y_popup_item` →
`native.publish_a11y_popup`。

## 根因

pinned Nax 编译器为返回大结构体的 `a11y_popup_item` 生成的结尾代码只把
隐藏返回缓冲区指针放在 `%rcx`，没有同步设置 `%rax`。调用方因此拿到结构体
最后一个字段（`0x1f`）当作返回地址并解引用。修复是在
`core/core.n::a11y_node_t.with_select_popup` 内直接构造 `a11y_node_t`
menuitem，删除该大结构体返回 helper；没有降低 select 行为或 A11Y 断言。

## 验证

强制重新编译 native `form-app`，在私有 Xvfb + openbox + AT-SPI bridge 中
执行：

```bash
x11_input focus 'NaxUI Form Widgets' tab tab tab tab enter
x11_input send down enter
x11_ctl a11y 'NaxUI Form Widgets'
```

结果：

```text
720x920
focus_rc=0
open_rc=0
select_rc=0
after_rc=0
APP_SURVIVED
app_exit=143
```

`app_exit=143` 是验证脚本主动发送 SIGTERM 停止应用，不是崩溃。打开 popup
时 JSON 含 `role=menu` 和 4 个 `role=menuitem`，其中
`0.6.popup.1` 为 `Banana`；Down+Enter 后 `Fruit value="Banana"`，popup
节点消失，应用仍存活。

文件：

- `build.log`：强制 native 重编译日志。
- `repro79.out`：真实 Xvfb/XTest/AT-SPI 运行日志。
- `a11y-open.json`、`a11y-after.json`：popup 打开与选择后的完整 A11Y JSON。
- `app.log`、`naxui-form-widgets.png`：应用日志和窗口截图。

回归测试：`tests/tests.n` 新增
`open select popup exposes an accessible menu`，2026-12-12 Linux pinned
全量运行 `tests/tests.n` 43/43 通过。
