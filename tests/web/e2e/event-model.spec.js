const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;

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
  const errors = [];
  testInfo._naxuiEventModelErrors = errors;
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
    testInfo._naxuiEventModelErrors || [],
    "browser console/network errors",
  ).toEqual([]);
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

function eventName(body) {
  return new URLSearchParams(body).get("event");
}

async function openFixture(page) {
  await page.goto(url, { waitUntil: "networkidle" });
  await expect(page).toHaveTitle("NaxUI Web Click Propagation");
  await expect(page.locator("#naxui-root")).toHaveCount(1);
}

test("markers, pointer lifecycle, wheel, focus and blur reach core", async ({
  page,
}) => {
  await openFixture(page);

  const pointerTarget = page.getByRole("button", { name: "Pointer target" });
  const pointerDownOnly = page.getByRole("button", { name: "Pointer down only" });
  const wheelTarget = page.locator('[data-key="wheel-target"]');
  const focusTarget = page.getByRole("button", { name: "Focus target" });
  const blurTarget = page.getByRole("button", { name: "Blur target" });
  const pointerState = page.locator('[data-key="pointer-state"]');
  const downOnlyState = page.locator('[data-key="pointer-down-only-state"]');
  const wheelState = page.locator('[data-key="wheel-state"]');
  const focusState = page.locator('[data-key="focus-state"]');

  await expect(pointerTarget).toHaveAttribute("data-pointer-down", "1");
  await expect(pointerTarget).toHaveAttribute("data-pointer-up", "1");
  await expect(pointerTarget).toHaveAttribute("data-pointer-cancel", "1");
  await expect(pointerTarget).not.toHaveAttribute("data-wheel");
  await expect(pointerTarget).not.toHaveAttribute("data-click");

  await expect(pointerDownOnly).toHaveAttribute("data-pointer-down", "1");
  await expect(pointerDownOnly).not.toHaveAttribute("data-pointer-up");
  await expect(pointerDownOnly).not.toHaveAttribute("data-pointer-cancel");
  await expect(pointerDownOnly).not.toHaveAttribute("data-click");

  await expect(wheelTarget).toHaveAttribute("data-wheel", "1");
  await expect(wheelTarget).not.toHaveAttribute("data-pointer-down");

  await expect(focusTarget).toHaveAttribute("data-focus", "1");
  await expect(focusTarget).not.toHaveAttribute("data-blur");
  await expect(blurTarget).toHaveAttribute("data-blur", "1");
  await expect(blurTarget).not.toHaveAttribute("data-focus");

  const posts = eventPosts(page);

  await pointerTarget.click();
  await expect(pointerState).toContainText(
    "pointer D=1 U=1 X=0 last=up b=0 mods=0000",
  );
  await expect.poll(() => posts.length).toBe(2);
  expect(posts.map(eventName)).toEqual(["pointerdown", "pointerup"]);

  await pointerDownOnly.click();
  await expect(downOnlyState).toContainText("pointer down-only=1");
  await expect(pointerState).toContainText(
    "pointer D=1 U=1 X=0 last=up b=0 mods=0000",
  );
  await expect.poll(() => posts.length).toBe(4);
  expect(eventName(posts[2])).toBe("pointerdown");
  expect(eventName(posts[3])).toBe("pointerup");
  expect(posts.some((body) => eventName(body) === "click")).toBe(false);

  await pointerTarget.evaluate((el) => {
    el.dispatchEvent(new PointerEvent("pointerdown", {
      bubbles: true,
      composed: true,
      pointerId: 7,
      button: 2,
      clientX: 12,
      clientY: 34,
      shiftKey: true,
    }));
    el.dispatchEvent(new PointerEvent("pointerup", {
      bubbles: true,
      composed: true,
      pointerId: 7,
      button: 2,
      clientX: 13,
      clientY: 35,
      ctrlKey: true,
      altKey: true,
    }));
  });
  await expect(pointerState).toContainText(
    "pointer D=2 U=2 X=0 last=up b=2 mods=0110 x=13 y=35",
  );
  await expect.poll(() => posts.length).toBe(6);

  await pointerTarget.evaluate((el) => {
    el.dispatchEvent(new PointerEvent("pointerdown", {
      bubbles: true,
      composed: true,
      pointerId: 8,
      button: 0,
      clientX: 20,
      clientY: 21,
    }));
    el.dispatchEvent(new PointerEvent("pointercancel", {
      bubbles: true,
      composed: true,
      pointerId: 8,
      button: -1,
      clientX: 22,
      clientY: 23,
      ctrlKey: true,
    }));
  });
  await expect(pointerState).toContainText(
    "pointer D=3 U=2 X=1 last=cancel b=0 mods=0100 x=22 y=23",
  );
  await expect.poll(() => posts.length).toBe(8);

  await wheelTarget.hover();
  await page.mouse.wheel(0, 120);
  await expect(wheelState).toContainText("wheel n=1");
  await expect.poll(() => posts.length).toBe(9);

  await wheelTarget.evaluate((el) => {
    const event = new WheelEvent("wheel", {
      bubbles: true,
      composed: true,
      cancelable: true,
      deltaMode: 1,
      deltaX: 0,
      deltaY: 3,
      shiftKey: true,
      clientX: 50,
      clientY: 60,
    });
    if (event.deltaMode !== 1) {
      Object.defineProperty(event, "deltaMode", { value: 1 });
    }
    el.dispatchEvent(event);
  });
  await expect(wheelState).toContainText(
    "wheel n=2 dx=48 dy=0 x=50 y=60",
  );
  await expect.poll(() => posts.length).toBe(10);

  await focusTarget.focus();
  await expect(focusState).toContainText("focus F=1 B=0");
  await blurTarget.focus();
  await expect(focusState).toContainText("focus F=1 B=0");
  await focusTarget.focus();
  await expect(focusState).toContainText("focus F=2 B=1");
  await expect.poll(() => posts.length).toBe(13);

  expect(posts.filter((body) => eventName(body) === "focus")).toHaveLength(2);
  expect(posts.filter((body) => eventName(body) === "blur")).toHaveLength(1);
  expect(posts.filter((body) => eventName(body) === "wheel")).toHaveLength(2);
  expect(posts.filter((body) => eventName(body) === "pointercancel")).toHaveLength(1);
});

