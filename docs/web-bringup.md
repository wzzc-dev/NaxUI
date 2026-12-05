# Web bring-up 记录

本文记录 2026-12-05 在 macOS 26.3 arm64 上对 `naxui.web` 的实际验证。
Linux/Windows 原生后端、WebView 和移动浏览器不能从本文结果推断。Playwright
WebKit 是 WebKit 引擎测试，不等同于真实 Safari 验证；两者在本文中分开记录。

## 1. 环境与版本

| 项 | 值 |
| --- | --- |
| 主机 | Apple Mac mini `Mac16,10`，Apple M4，16 GB 内存 |
| 系统 | macOS `26.3`，build `25D125`，Darwin `25.3.0` arm64 |
| 仓库 | `wzzc-dev/NaxUI`，P1 基线 `011a822c1daa68215de4d145ab1f79dd770881e1` |
| Nax tag | `weekly.2026.49` |
| Nax 编译器 | `.toolchain/nax-src/build/nax`，`nax v0.7.4` |
| Node / npm | `v24.22.3` / `11.19.1` |
| Playwright | `@playwright/test 1.65.2` |
| Playwright Chromium | `159.0.8154.6` |
| Playwright Firefox | `159.0` |
| Playwright WebKit | `27.2` |
| 已安装 Google Chrome | `157.0.8103.38` |
| 已安装 Microsoft Edge | `158.0.4370.45` |
| 已安装 Firefox | `151.0.4` |
| 真实 Safari / safaridriver | Safari `26.3 (21623.2.7.11.6)` |

Firefox 在本轮首次启动时由 Updater 从 `143.0.1` 自动升级到 `151.0.4`。升级
中断了第一次 WebDriver 会话；清理该测试 profile 后，最终两次连续验证都在
`151.0.4` 上完成。

## 2. 实现与测试改动

Web 仍使用同一棵 `node_t` 节点树和共享布局结果，没有在 JavaScript 里复制
布局逻辑。P1 在原有 bring-up 之上加入每会话视图、Cookie 生命周期和窄视口
证据；本轮改动集中在宿主构建、HTML 序列化和真实浏览器测试：

- `scripts/build-web.sh` 按宿主分派：Linux x86_64 使用原路径，Darwin arm64
  使用 `naxui_init_macos_build` 和 `--target darwin_arm64`；其他宿主显式报错。
- `web_counter` 和 `todo` 接受可选端口参数，默认仍分别为 `8080`/`8081`，
  使真实服务器测试可以使用临时端口。
- HTML 增加 data favicon，消除浏览器自动请求 `/favicon.ico` 造成的 404。
- 禁用按钮和禁用输入输出原生 `disabled`；复选框的 `aria-label`/
  `aria-description` 落在原生 `<input type="checkbox">` 上。
- 页面事件 POST 通过单一 promise 队列串行化，避免快速输入时响应乱序覆盖
  新状态；重渲染后继续按 `data-path` 恢复焦点、选区和滚动位置。
- 滚动监听把当前 `scrollTop` 四舍五入写入 `data-scroll-top`，只向服务器发送
  增量；移除基于时间的“正在恢复”保护后，合法的新滚动不会被误丢弃。
- 新增真实 Nax HTTP 服务器 fixture `tests/web_e2e/web_e2e.n`，覆盖禁用状态、
  受控输入、多行输入、复选框、滚动、a11y 属性和居中几何。
- 新增 Playwright 三引擎套件和本机 WebDriver smoke；两者都失败于空白页、
  控制台错误、页面异常、失败请求、HTTP 4xx/5xx 或交互状态不一致。
- `web.serve_sessions(make_view, port, title)` 为每个新会话调用一次
  `make_view()`，因此 counter、todo、输入和滚动 signal 不再跨浏览器共享；
  `web.serve(view, ...)` 保留为共享视图的兼容入口，只适合单客户端示例。
