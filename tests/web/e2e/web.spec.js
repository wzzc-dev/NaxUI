const fs = require("node:fs");
const path = require("node:path");
const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const EVIDENCE_DIR = path.resolve("test-results", "screenshots");

let servers;
let urls;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  fs.mkdirSync(EVIDENCE_DIR, { recursive: true });
  servers = {
    counter: await startServer("web_counter", BIN_DIR),
    todo: await startServer("todo", BIN_DIR),
    scroll: await startServer("web_scroll", BIN_DIR),
    fixture: await startServer("web_e2e", BIN_DIR),
    widgets: await startServer("web_widgets", BIN_DIR),
    expiry: await startServer("web_e2e", BIN_DIR, ["5"]),
    secure: await startServer("web_e2e", BIN_DIR, ["1800", "secure"]),
  };
  urls = {
    counter: servers.counter.url,
    todo: servers.todo.url,
    scroll: servers.scroll.url,
    fixture: servers.fixture.url,
    widgets: servers.widgets.url,
    expiry: servers.expiry.url,
    secure: servers.secure.url,
  };
});

test.afterAll(async () => {
  if (!servers) return;
  await Promise.all(Object.values(servers).map((server) => server.stop()));
});

function trackPageErrors(page, testInfo) {
  const errors = testInfo._naxuiErrors || [];
  testInfo._naxuiErrors = errors;
  page.on("console", (message) => {
    if (message.type() === "error") {
      errors.push(`console.error: ${message.text()}`);
    }
  });
  page.on("pageerror", (error) => {
    errors.push(`pageerror: ${error.message}`);
  });
  page.on("requestfailed", (request) => {
    if (request.url().startsWith("data:")) return;
    const failure = request.failure();
    errors.push(
      `requestfailed: ${request.method()} ${request.url()} ${failure ? failure.errorText : ""}`,
    );
  });
  page.on("response", (response) => {
    if (response.status() >= 400) {
      errors.push(`HTTP ${response.status()}: ${response.url()}`);
    }
  });
  return errors;
}

test.beforeEach(async ({ page }, testInfo) => {
  trackPageErrors(page, testInfo);
});

test.afterEach(async ({}, testInfo) => {
  expect(testInfo._naxuiErrors || [], "browser console/network errors").toEqual([]);
});

