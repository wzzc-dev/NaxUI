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
  server = await startServer("web_svg", BIN_DIR);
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
  await expect(page).toHaveTitle("NaxUI SVG E2E");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
}

async function box(page, selector) {
  return page.locator(selector).evaluate((el) => {
    const r = el.getBoundingClientRect();
    return { x: r.x, y: r.y, width: r.width, height: r.height };
  });
}

test("renders real inline SVG with matching aspect, intrinsic size, and clipping", async ({
  page,
}, testInfo) => {
  await openFixture(page);

  const aspect = await box(page, '[data-path="0.2.0"]');
  expect(aspect.width).toBeCloseTo(200, 0);
  expect(aspect.height).toBeCloseTo(100, 0);

  const intrinsic = await box(page, '[data-path="0.2.1"]');
  expect(intrinsic.width).toBeCloseTo(80, 0);
  expect(intrinsic.height).toBeCloseTo(40, 0);

  const clipped = await box(page, '[data-path="0.3.0"]');
  expect(clipped.width).toBeCloseTo(90, 0);
  expect(clipped.height).toBeCloseTo(80, 0);
  await expect(page.locator('[data-path="0.3.0"]')).toHaveCSS("overflow", "hidden");

  const svg = await box(page, '[data-path="0.3.0"] svg');
  expect(svg.width).toBeCloseTo(90, 0);
  expect(svg.height).toBeCloseTo(80, 0);
  await expect(page.locator('[data-path="0.3.0"] svg')).toHaveAttribute(
    "preserveAspectRatio",
    "xMidYMid meet",
  );
  await expect(page.locator('[data-path="0.2.0"]')).toHaveCSS(
    "aspect-ratio",
    "2 / 1",
  );
  expect(await page.locator(".nax-svg svg").count()).toBe(3);
  expect(await page.locator(".nax-svg svg script, .nax-svg svg image, .nax-svg svg use").count()).toBe(0);
  expect(await page.locator(".nax-svg svg path").count()).toBeGreaterThanOrEqual(5);

  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-svg.png`),
    fullPage: true,
  });
});

test("rejects active input and reports ignored unsupported features", async ({
  page,
}) => {
  await openFixture(page);
  await expect(page.locator('[data-path="0.5"] .nax-svg-missing')).toContainText(
    "unsupported active element: script",
  );
  await expect(page.locator('[data-path="0.4"]')).toContainText(
    "element <ellipse> ignored",
  );
  await expect(page.locator('[data-path="0.4"]')).toContainText(
    "attribute filter",
  );
  expect(await page.locator(".nax-svg svg script").count()).toBe(0);
  expect(await page.evaluate(() => window.__nax_svg_pwned)).toBeUndefined();
});
