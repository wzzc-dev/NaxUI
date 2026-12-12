# Web bring-up 记录

本文记录 2026-12-05 在 macOS 26.3 arm64 上对 `naxui.web` 的实际验证。
Linux/Windows 原生后端、WebView 和移动浏览器不能从本文结果推断。Playwright
WebKit 是 WebKit 引擎测试，不等同于真实 Safari 验证；两者在本文中分开记录。

## 1. 环境与版本

| 项 | 值 |
| --- | --- |
| 主机 | Apple Mac mini `Mac16,10`，Apple M4，16 GB 内存 |
| 系统 | macOS `26.3`，build `25D125`，Darwin `25.3.0` arm64 |
| 仓库 | `wzzc-dev/NaxUI`，P2 基线 `1f5e3f3dd7599c0244c127f9979a6f44c716444e` |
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
布局逻辑。P2 以 `main` 的 `1f5e3f3dd7599c0244c127f9979a6f44c716444e`
为基线，在 P1 的每会话视图、Cookie 生命周期和窄视口证据之上加入 CSRF、
同源 POST 校验和可选 Secure Cookie。本轮同时保留并重跑原有场景：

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
- 每个会话另有独立的 32 字节 CSRF token，与视图一起存储；创建会话和
  `POST /session/reset` 都同时轮换 session ID 与 CSRF token。`GET /` 把
  token 写入 `<meta name="naxui-csrf-token">`，页面脚本对 `POST /event`
  携带 `X-CSRF-Token`。
- `POST /event` 和 `POST /session/reset` 先校验同源，再校验 token 属于
  请求 Cookie 对应的会话。缺失 token、伪造 token、跨会话 token 和 reset
  后旧 token 都不能修改任何目标会话。
- 新增 `serve_sessions_secure` 和 `serve_sessions_with_ttl_secure`；
  只有显式使用这两个入口时 `Set-Cookie` 才带 `Secure`，默认
  `serve_sessions`/`serve_sessions_with_ttl` 保持非 Secure，以便本地 HTTP
  测试。Web 后端不提供 TLS，Secure 模式必须部署在 HTTPS 反向代理后面。