async function capture(page, testInfo, name, fullPage = true) {
  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-${name}.png`),
    fullPage,
  });
}

async function sessionCookieFor(context, url) {
  const cookies = await context.cookies(url);
  return cookies.find((cookie) => cookie.name === "naxui_session")?.value;
}

function sessionCookieFromHeaders(response) {
  const setCookie = response.headers.get("set-cookie") || "";
  return setCookie.match(/naxui_session=([0-9a-f]{64})/)?.[1];
}

function csrfTokenFromHtml(html) {
  return html.match(
    /<meta name="naxui-csrf-token" content="([0-9a-f]{64})">/,
  )?.[1];
}

async function openSession(server) {
  const response = await fetch(server.url);
  const html = await response.text();
  return {
    cookie: sessionCookieFromHeaders(response),
    csrf: csrfTokenFromHtml(html),
    setCookie: response.headers.get("set-cookie") || "",
    headers: response.headers,
  };
}

async function sessionPage(server, cookie) {
  const response = await fetch(server.url, {
    headers: { Cookie: `naxui_session=${cookie}` },
  });
  const html = await response.text();
  return {
    html,
    csrf: csrfTokenFromHtml(html),
    setCookie: response.headers.get("set-cookie") || "",
  };
}

async function sessionCount(server, cookie) {
  const page = await sessionPage(server, cookie);
  const match = page.html.match(/count (\d+)/);
  return match ? Number(match[1]) : NaN;
}

function stateChangeHeaders(cookie, csrf, { origin, referer } = {}) {
  const headers = {
    "Content-Type": "application/x-www-form-urlencoded",
    Cookie: `naxui_session=${cookie}`,
  };
  if (csrf !== null) headers["X-CSRF-Token"] = csrf;
  if (origin !== undefined) headers.Origin = origin;
  if (referer !== undefined) headers.Referer = referer;
  return headers;
}

async function postEvent(server, cookie, csrf, options = {}) {
  const response = await fetch(new URL("/event", server.url), {
    method: "POST",
    headers: stateChangeHeaders(cookie, csrf, options),
    body: options.body || "path=0.2.1.0&event=click&value=",
  });
  return {
    status: response.status,
    body: await response.text(),
    setCookie: response.headers.get("set-cookie") || "",
    headers: response.headers,
  };
}

async function resetSession(server, cookie, csrf, { origin, referer } = {}) {
  const response = await fetch(new URL("/session/reset", server.url), {
    method: "POST",
    headers: stateChangeHeaders(cookie, csrf, { origin, referer }),
  });
  return {
    status: response.status,
    body: await response.text(),
    setCookie: response.headers.get("set-cookie") || "",
    cookie: sessionCookieFromHeaders(response),
    headers: response.headers,
  };
}

function expectSecurityHeaders(headers, label) {
  expect(headers.get("x-frame-options"), label).toBe("DENY");
  expect(headers.get("referrer-policy"), label).toBe("same-origin");
  expect(headers.get("permissions-policy"), label).toBe(
    "camera=(), microphone=(), geolocation=()",
  );
  const csp = headers.get("content-security-policy") || "";
  expect(csp, label).toContain("default-src 'self'");
  expect(csp, label).toContain("frame-ancestors 'none'");
}

function headerValue(headers, name) {
  if (headers && typeof headers.get === "function") {
    return headers.get(name);
  }
  return headers?.[name.toLowerCase()] ?? null;
}

function expectResourceHeaders(headers, label, expectedCache) {
  expect(headerValue(headers, "x-content-type-options"), label).toBe(
    "nosniff",
  );
  expect(headerValue(headers, "referrer-policy"), label).toBe("same-origin");
  expect(headerValue(headers, "x-frame-options"), label).toBe("DENY");
  expect(headerValue(headers, "permissions-policy"), label).toBe(
    "camera=(), microphone=(), geolocation=()",
  );
  expect(headerValue(headers, "cache-control"), label).toBe(expectedCache);
  expect(headerValue(headers, "content-security-policy"), label).toBeNull();
}

async function expectRendered(page, title) {
  await expect(page).toHaveTitle(title);
  await expect(page.locator("#naxui-root")).toHaveCount(1);
  const body = await page.locator("body").innerText();
  expect(body.length, "blank page").toBeGreaterThan(80);
  return body;
}

async function markKeyedNodes(page) {
  await page.evaluate(() => {
    window.__naxuiKeyedIdentity = {};
    for (const el of document.querySelectorAll(
      '[data-key^="keyed-item-"]',
    )) {
      window.__naxuiKeyedIdentity[el.getAttribute("data-key")] = el;
    }
    window.__naxuiPatchStats = { patched: 0, fallback: 0, lastMode: "none" };
  });
}

async function keyedListState(page) {
  return page.evaluate(() => {
    const list = document.querySelector('[data-key="keyed-list"]');
    const rows = list
      ? Array.from(list.children).filter((el) =>
          (el.getAttribute("data-key") || "").startsWith("keyed-item-"),
        )
      : [];
    const keys = rows.map((el) => el.getAttribute("data-key"));
    const labels = rows.map((el) => {
      const text = el.querySelector(".nax-text");
      return text ? text.textContent : "";
    });
    const same = {};
    for (const [key, el] of Object.entries(window.__naxuiKeyedIdentity || {})) {
      same[key] = document.querySelector(`[data-key="${key}"]`) === el;
    }
    return { keys, labels, same, stats: window.__naxuiPatchStats };
  });
}

test("security: CSRF, same-origin checks, rotation, secure cookie", async () => {
  const origin = new URL(urls.fixture).origin;
  const defaults = await openSession(servers.fixture);
  expect(defaults.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(defaults.csrf).toMatch(/^[0-9a-f]{64}$/);
  expect(defaults.setCookie).toContain("Path=/");
  expect(defaults.setCookie).toContain("HttpOnly");
  expect(defaults.setCookie).toContain("SameSite=Lax");
  expect(defaults.setCookie).not.toContain("Secure");
  expect(defaults.setCookie).toContain("Max-Age=1800");
  expectSecurityHeaders(defaults.headers, "default GET /");

  const health = await fetch(new URL("/health", servers.fixture.url));
  expect(health.status).toBe(200);
  expect(await health.text()).toBe("ok");
  expect(health.headers.get("set-cookie")).toBeNull();
  expectResourceHeaders(health.headers, "GET /health", "no-store");

  const missingRoute = await fetch(
    new URL("/definitely-missing", servers.fixture.url),
  );
  expect(missingRoute.status).toBe(404);
  expectResourceHeaders(
    missingRoute.headers,
    "unmatched route 404",
    "no-store",
  );

  const invalidAsset = await fetch(
    new URL("/asset?path=../README.md", servers.fixture.url),
  );
  expect(invalidAsset.status).toBe(404);
  expectResourceHeaders(
    invalidAsset.headers,
    "invalid asset 404",
    "no-store",
  );

  const legal = await openSession(servers.fixture);
  const legalResponse = await postEvent(
    servers.fixture,
    legal.cookie,
    legal.csrf,
    { origin },
  );
  expect(legalResponse.status).toBe(200);
  expect(legalResponse.body).toContain("count 1");
  expect(legalResponse.setCookie).toBe("");
  expectSecurityHeaders(legalResponse.headers, "POST /event");
  expect(await sessionCount(servers.fixture, legal.cookie)).toBe(1);

  const emptyPathSession = await openSession(servers.fixture);
  const emptyPath = await postEvent(
    servers.fixture,
    emptyPathSession.cookie,
    emptyPathSession.csrf,
    { origin, body: "event=click&value=" },
  );
  expect(emptyPath.status).toBe(400);
  expect(emptyPath.body).toBe("missing path");
  expect(emptyPath.setCookie).toBe("");
  expectSecurityHeaders(emptyPath.headers, "POST /event missing path");

  const missingSession = await openSession(servers.fixture);
  const missing = await postEvent(
    servers.fixture,
    missingSession.cookie,
    null,
    { origin },
  );
  expect(missing.status).toBe(403);
  expect(missing.body).toBe("forbidden: missing CSRF token");
  expect(missing.setCookie).toBe("");
  expectSecurityHeaders(missing.headers, "rejected POST /event");
  expect(await sessionCount(servers.fixture, missingSession.cookie)).toBe(0);

  const missingResetSession = await openSession(servers.fixture);
  const missingReset = await resetSession(
    servers.fixture,
    missingResetSession.cookie,
    null,
    { origin },
  );
  expect(missingReset.status).toBe(403);
  expect(missingReset.body).toBe("forbidden: missing CSRF token");
  expect(missingReset.setCookie).toBe("");
  expect(await sessionCount(servers.fixture, missingResetSession.cookie)).toBe(
    0,
  );

  const forged = await openSession(servers.fixture);
  const forgedToken =
    forged.csrf === "a".repeat(64) ? "b".repeat(64) : "a".repeat(64);
  const forgedResponse = await postEvent(
    servers.fixture,
    forged.cookie,
    forgedToken,
    { origin },
  );
  expect(forgedResponse.status).toBe(403);
  expect(forgedResponse.body).toBe("forbidden: invalid CSRF token");
  expect(await sessionCount(servers.fixture, forged.cookie)).toBe(0);

  const sessionA = await openSession(servers.fixture);
  const sessionB = await openSession(servers.fixture);
  expect(sessionA.csrf).not.toBe(sessionB.csrf);
  const crossed = await postEvent(
    servers.fixture,
    sessionA.cookie,
    sessionB.csrf,
    { origin },
  );
  expect(crossed.status).toBe(403);
  expect(crossed.body).toBe("forbidden: invalid CSRF token");
  expect(crossed.setCookie).toBe("");
  expect(await sessionCount(servers.fixture, sessionA.cookie)).toBe(0);
  expect(await sessionCount(servers.fixture, sessionB.cookie)).toBe(0);

  const resetCrossA = await openSession(servers.fixture);
  const resetCrossB = await openSession(servers.fixture);
  const crossedReset = await resetSession(
    servers.fixture,
    resetCrossA.cookie,
    resetCrossB.csrf,
    { origin },
  );
  expect(crossedReset.status).toBe(403);
  expect(crossedReset.body).toBe("forbidden: invalid CSRF token");
  expect(crossedReset.setCookie).toBe("");
  expect(await sessionCount(servers.fixture, resetCrossA.cookie)).toBe(0);
  expect(await sessionCount(servers.fixture, resetCrossB.cookie)).toBe(0);

  const crossOrigin = await openSession(servers.fixture);
  const crossOrigins = [
    "http://evil.example",
    `https://127.0.0.1:${servers.fixture.port}`,
    `http://127.0.0.1:${servers.fixture.port + 1}`,
  ];
  for (const candidate of crossOrigins) {
    const response = await postEvent(
      servers.fixture,
      crossOrigin.cookie,
      crossOrigin.csrf,
      { origin: candidate },
    );
    expect(response.status, candidate).toBe(403);
    expect(response.body, candidate).toBe(
      "forbidden: cross-origin state-changing request",
    );
  }
  expect(await sessionCount(servers.fixture, crossOrigin.cookie)).toBe(0);

  const refererSession = await openSession(servers.fixture);
  const forbiddenReferer = await postEvent(
    servers.fixture,
    refererSession.cookie,
    refererSession.csrf,
    { referer: "http://evil.example/attack" },
  );
  expect(forbiddenReferer.status).toBe(403);
  expect(forbiddenReferer.body).toBe(
    "forbidden: cross-origin state-changing request",
  );
  const allowedReferer = await postEvent(
    servers.fixture,
    refererSession.cookie,
    refererSession.csrf,
    { referer: `${origin}/fixture` },
  );
  expect(allowedReferer.status).toBe(200);
  expect(allowedReferer.body).toContain("count 1");

  const noOriginSession = await openSession(servers.fixture);
  const noOrigin = await postEvent(
    servers.fixture,
    noOriginSession.cookie,
    noOriginSession.csrf,
  );
  expect(noOrigin.status).toBe(200);
  expect(noOrigin.body).toContain("count 1");

  const beforeReset = await openSession(servers.fixture);
  const reset = await resetSession(
    servers.fixture,
    beforeReset.cookie,
    beforeReset.csrf,
    { origin },
  );
  expect(reset.status).toBe(200);
  expect(reset.body).toContain("count 0");
  expect(reset.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(reset.cookie).not.toBe(beforeReset.cookie);
  expectSecurityHeaders(reset.headers, "POST /session/reset");
  const rotated = await sessionPage(servers.fixture, reset.cookie);
  expect(rotated.csrf).toMatch(/^[0-9a-f]{64}$/);
  expect(rotated.csrf).not.toBe(beforeReset.csrf);

  const staleToken = await postEvent(
    servers.fixture,
    reset.cookie,
    beforeReset.csrf,
    { origin },
  );
  expect(staleToken.status).toBe(403);
  expect(staleToken.body).toBe("forbidden: invalid CSRF token");
  expect(await sessionCount(servers.fixture, reset.cookie)).toBe(0);

  const staleReset = await resetSession(
    servers.fixture,
    beforeReset.cookie,
    beforeReset.csrf,
    { origin },
  );
  expect(staleReset.status).toBe(403);
  expect(staleReset.body).toBe("forbidden: unknown or expired session");
  expect(staleReset.setCookie).toBe("");
  expect(await sessionCount(servers.fixture, reset.cookie)).toBe(0);

  const secure = await openSession(servers.secure);
  expect(secure.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(secure.csrf).toMatch(/^[0-9a-f]{64}$/);
  expectSecurityHeaders(secure.headers, "secure GET /");
  expect(secure.setCookie).toMatch(
    /^naxui_session=[0-9a-f]{64}; Path=\/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800$/,
  );
  const secureOrigin = `https://127.0.0.1:${servers.secure.port}`;
  const securePost = await postEvent(
    servers.secure,
    secure.cookie,
    secure.csrf,
    { origin: secureOrigin },
  );
  expect(securePost.status).toBe(200);
  expect(securePost.body).toContain("count 1");
  expectSecurityHeaders(securePost.headers, "secure POST /event");

  const secureReset = await resetSession(
    servers.secure,
    secure.cookie,
    secure.csrf,
    { origin: secureOrigin },
  );
  expect(secureReset.status).toBe(200);
  expect(secureReset.body).toContain("count 0");
  expect(secureReset.setCookie).toMatch(
    /^naxui_session=[0-9a-f]{64}; Path=\/; HttpOnly; SameSite=Lax; Secure; Max-Age=1800$/,
  );
  expect(secureReset.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(secureReset.cookie).not.toBe(secure.cookie);
});

test("counter: click, controlled input, focus/caret, centering", async ({
  page,
}, testInfo) => {
  await page.goto(urls.counter, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Web Counter");
  expect(body).toContain("NaxUI · Web Counter");

  const number = page.locator('[data-path="0.2.0"]');
  const initial = Number((await number.innerText()).trim());
  expect(Number.isFinite(initial), "counter starts with a number").toBe(true);

  await page.getByRole("button", { name: "+1" }).click();
  await expect(number).toHaveText(String(initial + 1));
  await page.getByRole("button", { name: "Reset" }).click();
  await expect(number).toHaveText("0");

  const input = page.getByRole("textbox", { name: "你的名字" });
  await input.click();
  await input.fill("NaxUI");
  await expect(page.locator('[data-path="0.4.2"]')).toHaveText("你好，NaxUI！");
  await expect(input).toHaveValue("NaxUI");
  await expect
    .poll(() => input.evaluate((el) => document.activeElement === el))
    .toBe(true);

  await input.evaluate((el) => {
    el.focus();
    el.setSelectionRange(2, 2);
  });
  await page.keyboard.type("X");
  await expect(page.locator('[data-path="0.4.2"]')).toHaveText("你好，NaXxUI！");
  await expect
    .poll(() =>
      input.evaluate((el) => [
        el.value,
        document.activeElement === el,
        el.selectionStart,
        el.selectionEnd,
      ]),
    )
    .toEqual(["NaXxUI", true, 3, 3]);

  const centering = await page.evaluate(() => {
    const node = document.querySelector('[data-path="0.2.0"]');
    const card = document.querySelector('[data-path="0.2"]');
    const nodeRect = node.getBoundingClientRect();
    const cardRect = card.getBoundingClientRect();
    return {
      delta: Math.abs(
        nodeRect.left + nodeRect.width / 2 - (cardRect.left + cardRect.width / 2),
      ),
      textAlign: getComputedStyle(node).textAlign,
      display: getComputedStyle(card).display,
    };
  });
  expect(centering.display).toBe("flex");
  expect(centering.textAlign).toBe("center");
  expect(centering.delta).toBeLessThanOrEqual(1.5);

  await capture(page, testInfo, "counter");
});

test("render updates patch compatible trees without replacing the root", async ({
  page,
}) => {
  await page.goto(urls.counter, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Web Counter");

  await page.evaluate(() => {
    window.__naxuiRootIdentity = document.getElementById("naxui-root");
    window.__naxuiRootIdentity.__naxuiIdentityMarker = "kept";
    window.__naxuiStyleIdentity = document.querySelector(
      'style[data-naxui-dynamic="1"]',
    );
    window.__naxuiStyleIdentity.__naxuiStyleMarker = "kept";
    window.__naxuiPatchStats = { patched: 0, fallback: 0, lastMode: "none" };
  });

  const number = page.locator('[data-path="0.2.0"]');
  const initial = Number((await number.innerText()).trim());
  await page.getByRole("button", { name: "+1" }).click();
  await expect(number).toHaveText(String(initial + 1));

  const result = await page.evaluate(() => {
    const root = document.getElementById("naxui-root");
    const style = document.querySelector('style[data-naxui-dynamic="1"]');
    return {
      sameRoot: root === window.__naxuiRootIdentity,
      rootMarker: root.__naxuiIdentityMarker,
      sameStyle: style === window.__naxuiStyleIdentity,
      styleMarker: style.__naxuiStyleMarker,
      dynamicStyles: document.querySelectorAll('style[data-naxui-dynamic="1"]')
        .length,
      stats: window.__naxuiPatchStats,
    };
  });
  expect(result.sameRoot).toBe(true);
  expect(result.rootMarker).toBe("kept");
  expect(result.sameStyle).toBe(true);
  expect(result.styleMarker).toBe("kept");
  expect(result.dynamicStyles).toBe(1);
  expect(result.stats.lastMode).toBe("patched");
  expect(result.stats.patched).toBeGreaterThan(0);
  expect(result.stats.fallback).toBe(0);
});

test("render updates fall back on shape changes without style accumulation", async ({
  page,
}) => {
  await page.goto(urls.todo, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Todo");

  await page.evaluate(() => {
    window.__naxuiRootIdentity = document.getElementById("naxui-root");
    window.__naxuiRootIdentity.__naxuiIdentityMarker = "old";
    window.__naxuiPatchStats = { patched: 0, fallback: 0, lastMode: "none" };
  });

  await page.getByPlaceholder("要做什么？").fill("结构变化回退测试");
  await page.getByRole("button", { name: "添加" }).click();
  await expect(page.locator("body")).toContainText("4 项 · 3 项未完成");
  await expect(
    page.getByRole("checkbox", { name: "结构变化回退测试" }),
  ).not.toBeChecked();

  const result = await page.evaluate(() => {
    const root = document.getElementById("naxui-root");
    return {
      sameRoot: root === window.__naxuiRootIdentity,
      dynamicStyles: document.querySelectorAll('style[data-naxui-dynamic="1"]')
        .length,
      stats: window.__naxuiPatchStats,
    };
  });
  expect(result.sameRoot).toBe(false);
  expect(result.dynamicStyles).toBe(1);
  expect(result.stats.fallback).toBeGreaterThan(0);
  expect(result.stats.lastMode).toBe("fallback-shape-change");
});

test("render updates preserve uncontrolled scroll positions", async ({
  page,
}) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  const scrollCard = page.locator('[data-key="scroll-card"]');
  const scroll = scrollCard.locator("[data-scroll]");
  await scroll.evaluate((el) => {
    el.scrollTop = 40;
  });
  await expect(
    scrollCard.getByText("scroll-total 40", { exact: true }),
  ).toBeVisible();

  await page
    .locator('[data-key="counter-card"]')
    .getByRole("button", { name: "+1" })
    .click();
  await expect(
    page.locator('[data-key="counter-card"]').getByText("count 1", {
      exact: true,
    }),
  ).toBeVisible();
  await expect
    .poll(() => scroll.evaluate((el) => Math.round(el.scrollTop)))
    .toBe(40);
});

test("keyed list reorder keeps node identity, text order, and patch stats", async ({
  page,
}) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Web E2E");
  await markKeyedNodes(page);

  const initial = [
    "alpha",
    "beta",
    "gamma",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
  ];
  const before = await keyedListState(page);
  expect(before.keys).toEqual(initial.map((item) => `keyed-item-${item}`));
  expect(before.labels).toEqual(initial);

  await page.getByRole("button", { name: "reorder keyed" }).click();
  const rotated = [
    "beta",
    "gamma",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
    "alpha",
  ];
  await expect
    .poll(async () => (await keyedListState(page)).keys)
    .toEqual(rotated.map((item) => `keyed-item-${item}`));

  const after = await keyedListState(page);
  expect(after.labels).toEqual(rotated);
  for (const item of initial) {
    expect(after.same[`keyed-item-${item}`], `${item} identity`).toBe(true);
  }
  expect(after.stats.lastMode).toBe("patched");
  expect(after.stats.patched).toBeGreaterThan(0);
  expect(after.stats.fallback).toBe(0);
});

test("keyed list insert and delete reuse unaffected DOM nodes", async ({
  page,
}) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Web E2E");
  await markKeyedNodes(page);

  const initial = [
    "alpha",
    "beta",
    "gamma",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
  ];
  await page.getByRole("button", { name: "insert keyed middle" }).click();
  const insertedOrder = [
    "alpha",
    "beta",
    "inserted",
    "gamma",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
  ];
  await expect
    .poll(async () => (await keyedListState(page)).keys)
    .toEqual(insertedOrder.map((item) => `keyed-item-${item}`));

  const inserted = await keyedListState(page);
  expect(inserted.labels).toEqual(insertedOrder);
  for (const item of initial) {
    expect(inserted.same[`keyed-item-${item}`], `${item} identity`).toBe(true);
  }
  expect(inserted.stats.lastMode).toBe("patched");
  expect(inserted.stats.fallback).toBe(0);

  await page.evaluate(() => {
    window.__naxuiInsertedIdentity = document.querySelector(
      '[data-key="keyed-item-inserted"]',
    );
  });
  await page.getByRole("button", { name: "remove keyed middle" }).click();
  const removedOrder = [
    "alpha",
    "beta",
    "inserted",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
  ];
  await expect
    .poll(async () => (await keyedListState(page)).keys)
    .toEqual(removedOrder.map((item) => `keyed-item-${item}`));

  const removed = await keyedListState(page);
  expect(removed.labels).toEqual(removedOrder);
  for (const item of [
    "alpha",
    "beta",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
  ]) {
    expect(removed.same[`keyed-item-${item}`], `${item} identity`).toBe(true);
  }
  expect(removed.same["keyed-item-gamma"]).toBe(false);
  expect(
    await page.evaluate(
      () =>
        document.querySelector('[data-key="keyed-item-inserted"]') ===
        window.__naxuiInsertedIdentity,
    ),
    "inserted node identity survives the later delete",
  ).toBe(true);
  expect(removed.stats.lastMode).toBe("patched");
  expect(removed.stats.patched).toBeGreaterThanOrEqual(2);
  expect(removed.stats.fallback).toBe(0);
});

test("keyed list reorder preserves focus and scroll", async ({ page }) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Web E2E");
  await markKeyedNodes(page);

  const list = page.locator('[data-key="keyed-list"]');
  const moveBeta = page
    .locator('[data-key="keyed-item-beta"]')
    .getByRole("button", { name: "move beta" });
  await moveBeta.evaluate((el) => {
    window.__naxuiBetaMoveIdentity = el;
  });
  await moveBeta.evaluate((el) => el.focus({ preventScroll: true }));
  await list.evaluate((el) => {
    el.scrollTop = 10;
  });
  await expect.poll(() => list.evaluate((el) => Math.round(el.scrollTop))).toBe(
    10,
  );

  await page.keyboard.press("Enter");
  const movedOrder = [
    "beta",
    "alpha",
    "gamma",
    "delta",
    "epsilon",
    "zeta",
    "eta",
    "theta",
  ];
  await expect
    .poll(async () => (await keyedListState(page)).keys)
    .toEqual(movedOrder.map((item) => `keyed-item-${item}`));

  const focus = await page.evaluate(() => {
    const active = document.activeElement;
    return {
      same: active === window.__naxuiBetaMoveIdentity,
      key: active?.closest("[data-key]")?.getAttribute("data-key") || "",
      text: active?.textContent || "",
    };
  });
  expect(focus).toEqual({
    same: true,
    key: "keyed-item-beta",
    text: "move beta",
  });
  await expect.poll(() => list.evaluate((el) => Math.round(el.scrollTop))).toBe(
    10,
  );
  const state = await keyedListState(page);
  expect(state.same["keyed-item-beta"]).toBe(true);
  expect(state.stats.lastMode).toBe("patched");
  expect(state.stats.patched).toBeGreaterThan(0);
  expect(state.stats.fallback).toBe(0);
});

