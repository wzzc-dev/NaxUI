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
  server = await startServer("web_overlays", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

function trackPageErrors(page, testInfo) {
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

function colorAlpha(value) {
  const match = String(value).match(/rgba?\(([^)]+)\)/);
  if (!match) return value === "transparent" ? 0 : 1;
  const parts = match[1].split(",").map((part) => Number(part.trim()));
  return parts.length === 4 ? parts[3] : 1;
}

async function backgroundAlpha(locator) {
  const color = await locator.evaluate((el) =>
    getComputedStyle(el).backgroundColor,
  );
  return colorAlpha(color);
}

async function openFixture(page) {
  await page.goto(server.url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Overlays E2E");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "state modal=closed popover=closed toast=closed",
  );
}

test("overlays: modal focus containment, Escape, backdrop, and restoration", async ({
  page,
}, testInfo) => {
  await openFixture(page);
  const opener = page.getByRole("button", { name: "Open dialog" });
  const modal = page.getByRole("dialog", { name: "Overlay lab dialog" });
  const save = page.getByRole("button", { name: "Save dialog" });
  const cancel = page.getByRole("button", { name: "Cancel dialog" });

  await opener.click();
  await expect(modal).toBeVisible();
  await expect(modal).toHaveAttribute("aria-modal", "true");
  await expect(save).toBeFocused();
  const viewport = page.viewportSize();
  const backdrop = page.locator(".nax-modal-backdrop");
  const backdropBox = await backdrop.boundingBox();
  expect(backdropBox.x).toBeCloseTo(0, 1);
  expect(backdropBox.y).toBeCloseTo(0, 1);
  expect(backdropBox.width).toBeCloseTo(viewport.width, 1);
  expect(backdropBox.height).toBeCloseTo(viewport.height, 1);
  const scrimAlpha = await backgroundAlpha(backdrop);
  expect(scrimAlpha).toBeGreaterThan(0);
  expect(scrimAlpha).toBeLessThan(1);
  expect(await backgroundAlpha(modal)).toBeCloseTo(1, 2);

  await page.keyboard.press("Tab");
  await expect(cancel).toBeFocused();
  await page.keyboard.press("Tab");
  await expect(save).toBeFocused();
  await page.keyboard.press("Shift+Tab");
  await expect(cancel).toBeFocused();
  await page.keyboard.press("Shift+Tab");
  await expect(save).toBeFocused();

  const layerZ = await page.locator(".nax-layer").evaluate((el) =>
    Number(getComputedStyle(el).zIndex),
  );
  const modalZ = await page.locator(".nax-modal-layer").evaluate((el) =>
    Number(getComputedStyle(el).zIndex),
  );
  expect(layerZ).toBe(30);
  expect(modalZ).toBe(80);
  await capture(page, testInfo, "overlays-modal");

  await page.keyboard.press("Escape");
  await expect(modal).toHaveCount(0);
  await expect(opener).toBeFocused();
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "state modal=closed",
  );

  await opener.click();
  await expect(modal).toBeVisible();
  await expect(save).toBeFocused();
  await page.mouse.click(8, 8);
  await expect(modal).toHaveCount(0);
  await expect(opener).toBeFocused();
});

test("overlays: popover popup semantics, outside click, Escape, and toggling", async ({
  page,
}) => {
  await openFixture(page);
  const trigger = page.getByRole("button", { name: "Open menu" });
  const panel = page.getByRole("dialog", { name: "Popover" });

  await expect(trigger).toHaveAttribute("aria-haspopup", "dialog");
  await expect(trigger).toHaveAttribute("aria-expanded", "false");
  await trigger.click();
  await expect(trigger).toHaveAttribute("aria-expanded", "true");
  await expect(panel).toBeVisible();
  await expect(panel).toHaveAttribute("data-popover-panel", "1");
  await expect(page.getByRole("button", { name: "Duplicate item" })).toBeVisible();
  expect(await backgroundAlpha(panel)).toBeCloseTo(1, 2);
  const panelZ = await panel.evaluate((el) => Number(getComputedStyle(el).zIndex));
  expect(panelZ).toBe(70);

  await page.getByRole("button", { name: "Duplicate item" }).click();
  await expect(panel).toHaveCount(0);
  await expect(trigger).toHaveAttribute("aria-expanded", "false");
  await expect(page.locator('[data-path="0.0.2"]')).toContainText("duplicate=1");

  await trigger.click();
  await expect(panel).toBeVisible();
  await page.mouse.click(920, 760);
  await expect(panel).toHaveCount(0);
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "popover=closed",
  );

  await trigger.click();
  await expect(panel).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(panel).toHaveCount(0);

  await trigger.click();
  await expect(panel).toBeVisible();
  await trigger.click();
  await expect(panel).toHaveCount(0);
  await expect(trigger).toHaveAttribute("aria-expanded", "false");
});

