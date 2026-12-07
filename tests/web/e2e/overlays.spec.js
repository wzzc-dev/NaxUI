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