test("keyed reconciler fails closed for duplicate keys", async ({ page }) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Web E2E");

  const result = await page.evaluate(() => {
    const oldRoot = document.createElement("div");
    oldRoot.innerHTML =
      '<span data-key="duplicate">first</span>' +
      '<span data-key="duplicate">second</span>';
    const nextRoot = document.createElement("div");
    nextRoot.innerHTML =
      '<span data-key="duplicate">first</span>' +
      '<span data-key="duplicate">second</span>';
    const before = Array.from(oldRoot.children);
    const patched = window.__naxuiReconciler.patchCompatibleNode(
      oldRoot,
      nextRoot,
      true,
    );
    return {
      patched,
      sameNodes:
        oldRoot.children[0] === before[0] &&
        oldRoot.children[1] === before[1],
      text: oldRoot.textContent,
    };
  });
  expect(result.patched).toBe(false);
  expect(result.sameNodes).toBe(true);
  expect(result.text).toBe("firstsecond");
});

test("keyed reconciler reorders mixed keyed and unkeyed children in place", async ({
  page,
}) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  await expectRendered(page, "NaxUI Web E2E");

  const result = await page.evaluate(() => {
    const oldRoot = document.createElement("div");
    oldRoot.innerHTML =
      '<span data-key="alpha">alpha</span>' +
      '<span data-unkeyed="middle">middle</span>' +
      '<span data-key="beta">beta</span>';
    const nextRoot = document.createElement("div");
    nextRoot.innerHTML =
      '<span data-key="beta">beta</span>' +
      '<span data-key="alpha">alpha</span>' +
      '<span data-unkeyed="middle">middle</span>';
    const alpha = oldRoot.querySelector('[data-key="alpha"]');
    const beta = oldRoot.querySelector('[data-key="beta"]');
    const middle = oldRoot.querySelector("[data-unkeyed]");
    let clicks = 0;
    beta.addEventListener("click", () => {
      clicks += 1;
    });
    const patched = window.__naxuiReconciler.patchCompatibleNode(
      oldRoot,
      nextRoot,
      true,
    );
    beta.click();
    return {
      patched,
      order: Array.from(oldRoot.children).map((el) => el.textContent),
      sameAlpha:
        oldRoot.querySelector('[data-key="alpha"]') === alpha,
      sameBeta: oldRoot.querySelector('[data-key="beta"]') === beta,
      sameMiddle: oldRoot.querySelector("[data-unkeyed]") === middle,
      clicks,
    };
  });
  expect(result.patched).toBe(true);
  expect(result.order).toEqual(["beta", "alpha", "middle"]);
  expect(result.sameAlpha).toBe(true);
  expect(result.sameBeta).toBe(true);
  expect(result.sameMiddle).toBe(true);
  expect(result.clicks).toBe(1);
});