- 服务端生成 32 字节（64 个十六进制字符）随机会话 ID，放在
  `naxui_session` Cookie 中；Cookie 带 `HttpOnly; SameSite=Lax; Path=/`
  和 `Max-Age`。会话查找、淘汰、重置和事件分发由 `co.mutex` 串行化。
- 会话默认空闲 30 分钟后过期，进程内最多保留 512 个会话并淘汰最久未使用者；
  `POST /session/reset` 删除旧会话、轮换 Cookie 并返回新会话根节点。状态只在
  内存中，进程重启即丢失。
- 窄视口 CSS 在 `max-width:480px` 时把根节点和固定宽度卡片夹到内容宽度，
  并允许 row 换行；Playwright 用 390×844 视口检查横向溢出、输入、滚动和
  a11y 属性，不把该证据扩展成移动触控或 IME 支持。

### 会话模型

```nax
fn make_session():fn():ui.node_t {
    var count = ui.signal<int>(0)
    return fn():ui.node_t {
        return ui.column().with_children([
            ui.text(fmt.sprintf('%d', count.get())),
            ui.primary_button('+1').on_click(fn() {
                count.set(count.get() + 1)
            }),
        ])
    }
}

web.serve_sessions(make_session, 8080, 'Counter')
```

- 首次 `GET /` 或带无效/过期 Cookie 的请求会创建会话，并返回
  `Set-Cookie: naxui_session=<64 hex>; Path=/; HttpOnly; SameSite=Lax;
  Max-Age=<idle ttl>`。ID 来自 `libc.getentropy`，不是可猜测的递增编号；
  Cookie 值本身不携带状态，服务端只把已存在的 ID 映射到闭包。
- `serve_sessions_with_ttl(make_session, port, title, seconds)` 用于需要短 TTL
  的测试；正式示例使用 `serve_sessions` 的 1800 秒空闲过期。会话表有
  `MAX_SESSIONS=512` 上限，达到上限时淘汰最久未使用会话。
- `POST /session/reset` 只影响请求携带的旧 Cookie：删除旧会话、生成新 ID、
  返回新根节点并设置新 Cookie。另一个 Cookie 的 counter/todo/scroll 保持
  独立，自动化测试用两个浏览器 context 验证这一点。
- 所有会话表读写和 `ui.dispatch` 都在 `co.mutex` 内完成；同一进程内不会因为
  HTTP 协程交错而把两个会话的视图混在一起。这里没有跨进程锁或持久化存储。
- `serve(view, ...)` 仍把同一个 view 闭包交给所有请求，保持旧代码和
  “单客户端共享状态”示例可用；需要多客户端隔离时应使用
  `serve_sessions`。本机只测 HTTP，不把 Cookie 属性当作 TLS、身份认证或
  CSRF 防护的替代品。

## 3. 实际证据

“服务器/HTTP”表示进程真实监听端口并返回内容；“真实浏览器”表示浏览器真的
加载页面并执行 DOM 事件；“截图”表示该次浏览器会话写出的 PNG；“CI”只代表
工作流定义或 GitHub 上的运行结果，不把本地结果冒充 CI。