- 会话默认空闲 30 分钟后过期，进程内最多保留 512 个会话并淘汰最久未使用者；
  `POST /session/reset` 删除旧会话、轮换 Cookie/CSRF token 并返回新会话
  根节点。状态只在内存中，进程重启即丢失。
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
  Max-Age=<idle ttl>`，页面中同时出现当前会话的
  `<meta name="naxui-csrf-token" content="<64 hex>">`。session ID 和 CSRF
  token 都来自 `libc.getentropy`，不是可猜测的递增编号；Cookie 值本身不
  携带状态，服务端只把已存在的 ID 映射到闭包。
- `serve_sessions_with_ttl(make_session, port, title, seconds)` 用于需要短 TTL
  的测试；正式示例使用 `serve_sessions` 的 1800 秒空闲过期。会话表有
  `MAX_SESSIONS=512` 上限，达到上限时淘汰最久未使用会话。
- `POST /session/reset` 只影响请求携带的旧 Cookie：校验旧会话的 CSRF
  token 后删除旧会话、生成新 ID 和 CSRF token、返回新根节点并设置新
  Cookie。另一个 Cookie 的 counter/todo/scroll 保持独立，自动化测试用两个
  浏览器 context 验证这一点。reset 后旧 CSRF token 返回 403，旧 session
  Cookie 也不能再修改新会话。
- 页面脚本从 meta 读取 token，并对所有 state-changing 的 `/event` POST
  发送 `X-CSRF-Token`；`html.page()` 保持无 token 的兼容输出，
  `html.page_with_csrf(title, root, token)` 供 HTTP 会话页面使用。
- 缺失 token 返回 `403 forbidden: missing CSRF token`；token 伪造、属于
  另一会话或 reset 后失效返回 `403 forbidden: invalid CSRF token`；不带
  有效 Cookie 或会话已过期返回 `403 forbidden: unknown or expired
  session`。这些错误都带 `Cache-Control: no-store`，且不设置新 Cookie。
- 请求存在 `Origin` 时优先解析它；缺少 `Origin` 时解析 `Referer`。存在的头
  必须是 `http`/`https`，且 host 和 port 与请求 `Host` 完全同源（默认端口
  归一化）；否则返回 `403 forbidden: cross-origin state-changing
  request`。`Origin: null`、伪造 scheme/host/port 和另一个端口的 Referer
  都拒绝。
- 两者都缺失时服务端仍允许请求继续，但 CSRF token 校验不会跳过。这是为
  非浏览器客户端保留的显式兜底：缺少浏览器头不等于关闭保护；非浏览器
  客户端仍必须携带所属会话的 token。浏览器正常发出的同源 POST 会带
  `Origin`，跨源时不能读取 token。
- Secure 模式使用 `serve_sessions_secure(make_session, port, title)` 或
  `serve_sessions_with_ttl_secure(make_session, port, title, seconds)`，输出
  `naxui_session=<64 hex>; Path=/; HttpOnly; SameSite=Lax; Secure;
  Max-Age=<idle ttl>`。Secure 模式按 HTTPS 同源解析 `Origin`/`Referer`，
  但后端只监听 HTTP；必须由 HTTPS 反向代理终止 TLS、转发正确的 `Host`。
  默认 API 的 Cookie 不带 `Secure`。
- 所有会话表读写和 `ui.dispatch` 都在 `co.mutex` 内完成；同一进程内不会因为
  HTTP 协程交错而把两个会话的视图混在一起。这里没有跨进程锁或持久化存储。
- `serve(view, ...)` 仍把同一个 view 闭包交给所有请求，保持旧代码和
  “单客户端共享状态”示例可用；需要多客户端隔离时应使用
  `serve_sessions`。CSRF 只防跨站请求伪造，不是身份认证；Secure Cookie
  只限制浏览器通过 HTTPS 发送 Cookie，不等于 TLS 部署，也不提供用户身份、
  权限或审计。

## 3. 实际证据

“服务器/HTTP”表示进程真实监听端口并返回内容；“真实浏览器”表示浏览器真的
加载页面并执行 DOM 事件；“截图”表示该次浏览器会话写出的 PNG；“CI”只代表
工作流定义或 GitHub 上的运行结果，不把本地结果冒充 CI。

| 命令 | 浏览器 / 系统 | 实际结果 | 验证类型 |
| --- | --- | --- | --- |
| `./scripts/build-web.sh` | macOS 26.3 arm64 | `web_counter` 构建成功；E2E 脚本另外构建了 `todo`、`web_scroll`、`web_e2e`，共四个真实服务器二进制 | 仅构建 |
| `./tests/smoke/web_smoke.sh`（本轮用 `NAXUI_WEB_SMOKE_PORT=8190`、`NAXUI_WEB_SMOKE_SECURE_PORT=8191`） | macOS + curl | `200`；唯一 `Content-Type: text/html; charset=utf-8`；默认 Cookie 带 `HttpOnly`/`SameSite=Lax` 且无 `Secure`；同一 Cookie jar 的 `scroll-total 0→40→50`；scroll listener 存在；`missing=403 forged=403 cross-origin=403 secure-cookie=present` | 服务器 / HTTP |
| `./scripts/test-web-e2e.sh` | Playwright Chromium `159.0.8154.6`、Firefox `159.0`、WebKit `27.2`，macOS | 18/18 通过：三引擎 × counter/todo/fixture/security/session/mobile | 真实服务器浏览器自动化 |
| `NAXUI_REAL_CHROMIUM=1 ./scripts/test-web-e2e.sh --project=chrome-real --project=edge-real` | 已安装 Chrome `157.0.8103.38`、Edge `158.0.4370.45`，macOS | P1 历史结果 6/6（两引擎 × 三个场景）；P2 安全场景未在本轮重跑 | 已安装真实浏览器自动化（历史） |
| `./scripts/test-web-real-browser.sh firefox`（P1 本轮复跑 1 次） | 已安装 Firefox `151.0.4` + geckodriver `0.37.1`，macOS | 通过 counter/todo/fixture；控制台/页面异常列表为空；使用新的会话 Cookie 服务器 | 真实浏览器 WebDriver |
| `./scripts/test-web-real-browser.sh safari`（P1 本轮复跑 1 次） | 真实 Safari `26.3` + safaridriver，macOS | 通过 counter/todo/fixture；复选框、输入、滚动、a11y 和居中均保持；使用新的会话 Cookie 服务器 | 真实 Safari WebDriver |
| `./scripts/test-nax-macos.sh` | macOS，pinned Nax | `tests/tests.n` 41/41；`tests/alignment/alignment.n` 9/9 | 运行（单元/布局测试） |
| `.github/workflows/web.yml` | Ubuntu 24.04 CI | 新增 pinned Nax + Playwright Chromium/Firefox/WebKit + HTTP smoke 作业；实际 CI 结果以 PR checks 为准 | CI |
| `.github/workflows/macos.yml` | `macos-latest` arm64 CI | 新增 `build-web.sh` 和 `web_smoke.sh`；不运行 Safari GUI 自动化 | CI |

本轮使用的命令：

```bash
NAX_ROOT=<pinned-nax> ./scripts/test-nax-macos.sh
NAX_ROOT=<pinned-nax> NAXUI_WEB_SMOKE_PORT=8190 \
  NAXUI_WEB_SMOKE_SECURE_PORT=8191 ./tests/smoke/web_smoke.sh
