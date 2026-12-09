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
  server = await startServer("markdown", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

test.beforeEach(async ({ page }) => {
  page.on("pageerror", (error) => {
    throw new Error(`pageerror: ${error.message}`);
  });
  await page.goto(server.url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Markdown");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
});

function article(page) {
  return page.locator('article.nax-markdown[data-path="0.0"]');
}

test("renders semantic headings, paragraphs, nested lists, quotes, and code", async ({
  page,
}, testInfo) => {
  const doc = article(page);
  await expect(doc).toBeVisible();
  await expect(doc.locator("h1")).toHaveCount(1);
  await expect(doc.locator("h1")).toHaveText("NaxUI Markdown");
  await expect(doc.locator("h2")).toHaveCount(3);
  await expect(doc.locator("p").first()).toContainText(
    "A safe display subset with bold, italic, inline code",
  );
  await expect(doc.locator("p strong").first()).toHaveText("bold");
  await expect(doc.locator("p em").first()).toHaveText("italic");
  await expect(doc.locator("p code").first()).toHaveText("inline code");

  await expect(doc.locator("ol")).toHaveCount(1);
  await expect(doc.locator("ol > li")).toHaveCount(2);
  expect(await doc.locator(".nax-markdown-list .nax-markdown-list").count()).toBe(2);
  await expect(doc.locator("blockquote")).toHaveCount(2);
  await expect(doc.locator("blockquote blockquote")).toHaveCount(1);
  await expect(doc.locator("pre > code")).toHaveCount(2);
  await expect(doc.locator("pre").first()).toContainText("<script>window.pwn=1</script>");
  await expect(doc.locator("pre").last()).toContainText(
    "<b>unclosed fence stays literal</b>",
  );

  await expect(doc).toHaveCSS("display", "flex");
  await expect(doc.locator("pre").first()).toHaveCSS("white-space", "pre-wrap");
  await expect(doc.locator("blockquote").first()).toHaveCSS("border-left-width", "3px");

  await page.screenshot({
    path: path.join(EVIDENCE_DIR, `${testInfo.project.name}-markdown.png`),
    fullPage: true,
  });
});

test("escapes raw HTML and code payloads without creating active elements", async ({
  page,
}) => {
  const doc = article(page);
  await expect(doc).toContainText("Raw HTML stays text: <b>not html</b>");
  await expect(doc).toContainText('<img src=x onerror="window.pwn=1">');
  await expect(doc.locator("script, img, iframe, object, embed, style, svg")).toHaveCount(
    0,
  );
  expect(await doc.locator("[onerror], [onclick], [onload]").count()).toBe(0);
  expect(await page.evaluate(() => window.pwn)).toBeUndefined();

  const html = await doc.innerHTML();
  expect(html).toContain("&lt;img src=x onerror=&quot;window.pwn=1&quot;&gt;");
  expect(html).not.toContain("<img src=x onerror=");
  expect(html).not.toContain("<script>window.pwn=1</script>");
  expect(html).toContain(
    "&lt;script&gt;window.pwn=1&lt;/script&gt;",
  );
});

test("allows explicit safe schemes and drops unsafe link destinations", async ({
  page,
}) => {
  const doc = article(page);
  const links = doc.locator("a");
  await expect(links).toHaveCount(3);
  const hrefs = await links.evaluateAll((nodes) =>
    nodes.map((node) => node.getAttribute("href")),
  );
  expect(hrefs).toEqual([
    "https://example.com/docs",
    "mailto:docs@example.com",
    "/markdown",
  ]);
  for (const link of hrefs) {
    expect(link).not.toMatch(/^(javascript|data|vbscript|file):/i);
    expect(link).not.toMatch(/^\/\//);
  }

  const text = await doc.textContent();
  expect(text).toContain("unsafe");
  expect(text).toContain("Unsafe destinations keep only their label.");
  expect(text).not.toContain("javascript:alert(1)");
  expect(text).not.toContain("data:text/html,boom");
  expect(text).not.toContain("//evil.example/x");
});

test("keeps malformed markers and long text literal without overflow or panic", async ({
  page,
}) => {
  const doc = article(page);
  await expect(doc).toContainText(
    "Malformed markers: **unclosed *also [missing]( and",
  );
  await expect(doc.locator("pre").last()).toHaveText(
    "<b>unclosed fence stays literal</b>\nand never becomes markup",
  );

  const longParagraph = doc.locator("p", { hasText: "Long paragraph:" });
  await expect(longParagraph).toContainText("CJK 文本");
  await expect(longParagraph).toContainText("emoji 😀");
  expect((await longParagraph.textContent()).length).toBeGreaterThan(400);
  const overflow = await doc.evaluate((element) => ({
    scrollWidth: element.scrollWidth,
    clientWidth: element.clientWidth,
  }));
  expect(overflow.scrollWidth).toBeLessThanOrEqual(overflow.clientWidth + 2);
});