| 命令 | 浏览器 / 系统 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `./scripts/build-web.sh` | macOS 26.3 arm64 | `web_counter` 构建成功；E2E 脚本另外构建了 `todo`、`web_scroll`、`web_e2e`，共四个真实服务器二进制 | 仅构建 |
| `./tests/smoke/web_smoke.sh`（默认端口被本机旧进程占用时用 `NAXUI_WEB_SMOKE_PORT=8190`） | macOS + curl | `200`；唯一 `Content-Type: text/html; charset=utf-8`；`Set-Cookie` 是 64 位十六进制且带 `HttpOnly`/`SameSite=Lax`；同一 Cookie jar 的 `scroll-total 0→40→50`；scroll listener 存在 | 服务器 / HTTP |
| `./scripts/test-web-e2e.sh` | Playwright Chromium `159.0.8154.6`、Firefox `159.0`、WebKit `27.2`，macOS | 15/15 通过：三引擎 × counter/todo/fixture/session/mobile | 真实服务器浏览器自动化 |
| `NAXUI_REAL_CHROMIUM=1 ./scripts/test-web-e2e.sh --project=chrome-real --project=edge-real` | 已安装 Chrome `157.0.8103.38`、Edge `158.0.4370.45`，macOS | 6/6 通过：两引擎 × 三个场景 | 已安装真实浏览器自动化 |
| `./scripts/test-web-real-browser.sh firefox`（P1 本轮复跑 1 次） | 已安装 Firefox `151.0.4` + geckodriver `0.37.1`，macOS | 通过 counter/todo/fixture；控制台/页面异常列表为空；使用新的会话 Cookie 服务器 | 真实浏览器 WebDriver |
| `./scripts/test-web-real-browser.sh safari`（P1 本轮复跑 1 次） | 真实 Safari `26.3` + safaridriver，macOS | 通过 counter/todo/fixture；复选框、输入、滚动、a11y 和居中均保持；使用新的会话 Cookie 服务器 | 真实 Safari WebDriver |
| `./scripts/test-nax-macos.sh` | macOS，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 | 运行（单元/布局测试） |
| `.github/workflows/web.yml` | Ubuntu 24.04 CI | 新增 pinned Nax + Playwright Chromium/Firefox/WebKit + HTTP smoke 作业；实际 CI 结果以 PR checks 为准 | CI |
| `.github/workflows/macos.yml` | `macos-latest` arm64 CI | 新增 `build-web.sh` 和 `web_smoke.sh`；不运行 Safari GUI 自动化 | CI |

本轮使用的命令：

```bash
./scripts/test-nax-macos.sh
./tests/smoke/web_smoke.sh
./scripts/test-web-e2e.sh
```

`test-web-e2e.sh` 构建并启动真实 Nax HTTP 二进制，Playwright 配置固定
`workers:1`；CI 的 `web.yml` 执行同一条命令，因此新增的 session/mobile
场景会随浏览器 E2E 一起进入 CI。

Playwright 每个场景都在 `page.goto(..., { waitUntil: "networkidle" })` 后检查：

- 页面标题正确，`#naxui-root` 恰好一个，正文长度大于 80，避免空白页假通过；
- `console.error`、`pageerror`、非 data 请求失败和所有 HTTP >= 400 响应必须为空；
- counter 点击 `+1`/`Reset`，受控输入得到 `NaxUI`，在光标索引 2 插入 `X`
  后值为 `NaXxUI`，焦点仍在输入框且 `selectionStart=selectionEnd=3`；
- todo 第二个复选框从未选变为选中且重渲染后保持 checked，添加和删除后计数
  与列表文本一致；
- fixture 的禁用按钮点击后 `disabled-clicks 0`，禁用输入保持 disabled；
  多行输入 `ab\ncd` 长度为 5；复选框状态、`role=group`、`aria-valuenow=42`、
  `role=separator`、`aria-label`/`aria-description` 均保持；
- 滚动容器从 `scrollTop=40` 到 `80` 后，每次只产生一个 40 像素增量的 POST，
  重渲染后位置分别恢复到 40 和 80；页面显示 `scroll-total 40`/`80`；
- counter 数字、fixture 居中文本和居中按钮的中心偏差不超过 1.5 px，
  fixture 文本宽 400、按钮行宽 300；没有针对单一引擎硬编码 CSS。
- 两个独立 browser context 同时加载 fixture：A 点两次 `+1` 后 counter 为
  `2`，B 仍为 `0`；B 点一次后为 `1`。A 刷新后仍为 `2`；A 滚动 `40` 时 B 的
  `scroll-total` 仍为 `0`。A 的 `POST /session/reset` 返回新 `HttpOnly;
  SameSite=Lax` Cookie，刷新后 A 为 `0`，B 刷新后仍为 `1`；todo 的 A/B
  未完成数分别为 `1`/`2`。测试还用 A 的旧 token 直接 `GET /`，得到新
  `Set-Cookie` 和 `count 0`，确认旧会话已删除。