NAX_ROOT=<pinned-nax> ./scripts/test-web-e2e.sh
```

本机另用真实 HTTP/curl 复核了错误体和 Cookie 属性（token 值以占位符表示）：

```text
default Set-Cookie: naxui_session=<64 hex>; Path=/; HttpOnly; SameSite=Lax; Max-Age=1800
missing token: HTTP 403 body=forbidden: missing CSRF token
forged token: HTTP 403 body=forbidden: invalid CSRF token
cross-origin: HTTP 403 body=forbidden: cross-origin state-changing request
other-session token: HTTP 403 body=forbidden: invalid CSRF token
legal: HTTP 200 contains-count-1=1
secure Set-Cookie: naxui_session=<64 hex>; Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800
secure legal POST: HTTP 200 contains-count-1=1
```

`test-web-e2e.sh` 构建并启动真实 Nax HTTP 二进制，Playwright 配置固定
`workers:1`；CI 的 `web.yml` 执行同一条命令，因此 security/session/mobile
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
- 页面 meta 中存在 64 hex CSRF token，滚动 POST 的请求头携带同一 token；
  缺失 token、伪造 token、A 的 Cookie 配 B 的 token 都返回 `403` 且
  counter 保持 `0`；跨源 Origin、跨源 Referer 也返回 `403`；同源 Referer
  和缺失 Origin 但带正确 token 的请求成功；
- `POST /session/reset` 缺失/跨会话 token 返回 `403`；合法 reset 同时轮换
  session Cookie 与页面 CSRF token，旧 token 和旧 Cookie 都不能修改新会话；
  默认 Cookie 无 `Secure`，显式 Secure fixture 的 `Set-Cookie` 在首次页面和
  reset 都包含 `Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800`；
- counter 数字、fixture 居中文本和居中按钮的中心偏差不超过 1.5 px，
  fixture 文本宽 400、按钮行宽 300；没有针对单一引擎硬编码 CSS。
- 两个独立 browser context 同时加载 fixture：A 点两次 `+1` 后 counter 为
  `2`，B 仍为 `0`；B 点一次后为 `1`。A 刷新后仍为 `2`；A 滚动 `40` 时 B 的
  `scroll-total` 仍为 `0`。A 的 `POST /session/reset` 在携带 A 的 CSRF
  token 后返回新 `HttpOnly; SameSite=Lax` Cookie 和新 CSRF token，刷新后
  A 为 `0`，B 刷新后仍为 `1`；todo 的 A/B
  未完成数分别为 `1`/`2`。测试还用 A 的旧 session Cookie 直接 `GET /`，
  得到新 `Set-Cookie` 和 `count 0`，确认旧会话已删除。
- 短 TTL fixture 服务器使用 5 秒 TTL，在 `+1` 后等待 5.3 秒，旧 Cookie 被
  服务端判为过期并轮换新 Cookie；测试还用旧 session Cookie 直接 `GET /`，
  返回 `count 0` 和新 `Set-Cookie`，刷新后 counter 回到 `0`，证明 expiry 和
  reset 都不是只改页面文本。
- 390×844 窄视口检查 `document.documentElement.scrollWidth` 不超过
  `innerWidth + 1`，body padding 为 `16px`，根节点位于视口内；输入可填写并
  保持焦点，滚动 `scrollTop=40` 后页面显示 `scroll-total 40` 且位置恢复；
  `role=group`、checkbox `aria-description`、progress `aria-valuenow=42` 和
  separator label 保持。没有断言触控、软键盘、横竖屏或缩放。

### 截图

Playwright 证据写到 `test-results/screenshots/`，真实 WebDriver 证据写到
`test-results/real-browser/`。P2 只增加 HTML head 中的不可见 CSRF meta 和
HTTP/Cookie 行为，没有可见 UI 改动，因此没有新增 P2 截图；下面保留 P1 的
实际视觉证据：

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
| 本机 macOS | Chromium `159.0.8154.6`、Chrome `157.0.8103.38`、Edge `158.0.4370.45` | Playwright `159.0`、真实 Firefox `151.0.4` | Playwright WebKit `27.2`、真实 Safari `26.3` | P2 Playwright 全部六个场景 + 截图；真实 Chrome/Edge/Firefox/Safari 为 P1 历史证据 |
| Linux CI（`.github/workflows/web.yml`） | Playwright Chromium | Playwright Firefox | Playwright WebKit | 全部六个场景 + 截图 artifact；实际结果以 PR checks 为准 |
| macOS CI（`.github/workflows/macos.yml`） | 不启动浏览器 | 不启动浏览器 | 不启动浏览器 | Web 构建 + HTTP smoke |
| Windows CI | 已安装 Edge（headless） | 未覆盖 | 未覆盖 | Web 构建 + HTTP smoke + Edge E2E + WebView2 构建/probe |

Linux CI 的浏览器依赖由 `package-lock.json` 固定 Playwright `1.65.2`，浏览器
revision 来自该版本，安装命令为 `npx playwright install --with-deps chromium
firefox webkit`。CI 不上传真实 Safari 结果，因为 GitHub macOS runner 不能
可靠打开 Safari GUI 并启用远程自动化。

Linux 本机如果只运行了 `npx playwright install`，WebKit 首次真正启动时可能报
宿主库缺失：需要 `libevent-2.1-7t64`、`libgstreamer-plugins-bad1.0-0` 和
`libavif16`；`libjxl.so.0.8`/`libbacktrace.so.0` 由 Playwright 的 WebKit bundle
自带。用 `sudo npx playwright install-deps webkit` 或等价的发行版包安装后重跑，
不要把宿主库缺失误判为页面断言回归。2026-12-12 本机补齐后，Playwright WebKit
（`webkit-2388`）73 passed / 1 skipped / 0 failed。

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
- Windows Web 已在 Windows 主机验证，见第 8 节；该证据来自 P1。P2 的 HTTP
  smoke 已改为携带 CSRF 头和同源 Origin，Windows Edge 的 security 场景由 CI
  实际运行验证；Firefox/WebKit 仍由 Linux CI 覆盖。
- 兼容入口 `serve_sessions` 仍是单进程内存表：默认 30 分钟空闲过期、最多
  512 个，进程重启、崩溃或多进程部署都不会共享其状态。默认 Cookie 不带
  `Secure`；可选 Secure 模式仍要求外部 HTTPS 反向代理。P3 认证入口增加了
  磁盘用户库和会话恢复，但仍是单进程单写者，具体边界见第 10 节。当前没有
  分布式会话协调；CSRF 仍不是 auth；缺 `Origin`/`Referer` 时仍强制 token；
  移动证据仍只是 390×844 viewport。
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
- Windows Web 在 P1 已用 `scripts/build-web.ps1` 构建，并通过本机 HTTP smoke
  和已安装 Edge 的 Playwright E2E；WebView2 载体也已验证，见第 8 节与
  `docs/windows-bringup.md` 第 11、12 节。P2 更新了 Windows HTTP smoke
  以提取并发送 CSRF token；本次没有在 Windows 主机本机重跑，CI 结果以 PR
  checks 为准。
- 后续接手时先运行 `npm ci`、`npx playwright install chromium firefox webkit`
  和 `./scripts/test-web-e2e.sh`；只有需要声明 Safari 支持时才运行
  `./scripts/test-web-real-browser.sh safari` 并保留上述 GUI 前置条件。

## 8. Windows addendum (2026-12-05)

The Windows host P1 verification supersedes the old "Windows Web unverified"
matrix entries.  It remains historical evidence for P2: the P2 HTTP smoke now
extracts the session CSRF token and sends it with a same-origin `Origin`, while
the six-scenario P2 Edge run is left to PR checks.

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
- Playwright `edge-real` P1 passed 5/5 in 15.9 s: counter/todo/form input, scroll,
  disabled controls, alignment, ARIA attributes, independent sessions, reload
  persistence, expiry and the 390x844 mobile viewport;
- screenshots: `docs/screenshots/web/edge-real-windows-counter.png` and
  `docs/screenshots/web/edge-real-windows-fixture.png`.

Windows Web targets link `web/win32_entropy.c` because the pinned Nax Windows
runtime does not provide POSIX `libc.getentropy` or `fsync`.  The shim
implements `getentropy` with `BCryptGenRandom` and `fsync` with `_commit`;
Linux and macOS keep their native libc implementations.

The P2 Windows HTTP smoke still needs the session CSRF meta value for every
`POST /event`; the script now does that and sends the matching `Origin`.  The
P2 security scenario and exact Secure-cookie assertions are assigned to the
Edge Playwright project in CI; their actual status is reported by PR checks,
not by this local historical run.

Limits: Windows only exercises the installed Edge channel here; Firefox/WebKit
remain Linux CI coverage.  a11y is DOM/ARIA evidence, not a screen-reader
session.  CSRF is not authentication, the Nax backend terminates no TLS itself,
and Secure mode requires the bundled TLS terminator or another HTTPS reverse
proxy.  The Windows WebView2 carrier is covered separately in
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

## 10. P3 production security baseline (2026-12-05)

本节只覆盖 NaxUI Web HTTP 后端；不改变 native/GPU/WebView 结论。
P3 的目标是“有明确边界的生产安全基线”，不是完整的互联网身份平台。

### 10.1 HTTPS 路径

Nax `std/http` 仍是明文 HTTP；没有原生服务端 TLS。受支持的部署方式是
仓库内的 `scripts/web-tls-terminate.mjs`：它在前面终止 TLS，把请求转发给
只监听 `127.0.0.1` 的 Nax Web 进程，并设置 `X-Forwarded-Proto: https`。
terminator 支持 `--hsts-max-age`，设置后在响应中增加 HSTS。

证书和密钥示例（公网必须换成 CA 签发、覆盖域名或 IP SAN 的证书）：

```bash
node scripts/web-tls-terminate.mjs \
  --cert /etc/naxui/fullchain.pem \
  --key /etc/naxui/privkey.pem \
  --listen-host 0.0.0.0 --listen-port 8443 \
  --upstream-host 127.0.0.1 --upstream-port 8080 \
  --hsts-max-age 15552000
