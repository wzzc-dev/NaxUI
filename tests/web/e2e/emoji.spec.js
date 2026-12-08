const fs = require("node:fs");
const path = require("node:path");
const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const EVIDENCE_DIR = path.resolve("test-results", "screenshots");
const SIMPLE = "Simple: 😀";
const FAMILY = "👨‍👩‍👧‍👦";
const ZWJ = `ZWJ family: ${FAMILY}`;
const SURROUNDING = `Surrounding text: A 😀 B ${FAMILY} C`;
const WRAPPED = `Wrapped: before 😀${FAMILY} after`;
const ACCESSIBLE = `Accessible emoji: 😀 family ${FAMILY}`;

let server;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  fs.mkdirSync(EVIDENCE_DIR, { recursive: true });
  server = await startServer("web_color_emoji", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

test.beforeEach(async ({ page }) => {
  page.on("pageerror", (error) => {
    throw new Error(`pageerror: ${error.message}`);
  });
});

async function openFixture(page) {
  await page.goto(server.url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Color Emoji Web");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
  await page.evaluate(() => document.fonts.ready);
}

test("emoji remain exact UTF-8 text and keep surrounding layout", async ({
  page,
}, testInfo) => {
  await openFixture(page);
  const simple = page.locator('[data-path="0.2"]');
  const zwj = page.locator('[data-path="0.3"]');
  const surrounding = page.locator('[data-path="0.4"]');
  const accessible = page.locator('[data-path="0.7"]');

  await expect(simple).toHaveText(SIMPLE);
  await expect(zwj).toHaveText(ZWJ);
  await expect(surrounding).toHaveText(SURROUNDING);
  await expect(accessible).toHaveText(ACCESSIBLE);
  await expect(simple).toHaveAttribute("aria-label", SIMPLE);
  await expect(zwj).toHaveAttribute("aria-label", ZWJ);
  await expect(accessible).toHaveAttribute("aria-label", ACCESSIBLE);

  const facts = await page.evaluate(({ family }) => {
    const simpleEl = document.querySelector('[data-path="0.2"]');
    const zwjEl = document.querySelector('[data-path="0.3"]');
    const root = document.querySelector("#naxui-root");
    const style = getComputedStyle(simpleEl);
    const canvas = document.createElement("canvas");
    const context = canvas.getContext("2d");
    context.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
    const fullWidth = context.measureText(simpleEl.textContent).width;
    const prefixWidth = context.measureText("Simple: ").width;
    const badNodes = root.querySelectorAll(
      ".nax-text img, .nax-text canvas, .nax-text picture, .nax-text svg",
    );
    const text = simpleEl.textContent + zwjEl.textContent;
    return {
      fullWidth,
      prefixWidth,
      familyCodePoints: Array.from(family).length,
      familyGlyphs: Array.from(
        new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(
          family,
        ),
      ).length,
      replacementCharacters: (text.match(/\uFFFD/g) || []).length,
      injectedVisuals: badNodes.length,
    };
  }, { family: FAMILY });

  expect(facts.fullWidth).toBeGreaterThan(facts.prefixWidth + 4);
  expect(facts.familyCodePoints).toBe(7);
  expect(facts.familyGlyphs).toBe(1);
  expect(facts.replacementCharacters).toBe(0);
  expect(facts.injectedVisuals).toBe(0);

  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-emoji.png`),
    fullPage: true,
  });
});

test("emoji wrapping keeps the ZWJ family on one line", async ({ page }) => {
  await openFixture(page);
  const wrapped = page.locator('[data-path="0.5"]');
  await expect(wrapped).toHaveText(WRAPPED);

  const facts = await wrapped.evaluate((el) => {
    const node = el.firstChild;
    const text = node.textContent;
    const family = "👨‍👩‍👧‍👦";
    const start = text.indexOf(family);
    const range = document.createRange();
    range.setStart(node, start);
    range.setEnd(node, start + family.length);
    const familyRects = Array.from(range.getClientRects());
    const lineRange = document.createRange();
    lineRange.selectNodeContents(el);
    return {
      familyRects: familyRects.length,
      familyWidth: familyRects.reduce((sum, rect) => sum + rect.width, 0),
      lineRects: Array.from(lineRange.getClientRects()).length,
      scrollWidth: el.scrollWidth,
      clientWidth: el.clientWidth,
      text,
    };
  });

  expect(facts.text).toBe(WRAPPED);
  expect(facts.familyWidth).toBeGreaterThan(8);
  expect(facts.familyRects).toBe(1);
  expect(facts.lineRects).toBeGreaterThan(1);
  expect(facts.scrollWidth).toBeLessThanOrEqual(facts.clientWidth + 2);
});

test("missing glyph fallback stays text with no invented color element", async ({
  page,
}) => {
  await openFixture(page);
  const missing = page.locator('[data-path="0.6"]');
  await expect(missing).toHaveText("Missing glyph: ▯");
  await expect(missing.locator("img, canvas, picture, svg")).toHaveCount(0);
  const colors = await missing.evaluate((el) => ({
    missing: getComputedStyle(el).color,
    ordinary: getComputedStyle(document.querySelector('[data-path="0.2"]')).color,
  }));
  expect(colors.missing).toBe(colors.ordinary);
  expect(colors.missing).not.toBe("rgba(0, 0, 0, 0)");
});