test("todo: checked state, add, remove, labels", async ({ page }, testInfo) => {
  await page.goto(urls.todo, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Todo");
  expect(body).toContain("3 项 · 2 项未完成");

  const done = page.getByRole("checkbox", { name: "读完 NaxUI README" });
  await expect(done).toBeChecked();
  const second = page.getByRole("checkbox", { name: "写一个计数器" });
  await expect(second).not.toBeChecked();
  await second.click();
  await expect(page.locator("body")).toContainText("3 项 · 1 项未完成");
  await expect(
    page.getByRole("checkbox", { name: "写一个计数器" }),
  ).toBeChecked();

  const draft = page.getByPlaceholder("要做什么？");
  await draft.fill("跨浏览器测试");
  await page.getByRole("button", { name: "添加" }).click();
  await expect(page.locator("body")).toContainText("4 项 · 2 项未完成");
  const added = page.getByRole("checkbox", { name: "跨浏览器测试" });
  await expect(added).not.toBeChecked();
  await expect(added).toHaveAttribute("aria-label", "跨浏览器测试");

  await page.getByRole("button", { name: "删除" }).last().click();
  await expect(added).toHaveCount(0);
  await expect(page.locator("body")).toContainText("3 项 · 1 项未完成");

  await capture(page, testInfo, "todo");
});

test("fixture: disabled, checkbox, scroll, a11y, multiline, alignment", async ({
  page,
}, testInfo) => {
  await page.goto(urls.fixture, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Web E2E");
  expect(body).toContain("count 0");
  expect(body).toContain("scroll-total 0");

  const counter = page.locator('[data-key="counter-card"]');
  await counter.getByRole("button", { name: "+1" }).click();
  await expect(counter.getByText("count 1", { exact: true })).toBeVisible();

  const disabled = counter.getByRole("button", { name: "Disabled action" });
  await expect(disabled).toBeDisabled();
  await disabled.evaluate((el) => el.click());
  await expect(
    counter.getByText("disabled-clicks 0", { exact: true }),
  ).toBeVisible();

  const form = page.locator('[data-key="form-card"]');
  const name = form.getByRole("textbox", { name: "Name field" });
  await name.fill("NaxUI");
  await expect(form.getByText("name NaxUI", { exact: true })).toBeVisible();
  await expect
    .poll(() => name.evaluate((el) => document.activeElement === el))
    .toBe(true);

  const notes = form.getByRole("textbox", { name: "Notes field" });
  await notes.fill("first\nsecond");
  await expect(form.getByText("notes length 12", { exact: true })).toBeVisible();
  await expect(notes).toHaveValue("first\nsecond");
  await expect
    .poll(() => notes.evaluate((el) => document.activeElement === el))
    .toBe(true);

  const disabledInput = form.getByRole("textbox", { name: "Disabled input" });
  await expect(disabledInput).toBeDisabled();

  const state = page.locator('[data-key="state-card"]');
  const checkbox = state.getByRole("checkbox", { name: "Done checkbox" });
  await expect(checkbox).not.toBeChecked();
  await expect(checkbox).toHaveAttribute("aria-description", "toggle done");
  await checkbox.click();
  await expect(state.getByText("checkbox on", { exact: true })).toBeVisible();
  await expect(state.getByRole("checkbox", { name: "Done checkbox" })).toBeChecked();
  await state.getByRole("checkbox", { name: "Done checkbox" }).click();
  await expect(state.getByText("checkbox off", { exact: true })).toBeVisible();

  await expect(state).toHaveAttribute("role", "group");
  await expect(state).toHaveAttribute("aria-label", "Controls");
  await expect(state).toHaveAttribute("aria-description", "state controls");
  const progress = state.getByRole("progressbar", { name: "Progress" });
  await expect(progress).toHaveAttribute("aria-valuenow", "42");
  await expect(progress).toHaveAttribute("aria-description", "forty two percent");
  await expect(state.getByRole("separator")).toHaveAttribute(
    "aria-label",
    "Divider",
  );

  const scrollCard = page.locator('[data-key="scroll-card"]');
  const scroll = scrollCard.locator("[data-scroll]");
  const scrollPath = await scroll.getAttribute("data-path");
  const csrfToken = await page
    .locator('meta[name="naxui-csrf-token"]')
    .getAttribute("content");
  expect(csrfToken).toMatch(/^[0-9a-f]{64}$/);
  const scrollRequests = [];
  const scrollCsrfTokens = [];
  page.on("request", (request) => {
    if (request.method() === "POST" && request.url().endsWith("/event")) {
      scrollRequests.push(request.postData());
      const headers = request.headers();
      scrollCsrfTokens.push(
        headers["x-csrf-token"] || headers["X-CSRF-Token"],
      );
    }
  });
  await scroll.evaluate((el) => {
    el.scrollTop = 40;
  });
  await expect(
    scrollCard.getByText("scroll-total 40", { exact: true }),
  ).toBeVisible();
  await page.waitForTimeout(500);
  expect(scrollRequests).toEqual([
    `path=${scrollPath}&event=scroll&value=40`,
  ]);
  expect(scrollCsrfTokens).toEqual([csrfToken]);
  await expect
    .poll(() => scroll.evaluate((el) => el.scrollTop))
    .toBe(40);

  await scroll.evaluate((el) => {
    el.scrollTop = 80;
  });
  await expect(
    scrollCard.getByText("scroll-total 80", { exact: true }),
  ).toBeVisible();
  await page.waitForTimeout(500);
  expect(scrollRequests).toHaveLength(2);
  expect(scrollRequests[1]).toBe(`path=${scrollPath}&event=scroll&value=40`);
  expect(scrollCsrfTokens).toEqual([csrfToken, csrfToken]);
  await expect
    .poll(() => scroll.evaluate((el) => el.scrollTop))
    .toBe(80);

  const alignment = await page.evaluate(() => {
    const card = document.querySelector('[data-key="alignment-card"]');
    const text = card.querySelector(".nax-text");
    const row = card.querySelector(".nax-row");
    const cardRect = card.getBoundingClientRect();
    const textRect = text.getBoundingClientRect();
    const rowRect = row.getBoundingClientRect();
    return {
      textDelta: Math.abs(
        textRect.left -
          (cardRect.left + (cardRect.width - textRect.width) / 2),
      ),
      rowDelta: Math.abs(
        rowRect.left - (cardRect.left + (cardRect.width - rowRect.width) / 2),
      ),
      textAlign: getComputedStyle(text).textAlign,
      textWidth: textRect.width,
      rowWidth: rowRect.width,
    };
  });
  expect(alignment.textAlign).toBe("center");
  expect(alignment.textWidth).toBeCloseTo(400, 0);
  expect(alignment.rowWidth).toBeCloseTo(300, 0);
  expect(alignment.textDelta).toBeLessThanOrEqual(1.5);
  expect(alignment.rowDelta).toBeLessThanOrEqual(1.5);

  await capture(page, testInfo, "fixture");
});

test("widgets: tabs, table rows, and the 10k virtual window", async ({
  page,
}, testInfo) => {
  await page.goto(urls.widgets, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Widget E2E");
  expect(body).toContain("tab-selected 0");

  const overview = page.getByRole("tab", { name: "Overview" });
  const details = page.getByRole("tab", { name: "Details" });
  await expect(page.getByRole("tab")).toHaveCount(2);
  await expect(overview).toHaveAttribute("aria-selected", "true");
  await expect(details).toHaveAttribute("aria-selected", "false");
  await expect(page.locator(".nax-tabpanel").nth(0)).toBeVisible();
  await expect(page.locator(".nax-tabpanel").nth(1)).toBeHidden();

  await details.click();
  await expect(page.locator("body")).toContainText("tab-selected 1");
  await expect(details).toHaveAttribute("aria-selected", "true");
  await expect(overview).toHaveAttribute("aria-selected", "false");
  await expect(page.locator(".nax-tabpanel").nth(0)).toBeHidden();
  await expect(page.locator(".nax-tabpanel").nth(1)).toBeVisible();
  await expect(page.getByText("details panel", { exact: true })).toBeVisible();

  const table = page.locator("table.nax-table");
  await expect(table).toHaveCount(1);
  await expect(table.locator("thead th")).toHaveCount(3);
  await expect(table.locator("tbody tr")).toHaveCount(3);
  await expect(table.locator("tbody tr").first().locator("td").first()).toHaveCSS(
    "text-align",
    "start",
  );
  await expect(table.locator("tbody tr").first().locator("td").last()).toHaveCSS(
    "text-align",
    "end",
  );
  await table
    .locator("tbody tr")
    .filter({ hasText: "Ada Lovelace" })
    .click();
  await expect(page.getByText("row-click 0", { exact: true })).toBeVisible();

  const list = page.locator(".nax-virtual-list");
  await expect(list).toHaveCount(1);
  await expect(list).toHaveAttribute("data-virtual-count", "10000");
  await expect(list).toHaveAttribute("data-scroll", "1");
  await expect(page.getByText("visible 0-9 (10 rows)", { exact: true })).toBeVisible();
  await expect(list.locator(".nax-virtual-row")).toHaveCount(10);
  await expect(list.locator(".nax-virtual-inner")).toHaveCSS(
    "height",
    "300000px",
  );

  await list.evaluate((el) => {
    el.scrollTop = 600;
  });
  await expect(page.getByText("visible 18-29 (12 rows)", { exact: true })).toBeVisible();
  await expect(list.locator(".nax-virtual-row")).toHaveCount(12);
  await expect(list.locator(".nax-virtual-row").first()).toHaveAttribute(
    "data-virtual-row",
    "18",
  );
  await expect(list.locator(".nax-virtual-row").last()).toHaveAttribute(
    "data-virtual-row",
    "29",
  );
  await expect(list).toHaveAttribute("data-scroll-y", "600");
  await expect
    .poll(() => list.evaluate((el) => el.scrollTop))
    .toBe(600);

  await capture(page, testInfo, "widgets");
});

test("form widgets: radio, switch, slider, select, and tree interactions", async ({
  page,
}, testInfo) => {
  await page.goto(urls.widgets, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Widget E2E");
  expect(body).toContain("radio-selected 0");
  expect(body).toContain("switch off");
  expect(body).toContain("slider 30");
  expect(body).toContain("select Apple");
  expect(body).toContain("tree-selected 1 tree-expanded true");

  const group = page.getByRole("radiogroup", { name: "Plan" });
  const alpha = group.getByRole("radio", { name: "Alpha" });
  const bravo = group.getByRole("radio", { name: "Bravo" });
  await expect(alpha).toHaveAttribute("aria-checked", "true");
  await expect(bravo).toHaveAttribute("aria-checked", "false");
  await bravo.click();
  await expect(page.locator("body")).toContainText("radio-selected 1");
  await expect(alpha).toHaveAttribute("aria-checked", "false");
  await expect(bravo).toHaveAttribute("aria-checked", "true");

  const notifications = page.getByRole("switch", { name: "Notifications" });
  const disabledSwitch = page.getByRole("switch", {
    name: "Disabled switch",
  });
  await expect(notifications).toHaveAttribute("aria-checked", "false");
  await notifications.click();
  await expect(page.locator("body")).toContainText("switch on");
  await expect(notifications).toHaveAttribute("aria-checked", "true");
  await notifications.focus();
  await page.keyboard.press("Space");
  await expect(page.locator("body")).toContainText("switch off");
  await expect(notifications).toBeFocused();
  await page.keyboard.press("Enter");
  await expect(page.locator("body")).toContainText("switch on");
  await expect(disabledSwitch).toBeDisabled();
  await expect(disabledSwitch).toHaveAttribute("aria-checked", "true");

  const slider = page.getByRole("slider", { name: "Volume", exact: true });
  const disabledSlider = page.getByRole("slider", {
    name: "Disabled volume",
    exact: true,
  });
  await expect(slider).toHaveAttribute("aria-valuemin", "0");
  await expect(slider).toHaveAttribute("aria-valuemax", "100");
  await expect(slider).toHaveAttribute("aria-valuenow", "30");
  await slider.fill("70");
  await expect(page.locator("body")).toContainText("slider 70");
  await expect
    .poll(() => slider.evaluate((el) => document.activeElement === el))
    .toBe(true);
  await page.keyboard.press("ArrowRight");
  await expect(page.locator("body")).toContainText("slider 75");
  await page.keyboard.press("Home");
  await expect(page.locator("body")).toContainText("slider 0");
  await page.keyboard.press("End");
  await expect(page.locator("body")).toContainText("slider 100");
  await expect(disabledSlider).toBeDisabled();

  const select = page.getByRole("combobox", { name: "Fruit", exact: true });
  await expect(select.locator("option")).toHaveCount(3);
  await expect(select).toHaveValue("0");
  await select.selectOption("1");
  await expect(page.locator("body")).toContainText("select Banana");
  await expect(select).toHaveValue("1");

  const files = page.getByRole("tree", { name: "Files" });
  const root = files.getByRole("treeitem", { name: "Root" });
  const leafA = files.getByRole("treeitem", { name: "Leaf A" });
  const leafB = files.getByRole("treeitem", { name: "Leaf B" });
  const disabledLeaf = files.getByRole("treeitem", {
    name: "Disabled leaf",
  });
  await expect(root).toHaveAttribute("aria-expanded", "true");
  await expect(root).toHaveAttribute("aria-selected", "false");
  await expect(leafA).toHaveAttribute("aria-selected", "true");
  await expect(disabledLeaf).toHaveAttribute("aria-disabled", "true");
  await expect(root.locator(".nax-tree-group")).toHaveAttribute("role", "group");

  await root.locator(".nax-tree-disclosure").click();
  await expect(page.locator("body")).toContainText("tree-expanded false");
  await expect(root).toHaveAttribute("aria-expanded", "false");
  await expect(leafA).toHaveCount(0);
  await root.locator(".nax-tree-disclosure").click();
  await expect(page.locator("body")).toContainText("tree-expanded true");
  await expect(root).toHaveAttribute("aria-expanded", "true");
  await expect(leafA).toBeVisible();

  await leafB.click();
  await expect(page.locator("body")).toContainText("tree-selected 2");
  await expect(leafB).toHaveAttribute("aria-selected", "true");
  await expect(leafA).toHaveAttribute("aria-selected", "false");

  await leafB.focus();
  await page.keyboard.press("ArrowDown");
  await expect(leafB).toBeFocused();
  await page.keyboard.press("ArrowUp");
  await expect(leafA).toBeFocused();
  await page.keyboard.press("Enter");
  await expect(page.locator("body")).toContainText("tree-selected 1");
  await expect(leafA).toHaveAttribute("aria-selected", "true");
  await page.keyboard.press("ArrowLeft");
  await expect(root).toBeFocused();
  await page.keyboard.press("ArrowRight");
  await expect(leafA).toBeFocused();

  await disabledLeaf.evaluate((el) => el.click());
  await expect(page.locator("body")).toContainText("tree-selected 1");

  await capture(page, testInfo, "form-widgets");
});

test("searchable select filters, reports no matches, and preserves original indices", async ({
  page,
}, testInfo) => {
  await page.goto(urls.widgets, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Widget E2E");
  expect(body).toContain("search Apple");

  const search = page.getByRole("combobox", {
    name: "Search fruit",
    exact: true,
  });
  const root = page.locator("[data-select-root]").filter({ has: search });
  const listbox = root.getByRole("listbox");
  const options = root.locator("[data-select-option]");
  const visibleOptions = root.locator("[data-select-option]:not([hidden])");
  const empty = root.locator("[data-select-empty]");

  await expect(search).toHaveAttribute("aria-expanded", "false");
  await search.click();
  await expect(search).toHaveAttribute("aria-expanded", "true");
  await expect(search).toHaveAttribute("aria-autocomplete", "list");
  await expect(listbox).toBeVisible();
  const controlledId = await search.getAttribute("aria-controls");
  expect(controlledId).toBeTruthy();
  await expect(listbox).toHaveAttribute("id", controlledId);
  await expect(visibleOptions).toHaveCount(4);

  await search.fill("ap");
  await expect(visibleOptions).toHaveCount(2);
  await expect(visibleOptions.nth(0)).toHaveText("Apple");
  await expect(visibleOptions.nth(1)).toHaveText("Apricot");
  await expect(empty).toBeHidden();

  await search.fill("zz");
  await expect(visibleOptions).toHaveCount(0);
  await expect(empty).toBeVisible();
  await expect(empty).toHaveText("No matches");
  await expect(search).toHaveAttribute("aria-expanded", "true");
  await expect(options).toHaveCount(4);

  await page.keyboard.press("Escape");
  await expect(search).toHaveAttribute("aria-expanded", "false");
  await expect(listbox).toBeHidden();
  await expect(search).toHaveValue("Apple");
  await expect(search).toBeFocused();

  await search.click();
  await search.fill("AP");
  await expect(visibleOptions).toHaveCount(2);
  await page.keyboard.press("ArrowDown");
  const activeId = await search.getAttribute("aria-activedescendant");
  expect(activeId).toBeTruthy();
  await expect(root.locator(`#${activeId}`)).toHaveAttribute(
    "data-option-index",
    "3",
  );
  await expect(root.locator(`#${activeId}`)).toHaveAttribute(
    "data-select-active",
    "1",
  );
  await page.keyboard.press("Enter");
  await expect(page.locator("body")).toContainText("search Apricot");
  await expect(search).toHaveAttribute("aria-expanded", "false");
  await expect(search).toHaveValue("Apricot");
  await expect(search).toBeFocused();
  await expect(
    root.locator('[data-select-option][aria-selected="true"]'),
  ).toHaveCount(1);
  await expect(
    root.locator('[data-select-option][aria-selected="true"]'),
  ).toHaveAttribute("data-option-index", "3");

  await search.click();
  await search.fill("apx");
  await expect(visibleOptions).toHaveCount(0);
  await expect(empty).toHaveText("No matches");
  await page.keyboard.press("Backspace");
  await expect(visibleOptions).toHaveCount(2);
  await page.keyboard.press("Escape");
  await capture(page, testInfo, "searchable-select");
});

test("multi select exposes ARIA state, toggles with pointer and keyboard, and preserves selection", async ({
  page,
}, testInfo) => {
  await page.goto(urls.widgets, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Widget E2E");
  expect(body).toContain("multi 0,2");

  const multi = page.getByRole("combobox", {
    name: "Fruit picks",
    exact: true,
  });
  const root = page.locator("[data-select-root]").filter({ has: multi });
  const listbox = root.getByRole("listbox");
  const apple = root.locator('[data-select-option][data-option-index="0"]');
  const banana = root.locator('[data-select-option][data-option-index="1"]');
  const cherry = root.locator('[data-select-option][data-option-index="2"]');
  const apricot = root.locator('[data-select-option][data-option-index="3"]');

  await multi.click();
  await expect(multi).toHaveAttribute("aria-expanded", "true");
  await expect(listbox).toHaveAttribute("aria-multiselectable", "true");
  await expect(apple).toHaveAttribute("aria-selected", "true");
  await expect(banana).toHaveAttribute("aria-selected", "false");
  await expect(cherry).toHaveAttribute("aria-selected", "true");

  await banana.click();
  await expect(page.locator("body")).toContainText("multi 0,1,2");
  await expect(banana).toHaveAttribute("aria-selected", "true");
  await expect(multi).toBeFocused();
  await expect(multi).toHaveAttribute("aria-expanded", "true");

  await multi.press("Enter");
  await expect(multi).toHaveAttribute("aria-expanded", "false");
  await expect(listbox).toBeHidden();
  await expect(multi).toBeFocused();

  await multi.click();
  await expect(banana).toHaveAttribute("aria-selected", "true");
  await page.keyboard.press("ArrowDown");
  await expect(banana).toHaveAttribute("data-select-active", "1");
  await page.keyboard.press("Space");
  await expect(page.locator("body")).toContainText("multi 0,2");
  await expect(banana).toHaveAttribute("aria-selected", "false");
  await expect(multi).toHaveAttribute("aria-expanded", "true");
  await multi.press("Enter");
  await expect(multi).toHaveAttribute("aria-expanded", "false");

  await multi.click();
  await apricot.click();
  await expect(page.locator("body")).toContainText("multi 0,2,3");
  await apple.click();
  await expect(page.locator("body")).toContainText("multi 2,3");
  await expect(apple).toHaveAttribute("aria-selected", "false");
  await expect(apricot).toHaveAttribute("aria-selected", "true");
  await expect(multi).toBeFocused();
  await multi.press("Enter");

  await multi.click();
  await expect(apple).toHaveAttribute("aria-selected", "false");
  await expect(cherry).toHaveAttribute("aria-selected", "true");
  await expect(apricot).toHaveAttribute("aria-selected", "true");
  await multi.press("Enter");
  await capture(page, testInfo, "multi-select");
});

test("radio group has one tab stop and roving keyboard selection skips disabled items", async ({
  page,
}, testInfo) => {
  await page.goto(urls.widgets, { waitUntil: "networkidle" });
  const body = await expectRendered(page, "NaxUI Widget E2E");
  expect(body).toContain("radio-selected 0");

  const group = page.getByRole("radiogroup", { name: "Plan", exact: true });
  const alpha = group.getByRole("radio", { name: "Alpha", exact: true });
  const bravo = group.getByRole("radio", { name: "Bravo", exact: true });
  const charlie = group.getByRole("radio", { name: "Charlie", exact: true });
  const delta = group.getByRole("radio", { name: "Delta", exact: true });

  await expect(alpha).toHaveAttribute("tabindex", "0");
  await expect(bravo).toHaveAttribute("tabindex", "-1");
  await expect(charlie).toHaveAttribute("tabindex", "-1");
  await expect(delta).toHaveAttribute("tabindex", "-1");
  await expect(delta).toBeDisabled();
  await expect(alpha).toHaveAttribute("aria-checked", "true");

  await alpha.focus();
  await page.keyboard.press("ArrowDown");
  await expect(bravo).toBeFocused();
  await expect(bravo).toHaveAttribute("aria-checked", "true");
  await expect(bravo).toHaveAttribute("tabindex", "0");
  await expect(alpha).toHaveAttribute("tabindex", "-1");
  await expect(page.locator("body")).toContainText("radio-selected 1");

  await page.keyboard.press("ArrowDown");
  await expect(charlie).toBeFocused();
  await expect(page.locator("body")).toContainText("radio-selected 2");
  await page.keyboard.press("ArrowDown");
  await expect(alpha).toBeFocused();
  await expect(page.locator("body")).toContainText("radio-selected 0");

  await page.keyboard.press("End");
  await expect(charlie).toBeFocused();
  await expect(page.locator("body")).toContainText("radio-selected 2");
  await page.keyboard.press("Home");
  await expect(alpha).toBeFocused();
  await expect(page.locator("body")).toContainText("radio-selected 0");

  await bravo.focus();
  await expect(page.locator("body")).toContainText("radio-selected 0");
  await page.keyboard.press("Space");
  await expect(bravo).toHaveAttribute("aria-checked", "true");
  await expect(page.locator("body")).toContainText("radio-selected 1");
  await expect(bravo).toBeFocused();

  await charlie.click();
  await expect(charlie).toHaveAttribute("aria-checked", "true");
  await expect(page.locator("body")).toContainText("radio-selected 2");
  await expect(charlie).toBeFocused();

  await delta.evaluate((el) => el.click());
  await expect(page.locator("body")).toContainText("radio-selected 2");
  await expect(delta).not.toBeChecked();
  await expect(delta).toHaveAttribute("aria-checked", "false");
  await capture(page, testInfo, "radio-roving-focus");
});

test("session: independent clients, reload persistence, reset, expiry", async ({
  browser,
}, testInfo) => {
  const contextA = await browser.newContext();
  const contextB = await browser.newContext();
  const pageA = await contextA.newPage();
  const pageB = await contextB.newPage();
  trackPageErrors(pageA, testInfo);
  trackPageErrors(pageB, testInfo);

  try {
    await Promise.all([
      pageA.goto(urls.fixture, { waitUntil: "networkidle" }),
      pageB.goto(urls.fixture, { waitUntil: "networkidle" }),
    ]);
    const counterA = pageA.locator('[data-key="counter-card"]');
    const counterB = pageB.locator('[data-key="counter-card"]');
    const plusA = counterA.getByRole("button", { name: "+1" });
    const plusB = counterB.getByRole("button", { name: "+1" });

    await plusA.click();
    await expect(counterA.getByText("count 1", { exact: true })).toBeVisible();
    await plusA.click();
    await expect(counterA.getByText("count 2", { exact: true })).toBeVisible();
    await expect(counterB.getByText("count 0", { exact: true })).toBeVisible();

    await plusB.click();
    await expect(counterB.getByText("count 1", { exact: true })).toBeVisible();
    await expect(counterA.getByText("count 2", { exact: true })).toBeVisible();

    await pageA.reload({ waitUntil: "networkidle" });
    await expect(
      pageA
        .locator('[data-key="counter-card"]')
        .getByText("count 2", { exact: true }),
    ).toBeVisible();

    const scrollA = pageA
      .locator('[data-key="scroll-card"]')
      .locator("[data-scroll]");
    await scrollA.evaluate((el) => {
      el.scrollTop = 40;
    });
    await expect(
      pageA
        .locator('[data-key="scroll-card"]')
        .getByText("scroll-total 40", { exact: true }),
    ).toBeVisible();
    await expect(
      pageB
        .locator('[data-key="scroll-card"]')
        .getByText("scroll-total 0", { exact: true }),
    ).toBeVisible();

    await capture(pageA, testInfo, "session-a");
    await capture(pageB, testInfo, "session-b");

    const fixtureCookie = (
      await contextA.cookies(urls.fixture)
    ).find((cookie) => cookie.name === "naxui_session");
    expect(fixtureCookie).toBeTruthy();
    expect(fixtureCookie.httpOnly).toBe(true);
    expect(fixtureCookie.sameSite).toBe("Lax");
    expect(fixtureCookie.secure).toBe(false);
    const fixtureCookieBeforeReset = fixtureCookie.value;
    const csrfBeforeReset = await pageA
      .locator('meta[name="naxui-csrf-token"]')
      .getAttribute("content");
    expect(csrfBeforeReset).toMatch(/^[0-9a-f]{64}$/);
    const resetStatus = await pageA.evaluate(async (csrfToken) => {
      const response = await fetch("/session/reset", {
        method: "POST",
        credentials: "same-origin",
        headers: { "X-CSRF-Token": csrfToken },
      });
      await response.text();
      return response.status;
    }, csrfBeforeReset);
    expect(resetStatus).toBe(200);
    const fixtureCookieAfterReset = await sessionCookieFor(
      contextA,
      urls.fixture,
    );
    expect(fixtureCookieAfterReset).toBeTruthy();
    expect(fixtureCookieAfterReset).not.toBe(fixtureCookieBeforeReset);
    const oldResetResponse = await fetch(urls.fixture, {
      headers: { Cookie: `naxui_session=${fixtureCookieBeforeReset}` },
    });
    const oldResetSetCookie = oldResetResponse.headers.get("set-cookie") || "";
    const oldResetBody = await oldResetResponse.text();
    expect(oldResetSetCookie).toContain("naxui_session=");
    expect(oldResetSetCookie).not.toContain(fixtureCookieBeforeReset);
    expect(oldResetBody).toContain("count 0");
    await pageA.reload({ waitUntil: "networkidle" });
    await expect(
      pageA
        .locator('[data-key="counter-card"]')
        .getByText("count 0", { exact: true }),
    ).toBeVisible();
    const csrfAfterReset = await pageA
      .locator('meta[name="naxui-csrf-token"]')
      .getAttribute("content");
    expect(csrfAfterReset).toMatch(/^[0-9a-f]{64}$/);
    expect(csrfAfterReset).not.toBe(csrfBeforeReset);
    await pageB.reload({ waitUntil: "networkidle" });
    await expect(
      pageB
        .locator('[data-key="counter-card"]')
        .getByText("count 1", { exact: true }),
    ).toBeVisible();

    await Promise.all([
      pageA.goto(urls.todo, { waitUntil: "networkidle" }),
      pageB.goto(urls.todo, { waitUntil: "networkidle" }),
    ]);
    await pageA.getByRole("checkbox", { name: "写一个计数器" }).click();
    await expect(pageA.locator("body")).toContainText("3 项 · 1 项未完成");
    await expect(pageB.locator("body")).toContainText("3 项 · 2 项未完成");

    const expiryContext = await browser.newContext();
    const expiryPage = await expiryContext.newPage();
    trackPageErrors(expiryPage, testInfo);
    try {
      await expiryPage.goto(urls.expiry, { waitUntil: "networkidle" });
      const expiryCookieBefore = await sessionCookieFor(
        expiryContext,
        urls.expiry,
      );
      expect(expiryCookieBefore).toBeTruthy();
      const expiryCounter = expiryPage.locator('[data-key="counter-card"]');
      await expiryCounter.getByRole("button", { name: "+1" }).click();
      await expect(
        expiryCounter.getByText("count 1", { exact: true }),
      ).toBeVisible();
      await expiryPage.waitForTimeout(5_300);
      const expiredResponse = await fetch(urls.expiry, {
        headers: { Cookie: `naxui_session=${expiryCookieBefore}` },
      });
      const expiredSetCookie = expiredResponse.headers.get("set-cookie") || "";
      const expiredBody = await expiredResponse.text();
      expect(expiredSetCookie).toContain("naxui_session=");
      expect(expiredSetCookie).not.toContain(expiryCookieBefore);
      expect(expiredBody).toContain("count 0");
      await expiryPage.reload({ waitUntil: "networkidle" });
      await expect(
        expiryCounter.getByText("count 0", { exact: true }),
      ).toBeVisible();
      const expiryCookieAfter = await sessionCookieFor(
        expiryContext,
        urls.expiry,
      );
      expect(expiryCookieAfter).toBeTruthy();
      expect(expiryCookieAfter).not.toBe(expiryCookieBefore);
    } finally {
      await expiryContext.close();
    }
  } finally {
    await contextA.close();
    await contextB.close();
  }
});

test.describe("mobile viewport 390x844", () => {
  test.use({ viewport: { width: 390, height: 844 }, hasTouch: true });

  test("fixture: narrow layout, touch targets, touch tap/scroll, accessibility", async ({
    page,
    context,
    browserName,
  }, testInfo) => {
    await page.goto(urls.fixture, { waitUntil: "networkidle" });
    await expectRendered(page, "NaxUI Web E2E");
    expect(page.viewportSize()).toEqual({ width: 390, height: 844 });

    const viewportMeta = await page
      .locator('meta[name="viewport"]')
      .getAttribute("content");
    expect(viewportMeta).toBe(
      "width=device-width, initial-scale=1, viewport-fit=cover",
    );

    const declaredCss = await page.evaluate(() =>
      Array.from(document.styleSheets)
        .flatMap((sheet) => Array.from(sheet.cssRules))
        .map((rule) => rule.cssText)
        .join("\n"),
    );
    for (const side of ["top", "right", "bottom", "left"]) {
      expect(declaredCss).toContain(`env(safe-area-inset-${side})`);
    }
    expect(declaredCss).toContain("min-height: 100dvh");

    const layout = await page.evaluate(() => {
      const root = document.querySelector("#naxui-root");
      const rootRect = root.getBoundingClientRect();
      return {
        viewportWidth: window.innerWidth,
        documentWidth: document.documentElement.scrollWidth,
        padding: getComputedStyle(document.body).paddingLeft,
        rootLeft: rootRect.left,
        rootRight: rootRect.right,
      };
    });
    expect(layout.documentWidth).toBeLessThanOrEqual(
      layout.viewportWidth + 1,
    );
    expect(layout.padding).toBe("16px");
    expect(layout.rootLeft).toBeGreaterThanOrEqual(0);
    expect(layout.rootRight).toBeLessThanOrEqual(layout.viewportWidth + 1);

    const form = page.locator('[data-key="form-card"]');
    const name = form.getByRole("textbox", { name: "Name field" });
    const counter = page.locator('[data-key="counter-card"]');
    const increment = counter.getByRole("button", { name: "+1" });
    const reset = counter.getByRole("button", { name: "Reset" });
    const checkboxLabel = page
      .locator('[data-key="state-card"]')
      .getByRole("checkbox", { name: "Done checkbox" })
      .locator("..");

    for (const control of [increment, reset, name, checkboxLabel]) {
      const box = await control.boundingBox();
      expect(box, "touch target has no box").not.toBeNull();
      expect(box.height, "touch target height").toBeGreaterThanOrEqual(44);
      expect(box.width, "touch target width").toBeGreaterThanOrEqual(44);
    }

    const incrementBox = await increment.boundingBox();
    await page.touchscreen.tap(
      incrementBox.x + incrementBox.width / 2,
      incrementBox.y + incrementBox.height / 2,
    );
    await expect(counter.getByText("count 1", { exact: true })).toBeVisible();

    const inputBox = await name.boundingBox();
    expect(inputBox).not.toBeNull();
    expect(inputBox.x).toBeGreaterThanOrEqual(0);
    expect(inputBox.width).toBeLessThanOrEqual(390);
    await name.fill("Narrow");
    await expect(form.getByText("name Narrow", { exact: true })).toBeVisible();
    await expect
      .poll(() => name.evaluate((el) => document.activeElement === el))
      .toBe(true);

    const scrollCard = page.locator('[data-key="scroll-card"]');
    const scroll = scrollCard.locator("[data-scroll]");
    await scroll.evaluate((el) => {
      el.scrollTop = 40;
    });
    await expect(
      scrollCard.getByText("scroll-total 40", { exact: true }),
    ).toBeVisible();
    await expect
      .poll(() => scroll.evaluate((el) => el.scrollTop))
      .toBe(40);

    if (browserName === "chromium") {
      await scroll.scrollIntoViewIfNeeded();
      const scrollBox = await scroll.boundingBox();
      const cdp = await context.newCDPSession(page);
      const x = scrollBox.x + scrollBox.width / 2;
      const startY = scrollBox.y + scrollBox.height - 10;
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchStart",
        touchPoints: [{ x, y: startY }],
      });
      for (let step = 1; step <= 12; step += 1) {
        await cdp.send("Input.dispatchTouchEvent", {
          type: "touchMove",
          touchPoints: [{ x, y: startY - step * 8 }],
        });
      }
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchEnd",
        touchPoints: [],
      });
      await expect
        .poll(() => scroll.evaluate((el) => el.scrollTop))
        .toBeGreaterThan(0);
      await expect
        .poll(async () => {
          const state = await scroll.evaluate((el) => ({
            top: Math.round(el.scrollTop),
            text: el.closest('[data-key="scroll-card"]')?.innerText || "",
          }));
          return state.text.includes(`scroll-total ${state.top}`);
        })
        .toBe(true);
    }

    const state = page.locator('[data-key="state-card"]');
    await expect(state).toHaveAttribute("role", "group");
    await expect(state).toHaveAttribute("aria-label", "Controls");
    await expect(
      state.getByRole("checkbox", { name: "Done checkbox" }),
    ).toHaveAttribute("aria-description", "toggle done");
    await expect(
      state.getByRole("progressbar", { name: "Progress" }),
    ).toHaveAttribute("aria-valuenow", "42");
    await expect(state.getByRole("separator")).toHaveAttribute(
      "aria-label",
      "Divider",
    );

    const finalLayout = await page.evaluate(() => ({
      documentWidth: document.documentElement.scrollWidth,
      viewportWidth: window.innerWidth,
    }));
    expect(finalLayout.documentWidth).toBeLessThanOrEqual(
      finalLayout.viewportWidth + 1,
    );
    await capture(page, testInfo, "mobile");
  });

  test("safe-area CSS is declared for all edges", async ({
    page,
  }) => {
    await page.goto(urls.fixture, { waitUntil: "networkidle" });
    const css = await page.evaluate(() =>
      Array.from(document.styleSheets)
        .flatMap((sheet) => Array.from(sheet.cssRules))
        .map((rule) => rule.cssText)
        .join("\n"),
    );
    for (const side of ["top", "right", "bottom", "left"]) {
      expect(css).toContain(`env(safe-area-inset-${side})`);
    }
    expect(css).toContain("max(16px,env(safe-area-inset-top))");
    expect(css).toContain("max(32px,env(safe-area-inset-top))");
    expect(css).toContain("min-height: 100dvh");
  });

  test("Chromium applies safe-area inset overrides", async ({
    page,
    context,
    browserName,
  }) => {
    test.skip(
      browserName !== "chromium",
      "CDP safe-area override is Chromium-only",
    );
    await page.goto(urls.fixture, { waitUntil: "networkidle" });
    const cdp = await context.newCDPSession(page);
    await cdp.send("Emulation.setSafeAreaInsetsOverride", {
      insets: { top: 47, left: 0, bottom: 34, right: 0 },
    });
    await page.reload({ waitUntil: "networkidle" });
    const padding = await page.evaluate(() => {
      const style = getComputedStyle(document.body);
      return {
        top: style.paddingTop,
        right: style.paddingRight,
        bottom: style.paddingBottom,
        left: style.paddingLeft,
      };
    });
    expect(padding).toEqual({
      top: "47px",
      right: "16px",
      bottom: "34px",
      left: "16px",
    });
    const layout = await page.evaluate(() => ({
      documentWidth: document.documentElement.scrollWidth,
      viewportWidth: window.innerWidth,
    }));
    expect(layout.documentWidth).toBeLessThanOrEqual(
      layout.viewportWidth + 1,
    );
  });

  test("PWA: manifest, icons, cache-free worker, session/CSRF after install", async ({
    page,
    context,
    request,
  }, testInfo) => {
    const manifestResponse = await request.get(
      new URL("/manifest.webmanifest", urls.fixture).toString(),
    );
    expect(manifestResponse.status()).toBe(200);
    expect(manifestResponse.headers()["content-type"]).toContain(
      "application/manifest+json",
    );
    expectResourceHeaders(
      manifestResponse.headers(),
      "manifest route",
      "public, max-age=3600",
    );
    const manifest = await manifestResponse.json();
    expect(manifest.name).toBe("NaxUI Web");
    expect(manifest.short_name).toBe("NaxUI");
    expect(manifest.display).toBe("standalone");
    expect(manifest.start_url).toBe("/");
    expect(manifest.scope).toBe("/");
    expect(manifest.theme_color).toBe("#101828");
    expect(manifest.background_color).toBe("#f4f6fa");
    expect(manifest.icons.map((icon) => icon.sizes)).toEqual([
      "192x192",
      "512x512",
    ]);
    expect(manifest.icons.every((icon) => icon.type === "image/png")).toBe(
      true,
    );

    const iconPaths = [
      "packaging/icons/naxui-192.png",
      "packaging/icons/naxui-180.png",
      "packaging/icons/naxui-512.png",
    ];
    for (const iconPath of iconPaths) {
      const iconResponse = await request.get(
        new URL(
          `/asset?path=${encodeURIComponent(iconPath)}`,
          urls.fixture,
        ).toString(),
      );
      expect(iconResponse.status(), iconPath).toBe(200);
      expect(iconResponse.headers()["content-type"], iconPath).toContain(
        "image/png",
      );
      expectResourceHeaders(
        iconResponse.headers(),
        `asset ${iconPath}`,
        "public, max-age=3600",
      );
      const bytes = await iconResponse.body();
      expect(bytes.subarray(0, 8), iconPath).toEqual(
        Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
      );
    }

    const workerResponse = await request.get(
      new URL("/service-worker.js", urls.fixture).toString(),
    );
    expect(workerResponse.status()).toBe(200);
    expect(workerResponse.headers()["content-type"]).toContain(
      "application/javascript",
    );
    expectResourceHeaders(
      workerResponse.headers(),
      "service-worker route",
      "no-cache",
    );
    expect(workerResponse.headers()["service-worker-allowed"]).toBe("/");
    const workerBody = await workerResponse.text();
    expect(workerBody).toContain('self.addEventListener("install"');
    expect(workerBody).toContain('self.addEventListener("fetch"');
    expect(workerBody).not.toMatch(/\bcaches\b/);
    expect(workerBody).not.toContain("respondWith");
    expect(workerBody).not.toContain("cache.put");

    let eventCsrf = null;
    page.on("request", (requestEvent) => {
      if (
        requestEvent.method() === "POST" &&
        new URL(requestEvent.url()).pathname === "/event"
      ) {
        eventCsrf = requestEvent.headers()["x-csrf-token"] || null;
      }
    });

    await page.goto(urls.fixture, { waitUntil: "networkidle" });
    await expect
      .poll(() => page.evaluate(() => window.__naxuiPwa.status))
      .toBe("registered");
    const pwa = await page.evaluate(async () => {
      const registration = await navigator.serviceWorker.getRegistration("/");
      return {
        ...window.__naxuiPwa,
        active: Boolean(registration?.active),
      };
    });
    expect(pwa.error).toBe("");
    const origin = new URL(urls.fixture).origin;
    expect(pwa.scope).toBe(`${origin}/`);
    expect(pwa.active).toBe(true);

    await page.reload({ waitUntil: "networkidle" });
    const sessionCookie = await sessionCookieFor(context, urls.fixture);
    expect(sessionCookie).toMatch(/^[0-9a-f]{64}$/);
    const increment = page
      .locator('[data-key="counter-card"]')
      .getByRole("button", { name: "+1" });
    const box = await increment.boundingBox();
    await page.touchscreen.tap(
      box.x + box.width / 2,
      box.y + box.height / 2,
    );
    await expect(page.getByText("count 1", { exact: true })).toBeVisible();
    expect(eventCsrf).toMatch(/^[0-9a-f]{64}$/);
    expect(await sessionCookieFor(context, urls.fixture)).toBe(sessionCookie);
    await page.reload({ waitUntil: "networkidle" });
    await expect(page.getByText("count 1", { exact: true })).toBeVisible();
    await capture(page, testInfo, "mobile-pwa");
    await capture(page, testInfo, "mobile-pwa-fold", false);
  });
});