test("overlays: keyboard popover opens into panel and restores trigger focus", async ({
  page,
}) => {
  await openFixture(page);
  const trigger = page.getByRole("button", { name: "Open menu" });
  const panel = page.getByRole("dialog", { name: "Popover" });
  const duplicate = page.getByRole("button", { name: "Duplicate item" });
  const close = page.getByRole("button", { name: "Close menu" });

  await trigger.focus();
  await expect(trigger).toBeFocused();
  await page.keyboard.press("Enter");
  await expect(trigger).toHaveAttribute("aria-expanded", "true");
  await expect(panel).toBeVisible();
  await expect(duplicate).toBeFocused();

  await page.keyboard.press("Tab");
  await expect(close).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(panel).toHaveCount(0);
  await expect(trigger).toBeFocused();
  await expect(trigger).toHaveAttribute("aria-expanded", "false");

  await page.keyboard.press(" ");
  await expect(trigger).toHaveAttribute("aria-expanded", "true");
  await expect(panel).toBeVisible();
  await expect(duplicate).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(panel).toHaveCount(0);
  await expect(trigger).toBeFocused();
});

test("overlays: edge popover flips, clamps, and follows page scroll", async ({
  page,
}, testInfo) => {
  await openFixture(page);
  await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
  const trigger = page.getByRole("button", { name: "Edge menu", exact: true });
  const panel = page.getByRole("dialog", { name: "Edge menu panel" });
  await trigger.click();
  await expect(panel).toBeVisible();
  await expect(panel).toHaveAttribute("data-placement", "above");
  await expect(panel).toHaveAttribute("data-collision", "flipped");
  const wrapper = trigger.locator("xpath=..");
  await expect(wrapper).toHaveAttribute(
    "data-popover-placement",
    "bottom-start",
  );
  await expect(wrapper).toHaveAttribute("data-popover-align", "start");

  const viewport = page.viewportSize();
  const firstTriggerBox = await trigger.boundingBox();
  const firstPanelBox = await panel.boundingBox();
  expect(firstPanelBox.x).toBeGreaterThanOrEqual(7.5);
  expect(firstPanelBox.y).toBeGreaterThanOrEqual(7.5);
  expect(firstPanelBox.x + firstPanelBox.width).toBeLessThanOrEqual(
    viewport.width - 7.5,
  );
  expect(firstPanelBox.y + firstPanelBox.height).toBeLessThanOrEqual(
    viewport.height - 7.5,
  );
  expect(firstPanelBox.y + firstPanelBox.height).toBeLessThanOrEqual(
    firstTriggerBox.y + 0.5,
  );
  expect(firstPanelBox.x).toBeLessThan(firstTriggerBox.x);
  expect(await backgroundAlpha(panel)).toBeCloseTo(1, 2);
  await capture(page, testInfo, "overlays-edge-popover");

  await page.evaluate(() => window.scrollBy(0, -80));
  await page.waitForTimeout(100);
  const scrolledTriggerBox = await trigger.boundingBox();
  const scrolledPanelBox = await panel.boundingBox();
  expect(scrolledTriggerBox.y - firstTriggerBox.y).toBeCloseTo(80, 0);
  expect(scrolledPanelBox.y - firstPanelBox.y).toBeCloseTo(
    scrolledTriggerBox.y - firstTriggerBox.y,
    0,
  );
  await page.keyboard.press("Escape");
  await expect(panel).toHaveCount(0);
});

test("overlays: popover follows an in-container scroll and hides when clipped", async ({
  page,
}) => {
  await openFixture(page);
  const region = page.locator('[data-key="overlay-scroll-region"]');
  const trigger = page.getByRole("button", { name: "Scrolled menu", exact: true });
  const panel = page.getByRole("dialog", { name: "Scrolled menu panel" });
  await region.scrollIntoViewIfNeeded();
  await trigger.click();
  await expect(panel).toBeVisible();
  const wrapper = trigger.locator("xpath=..");
  const firstTriggerBox = await trigger.boundingBox();
  const firstPanelBox = await panel.boundingBox();
  const regionBox = await region.boundingBox();
  expect(firstPanelBox.y).toBeGreaterThan(firstTriggerBox.y);
  expect(firstPanelBox.x).toBeGreaterThanOrEqual(regionBox.x - 0.5);
  expect(firstPanelBox.y).toBeGreaterThanOrEqual(regionBox.y - 0.5);
  expect(firstPanelBox.x + firstPanelBox.width).toBeLessThanOrEqual(
    regionBox.x + regionBox.width + 0.5,
  );
  expect(firstPanelBox.y + firstPanelBox.height).toBeLessThanOrEqual(
    regionBox.y + regionBox.height + 0.5,
  );

  await region.evaluate((el) => {
    el.scrollTop = 40;
  });
  await page.waitForTimeout(100);
  const scrolledTriggerBox = await trigger.boundingBox();
  const scrolledPanelBox = await panel.boundingBox();
  expect(firstTriggerBox.y - scrolledTriggerBox.y).toBeCloseTo(40, 0);
  expect(firstPanelBox.y - scrolledPanelBox.y).toBeCloseTo(
    firstTriggerBox.y - scrolledTriggerBox.y,
    0,
  );

  await region.evaluate((el) => {
    el.scrollTop = el.scrollHeight;
  });
  await page.waitForTimeout(100);
  await expect(panel).toBeHidden();
  await expect(wrapper).toHaveAttribute("data-panel-clipped", "1");
  await page.keyboard.press("Escape");
  await expect(panel).toHaveCount(0);
});