- 短 TTL fixture 服务器在 `+1` 后等待 1.3 秒，旧 Cookie 被服务端判为过期并
  轮换新 Cookie；测试还用旧 token 直接 `GET /`，返回 `count 0` 和新
  `Set-Cookie`，刷新后 counter 回到 `0`，证明 expiry 和 reset 都不是只改
  页面文本。
- 390×844 窄视口检查 `document.documentElement.scrollWidth` 不超过
  `innerWidth + 1`，body padding 为 `16px`，根节点位于视口内；输入可填写并
  保持焦点，滚动 `scrollTop=40` 后页面显示 `scroll-total 40` 且位置恢复；
  `role=group`、checkbox `aria-description`、progress `aria-valuenow=42` 和
  separator label 保持。没有断言触控、软键盘、横竖屏或缩放。

### 截图

Playwright 证据写到 `test-results/screenshots/`，真实 WebDriver 证据写到
`test-results/real-browser/`。仓库内保留本次实际截图：

- `docs/screenshots/web/playwright-{chromium,firefox,webkit}-{counter,todo,fixture}.png`
- `docs/screenshots/web/playwright-{chromium,firefox,webkit}-{mobile,session-a,session-b}.png`
- `docs/screenshots/web/{chrome-real,edge-real}-counter.png`
- `docs/screenshots/web/{safari-real,firefox-real}-{counter,todo,fixture}.png`

![Chromium fixture](screenshots/web/playwright-chromium-fixture.png)

![Safari fixture](screenshots/web/safari-real-fixture.png)

![Firefox todo](screenshots/web/firefox-real-todo.png)

![Chromium 390×844 mobile fixture](screenshots/web/playwright-chromium-mobile.png)

## 4. 根因修复与浏览器差异

- **favicon 404**：默认页面没有声明 icon，浏览器自动请求 `/favicon.ico`，
  服务器只注册 `/` 和 `/health`。加入内联 data favicon 后请求和对应控制台
  错误消失；不是靠忽略 404 测试绕过。
- **禁用控件语义**：Web 之前只在视觉上弱化禁用按钮，输入也没有原生
  disabled。现在按钮/输入输出原生 `disabled`，浏览器和辅助技术都能识别；
  fixture 主动调用 `el.click()` 仍验证不会触发服务端处理器。
- **复选框可访问性**：标签移到内部原生 input，避免 `aria-*` 挂在 label 外层
  导致 `getByRole("checkbox", { name })` 和读屏标签不一致。
- **快速输入乱序**：逐键 `input` 会并发 POST；单一 `sendQueue` 串行发送并
  只应用最新响应，防止旧响应覆盖新的受控值，同时仍恢复焦点和光标。
- **滚动重复累计**：`data-scroll-top` 使用浏览器当前取整值，发送
  `current-prev`；重渲染恢复后不会因为浮点/取整差异再次累计。测试同时断言
  请求数量和最终 `scrollTop`，不是只看页面文本。
- **Safari 点击投递**：safaridriver 在输入后对部分元素的 element-click
  不可靠，因此真实 Safari harness 用 W3C pointer down/up 执行鼠标点击，
  并在“添加/删除”按钮上使用已聚焦元素的 Enter 激活。该 workaround 只存在
  于本机 WebDriver smoke；Playwright 的 Safari 引擎路径仍执行正常 click。
- **测试 harness 的 Firefox 误报**：真实 Firefox smoke 为统计事件 POST
  临时包装 `window.fetch`；包装器最初用错误 receiver 调用原生 fetch，
  Firefox 151 拒绝该调用。改为 `originalFetch.call(window, ...)` 后请求正常，
  产品页面本身没有这个问题。Firefox 的普通点击使用 W3C element click。

