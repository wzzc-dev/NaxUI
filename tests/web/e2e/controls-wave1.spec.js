const fs = require("node:fs");
const path = require("node:path");
const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const EVIDENCE_DIR = path.resolve("test-results", "screenshots");

let server;
let state;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  fs.mkdirSync(EVIDENCE_DIR, { recursive: true });
  server = await startServer("controls_wave1", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

function trackPageErrors(page, testInfo) {
  const errors = [];
  testInfo._naxuiControlErrors = errors;
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(`console.error: ${message.text()}`);
  });
  page.on("pageerror", (error) => errors.push(`pageerror: ${error.message}`));
  page.on("requestfailed", (request) => {
    if (request.url().startsWith("data:")) return;
    const failure = request.failure();
    errors.push(
      `requestfailed: ${request.method()} ${request.url()} ${failure ? failure.errorText : ""}`,
    );
  });
  page.on("response", (response) => {
    if (response.status() >= 400) errors.push(`HTTP ${response.status()}: ${response.url()}`);
  });
}

test.beforeEach(async ({ page }, testInfo) => {
  trackPageErrors(page, testInfo);
  await page.goto(server.url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Controls Wave 1 E2E");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
  state = page.locator('[data-path="0.2"]');
});

test.afterEach(async ({}, testInfo) => {
  expect(testInfo._naxuiControlErrors || [], "browser console/network errors").toEqual([]);
});

async function screenshot(page, testInfo, name) {
  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-controls-wave1-${name}.png`),
    fullPage: true,
  });
}

test("accordion uses buttons, one expanded item, keyboard focus, and aria regions", async ({
  page,
}, testInfo) => {
  const account = page.getByRole("button", { name: "Account" });
  const billing = page.getByRole("button", { name: "Billing" });
  const accountBody = page.locator('[data-path="0.4.0.1"]');
  const billingBody = page.locator('[data-path="0.4.1.1"]');

  await expect(account).toHaveAttribute("aria-expanded", "true");
  await expect(billing).toHaveAttribute("aria-expanded", "false");
  await expect(accountBody).toBeVisible();
  await expect(billingBody).toBeHidden();
  await expect(page.locator('[role="region"][aria-labelledby="nax-accordion-header-0-4-0-0"]')).toHaveCount(1);

  await billing.click();
  await expect(billing).toHaveAttribute("aria-expanded", "true");
  await expect(account).toHaveAttribute("aria-expanded", "false");
  await expect(billingBody).toBeVisible();
  await expect(accountBody).toBeHidden();
  await expect(state).toContainText("accordion=1");

  await account.focus();
  await page.keyboard.press("ArrowDown");
  await expect(billing).toBeFocused();
  await page.keyboard.press("Enter");
  await expect(account).toHaveAttribute("aria-expanded", "false");
  await expect(billing).toHaveAttribute("aria-expanded", "false");
  await expect(state).toContainText("accordion=-1");
  await page.keyboard.press("End");
  await page.keyboard.press("Space");
  await expect(page.getByRole("button", { name: "Security" })).toBeFocused();
  await expect(page.getByRole("button", { name: "Security" })).toHaveAttribute("aria-expanded", "true");
  await screenshot(page, testInfo, "accordion");
});

test("breadcrumbs preserve current item semantics and invoke only links", async ({
  page,
}, testInfo) => {
  const nav = page.getByRole("navigation", { name: "Breadcrumb" });
  const current = page.locator('[data-path="0.6.2"]');
  await expect(nav).toHaveCount(1);
  await expect(current).toHaveAttribute("aria-current", "page");
  await expect(current).toHaveAttribute("aria-disabled", "true");
  await expect(current).not.toHaveAttribute("href");

  await page.getByRole("link", { name: "Workspace" }).click();
  await expect(state).toContainText("breadcrumb=0");
  await screenshot(page, testInfo, "breadcrumbs");
});

test("segmented control is a radiogroup with one tab stop and skips disabled options", async ({
  page,
}, testInfo) => {
  const group = page.getByRole("radiogroup", { name: "Period" });
  const day = page.getByRole("radio", { name: "Day" });
  const week = page.getByRole("radio", { name: "Week" });
  const month = page.getByRole("radio", { name: "Month" });

  await expect(group).toHaveCount(1);
  await expect(day).toHaveAttribute("aria-checked", "true");
  await expect(day).toHaveAttribute("tabindex", "0");
  await expect(month).toHaveAttribute("tabindex", "-1");
  await expect(week).toBeDisabled();

  await month.click();
  await expect(month).toHaveAttribute("aria-checked", "true");
  await expect(day).toHaveAttribute("aria-checked", "false");
  await expect(state).toContainText("segment=2");

  await day.focus();
  await page.keyboard.press("ArrowRight");
  await expect(month).toBeFocused();
  await expect(month).toHaveAttribute("aria-checked", "true");
  await page.keyboard.press("Home");
  await expect(day).toBeFocused();
  await expect(day).toHaveAttribute("aria-checked", "true");
  await page.keyboard.press("End");
  await expect(month).toBeFocused();
  await screenshot(page, testInfo, "segmented");
});

test("stepper clamps with buttons and keyboard and exposes spinbutton semantics", async ({
  page,
}, testInfo) => {
  const stepper = page.getByRole("spinbutton", { name: "Quantity" });
  const increase = page.getByRole("button", { name: "Increase" });
  const decrease = page.getByRole("button", { name: "Decrease" });
  await expect(stepper).toHaveAttribute("aria-valuemin", "0");
  await expect(stepper).toHaveAttribute("aria-valuemax", "10");
  await expect(stepper).toHaveAttribute("aria-valuenow", "4");

  await increase.click();
  await expect(stepper).toHaveAttribute("aria-valuenow", "6");
  await expect(state).toContainText("stepper=6");
  await stepper.focus();
  await page.keyboard.press("Home");
  await expect(stepper).toHaveAttribute("aria-valuenow", "0");
  await expect(decrease).toBeDisabled();
  await page.keyboard.press("ArrowDown");
  await expect(stepper).toHaveAttribute("aria-valuenow", "0");
  await page.keyboard.press("ArrowUp");
  await expect(stepper).toHaveAttribute("aria-valuenow", "2");
  await page.keyboard.press("PageUp");
  await expect(stepper).toHaveAttribute("aria-valuenow", "10");
  await expect(increase).toBeDisabled();
  await page.keyboard.press("PageUp");
  await expect(stepper).toHaveAttribute("aria-valuenow", "10");
  await page.keyboard.press("End");
  await expect(stepper).toHaveAttribute("aria-valuenow", "10");
  await page.keyboard.press("Home");
  await expect(stepper).toHaveAttribute("aria-valuenow", "0");
  await screenshot(page, testInfo, "stepper");
});

test("rating previews on hover, restores on leave, and clamps keyboard changes", async ({
  page,
}, testInfo) => {
  const rating = page.getByRole("slider", { name: "Quality" });
  const star5 = page.locator('[data-rating-star="5"]');
  const star3 = page.locator('[data-rating-star="3"]');
  await expect(rating).toHaveAttribute("aria-valuemin", "1");
  await expect(rating).toHaveAttribute("aria-valuemax", "5");
  await expect(rating).toHaveAttribute("aria-valuenow", "3");

  await star5.hover();
  await expect(star5).toHaveAttribute("data-preview", "1");
  await page.mouse.move(0, 0);
  await expect(star5).toHaveAttribute("data-preview", "0");
  await expect(star3).toHaveAttribute("data-preview", "1");

  await rating.focus();
  await page.keyboard.press("End");
  await expect(rating).toHaveAttribute("aria-valuenow", "5");
  await page.keyboard.press("ArrowUp");
  await expect(rating).toHaveAttribute("aria-valuenow", "5");
  await page.keyboard.press("Home");
  await expect(rating).toHaveAttribute("aria-valuenow", "1");
  await page.keyboard.press("ArrowDown");
  await expect(rating).toHaveAttribute("aria-valuenow", "1");
  await page.locator('[data-rating-star="4"]').click();
  await expect(rating).toHaveAttribute("aria-valuenow", "4");
  await expect(state).toContainText("rating=4");
  await screenshot(page, testInfo, "rating");
});

test("avatar, badge, breadcrumb, and skeleton retain visual-only semantics", async ({
  page,
}, testInfo) => {
  const avatar = page.getByRole("img", { name: "Wave one user" });
  await expect(avatar).toHaveAttribute("aria-description", "Status: online");
  expect(await avatar.evaluate((element) => getComputedStyle(element).borderRadius)).toBe("50%");

  await expect(page.getByRole("status")).toHaveCount(3);
  await expect(page.getByRole("status", { name: "99+" })).toHaveText("99+");
  expect(await page.getByRole("status").first().getAttribute("tabindex")).toBeNull();

  const skeleton = page.locator(".nax-skeleton").first();
  await expect(skeleton).toHaveAttribute("aria-hidden", "true");
  expect(await skeleton.evaluate((element) => element.tabIndex)).toBe(-1);
  expect(await skeleton.evaluate((element) => getComputedStyle(element).pointerEvents)).toBe("none");
  await screenshot(page, testInfo, "avatar-badge-skeleton");
});

test("prefers-reduced-motion disables skeleton animation", async ({ page }, testInfo) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  const skeleton = page.locator(".nax-skeleton").first();
  await expect(skeleton).toHaveAttribute("aria-hidden", "true");
  expect(await skeleton.evaluate((element) => getComputedStyle(element).animationName)).toBe("none");
  expect(await skeleton.evaluate((element) => getComputedStyle(element).opacity)).toBe("0.75");
  await screenshot(page, testInfo, "reduced-motion");
});