test("window blur sends a best-effort cancel to the tracked press target", async ({
  page,
}) => {
  await openFixture(page);
  const posts = eventPosts(page);
  const pointerTarget = page.getByRole("button", { name: "Pointer target" });
  const pointerState = page.locator('[data-key="pointer-state"]');

  await pointerTarget.evaluate((el) => {
    el.dispatchEvent(new PointerEvent("pointerdown", {
      bubbles: true,
      composed: true,
      pointerId: 9,
      button: 0,
      clientX: 5,
      clientY: 6,
    }));
  });
  await expect(pointerState).toContainText(
    "pointer D=1 U=0 X=0 last=down b=0 mods=0000 x=5 y=6",
  );

  await page.evaluate(() => window.dispatchEvent(new Event("blur")));
  await expect(pointerState).toContainText(
    "pointer D=1 U=0 X=1 last=cancel b=0 mods=0000 x=5 y=6",
  );
  await expect.poll(() => posts.length).toBe(2);
  expect(posts.map(eventName)).toEqual(["pointerdown", "pointercancel"]);
});

test("pointerup falls back to press A when released over B", async ({
  page,
}) => {
  await openFixture(page);
  const posts = eventPosts(page);
  const pressTarget = page.getByRole("button", { name: "Pointer target" });
  const releaseTarget = page.getByRole("button", {
    name: "Pointer release only",
  });
  const pointerState = page.locator('[data-key="pointer-state"]');
  const releaseState = page.locator('[data-key="pointer-up-only-state"]');
  const pressPath = await pressTarget.getAttribute("data-path");
  const releasePath = await releaseTarget.getAttribute("data-path");

  expect(pressPath).toMatch(/^0\./);
  expect(releasePath).toMatch(/^0\./);
  expect(releasePath).not.toBe(pressPath);
  await expect(releaseTarget).toHaveAttribute("data-pointer-up", "1");
  await expect(releaseTarget).not.toHaveAttribute("data-pointer-down");

  await pressTarget.evaluate((el) => {
    el.dispatchEvent(new PointerEvent("pointerdown", {
      bubbles: true,
      composed: true,
      pointerId: 11,
      button: 2,
      clientX: 12,
      clientY: 34,
      shiftKey: true,
    }));
  });
  await releaseTarget.evaluate((el) => {
    el.dispatchEvent(new PointerEvent("pointerup", {
      bubbles: true,
      composed: true,
      pointerId: 11,
      button: 0,
      clientX: 99,
      clientY: 100,
      ctrlKey: true,
    }));
  });

  await expect(pointerState).toContainText(
    "pointer D=1 U=1 X=0 last=up b=2 mods=1000 x=12 y=34",
  );
  await expect(releaseState).toContainText("pointer release-only=0");
  await expect.poll(() => posts.length).toBe(2);
  expect(posts.map(eventName)).toEqual(["pointerdown", "pointerup"]);

  const down = new URLSearchParams(posts[0]);
  const up = new URLSearchParams(posts[1]);
  expect(down.get("path")).toBe(pressPath);
  expect(up.get("path")).toBe(pressPath);
  expect(up.get("path")).not.toBe(releasePath);
  expect(up.get("x")).toBe("12");
  expect(up.get("y")).toBe("34");
  expect(up.get("button")).toBe("2");
  expect(up.get("shift")).toBe("1");
  expect(up.get("ctrl")).toBe("0");
});
