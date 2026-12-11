const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;

let server;
let url;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  server = await startServer("tooltip", BIN_DIR);
  url = server.url;
});

test.afterAll(async () => {
  if (server) await server.stop();
});

function trackPageErrors(page, testInfo) {
  const errors = [];
  testInfo._naxuiTooltipErrors = errors;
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
  expect(
    testInfo._naxuiTooltipErrors || [],
    "browser console/network errors",
  ).toEqual([]);
});

function tooltipFor(page, path) {
  return page.locator(`.nax-tooltip[data-tooltip-for="${path}"]`);
}

async function elementRect(locator) {
  return locator.evaluate((element) => {
    const rect = element.getBoundingClientRect();
    return {
      left: rect.left,
      top: rect.top,
      right: rect.right,
      bottom: rect.bottom,
      width: rect.width,
      height: rect.height,
    };
  });
}

async function openTooltipPage(page) {
  await page.goto(url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Tooltip");
  await page.mouse.move(1, 1);
  await page.waitForTimeout(100);
}

test("hover enters once, renders semantic tooltip, moves pointer and leaves once", async ({
  page,
}) => {
  await openTooltipPage(page);
  const trigger = page.getByRole("button", { name: "Hover for tooltip" });
  const tip = tooltipFor(page, "0.0.2.1.0");
  const status = page.locator('[data-path="0.0.2.2"]');

  expect(await tip.getAttribute("role")).toBe("tooltip");
  expect(await tip.getAttribute("aria-hidden")).toBeNull();
  expect(await tip.getAttribute("hidden")).toBe("");
  expect(await trigger.getAttribute("aria-describedby")).toBe(
    "nax-tooltip-0-0-2-1-0",
  );

  await trigger.hover();
  await page.waitForTimeout(150);
  await expect(tip).toBeHidden();
  await expect(tip).toBeVisible({ timeout: 3000 });
  expect((await tip.textContent()).trim()).toBe(
    "Native and Web share this delayed tooltip.",
  );
  await expect(status).toContainText("hover=Hover for tooltip");
  await expect(status).toContainText("enters=1 leaves=0");
  await expect(status).not.toContainText("pointer=-1,-1");

  const triggerBox = await elementRect(trigger);
  const tipBox = await elementRect(tip);
  expect(tipBox.top).toBeGreaterThanOrEqual(triggerBox.bottom);
  expect(tipBox.left).toBeGreaterThanOrEqual(8);
  expect(tipBox.right).toBeLessThanOrEqual(
    (await page.evaluate(() => window.innerWidth)) - 8 + 0.5,
  );
  expect(await tip.evaluate((el) => getComputedStyle(el).pointerEvents)).toBe(
    "none",
  );

  for (let i = 0; i < 8; i += 1) {
    await page.mouse.move(
      triggerBox.left + 8 + (i % 4) * 8,
      triggerBox.top + 8 + (i % 3) * 6,
    );
    await page.waitForTimeout(20);
  }
  await page.waitForTimeout(200);
  await expect(status).toContainText("enters=1 leaves=0");
  await expect(tip).toBeVisible();

  await page.mouse.move(2, 2);
  await expect(tip).toBeHidden();
  await expect(status).toContainText("hover=none");
  await expect(status).toContainText("enters=1 leaves=1");
});

test("pointermove channel is throttled instead of flooding the server", async ({
  page,
}) => {
  const eventBodies = [];
  page.on("request", (request) => {
    if (request.url().endsWith("/event") && request.postData()) {
      eventBodies.push(request.postData());
    }
  });
  await openTooltipPage(page);
  const trigger = page.getByRole("button", { name: "Hover for tooltip" });
  const box = await trigger.boundingBox();
  const moveStartedAt = Date.now();
  // Buttons are pill shaped (`border-radius: 999px`), so the corner pixels sit
  // outside the rounded hit area and would read as a pointer leave. Sweep along
  // the horizontal centreline so the path stays inside the trigger at any
  // radius the theme picks.
  const sweepY = box.y + box.height / 2;
  await page.mouse.move(box.x + 6, sweepY);
  await page.mouse.move(box.x + box.width - 6, sweepY, { steps: 30 });
  const moveElapsedMs = Date.now() - moveStartedAt;
  await page.waitForTimeout(500);
  await expect(tooltipFor(page, "0.0.2.1.0")).toBeVisible();

  const pointerMoves = eventBodies.filter((body) =>
    body.includes("event=pointermove"),
  );
  const transitions = eventBodies.filter((body) =>
    body.includes("event=hover-transition"),
  );
  expect(pointerMoves.length).toBeGreaterThan(0);
  expect(pointerMoves.length).toBeLessThanOrEqual(
    Math.ceil(moveElapsedMs / 100) + 2,
  );
  expect(transitions.length).toBe(1);
  expect(new URLSearchParams(transitions[0]).get("next")).toBe(
    "0,0.0.2.1.0",
  );
  expect(new URLSearchParams(pointerMoves[0]).get("paths")).toBe("0");
});

test("keyboard focus shows the same tooltip and blur hides it", async ({
  page,
}) => {
  await openTooltipPage(page);
  const button = page.getByRole("button", { name: "Hover for tooltip" });
  const input = page.getByRole("textbox", { name: "Name" });
  const buttonTip = tooltipFor(page, "0.0.2.1.0");
  const inputTip = tooltipFor(page, "0.0.2.1.1");

  await page.keyboard.press("Tab");
  await expect(button).toBeFocused();
  await expect(buttonTip).toBeVisible({ timeout: 3000 });
  expect(await buttonTip.textContent()).toBe(
    "Native and Web share this delayed tooltip.",
  );

  await page.keyboard.press("Tab");
  await expect(input).toBeFocused();
  await expect(inputTip).toBeVisible({ timeout: 2000 });
  await expect(buttonTip).toBeHidden();
  expect(await input.getAttribute("aria-describedby")).toBe(
    "nax-tooltip-0-0-2-1-1",
  );

  await page.evaluate(() => document.activeElement.blur());
  await expect(inputTip).toBeHidden();
  await expect(buttonTip).toBeHidden();
});

test("viewport-edge tooltip flips above and clamps horizontally", async ({
  page,
}) => {
  await openTooltipPage(page);
  const trigger = page.getByRole("button", { name: "Viewport edge trigger" });
  const tip = tooltipFor(page, "0.1.0.1");
  const triggerBox = await elementRect(trigger);
  expect(triggerBox.bottom).toBeGreaterThan(800);

  await trigger.hover();
  await expect(tip).toBeVisible({ timeout: 2000 });
  expect(await tip.getAttribute("data-placement")).toBe("above");
  const tipBox = await elementRect(tip);
  expect(tipBox.bottom).toBeLessThanOrEqual(triggerBox.top);
  expect(tipBox.left).toBeGreaterThanOrEqual(8);
  expect(tipBox.right).toBeLessThanOrEqual(
    (await page.evaluate(() => window.innerWidth)) - 8 + 0.5,
  );
  expect(tipBox.bottom).toBeLessThanOrEqual(
    (await page.evaluate(() => window.innerHeight)) - 8 + 0.5,
  );
});

test("scroll, pointer down and window blur dismiss visible tooltips", async ({
  page,
}) => {
  await openTooltipPage(page);
  const trigger = page.getByRole("button", { name: "Hover for tooltip" });
  const tip = tooltipFor(page, "0.0.2.1.0");

  await trigger.hover();
  await expect(tip).toBeVisible({ timeout: 3000 });
  await page.locator('[data-path="0.0.3.2"]').evaluate((el) => {
    // The scroll viewport is restored to its declared offset (56) clamped by
    // its own content, so the old hard-coded 96 sat past the range and moved
    // nothing. Scroll the viewport the other way instead: any real movement
    // is what dismisses the tooltip.
    el.scrollTop = 0;
  });
  await expect(tip).toBeHidden();

  await page.mouse.move(2, 2);
  await trigger.hover();
  await expect(tip).toBeVisible({ timeout: 3000 });
  const box = await trigger.boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.down();
  await expect(tip).toBeHidden();
  await page.mouse.up();

  await page.mouse.move(2, 2);
  await trigger.hover();
  await expect(tip).toBeVisible({ timeout: 3000 });
  await page.evaluate(() => window.dispatchEvent(new Event("blur")));
  await expect(tip).toBeHidden();
});

test("fully clipped trigger never exposes its tooltip", async ({ page }) => {
  await openTooltipPage(page);
  const clipped = page.locator('[data-path="0.0.3.2.0"]');
  const container = page.locator('[data-path="0.0.3.2"]');
  const clippedBox = await elementRect(clipped);
  const containerBox = await elementRect(container);
  expect(clippedBox.bottom).toBeLessThanOrEqual(containerBox.top);

  const tip = tooltipFor(page, "0.0.3.2.0");
  await page.mouse.move(
    clippedBox.left + clippedBox.width / 2,
    clippedBox.top + clippedBox.height / 2,
  );
  await page.waitForTimeout(800);
  await expect(tip).toBeHidden();
  await expect(page.locator(".nax-tooltip:not([hidden])")).toHaveCount(0);
});
