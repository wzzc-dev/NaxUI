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
  servers = [
    await startServer("web_counter", BIN_DIR),
    await startServer("todo", BIN_DIR),
    await startServer("web_scroll", BIN_DIR),
    await startServer("web_e2e", BIN_DIR),
  ];
  urls = {
    counter: servers[0].url,
    todo: servers[1].url,
    scroll: servers[2].url,
    fixture: servers[3].url,
  };
});

test.afterAll(async () => {
  if (!servers) return;
  await Promise.all(servers.map((server) => server.stop()));
});

test.beforeEach(async ({ page }, testInfo) => {
  const errors = [];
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
