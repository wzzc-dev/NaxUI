const fs = require("node:fs");
const path = require("node:path");
const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const EVIDENCE_DIR = path.resolve("test-results", "screenshots");

let server;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  fs.mkdirSync(EVIDENCE_DIR, { recursive: true });
  server = await startServer("web_layout_primitives", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

function trackPageErrors(page, testInfo) {
  const errors = [];
  testInfo._naxuiErrors = errors;
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(`console.error: ${message.text()}`);
  });
  page.on("pageerror", (error) => errors.push(`pageerror: ${error.message}`));
  page.on("requestfailed", (request) => {
    if (!request.url().startsWith("data:")) {
      const failure = request.failure();
      errors.push(`requestfailed: ${request.url()} ${failure ? failure.errorText : ""}`);
    }
  });
  page.on("response", (response) => {
    if (response.status() >= 400) errors.push(`HTTP ${response.status()}: ${response.url()}`);
  });
}

test.beforeEach(async ({ page }, testInfo) => {
  trackPageErrors(page, testInfo);
});

test.afterEach(async ({}, testInfo) => {
  expect(testInfo._naxuiErrors || [], "browser console/network errors").toEqual([]);
});

async function openFixture(page) {
  await page.goto(server.url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Layout Primitives E2E");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
}

async function box(page, selector) {
  return page.locator(selector).evaluate((el) => {
    const r = el.getBoundingClientRect();
    return { x: r.x, y: r.y, width: r.width, height: r.height };
  });
}

async function scrollState(page, selector) {
  return page.locator(selector).evaluate((el) => ({
    top: el.scrollTop,
    max: el.scrollHeight - el.clientHeight,
  }));
}

test("layout primitives: aspect geometry in column, row, and grid", async ({
  page,
}, testInfo) => {
  await openFixture(page);
  const columnAspect = await box(page, '[data-path="0.1.0"]');
  expect(columnAspect.width).toBeCloseTo(300, 0);
  expect(columnAspect.height).toBeCloseTo(300 * 9 / 16, 0);

  const rowAspect = await box(page, '[data-path="0.2.0"]');
  expect(rowAspect.width).toBeCloseTo(160, 0);
  expect(rowAspect.height).toBeCloseTo(90, 0);

  const gridAspect = await box(page, '[data-path="0.3.0"]');
  expect(gridAspect.width).toBeCloseTo(145, 0);
  expect(gridAspect.height).toBeCloseTo(145 * 9 / 16, 0);

  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-layout-primitives.png`),
    fullPage: true,
  });
});

test("layout primitives: absolute positioning, out-of-flow, and hit target", async ({
  page,
}) => {
  await openFixture(page);
  const stage = await box(page, '[data-path="0.4"]');
  const normal = await box(page, '[data-path="0.4.0"]');
  const first = await box(page, '[data-path="0.4.1"]');
  const second = await box(page, '[data-path="0.4.2"]');

  expect(normal.y).toBeCloseTo(stage.y + 1, 0);
  expect(first.x).toBeCloseTo(stage.x + 1 + 190, 0);
  expect(first.y).toBeCloseTo(stage.y + 1 + 20, 0);
  expect(second.x).toBeCloseTo(stage.x + 1 + 20, 0);
  expect(second.y).toBeCloseTo(stage.y + 1 + 80, 0);

  const hitPath = await page.evaluate(({ x, y }) => {
    const target = document.elementFromPoint(x, y);
    return target ? target.getAttribute("data-path") : "";
  }, { x: first.x + 10, y: first.y + 10 });
  expect(hitPath).toBe("0.4.1");

  await page.locator('[data-path="0.4.1"]').click({ position: { x: 10, y: 10 } });
  await expect(page.locator('[data-path="0.4.1"]')).toBeVisible();
});

test("layout primitives: sticky keeps its offset inside the scroll container", async ({
  page,
}) => {
  await openFixture(page);
  const stickySelector = '[data-path="0.5.1"]';
  const scrollSelector = '[data-path="0.5"]';
  const parent = await box(page, scrollSelector);
  const before = await box(page, stickySelector);
  expect(before.y).toBeCloseTo(parent.y + 1 + 130, 0);

  const scrollBox = await box(page, scrollSelector);
  await page.mouse.move(scrollBox.x + 40, scrollBox.y + 40);
  await page.mouse.wheel(0, 160);
  await expect.poll(async () => (await scrollState(page, scrollSelector)).top).toBeGreaterThan(140);

  const after = await box(page, stickySelector);
  expect(after.y).toBeCloseTo(parent.y + 1 + 8, 0);
});

test("layout primitives: nested wheel routing goes deepest first then chains", async ({
  page,
}) => {
  await openFixture(page);
  const outer = '[data-path="0.6"]';
  const inner = '[data-path="0.6.0"]';
  const innerBox = await box(page, inner);

  await page.mouse.move(innerBox.x + 40, innerBox.y + 30);
  await page.mouse.wheel(0, 40);
  await expect.poll(async () => (await scrollState(page, inner)).top).toBeGreaterThan(35);
  expect((await scrollState(page, outer)).top).toBeLessThanOrEqual(1);

  await page.mouse.wheel(0, 100);
  await expect.poll(async () => (await scrollState(page, inner)).top).toBeGreaterThan(55);
  await expect.poll(async () => (await scrollState(page, outer)).top).toBeGreaterThan(20);
  const innerState = await scrollState(page, inner);
  const outerState = await scrollState(page, outer);
  expect(innerState.top).toBeCloseTo(innerState.max, 0);
  expect(outerState.top).toBeLessThanOrEqual(85);
});

test("layout primitives: baseline alignment shares a real text baseline", async ({
  page,
}) => {
  await openFixture(page);
  const baselines = await page.evaluate(() => {
    function firstTextNode(el) {
      const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, null);
      return walker.nextNode();
    }
    function baselineOf(el) {
      const range = document.createRange();
      range.selectNodeContents(el);
      const rect = range.getClientRects()[0];
      if (!rect) return null;
      const style = getComputedStyle(el);
      const canvas = document.createElement("canvas");
      const ctx = canvas.getContext("2d");
      ctx.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
      const metrics = ctx.measureText(el.textContent || "x");
      return rect.top + metrics.fontBoundingBoxAscent;
    }
    return ["0.7.0", "0.7.1", "0.7.2"].map((p) => {
      const el = document.querySelector(`[data-path="${p}"]`);
      return { path: p, baseline: baselineOf(el) };
    });
  });
  expect(baselines.every((item) => typeof item.baseline === "number")).toBe(true);
  const [small, big, button] = baselines;
  expect(Math.abs(small.baseline - big.baseline)).toBeLessThanOrEqual(1.5);
  expect(Math.abs(big.baseline - button.baseline)).toBeLessThanOrEqual(1.5);
  await expect(page.locator('[data-path="0.7"]')).toHaveCSS("align-items", "baseline");
});