```

应用进程必须使用认证入口和 Secure Cookie，例如
`web.serve_auth_sessions_secure(make_view, 8080, "App", data_dir)`；上游
端口不要暴露到公网。反向代理和 Nax 进程之间仍是 HTTP，二者必须同机或
受保护网络连接。生产证书、私钥权限、OCSP/续期、负载均衡和 DDoS 防护不在
本仓库范围内。

本仓库可直接用认证 fixture 验证同一条路径：

```bash
./scripts/build-web.sh tests/web_auth/web_auth.n build/web_auth
mkdir -p build/web-auth-data
chmod 700 build/web-auth-data
NAXUI_WEB_AUTH_DIR="$PWD/build/web-auth-data" \
NAXUI_WEB_BOOTSTRAP_USER=alice \
NAXUI_WEB_BOOTSTRAP_PASSWORD='correct-horse-battery' \
./build/web_auth 8080 1800 secure &
```

fixture 是测试载体，不是生产用户管理系统；生产应用应使用上面的认证 API，
并自行实现账户生命周期、审计和运维流程。

### 10.2 认证

- 首次启动且用户库为空时，可设置 `NAXUI_WEB_BOOTSTRAP_USER` 和
  `NAXUI_WEB_BOOTSTRAP_PASSWORD` 创建一个用户；密码需 8–1024 字节，用户名
  限 1–64 个 ASCII 字母、数字、点、下划线或连字符。用户库非空后这两个变量
  被忽略。
- 密码使用 PBKDF2-HMAC-SHA256，120000 次迭代，16 字节随机 salt，32 字节
  输出；比较是常数时间。用户不存在时仍执行一次 decoy PBKDF2，减少明显
  的用户枚举时序差。
- 登录成功删除登录前的匿名会话，生成新 session ID 和 CSRF token，并返回
  303 到 `/`；登录失败返回 401 登录页。登出删除认证会话、生成新的匿名会话
  并返回 303。
- `POST /event`、`POST /session/reset` 和 `POST /logout` 要求已认证、
  有效 CSRF token 和同源；`POST /login` 也要求匿名会话的 CSRF token 和
  同源。Cookie 为 `HttpOnly; SameSite=Lax`，Secure 入口额外带 `Secure`。
- `POST /session/reset` 保留用户绑定，轮换 session ID 与 CSRF token；旧
  Cookie 和旧 token 均不可继续使用。

P3 不提供外部 IdP/OIDC/SAML、MFA、邮件验证、密码重置、密码修改页面、
账户锁定、登录限速、审计日志或多租户。登录页和认证入口是同一进程内的
最小实现。CSRF token 只防跨站请求伪造，不是身份认证；不要把它当作 auth。

### 10.3 持久化

- 数据目录由 `NAXUI_WEB_AUTH_DIR` 指定（或调用 `serve_auth_sessions` 系列
  时传入）。目录权限 `0700`；`users.tsv`、`sessions.tsv` 权限 `0600`。
- `0700`/`0600` 是 POSIX（macOS/Linux）权限；Windows 上没有等价的 ACL
  实现，不要从 Windows 的 `chmod` 结果推断文件已对其他用户不可读。
- 写入采用同目录临时文件、`fsync`、`rename`，然后再次 chmod `0600`；启动
  时校验文件头和字段。用户文件格式为
  `naxui-web-users-v1`，会话文件为 `naxui-web-sessions-v1`。
- 会话按 wall-clock 空闲 TTL 过筛，并绑定用户名；重启后认证 Cookie 仍可用。
  每个会话的 `ui.signal` 和视图状态不持久化，重启后由 `make_view()` 重建。
- 单进程单写者：没有跨进程文件锁、共享存储协议或分布式失效。不要把同一
  数据目录同时给两个进程；多进程部署未验证，不得声称支持。

### 10.4 自动化证据与信任声明

```bash
./scripts/test-web-e2e.sh      # Chromium/Firefox/WebKit：原有场景 + 认证套件
./scripts/test-web-https.sh    # openssl 自签名证书 + curl + Chromium
```

`test-web-https.sh` 用 `IP:127.0.0.1` SAN 生成两天有效期的自签名证书，
curl 通过 `--cacert` 校验，Chromium 只在测试上下文启用
`ignoreHTTPSErrors`。测试验证 Secure Cookie、登录、认证事件、缺失 CSRF
拒绝、跨源拒绝和登出；它证明 TLS 终止接线和浏览器行为正确，不证明公共
CA 信任、证书透明度、主域名部署或生产证书轮换。自签名证书不能对外宣称
受浏览器或操作系统默认信任。

## 11. Mobile Web/PWA addendum (2026-12-08)

本节更新 2026-12-05 P1/P2 记录中的移动状态。它只扩展 **Web 浏览器/PWA**
载体，不新增 native iOS/Android target，也不把结果推断到 UIKit、Android、
WebView、软键盘或真实设备矩阵。

### 11.1 实际改动

- `web/html/html.n` 输出
  `width=device-width, initial-scale=1, viewport-fit=cover`；body 使用
  `max(16px|32px, env(safe-area-inset-*))` 的四边 padding，并保留
  `100vh` + `100dvh` 双回退。
- `max-width:480px` 或 `pointer:coarse` 下，主要按钮、tab、输入、复选框、
  switch、radio、slider、tree row 和登录按钮的命中高度至少 44 px；按钮/tab
  最小宽度 44 px。移动断点继续限制固定宽度卡片，避免横向溢出。
- HTML head 增加 manifest、theme-color、Apple standalone/status/title meta、
  192 px favicon 和 180 px Apple touch icon；登录页和认证页使用同一套 head。
- `web/web.n` 新增 `/manifest.webmanifest` 和 `/service-worker.js` 真实路由；
  `/asset?path=` 白名单只额外允许 `packaging/icons/` 下的 PWA 图标。
- worker 只执行 `skipWaiting()`/`clients.claim()`，`fetch` listener 为空，
  没有 `respondWith`、`caches` 或 `cache.put`。这是刻意的 fail-closed 选择：
  服务端会话 Cookie、CSRF meta、`POST /event`、login/logout/reset 都不能被
  离线 HTML 或旧事件响应替代；当前没有 offline 模式。
- `window.__naxuiPwa` 暴露 `unsupported`、`insecure-context`、`registering`、
  `registered`、`failed` 状态，供真实浏览器断言注册路径，不把非安全上下文
  伪装成成功。

### 11.2 浏览器证据

本轮在 macOS 主机使用 pinned Nax `v0.7.4` 和 Playwright 1.65.2：

```bash
NAX_ROOT=<pinned-nax> ./scripts/test-web-e2e.sh --grep 'mobile viewport'
NAX_ROOT=<pinned-nax> NAXUI_WEB_SMOKE_PORT=8190 \
  NAXUI_WEB_SMOKE_SECURE_PORT=8191 ./tests/smoke/web_smoke.sh
