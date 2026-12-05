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
    expiry: await startServer("web_e2e", BIN_DIR, ["1"]),
  };
  urls = {
    counter: servers.counter.url,
    todo: servers.todo.url,
    scroll: servers.scroll.url,
    fixture: servers.fixture.url,
    expiry: servers.expiry.url,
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

async function expectRendered(page, title) {
  await expect(page).toHaveTitle(title);
  await expect(page.locator("#naxui-root")).toHaveCount(1);
  const body = await page.locator("body").innerText();
  expect(body.length, "blank page").toBeGreaterThan(80);
  return body;
}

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
  const scrollRequests = [];
  page.on("request", (request) => {
    if (request.method() === "POST" && request.url().endsWith("/event")) {
      scrollRequests.push(request.postData());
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
    const fixtureCookieBeforeReset = fixtureCookie.value;
    const resetStatus = await pageA.evaluate(async () => {
      const response = await fetch("/session/reset", {
        method: "POST",
        credentials: "same-origin",
      });
      await response.text();
      return response.status;
    });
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
      await expiryPage.waitForTimeout(1_300);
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
  test.use({ viewport: { width: 390, height: 844 } });

  test("fixture: narrow layout, input, scroll, accessibility", async ({
    page,
  }, testInfo) => {
    await page.goto(urls.fixture, { waitUntil: "networkidle" });
    await expectRendered(page, "NaxUI Web E2E");
    expect(page.viewportSize()).toEqual({ width: 390, height: 844 });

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
});
