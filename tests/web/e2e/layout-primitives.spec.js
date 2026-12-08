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
    left: el.scrollLeft,
    maxLeft: el.scrollWidth - el.clientWidth,
  }));
}

async function rootScrollState(page) {
  return page.evaluate(() => {
    const root = document.scrollingElement || document.documentElement;
    return { top: root.scrollTop, max: root.scrollHeight - root.clientHeight };
  });
}

async function installDefaultPreventedProbe(page) {
  await page.evaluate(() => {
    window.__naxuiKeyDefaultPrevented = null;
    document.addEventListener("keydown", (event) => {
      window.__naxuiKeyDefaultPrevented = event.defaultPrevented;
    });
  });
}

async function keyDefaultPrevented(page, key) {
  await page.evaluate(() => {
    window.__naxuiKeyDefaultPrevented = null;
  });
  await page.keyboard.press(key);
  return page.evaluate(() => window.__naxuiKeyDefaultPrevented);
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

test("layout primitives: nested keyboard scroll consumes inner then outer", async ({
  page,
}) => {
  await openFixture(page);
  const outer = '[data-path="0.8"]';
  const inner = '[data-path="0.8.0"]';
  const button = page.locator('[data-path="0.8.0.0"]');
  await installDefaultPreventedProbe(page);
  await button.focus();
  const rootBefore = await rootScrollState(page);
  const outerBefore = await scrollState(page, outer);

  expect(await keyDefaultPrevented(page, "ArrowDown")).toBe(true);
  await expect.poll(async () => (await scrollState(page, inner)).top).toBe(40);
  expect((await scrollState(page, outer)).top).toBe(outerBefore.top);
  expect((await rootScrollState(page)).top).toBe(rootBefore.top);

  expect(await keyDefaultPrevented(page, "PageDown")).toBe(true);
  const innerPage = await scrollState(page, inner);
  expect(innerPage.top).toBe(innerPage.max);
  expect(innerPage.top).toBe(90);
  const outerPage = await scrollState(page, outer);
  expect(outerPage.top).toBeCloseTo(outerBefore.top + 10, 0);
  expect((await rootScrollState(page)).top).toBe(rootBefore.top);
});

test("layout primitives: keyboard Home/End chains and falls back to root", async ({
  page,
}) => {
  await openFixture(page);
  const outer = '[data-path="0.8"]';
  const inner = '[data-path="0.8.0"]';
  const button = page.locator('[data-path="0.8.0.0"]');
  await button.focus();
  const outerBefore = await scrollState(page, outer);
  const rootBefore = await rootScrollState(page);

  await page.keyboard.press("End");
  expect((await scrollState(page, inner)).top).toBe(90);
  expect((await scrollState(page, outer)).top).toBe(outerBefore.top);
  expect((await rootScrollState(page)).top).toBe(rootBefore.top);

  await page.keyboard.press("End");
  const outerEnd = await scrollState(page, outer);
  expect(outerEnd.top).toBe(outerEnd.max);
  expect((await rootScrollState(page)).top).toBe(rootBefore.top);

  const rootPageStart = await rootScrollState(page);
  await page.keyboard.press("PageDown");
  await expect
    .poll(async () => (await rootScrollState(page)).top)
    .toBeGreaterThan(rootPageStart.top);

  await page.keyboard.press("End");
  const rootEnd = await rootScrollState(page);
  expect(rootEnd.top).toBe(rootEnd.max);

  await page.keyboard.press("Home");
  expect((await scrollState(page, inner)).top).toBe(0);
  expect((await scrollState(page, outer)).top).toBe(outerEnd.top);
  expect((await rootScrollState(page)).top).toBe(rootEnd.top);

  await page.keyboard.press("Home");
  expect((await scrollState(page, outer)).top).toBe(0);
  expect((await rootScrollState(page)).top).toBe(rootEnd.top);

  await page.keyboard.press("Home");
  expect((await rootScrollState(page)).top).toBe(0);
});

test("layout primitives: keyboard scroll does not reset nested positions at every boundary", async ({
  page,
}) => {
  await openFixture(page);
  const outer = '[data-path="0.8"]';
  const inner = '[data-path="0.8.0"]';
  await page.locator('[data-path="0.8.0.0"]').focus();
  await installDefaultPreventedProbe(page);
  await page.evaluate(({ outer, inner }) => {
    for (const selector of [outer, inner]) {
      const el = document.querySelector(selector);
      el.scrollTop = el.scrollHeight - el.clientHeight;
    }
    const root = document.scrollingElement || document.documentElement;
    root.scrollTop = root.scrollHeight - root.clientHeight;
  }, { outer, inner });
  await page.waitForTimeout(100);
  const before = {
    inner: await scrollState(page, inner),
    outer: await scrollState(page, outer),
    root: await rootScrollState(page),
  };

  expect(await keyDefaultPrevented(page, "ArrowDown")).toBe(true);
  expect((await scrollState(page, inner)).top).toBe(before.inner.top);
  expect((await scrollState(page, outer)).top).toBe(before.outer.top);
  expect((await rootScrollState(page)).top).toBe(before.root.top);

  expect(await keyDefaultPrevented(page, "PageDown")).toBe(true);
  expect((await scrollState(page, inner)).top).toBe(before.inner.top);
  expect((await scrollState(page, outer)).top).toBe(before.outer.top);
  expect((await rootScrollState(page)).top).toBe(before.root.top);
});

test("layout primitives: keyboard scroll leaves input and select defaults intact", async ({
  page,
}) => {
  await openFixture(page);
  const outer = '[data-path="0.8"]';
  const inner = '[data-path="0.8.0"]';
  const input = page.locator('[data-path="0.8.1"]');
  const select = page.locator('[data-path="0.8.2"]');
  await installDefaultPreventedProbe(page);

  await input.focus();
  await input.fill("abcdef");
  await input.evaluate((el) => el.setSelectionRange(3, 3));
  await page.waitForTimeout(100);
  const inputScroll = {
    inner: await scrollState(page, inner),
    outer: await scrollState(page, outer),
    root: await rootScrollState(page),
  };
  expect(await keyDefaultPrevented(page, "ArrowDown")).toBe(false);
  await page.waitForTimeout(100);
  expect((await scrollState(page, inner)).top).toBe(inputScroll.inner.top);
  expect((await scrollState(page, outer)).top).toBe(inputScroll.outer.top);
  expect((await rootScrollState(page)).top).toBe(inputScroll.root.top);
  expect(await page.evaluate(() => document.activeElement.getAttribute("data-path"))).toBe(
    "0.8.1",
  );

  await select.focus();
  await page.waitForTimeout(100);
  const selectScroll = {
    inner: await scrollState(page, inner),
    outer: await scrollState(page, outer),
    root: await rootScrollState(page),
  };
  expect(await keyDefaultPrevented(page, "ArrowDown")).toBe(false);
  await page.waitForTimeout(100);
  expect((await scrollState(page, inner)).top).toBe(selectScroll.inner.top);
  expect((await scrollState(page, outer)).top).toBe(selectScroll.outer.top);
  expect((await rootScrollState(page)).top).toBe(selectScroll.root.top);
  expect(await page.evaluate(() => document.activeElement.tagName)).toBe("SELECT");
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

test("layout primitives: explicit z-index changes real hit priority", async ({
  page,
}) => {
  await openFixture(page);
  await page.locator('[data-path="0.10"]').scrollIntoViewIfNeeded();
  const stage = await box(page, '[data-path="0.10"]');
  const x = stage.x + 80;
  const y = stage.y + 70;
  const hitPath = await page.evaluate(({ x, y }) => {
    const target = document.elementFromPoint(x, y);
    return target ? target.getAttribute("data-path") : "";
  }, { x, y });
  expect(hitPath).toBe("0.10.1");
  await page.locator('[data-path="0.10.1"]').click({ position: { x: 30, y: 30 } });
  await expect(page.locator('[data-path="0.10.1"]')).toBeVisible();
});

test("layout primitives: four-edge sticky pins bottom, left, right, and both axes", async ({
  page,
}) => {
  await openFixture(page);
  await page.locator('[data-path="0.11"]').scrollIntoViewIfNeeded();
  const bottomContainer = await box(page, '[data-path="0.11"]');
  const bottom = await box(page, '[data-path="0.11.1"]');
  expect(bottom.y).toBeCloseTo(bottomContainer.y + 105, 0);
  await page.locator('[data-path="0.11"]').evaluate((el) => {
    el.scrollTop = 80;
  });
  await page.waitForTimeout(60);
  const bottomAfter = await box(page, '[data-path="0.11.1"]');
  expect(bottomAfter.y).toBeCloseTo(bottomContainer.y + 105, 0);

  await page.locator('[data-path="0.12"]').scrollIntoViewIfNeeded();
  const horizontal = await box(page, '[data-path="0.12"]');
  const left = await box(page, '[data-path="0.12.0"]');
  const right = await box(page, '[data-path="0.12.3"]');
  expect(left.x).toBeCloseTo(horizontal.x + 11, 0);
  expect(right.x).toBeCloseTo(horizontal.x + 249, 0);
  await page.locator('[data-path="0.12"]').evaluate((el) => {
    el.scrollLeft = 120;
  });
  await page.waitForTimeout(60);
  const leftAfter = await box(page, '[data-path="0.12.0"]');
  const rightAfter = await box(page, '[data-path="0.12.3"]');
  expect(leftAfter.x).toBeCloseTo(horizontal.x + 11, 0);
  expect(rightAfter.x).toBeCloseTo(horizontal.x + 249, 0);

  await page.locator('[data-path="0.15"]').scrollIntoViewIfNeeded();
  const both = await box(page, '[data-path="0.15"]');
  await page.locator('[data-path="0.15"]').evaluate((el) => {
    el.scrollTop = 80;
    el.scrollLeft = 80;
  });
  await page.waitForTimeout(60);
  const topLeft = await box(page, '[data-path="0.15.0"]');
  const bottomRight = await box(page, '[data-path="0.15.2"]');
  expect(topLeft.x).toBeCloseTo(both.x + 9, 0);
  expect(topLeft.y).toBeCloseTo(both.y + 9, 0);
  expect(bottomRight.x).toBeCloseTo(both.x + 9, 0);
  expect(bottomRight.y).toBeCloseTo(both.y + 140 - 1 - 8 - 30, 0);
});

test("layout primitives: horizontal wheel, Shift+wheel, and arrow keys really scroll", async ({
  page,
}) => {
  await openFixture(page);
  const horizontal = '[data-path="0.13"]';
  await page.locator('[data-path="0.13.0"]').scrollIntoViewIfNeeded();
  const target = await box(page, '[data-path="0.13.0"]');
  await page.mouse.move(target.x + 80, target.y + 40);
  await page.mouse.wheel(80, 0);
  await expect.poll(async () => (await scrollState(page, horizontal)).left).toBeGreaterThan(30);
  await page.keyboard.down("Shift");
  await page.mouse.wheel(0, 80);
  await page.keyboard.up("Shift");
  await expect.poll(async () => (await scrollState(page, horizontal)).left).toBeGreaterThan(70);

  const button = page.locator('[data-path="0.13.0.0"]');
  await button.focus();
  await installDefaultPreventedProbe(page);
  expect(await keyDefaultPrevented(page, "End")).toBe(true);
  await expect.poll(async () => (await scrollState(page, horizontal)).left).toBeGreaterThan(100);
  expect(await keyDefaultPrevented(page, "Home")).toBe(true);
  await expect.poll(async () => (await scrollState(page, horizontal)).left).toBe(0);
  expect(await keyDefaultPrevented(page, "ArrowRight")).toBe(true);
  await expect.poll(async () => (await scrollState(page, horizontal)).left).toBe(40);
  expect(await keyDefaultPrevented(page, "ArrowLeft")).toBe(true);
  await expect.poll(async () => (await scrollState(page, horizontal)).left).toBe(0);
});

test("layout primitives: dual-axis container scrolls both axes and keeps vertical Home/End priority", async ({
  page,
}) => {
  await openFixture(page);
  const dual = '[data-path="0.14"]';
  await page.locator('[data-path="0.14.0.0"]').scrollIntoViewIfNeeded();
  const target = await box(page, '[data-path="0.14.0.0"]');
  await page.mouse.move(target.x + 40, target.y + 20);
  await page.mouse.wheel(70, 0);
  await expect.poll(async () => (await scrollState(page, dual)).left).toBeGreaterThan(30);
  await page.mouse.wheel(0, 90);
  await expect.poll(async () => (await scrollState(page, dual)).top).toBeGreaterThan(50);

  const button = page.locator('[data-path="0.14.0.0"]');
  await button.focus();
  await page.locator(dual).evaluate((el) => {
    el.scrollLeft = 70;
  });
  await installDefaultPreventedProbe(page);
  expect(await keyDefaultPrevented(page, "End")).toBe(true);
  const endState = await scrollState(page, dual);
  expect(endState.top).toBe(endState.max);
  expect(endState.left).toBeGreaterThan(30);
  expect(await keyDefaultPrevented(page, "Home")).toBe(true);
  expect((await scrollState(page, dual)).top).toBe(0);
  expect((await scrollState(page, dual)).left).toBeGreaterThan(30);
  expect(await keyDefaultPrevented(page, "ArrowRight")).toBe(true);
  await expect.poll(async () => (await scrollState(page, dual)).left).toBeGreaterThan(60);
});