没有发现需要按引擎分支的产品 CSS。Chromium、Firefox、WebKit 和 Safari
共享同一套 HTML/CSS；差异集中在测试驱动的输入投递方式。

## 5. 浏览器与 CI 矩阵

| 环境 | Chromium/Chrome | Firefox | WebKit/Safari | 覆盖方式 |
| --- | --- | --- | --- | --- |
| 本机 macOS | Chromium `159.0.8154.6`、Chrome `157.0.8103.38`、Edge `158.0.4370.45` | Playwright `159.0`、真实 Firefox `151.0.4` | Playwright WebKit `27.2`、真实 Safari `26.3` | Playwright 全部五个场景 + 截图；真实浏览器本轮复跑三场景 |
| Linux CI（`.github/workflows/web.yml`） | Playwright Chromium | Playwright Firefox | Playwright WebKit | 全部五个场景 + 截图 artifact |
| macOS CI（`.github/workflows/macos.yml`） | 不启动浏览器 | 不启动浏览器 | 不启动浏览器 | Web 构建 + HTTP smoke |
| Windows CI | 已安装 Edge（headless） | 未覆盖 | 未覆盖 | Web 构建 + HTTP smoke + Edge E2E + WebView2 构建/probe |

Linux CI 的浏览器依赖由 `package-lock.json` 固定 Playwright `1.65.2`，浏览器
revision 来自该版本，安装命令为 `npx playwright install --with-deps chromium
firefox webkit`。CI 不上传真实 Safari 结果，因为 GitHub macOS runner 不能
可靠打开 Safari GUI 并启用远程自动化。

真实 Safari 的本机前置条件：

1. Safari → Settings → Developer → 勾选 “Allow Remote Automation”；
2. `safaridriver` 位于 `/System/Cryptexes/App/usr/bin/safaridriver`；
3. 需要当前登录用户的 Aqua 会话；首次运行可能还需要系统授权。

本机 safaridriver 已在 `127.0.0.1:7055` 上运行；脚本也支持用
`SAFARIDRIVER_URL` 指定已有 driver。CI 无法复现这个 GUI 设置，因此不能把
Playwright WebKit 当作 Safari 证据，也不能声称 macOS CI 覆盖了 Safari。

## 6. 已知限制

- 真实 Safari 只在当前 macOS 主机和当前 GUI 会话验证；没有 iOS Safari、
  macOS 多版本或远程 Safari 设备矩阵。
- Playwright WebKit `27.2` 证明 WebKit 引擎行为，不证明 Safari 应用、原生
  输入法、系统辅助技术或 safaridriver 行为。
- 真实 Chrome/Edge 项目是本机可选验证，不在 CI 中下载签名安装包。
- Playwright 已验证 1000×900 桌面和 390×844 窄视口；没有真实移动设备、
  触控手势、软键盘、IME、横竖屏切换、缩放或平板视口矩阵。
- a11y 只验证 DOM 属性和角色；没有 VoiceOver/NVDA 实机读屏审计。
- 本文的 Web HTTP/浏览器证据不覆盖 WebView、WebView 内 IME、剪贴板或嵌套
  滚动；macOS WKWebView 载体单列第 9 节，不能从本文的 Web 结果推断。
- Windows Web 已在 Windows 主机验证，见第 8 节；仍只有已安装 Edge 的真实浏览器证据，
  Firefox/WebKit 仍由 Linux CI 覆盖。
- 会话是单进程内存表：默认 30 分钟空闲过期、最多 512 个，进程重启、崩溃或
  多进程部署都不会共享状态。Cookie 没有 `Secure`，因为当前只验证本机 HTTP；
  也没有身份认证、CSRF token、TLS、持久化或分布式会话协调。
- `web.serve(view, ...)` 仍是共享视图兼容入口；需要隔离的示例必须使用
  `serve_sessions`。

