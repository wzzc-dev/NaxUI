#!/usr/bin/env node

import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium } = require("@playwright/test");

const baseUrl = process.env.NAXUI_HTTPS_URL;
if (!baseUrl) {
  console.error("NAXUI_HTTPS_URL is required");
  process.exit(2);
}
const expectedOrigin = new URL(baseUrl).origin;

const browser = await chromium.launch({ headless: true });
const context = await browser.newContext({ ignoreHTTPSErrors: true });
const page = await context.newPage();
const pageErrors = [];
page.on("pageerror", (error) => pageErrors.push(`pageerror: ${error.message}`));
page.on("console", (message) => {
  if (message.type() === "error") {
    // Chromium's service-worker script fetch does not honor
    // ignoreHTTPSErrors, so the test-only self-signed certificate prevents
    // the cache-free worker from registering here. Normal page requests and
    // the HTTP localhost PWA test still exercise registration.
    if (message.text() === "An unknown error occurred when fetching the script.") {
      return;
    }
    pageErrors.push(`console.error: ${message.text()}`);
  }
});

try {
  await page.goto(baseUrl);
  assert.equal(new URL(page.url()).protocol, "https:");
  await page.locator("#nax-username").fill("alice");
  await page.locator("#nax-password").fill("correct-horse-battery");
  await page.getByRole("button", { name: "Sign in" }).click();
  await page.waitForURL(baseUrl);
  await page.getByText("Signed in as", { exact: false }).waitFor();

  const cookies = await context.cookies(baseUrl);
  const session = cookies.find((cookie) => cookie.name === "naxui_session");
  assert.ok(session, "missing naxui_session cookie");
  assert.equal(session.secure, true, "session cookie must be Secure");
  assert.equal(session.httpOnly, true, "session cookie must be HttpOnly");
  assert.equal(session.sameSite, "Lax", "session cookie must be SameSite=Lax");

  const csrfResponse = await context.request.post(new URL("/event", baseUrl).toString(), {
    form: { path: "0.2.1.0", event: "click", value: "" },
    headers: { Origin: expectedOrigin },
    failOnStatusCode: false,
  });
  const missingCsrf = {
    status: csrfResponse.status(),
    body: await csrfResponse.text(),
  };
  assert.equal(missingCsrf.status, 403);
  assert.equal(missingCsrf.body, "forbidden: missing CSRF token");

  await page.getByRole("button", { name: "+1" }).click();
  await page.waitForFunction(() =>
    document.querySelector("#naxui-root")?.textContent.includes("count 1"),
  );
  await page.getByRole("button", { name: "Sign out" }).click();
  await page.waitForURL(baseUrl);
  await page.getByRole("heading", { name: "Sign in" }).waitFor();

  const afterLogout = await context.cookies(baseUrl);
  const rotated = afterLogout.find((cookie) => cookie.name === "naxui_session");
  assert.ok(rotated, "missing rotated session cookie");
  assert.equal(rotated.secure, true, "rotated cookie must remain Secure");
  assert.notEqual(rotated.value, session.value, "logout must rotate the session");
  assert.deepEqual(pageErrors, [], "browser console/page errors");

  console.log(
    `HTTPS Chromium E2E passed against ${expectedOrigin} with a test-only ` +
      "self-signed certificate: Secure HttpOnly SameSite=Lax cookie, login, " +
      "CSRF rejection, authenticated event, and logout verified.",
  );
} finally {
  await context.close();
  await browser.close();
}