NAX_ROOT=<pinned-nax> ./tests/smoke/mobile_native_blocker.sh
```

移动子集的实际结果：

- Chromium、Firefox、WebKit 都在 `390×844` + `hasTouch: true` 下通过真实
  `page.touchscreen.tap()`，点击 `+1` 后服务器返回 `count 1`；
- 三引擎都断言 viewport meta、无横向溢出、body `16px` padding、safe-area
  CSS、44 px 命中目标、输入/滚动/a11y 和 PWA 注册；
- Chromium 额外通过 `Input.dispatchTouchEvent` 拖动滚动容器，确认
  `scrollTop > 0` 且页面 `scroll-total` 同步；并通过
  `Emulation.setSafeAreaInsetsOverride` 注入 `top=47,right=0,bottom=34,left=0`，
  computed padding 为 `47px/16px/34px/16px`；
- worker 注册后刷新页面，触控 `+1` 仍发送 64 hex `X-CSRF-Token`，会话
  Cookie 不轮换，reload 后仍为 `count 1`；
- 认证 fixture 的登录页也完成 worker 注册，之后真实登录、`+1`、登出通过；
- 移动子集结果：`10 passed, 2 skipped`（仅 Chromium 的 safe-area 注入在另外
  两个引擎显式 skip）。

截图由同一次 Playwright Chromium 运行以 `390×844` viewport 捕获，已提交为
`docs/screenshots/web/naxui-mobile-pwa-390x844.png`。`web_smoke.sh` 另外用
真实 HTTP server 验证 manifest 200、`application/manifest+json`、图标 3 个
PNG 和 worker 的 `no-cache`/`Service-Worker-Allowed: /`/无缓存关键字。

### 11.3 iOS/Android native blocker（精确）

pinned Nax 的 CLI help 和 `--target` 错误都只列出六个 target：
`linux_amd64`、`linux_arm64`、`linux_riscv64`、`darwin_amd64`、
`darwin_arm64`、`windows_amd64`。实际尝试：

```text
$ nax build --target ios_arm64 tests/web_e2e/web_e2e.n -o /tmp/ios
Invalid target: ios_arm64
Available targets: linux_amd64, linux_arm64, linux_riscv64, darwin_amd64, darwin_arm64, windows_amd64
exit=1