## 7. 跨平台交接

- Linux 的 HTTP smoke 和 pinned Nax 构建仍然保留；浏览器 E2E 现在由新的
  `web.yml` 在 Linux 上执行 Chromium/Firefox/WebKit，不替代 native/GPU/
  WebView 工作流。
- macOS 工作流只增加 Web 构建和 HTTP smoke；真实 Safari/Firefox smoke 是
  本机有 GUI 时的补充验证，不能被 CI 绿勾替代。
- macOS WKWebView 载体已在同一台 macOS 26.3 arm64 主机完成真实窗口、JS
  eval、双向消息和截图验证；它是 WebView，不是 Safari，也没有把本文的 Web
  浏览器矩阵扩展成 WebView 矩阵。证据见 `docs/macos-bringup.md` 第 8 节。
- Windows Web 已用 `scripts/build-web.ps1` 构建，并通过本机 HTTP smoke 和
  已安装 Edge 的 Playwright E2E；WebView2 载体也已验证，见第 8 节与
  `docs/windows-bringup.md` 第 11、12 节。
- 后续接手时先运行 `npm ci`、`npx playwright install chromium firefox webkit`
  和 `./scripts/test-web-e2e.sh`；只有需要声明 Safari 支持时才运行
  `./scripts/test-web-real-browser.sh safari` 并保留上述 GUI 前置条件。

## 8. Windows addendum (2026-12-05)

Windows Web is now verified on the Windows host, so the old "Windows Web
unverified" matrix entries are superseded.  Full host/toolchain detail and the
WebView2 evidence are in `docs/windows-bringup.md` sections 11 and 12.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/web_smoke.ps1
npm ci
powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke/web_browser_smoke.ps1
```

Observed on Windows 11 `10.0.26300` with the pinned Nax and installed Edge
`158.0.4370.45`:

- four real x86_64 server binaries built (`web_counter`, `todo`, `web_scroll`,
  `web_e2e`);
- HTTP smoke passed: 200, one `text/html; charset=utf-8`, session cookie,
  scroll listener and
  `0→40→50` event round trips;
- Playwright `edge-real` passed 5/5 in 15.9 s: counter/todo/form input, scroll,
  disabled controls, alignment, ARIA attributes, independent sessions, reload
  persistence, expiry and the 390x844 mobile viewport;
- screenshots: `docs/screenshots/web/edge-real-windows-counter.png` and
  `docs/screenshots/web/edge-real-windows-fixture.png`.

Windows Web targets link `web/win32_entropy.c` because the pinned Nax Windows
runtime does not provide POSIX `libc.getentropy` for session tokens.  The shim
implements `getentropy` with `BCryptGenRandom`; Linux and macOS keep their
native libc implementations.

Limits: Windows only exercises the installed Edge channel here; Firefox/WebKit
remain Linux CI coverage.  a11y is DOM/ARIA evidence, not a screen-reader
session.  The Windows WebView2 carrier is covered separately in
`docs/windows-bringup.md`; its real window/JS/message evidence required a
Session 1 console launch, not the CI service session.

## 9. macOS WebView addendum (2026-12-05)

macOS now has a separate Cocoa + WKWebView carrier behind the existing
`naxui.webview` C ABI.  It is not part of the Web HTTP/browser matrix above:
the Web evidence exercises HTTP servers in Chromium/Firefox/WebKit/Safari,
while the WebView evidence exercises a native `NSWindow` with a system
`WKWebView`.

On the same macOS 26.3 arm64 host, the P2 branch
`naxui-macos-webview-p2` built a Mach-O arm64 WebView target linked against
`WebKit.framework` and passed a real Aqua smoke: visible window,
`last_eval=42`, page→native, two native→page acknowledgements, a
`screencapture -l` window PNG, and clean exit.  Exact commands, screenshot
dimensions/colors/hashes, and the CI-versus-local boundary are in
`docs/macos-bringup.md` section 8.
