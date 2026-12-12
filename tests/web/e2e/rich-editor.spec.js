const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const INITIAL = "Hello bold and italic plus primary text. code link";

let server;

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  server = await startServer("rich_editor", BIN_DIR);
});

test.afterAll(async () => {
  if (server) await server.stop();
});

test.beforeEach(async ({ page }) => {
  page.on("pageerror", (error) => {
    throw new Error(`pageerror: ${error.message}`);
  });
  await page.goto(server.url, { waitUntil: "networkidle" });
});

function editor(page) {
  return page.locator(".nax-rich-editor");
}

function editorText(page) {
  return editor(page).evaluate((el) => el.innerText.replace(/\r\n/g, "\n"));
}

async function collapseToEnd(page) {
  await page.evaluate(() => {
    const el = document.querySelector(".nax-rich-editor");
    el.focus();
    const selection = window.getSelection();
    selection.selectAllChildren(el);
    selection.collapseToEnd();
  });
}

async function selectRange(page, start, length) {
  await page.evaluate(() => {
    const el = document.querySelector(".nax-rich-editor");
    el.focus();
    const selection = window.getSelection();
    selection.selectAllChildren(el);
    selection.collapseToStart();
  });
  if (start > 0) {
    for (let i = 0; i < start; i += 1) {
      await page.keyboard.press("ArrowRight");
    }
  }
  for (let i = 0; i < length; i += 1) {
    await page.keyboard.press("Shift+ArrowRight");
  }
}

test("rich editor exposes textbox semantics and real typing flow", async ({ page }) => {
  const rich = editor(page);
  await expect(rich).toHaveAttribute("role", "textbox");
  await expect(rich).toHaveAttribute("aria-multiline", "true");
  await expect(rich).toHaveAttribute("aria-label", "Rich message");
  await expect(rich).toHaveAttribute("aria-placeholder", "Start typing…");
  await expect(rich).toHaveAttribute("contenteditable", "true");
  await expect(rich).toHaveText(INITIAL);

  const bold = rich.locator("span", { hasText: "bold" }).first();
  const italic = rich.locator("span", { hasText: "italic" }).first();
  const primary = rich.locator("span", { hasText: "primary" }).first();
  await expect(bold).toHaveCSS("font-weight", "700");
  await expect(italic).toHaveCSS("font-style", "italic");
  // ui.primary_color() resolves to the theme brand token (core/core.n).
  await expect(primary).toHaveCSS("color", "rgb(109, 156, 254)");

  await collapseToEnd(page);
  await page.keyboard.type(" typed");
  await expect
    .poll(() => editorText(page))
    .toBe(INITIAL + " typed");

  await page.keyboard.press("Enter");
  await page.keyboard.type("line2");
  await expect
    .poll(() => editorText(page))
    .toBe(INITIAL + " typed\nline2");

  await page.keyboard.press("Backspace");
  await expect
    .poll(() => editorText(page))
    .toBe(INITIAL + " typed\nline");

  await page.keyboard.press("ControlOrMeta+a");
  await page.keyboard.press("Backspace");
  await expect.poll(() => editorText(page)).toBe("");
  await expect(rich).toHaveAttribute("data-empty", "1");
  await expect(rich).toHaveAttribute("aria-placeholder", "Start typing…");
});

test("cross-run selection toggles bold through real keyboard selection", async ({
  page,
}) => {
  const rich = editor(page);
  await selectRange(page, 3, 7);
  await page.getByRole("button", { name: "Bold", exact: true }).click();

  const bold = rich.locator("span", { hasText: "lo bold" }).first();
  await expect(bold).toHaveCSS("font-weight", "700");
  await expect(rich.locator("span", { hasText: "Hel" }).first()).toHaveCSS(
    "font-weight",
    "400",
  );

  await page.getByRole("button", { name: "Unbold" }).click();
  await expect(rich.locator("span").first()).toHaveCSS("font-weight", "400");
  await expect(rich.locator("span").first()).toContainText("Hello bold and");
});

test("italic, color, and size apply to real selected ranges", async ({ page }) => {
  const rich = editor(page);

  await selectRange(page, 14, 7);
  await page.getByRole("button", { name: "Italic" }).click();
  await expect(rich.locator("span", { hasText: " italic" }).first()).toHaveCSS(
    "font-style",
    "italic",
  );

  await selectRange(page, 0, 5);
  await page.getByRole("button", { name: "Primary" }).click();
  await expect(rich.locator("span", { hasText: "Hello" }).first()).toHaveCSS(
    "color",
    "rgb(109, 156, 254)",
  );

  await selectRange(page, 22, 4);
  await page.getByRole("button", { name: "Size 24" }).click();
  await expect(rich.locator("span", { hasText: "plus" }).first()).toHaveCSS(
    "font-size",
    "24px",
  );
});

test("code and link runs keep rte2 metadata through client sync", async ({
  page,
}) => {
  const rich = editor(page);
  const code = rich.locator("span", { hasText: "code" }).first();
  const link = rich.locator("span", { hasText: "link" }).first();
  await expect(code).toHaveAttribute("data-code", "1");
  await expect(code).toHaveAttribute("data-link-set", "0");
  await expect(code).toHaveCSS("font-family", /monospace/);
  await expect(link).toHaveAttribute("data-code", "0");
  await expect(link).toHaveAttribute("data-link-set", "1");
  await expect(link).toHaveAttribute(
    "data-link-href",
    "https://example.com/doc?x=1&y=2",
  );
  await expect(link).toHaveCSS("text-decoration-line", "underline");

  await collapseToEnd(page);
  const requestPromise = page.waitForRequest(
    (request) => request.method() === "POST",
  );
  await page.keyboard.type("!");
  const request = await requestPromise;
  const payload = decodeURIComponent(
    (request.postData() || "").replace(/\+/g, " "),
  );
  expect(payload).toContain("rte2|");
  expect(payload).toContain(
    "|0|1|68747470733a2f2f6578616d706c652e636f6d2f646f633f783d3126793d32|",
  );
});

test("plain text paste is escaped and cannot inject markup", async ({ page }) => {
  const rich = editor(page);
  await collapseToEnd(page);
  await page.evaluate(() => {
    const el = document.querySelector(".nax-rich-editor");
    const plain = '<img src=x onerror="window.__naxuiPaste=1"> & <b>no</b>';
    const data = {
      getData(type) {
        return type === "text/plain" ? plain : "";
      },
    };
    const event = new Event("paste", { bubbles: true, cancelable: true });
    Object.defineProperty(event, "clipboardData", { value: data });
    el.dispatchEvent(event);
  });
  await expect
    .poll(() => rich.evaluate((el) => el.textContent))
    .toContain('<img src=x onerror="window.__naxuiPaste=1"> & <b>no</b>');
  expect(await page.evaluate(() => window.__naxuiPaste)).toBeUndefined();
  await expect(rich.locator("img,b")).toHaveCount(0);
});