test("overlays: toast queue caps overflow and preserves oldest visible", async ({
  page,
}, testInfo) => {
  await openFixture(page);
  const stack = page.locator(".nax-toast-stack");
  await expect(stack).toHaveAttribute("data-toast-max-visible", "3");
  await expect(stack).toHaveAttribute("data-toast-overflow", "replace-oldest");

  await page.getByRole("button", { name: "Burst 4 toasts" }).click();
  await expect(page.locator('[data-path="0.0.2"]')).toContainText("burst=3");
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "burst-dismiss=1",
  );
  const burstA = page.getByRole("status", { name: "Burst A" });
  const burstB = page.getByRole("status", { name: "Burst B" });
  const burstC = page.getByRole("alert", { name: "Burst C" });
  const burstD = page.getByRole("alert", { name: "Burst D" });
  await expect(burstA).toHaveCount(0);
  await expect(burstB).toBeVisible();
  await expect(burstC).toBeVisible();
  await expect(burstD).toBeVisible();
  const replaceB = await burstB.boundingBox();
  const replaceC = await burstC.boundingBox();
  const replaceD = await burstD.boundingBox();
  expect(replaceB.y).toBeLessThan(replaceC.y);
  expect(replaceC.y).toBeLessThan(replaceD.y);

  await page.getByRole("button", { name: "Toggle queue" }).click();
  await expect(stack).toHaveAttribute("data-toast-overflow", "queue");
  await page.getByRole("button", { name: "Burst 4 toasts" }).click();
  await expect(page.locator('[data-path="0.0.2"]')).toContainText("burst=4");
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "burst-dismiss=1",
  );
  await expect(burstA).toHaveCount(0);
  await expect(burstB).toBeVisible();
  await expect(burstC).toBeVisible();
  await expect(burstD).toBeVisible();
  await expect(page.locator(".nax-toast")).toHaveCount(3);
  await page.waitForTimeout(200);
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "burst-dismiss=1",
  );
  await capture(page, testInfo, "overlays-queue");
});

test("overlays: toast hover pauses and resumes from the remaining time", async ({
  page,
}) => {
  await openFixture(page);
  const alert = page.getByRole("alert", { name: "Upload failed" });
  await page.getByRole("button", { name: "Show alert" }).click();
  await expect(alert).toBeVisible();
  await page.waitForTimeout(1200);
  await alert.hover();
  await page.waitForTimeout(2200);
  await expect(alert).toBeVisible();
  await page.mouse.move(4, 4);
  await expect(alert).toHaveCount(0, { timeout: 2600 });
  await expect(page.locator('[data-path="0.0.2"]')).toContainText("alert=closed");
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "alert-dismiss=1",
  );
  await page.waitForTimeout(500);
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "alert-dismiss=1",
  );
});

test("overlays: toast stack status/alert semantics, action, dismiss, timeout", async ({
  page,
}, testInfo) => {
  await openFixture(page);
  const status = page.getByRole("status", { name: "Draft saved" });
  const alert = page.getByRole("alert", { name: "Upload failed" });

  await page.getByRole("button", { name: "Show toast" }).click();
  await expect(status).toBeVisible();
  await expect(status).toHaveAttribute("aria-live", "polite");
  await expect(status).toHaveAttribute("aria-atomic", "true");
  await expect(status).toHaveAttribute("data-toast", "1");
  const remaining = Number(
    await status.locator("[data-toast-timeout]").getAttribute("data-toast-timeout"),
  );
  expect(remaining).toBeGreaterThan(0);
  expect(remaining).toBeLessThanOrEqual(15000);

  await page.getByRole("button", { name: "Show alert" }).click();
  await expect(alert).toBeVisible();
  await expect(alert).toHaveAttribute("aria-live", "assertive");
  await expect(page.locator(".nax-toast-stack .nax-toast")).toHaveCount(2);
  const stackZ = await page.locator(".nax-toast-stack").evaluate((el) =>
    Number(getComputedStyle(el).zIndex),
  );
  expect(stackZ).toBe(90);

  await page.getByRole("button", { name: "Undo" }).click();
  await expect(page.locator('[data-path="0.0.2"]')).toContainText(
    "toast-action=1",
  );
  await expect(status).toBeVisible();
  await status.getByRole("button", { name: "Dismiss" }).click();
  await expect(status).toHaveCount(0);
  await expect(alert).toBeVisible();
  await expect(alert).toHaveCount(0, { timeout: 6000 });
  await expect(page.locator('[data-path="0.0.2"]')).toContainText("alert=closed");

  await page.getByRole("button", { name: "Show toast" }).click();
  await page.getByRole("button", { name: "Open menu" }).click();
  await expect(status).toBeVisible();
  await expect(page.getByRole("dialog", { name: "Popover" })).toBeVisible();
  await capture(page, testInfo, "overlays-stack");
});