$ nax build --target android_arm64 tests/web_e2e/web_e2e.n -o /tmp/android
Invalid target: android_arm64
Available targets: linux_amd64, linux_arm64, linux_riscv64, darwin_amd64, darwin_arm64, windows_amd64
exit=1

$ BUILD_OS=ios BUILD_ARCH=arm64 nax build tests/web_e2e/web_e2e.n -o /tmp/ios-env
Assert (false) failed: only support compiles to os linux/darwin/windows
```

工具链 `lib/` 下只有上述六个平台目录，没有 `lib/ios_*` 或 `lib/android_*`
runtime/sysroot。因此当前缺少 iOS/Android native target、runtime、linker、
UIKit/Android UI 后端、原生输入/IME、mobile GPU 和 App Store/Play 打包路径。
`tests/smoke/mobile_native_blocker.sh` 每次 Web E2E 前真实重跑这些检查；不能
把本节的浏览器/PWA 结果写成 native mobile 支持。

### 11.4 仍未覆盖

- 没有真实 iPhone/iPad/Android 设备、软键盘、触控 IME、横竖屏切换、缩放、
  平板视口或浏览器版本矩阵；证据是 Playwright 390×844 模拟视口；
- 没有 offline service worker 缓存，也没有安装提示 UI、推送、后台同步、
  File System Access 或应用商店包；
- PWA manifest/service worker 的可用性取决于宿主浏览器的 safe context 和
  standalone 支持，不能保证每个移动浏览器都提供相同安装行为；
- 真实 Safari 仍需当前 macOS Aqua 会话手动验证，Playwright WebKit 不能替代
  真实 Safari/iOS Safari 证据。
