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
  server = await startServer("web_rtl_transform", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

test.beforeEach(async ({ page }, testInfo) => {
  const errors = [];
  testInfo._naxuiRtlErrors = errors;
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
});

test.afterEach(async ({}, testInfo) => {
  expect(testInfo._naxuiRtlErrors || [], "browser console/network errors").toEqual([]);
});

async function openFixture(page) {
  await page.goto(server.url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI RTL Transform E2E");
  await expect(page.locator("#naxui-root")).toHaveAttribute("dir", "ltr");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
}

async function setDirection(page, direction) {
  const label = direction === "rtl" ? "RTL" : "LTR";
  await page.getByRole("button", { name: label }).click();
  await expect(page.locator("#naxui-root")).toHaveAttribute("dir", direction);
  await expect(page.locator('[data-path="0.3"]')).toContainText(`dir=${direction}`);
}

async function box(page, selector) {
  return page.locator(selector).evaluate((el) => {
    const r = el.getBoundingClientRect();
    return { x: r.x, y: r.y, width: r.width, height: r.height, right: r.right, bottom: r.bottom };
  });
}

async function textRange(page, selector) {
  return page.locator(selector).evaluate((el) => {
    const element = el.getBoundingClientRect();
    const range = document.createRange();
    range.selectNodeContents(el);
    const text = range.getBoundingClientRect();
    return {
      element: {
        x: element.x,
        y: element.y,
        width: element.width,
        height: element.height,
        right: element.right,
      },
      text: {
        x: text.x,
        y: text.y,
        width: text.width,
        height: text.height,
        right: text.right,
      },
    };
  });
}

async function targetStyle(page) {
  return page.locator('[data-key="transition-target"]').evaluate((el) => {
    const style = getComputedStyle(el);
    return {
      background: style.backgroundColor,
      opacity: style.opacity,
      transform: style.transform,
      transitionProperty: style.transitionProperty,
      transitionDuration: style.transitionDuration,
      transitionTimingFunction: style.transitionTimingFunction,
    };
  });
}

async function screenshot(page, testInfo, name) {
  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-rtl-transform-${name}.png`),
    fullPage: true,
  });
}

test("rtl transform: logical main axis, grid, inset, and padding mirror", async ({
  page,
}, testInfo) => {
  await openFixture(page);

  const ltrRow = await box(page, '[data-key="axis-row"]');
  const ltrA = await box(page, '[data-key="axis-a"]');
  const ltrB = await box(page, '[data-key="axis-b"]');
  const ltrC = await box(page, '[data-key="axis-c"]');
  expect(ltrA.x).toBeCloseTo(ltrRow.x, 0);
  expect(ltrB.x).toBeCloseTo(ltrA.right + 10, 0);
  expect(ltrC.x).toBeCloseTo(ltrB.right + 10, 0);

  const ltrGrid = await box(page, '[data-key="mirror-grid"]');
  const ltrGridA = await box(page, '[data-key="grid-a"]');
  const ltrGridB = await box(page, '[data-key="grid-b"]');
  const ltrGridC = await box(page, '[data-key="grid-c"]');
  expect(ltrGridA.x).toBeCloseTo(ltrGrid.x, 0);
  expect(ltrGridB.x).toBeGreaterThan(ltrGridA.x);
  expect(ltrGridC.x).toBeCloseTo(ltrGridA.x, 0);
  expect(ltrGridC.y).toBeGreaterThan(ltrGridA.y);

  const ltrStage = await box(page, '[data-key="inset-stage"]');
  const ltrInset = await box(page, '[data-key="inset-target"]');
  const ltrPadding = await box(page, '[data-key="padding-box"]');
  const ltrPaddingInner = await box(page, '[data-key="padding-inner"]');
  expect(ltrInset.x).toBeCloseTo(ltrStage.x + 20, 0);
  expect(ltrPaddingInner.x).toBeCloseTo(ltrPadding.x + 24, 0);
  expect(ltrPaddingInner.width).toBeCloseTo(ltrPadding.width - 32, 0);

  const insetStyle = await page
    .locator('[data-key="inset-target"]')
    .getAttribute("style");
  const paddingStyle = await page
    .locator('[data-key="padding-box"]')
    .getAttribute("style");
  expect(insetStyle).toContain("inset-inline-start:20px");
  expect(paddingStyle).toContain("padding-inline-start:24px");
  expect(paddingStyle).toContain("padding-inline-end:8px");
  await screenshot(page, testInfo, "ltr");

  await setDirection(page, "rtl");

  const rtlRow = await box(page, '[data-key="axis-row"]');
  const rtlA = await box(page, '[data-key="axis-a"]');
  const rtlB = await box(page, '[data-key="axis-b"]');
  const rtlC = await box(page, '[data-key="axis-c"]');
  expect(rtlA.right).toBeCloseTo(rtlRow.right, 0);
  expect(rtlB.right).toBeCloseTo(rtlA.x - 10, 0);
  expect(rtlC.right).toBeCloseTo(rtlB.x - 10, 0);
  expect(rtlA.x).toBeGreaterThan(rtlB.x);
  expect(rtlB.x).toBeGreaterThan(rtlC.x);

  const rtlGrid = await box(page, '[data-key="mirror-grid"]');
  const rtlGridA = await box(page, '[data-key="grid-a"]');
  const rtlGridB = await box(page, '[data-key="grid-b"]');
  const rtlGridC = await box(page, '[data-key="grid-c"]');
  expect(rtlGridA.right).toBeCloseTo(rtlGrid.right, 0);
  expect(rtlGridA.x).toBeGreaterThan(rtlGridB.x);
  expect(rtlGridC.x).toBeCloseTo(rtlGridA.x, 0);
  expect(rtlGridC.y).toBeGreaterThan(rtlGridA.y);

  const rtlStage = await box(page, '[data-key="inset-stage"]');
  const rtlInset = await box(page, '[data-key="inset-target"]');
  const rtlPadding = await box(page, '[data-key="padding-box"]');
  const rtlPaddingInner = await box(page, '[data-key="padding-inner"]');
  expect(rtlInset.right).toBeCloseTo(rtlStage.right - 20, 0);
  expect(rtlPaddingInner.x).toBeCloseTo(rtlPadding.x + 8, 0);
  expect(rtlPaddingInner.width).toBeCloseTo(rtlPadding.width - 32, 0);
  await screenshot(page, testInfo, "rtl");
});

test("rtl transform: start/end text alignment and ARIA survive direction changes", async ({
  page,
}, testInfo) => {
  await openFixture(page);

  let start = await textRange(page, '[data-path="0.6.1"]');
  let end = await textRange(page, '[data-path="0.6.2"]');
  let forced = await textRange(page, '[data-path="0.6.3"]');
  expect(start.text.x).toBeCloseTo(start.element.x, 0);
  expect(end.text.right).toBeCloseTo(end.element.right, 0);
  expect(forced.text.right).toBeCloseTo(forced.element.right, 0);
  expect(await page.locator('[data-path="0.6.1"]').evaluate((el) => getComputedStyle(el).textAlign))
    .toBe("start");
  expect(await page.locator('[data-path="0.6.2"]').evaluate((el) => getComputedStyle(el).textAlign))
    .toBe("end");
  await expect(page.locator('[data-path="0.6.3"]')).toHaveAttribute("dir", "rtl");
  await expect(page.locator('[data-path="0.6.1"]')).toHaveAttribute(
    "aria-label",
    "start aligned sample",
  );

  await setDirection(page, "rtl");

  start = await textRange(page, '[data-path="0.6.1"]');
  end = await textRange(page, '[data-path="0.6.2"]');
  forced = await textRange(page, '[data-path="0.6.3"]');
  expect(start.text.right).toBeCloseTo(start.element.right, 0);
  expect(end.text.x).toBeCloseTo(end.element.x, 0);
  expect(forced.text.right).toBeCloseTo(forced.element.right, 0);
  await expect(page.locator('[data-path="0.6.1"]')).toHaveAttribute(
    "aria-label",
    "start aligned sample",
  );
  await expect(page.locator('[data-path="0.6.2"]')).toHaveAttribute(
    "aria-label",
    "end aligned sample",
  );
  await screenshot(page, testInfo, "text");
});

test("rtl transform: translate, scale, rotate drive visible hit and focus geometry", async ({
  page,
}, testInfo) => {
  await openFixture(page);

  const row = await box(page, '[data-key="transform-row"]');
  const translated = await box(page, '[data-key="transform-translate"]');
  const scaled = await box(page, '[data-key="transform-scale"]');
  const rotated = await box(page, '[data-key="transform-rotate"]');

  expect(translated.x).toBeCloseTo(row.x + 40, 0);
  expect(translated.y).toBeCloseTo(row.y + 20, 0);
  expect(translated.width).toBeCloseTo(80, 0);
  expect(translated.height).toBeCloseTo(60, 0);

  const scaleCenterX = row.x + 80 + 24 + 40;
  const scaleCenterY = row.y + 30;
  expect(scaled.width).toBeCloseTo(120, 0);
  expect(scaled.height).toBeCloseTo(90, 0);
  expect(scaled.x + scaled.width / 2).toBeCloseTo(scaleCenterX, 0);
  expect(scaled.y + scaled.height / 2).toBeCloseTo(scaleCenterY, 0);

  const rotateCenterX = row.x + 80 * 2 + 24 * 2 + 40;
  const rotateCenterY = row.y + 30;
  expect(rotated.width).toBeCloseTo(60, 0);
  expect(rotated.height).toBeCloseTo(80, 0);
  expect(rotated.x + rotated.width / 2).toBeCloseTo(rotateCenterX, 0);
  expect(rotated.y + rotated.height / 2).toBeCloseTo(rotateCenterY, 0);
  expect(row.width).toBeCloseTo(420, 0);

  const hit = page.getByRole("button", { name: "Transformed hit" });
  await expect(hit).toHaveAttribute("role", "button");
  await hit.scrollIntoViewIfNeeded();
  let hitBox = await hit.boundingBox();
  const originalPoint = {
    x: hitBox.x - 50 + 5,
    y: hitBox.y - 10 + 5,
  };
  const transformedPoint = {
    x: hitBox.x + hitBox.width / 2,
    y: hitBox.y + hitBox.height / 2,
  };
  expect(
    await page.evaluate(
      ({ x, y }) => document.elementFromPoint(x, y)?.getAttribute("data-path") || "",
      originalPoint,
    ),
  ).toBe("0.7.2");
  expect(
    await page.evaluate(
      ({ x, y }) => document.elementFromPoint(x, y)?.getAttribute("data-path") || "",
      transformedPoint,
    ),
  ).toBe("0.7.2.0");

  await page.mouse.click(transformedPoint.x, transformedPoint.y);
  await expect(page.locator('[data-path="0.3"]')).toContainText("hits=1");
  await hit.focus();
  await expect(hit).toBeFocused();

  await setDirection(page, "rtl");
  const rtlHit = page.getByRole("button", { name: "Transformed hit" });
  await expect(rtlHit).toHaveAttribute("role", "button");
  await expect(rtlHit).toHaveAttribute("aria-label", "Transformed hit");
  await rtlHit.focus();
  await expect(rtlHit).toBeFocused();
  await rtlHit.scrollIntoViewIfNeeded();
  hitBox = await rtlHit.boundingBox();
  await page.mouse.click(hitBox.x + hitBox.width / 2, hitBox.y + hitBox.height / 2);
  await expect(page.locator('[data-path="0.3"]')).toContainText("hits=2");
  await screenshot(page, testInfo, "transform");
});

test("rtl transform: explicit transitions reach exact terminal state on rapid updates", async ({
  page,
}, testInfo) => {
  await openFixture(page);

  let style = await targetStyle(page);
  expect(style.background).toBe("rgb(220, 80, 70)");
  expect(Number(style.opacity)).toBeCloseTo(160 / 255, 2);
  expect(style.transform).toBe("none");
  expect(style.transitionProperty).toBe(
    "background-color, color, border-color, opacity, transform",
  );
  expect(style.transitionDuration).toBe("0.24s");
  expect(style.transitionTimingFunction).toBe("ease-out");
  await expect(page.locator('[data-key="transition-target"]')).toHaveAttribute(
    "data-nax-transition",
    "1",
  );
  await expect(page.locator('[data-key="axis-a"]')).not.toHaveAttribute(
    "data-nax-transition",
    "1",
  );
  expect(
    await page
      .locator('[data-key="axis-a"]')
      .evaluate((el) => getComputedStyle(el).transitionDuration),
  ).toBe("0s");

  const toggle = page.getByRole("button", { name: "Toggle transition" });
  await toggle.click();
  await expect(page.locator('[data-path="0.3"]')).toContainText("transition=target");
  await page.waitForTimeout(300);
  style = await targetStyle(page);
  expect(style.background).toBe("rgb(30, 100, 220)");
  expect(style.opacity).toBe("1");
  expect(style.transform).toBe("matrix(1, 0, 0, 1, 80, 0)");

  for (let count = 2; count <= 5; count += 1) {
    await page.getByRole("button", { name: "Toggle transition" }).click();
    await expect(page.locator('[data-path="0.3"]')).toContainText(`toggles=${count}`);
  }
  await page.waitForTimeout(300);
  style = await targetStyle(page);
  expect(style.background).toBe("rgb(30, 100, 220)");
  expect(style.transform).toBe("matrix(1, 0, 0, 1, 80, 0)");

  await page.getByRole("button", { name: "Toggle transition" }).click();
  await expect(page.locator('[data-path="0.3"]')).toContainText("transition=base");
  await expect(page.locator('[data-path="0.3"]')).toContainText("toggles=6");
  await page.waitForTimeout(300);
  style = await targetStyle(page);
  expect(style.background).toBe("rgb(220, 80, 70)");
  expect(Number(style.opacity)).toBeCloseTo(160 / 255, 2);
  expect(style.transform).toBe("none");
  await screenshot(page, testInfo, "transition");
});

test("rtl transform: reduced motion disables transition and lands immediately", async ({
  page,
}, testInfo) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  await openFixture(page);
  expect(await page.evaluate(() => matchMedia("(prefers-reduced-motion: reduce)").matches)).toBe(true);

  let style = await targetStyle(page);
  expect(style.transitionProperty).toBe("none");
  expect(style.transitionDuration).toBe("0s");
  expect(style.background).toBe("rgb(220, 80, 70)");
  expect(style.transform).toBe("none");

  await page.getByRole("button", { name: "Toggle transition" }).click();
  await expect(page.locator('[data-path="0.3"]')).toContainText("transition=target");
  style = await targetStyle(page);
  expect(style.transitionProperty).toBe("none");
  expect(style.transitionDuration).toBe("0s");
  expect(style.background).toBe("rgb(30, 100, 220)");
  expect(style.opacity).toBe("1");
  expect(style.transform).toBe("matrix(1, 0, 0, 1, 80, 0)");
  await screenshot(page, testInfo, "reduced-motion");
});
