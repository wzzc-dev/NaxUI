const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;

let server;
let url;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  server = await startServer("rich_text", BIN_DIR);
  url = server.url;
});

test.afterAll(async () => {
  if (server) await server.stop();
});

test("rich text serializes semantic spans with equivalent styles", async ({ page }) => {
  await page.goto(url);
  const rich = page.locator(".nax-rich-text").first();
  await expect(rich).toBeVisible();
  await expect(rich).toHaveCSS("white-space", "pre-wrap");
  const lineHeight = await rich.evaluate((el) =>
    parseFloat(window.getComputedStyle(el).lineHeight),
  );
  expect(lineHeight).toBeCloseTo(25.2, 1);
  const spans = rich.locator("span");
  await expect(spans).toHaveCount(10);
  await expect(spans.nth(1)).toHaveCSS("font-weight", "700");
  await expect(spans.nth(3)).toHaveCSS("font-style", "italic");
  await expect(spans.nth(5)).toHaveCSS("font-size", "28px");
  // color_token_t.PRIMARY resolves to the theme brand token (core/core.n).
  await expect(spans.nth(7)).toHaveCSS("color", "rgb(109, 156, 254)");
  await expect(spans.nth(9)).toHaveCSS("color", "rgb(214, 40, 40)");
  expect(await rich.textContent()).toBe("Regular bold, italic, big, primary, red");
  await expect(rich).toHaveAttribute("aria-label", "Regular bold, italic, big, primary, red");
});

test("rich text wraps mixed runs and preserves explicit whitespace", async ({ page }) => {
  await page.goto(url);
  const rich = page.locator(".nax-rich-text").nth(1);
  await expect(rich).toBeVisible();
  await expect(rich).toHaveCSS("width", "220px");
  await expect(rich).toHaveCSS("white-space", "pre-wrap");
  const box = await rich.boundingBox();
  expect(box).not.toBeNull();
  expect(box.height).toBeGreaterThan(60);
  expect(await rich.textContent()).toBe(
    "Wrapping uses measured advances across mixed runs, explicit\nnewlines, and   preserved spaces.",
  );
  const visualLines = await rich.evaluate((el) => {
    const range = document.createRange();
    range.selectNodeContents(el);
    const tops = Array.from(range.getClientRects())
      .filter((rect) => rect.width > 0 && rect.height > 0)
      .map((rect) => Math.round(rect.top * 10) / 10);
    return new Set(tops).size;
  });
  expect(visualLines).toBeGreaterThan(2);
});
