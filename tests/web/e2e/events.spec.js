const fs = require("node:fs");
const path = require("node:path");
const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const EVIDENCE_DIR = path.resolve("test-results", "screenshots");

let server;
let url;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  server = await startServer("web_events", BIN_DIR);
  url = server.url;
});

test.afterAll(async () => {
  if (server) {
    await server.stop();
  }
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

function eventPosts(page) {
  const posts = [];
  page.on("request", (request) => {
    if (request.method() === "POST" && request.url().endsWith("/event")) {
      posts.push(request.postData() || "");
    }
  });
  return posts;
}

async function capture(page, testInfo, name) {
  fs.mkdirSync(EVIDENCE_DIR, { recursive: true });
  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-${name}.png`),
    fullPage: true,
  });
}

test("click propagation: capture target bubble and stop", async ({
  page,
}, testInfo) => {
  await page.goto(url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Web Click Propagation");
  await expect(page.locator("#naxui-root")).toHaveCount(1);

  const root = page.locator('[data-key="event-root"]');
  const normalButton = page.getByRole("button", { name: "Normal target" });
  const blockedButton = page.getByRole("button", { name: "Blocked target" });
  const normalAncestor = page.locator('[data-key="normal-ancestor"]');
  const blockedAncestor = page.locator('[data-key="blocked-ancestor"]');
  const normalBlank = page.getByText("blank descendant", { exact: true });

  await expect(normalButton).toHaveAttribute("data-click", "1");
  await expect(blockedButton).toHaveAttribute("data-click", "1");
  expect(
    await root.getAttribute("data-click"),
    "capture-only root observer must not advertise itself as a click target",
  ).toBeNull();
  expect(
    await normalAncestor.getAttribute("data-click"),
    "typed capture/bubble ancestor must not advertise itself as a click target",
  ).toBeNull();
  expect(
    await blockedAncestor.getAttribute("data-click"),
    "stopping capture ancestor must not advertise itself as a click target",
  ).toBeNull();

  const normalPath = await normalButton.getAttribute("data-path");
  const blockedPath = await blockedButton.getAttribute("data-path");
  const normalAncestorPath = await normalAncestor.getAttribute("data-path");
  const blockedAncestorPath = await blockedAncestor.getAttribute("data-path");
  expect(normalPath).toMatch(/^0\./);
  expect(blockedPath).toMatch(/^0\./);
  expect(normalPath.startsWith(`${normalAncestorPath}.`)).toBe(true);
  expect(blockedPath.startsWith(`${blockedAncestorPath}.`)).toBe(true);

  const posts = eventPosts(page);

  await normalButton.click();
  await expect(
    page.getByText("normal C=1 T=1 B=1 order=CTB", { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText(`observed path=${normalPath}`, { exact: true }),
  ).toBeVisible();
  await expect.poll(() => posts.length).toBe(1);
  expect(posts[0]).toBe(`path=${encodeURIComponent(normalPath)}&event=click&value=`);

  await normalBlank.click();
  await expect(
    page.getByText("normal C=1 T=1 B=1 order=CTB", { exact: true }),
  ).toBeVisible();
  await expect.poll(() => posts.length).toBe(1);

  await blockedButton.click();
  await expect(
    page.getByText("blocked C=1 T=0 B=0 order=C", { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText(`observed path=${blockedPath}`, { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText("normal C=1 T=1 B=1 order=CTB", { exact: true }),
  ).toBeVisible();
  await expect.poll(() => posts.length).toBe(2);
  expect(posts[1]).toBe(`path=${encodeURIComponent(blockedPath)}&event=click&value=`);

  await capture(page, testInfo, "events");
});
