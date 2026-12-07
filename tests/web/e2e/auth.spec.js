const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { test, expect } = require("@playwright/test");
const { startServer } = require("./server");

const BIN_DIR = process.env.NAXUI_WEB_BIN_DIR;
const USER = "alice";
const PASSWORD = "correct-horse-battery";
const ITERATIONS = 120000;

test.describe.configure({ mode: "serial" });

let server;
let dataDir;

function tempDir(prefix) {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

async function startAuth(dir, bootstrap = true) {
  const env = { NAXUI_WEB_AUTH_DIR: dir };
  if (bootstrap) {
    env.NAXUI_WEB_BOOTSTRAP_USER = USER;
    env.NAXUI_WEB_BOOTSTRAP_PASSWORD = PASSWORD;
  }
  return startServer("web_auth", BIN_DIR, [], { env });
}

function cookieFrom(response) {
  const setCookie = response.headers.get("set-cookie") || "";
  return setCookie.match(/naxui_session=([0-9a-f]{64})/)?.[1] || "";
}

function csrfFrom(html) {
  return html.match(
    /<meta name="naxui-csrf-token" content="([0-9a-f]{64})">/,
  )?.[1];
}

async function openSession(target = server) {
  const response = await fetch(target.url);
  const html = await response.text();
  return {
    cookie: cookieFrom(response),
    csrf: csrfFrom(html),
    html,
    setCookie: response.headers.get("set-cookie") || "",
  };
}

async function postForm(target, pathname, cookie, fields, options = {}) {
  const headers = {
    "Content-Type": "application/x-www-form-urlencoded",
    Origin: options.origin || new URL(target.url).origin,
  };
  if (cookie) headers.Cookie = `naxui_session=${cookie}`;
  const response = await fetch(new URL(pathname, target.url), {
    method: "POST",
    headers,
    body: new URLSearchParams(fields).toString(),
    redirect: "manual",
  });
  return {
    status: response.status,
    body: await response.text(),
    setCookie: response.headers.get("set-cookie") || "",
    cookie: cookieFrom(response),
    location: response.headers.get("location") || "",
  };
}

async function login(target, session, options = {}) {
  const fields = {
    username: options.username ?? USER,
    password: options.password ?? PASSWORD,
  };
  if (options.csrf !== null) {
    fields.csrf_token = options.csrf ?? session.csrf;
  }
  return postForm(target, "/login", session.cookie, fields, options);
}

async function logout(target, session, options = {}) {
  const fields = {};
  if (options.csrf !== null) {
    const token = options.csrf ?? session.csrf;
    if (token) fields.csrf_token = token;
  }
  return postForm(target, "/logout", session.cookie, fields, options);
}

async function event(target, cookie, csrf, options = {}) {
  const fields = { path: "0.2.1.0", event: "click", value: "" };
  if (csrf !== null) fields.csrf_token = csrf;
  return postForm(target, "/event", cookie, fields, options);
}

async function reset(target, cookie, csrf, options = {}) {
  const fields = {};
  if (csrf !== null) fields.csrf_token = csrf;
  return postForm(target, "/session/reset", cookie, fields, options);
}

async function pageFor(target, cookie) {
  const response = await fetch(target.url, {
    headers: { Cookie: `naxui_session=${cookie}` },
  });
  return { status: response.status, html: await response.text() };
}

test.beforeAll(async () => {
  if (!BIN_DIR) {
    throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
  }
  dataDir = tempDir("naxui-web-auth-");
  server = await startAuth(dataDir);
});

test.afterAll(async () => {
  if (server) await server.stop();
  if (dataDir) fs.rmSync(dataDir, { recursive: true, force: true });
});

test("unauthenticated state changes are rejected", async () => {
  const anonymous = await openSession();
  expect(anonymous.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(anonymous.csrf).toMatch(/^[0-9a-f]{64}$/);
  expect(anonymous.html).toContain("<h1 id=\"nax-login-title\">Sign in</h1>");

  const withoutSession = await event(server, "", null);
  expect(withoutSession.status).toBe(401);
  expect(withoutSession.body).toBe("authentication required");

  const withAnonymousSession = await event(
    server,
    anonymous.cookie,
    anonymous.csrf,
  );
  expect(withAnonymousSession.status).toBe(401);
  expect(withAnonymousSession.body).toBe("authentication required");

  const unauthReset = await reset(server, anonymous.cookie, anonymous.csrf);
  expect(unauthReset.status).toBe(401);
  expect(unauthReset.body).toBe("authentication required");
});

test("login, authenticated CSRF, origin checks, logout, and fixation", async () => {
  const beforeLogin = await openSession();
  const wrongPassword = await login(server, beforeLogin, {
    password: "wrong-password",
  });
  expect(wrongPassword.status).toBe(401);
  expect(wrongPassword.body).toContain("Invalid username or password");

  const missingLoginCsrf = await login(server, beforeLogin, { csrf: null });
  expect(missingLoginCsrf.status).toBe(403);
  expect(missingLoginCsrf.body).toBe("forbidden: missing CSRF token");

  const crossOriginLogin = await login(server, beforeLogin, {
    origin: "http://attacker.example",
  });
  expect(crossOriginLogin.status).toBe(403);
  expect(crossOriginLogin.body).toBe(
    "forbidden: cross-origin state-changing request",
  );

  const authenticated = await login(server, beforeLogin);
  expect(authenticated.status).toBe(303);
  expect(authenticated.location).toBe("/");
  expect(authenticated.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(authenticated.cookie).not.toBe(beforeLogin.cookie);
  expect(authenticated.setCookie).not.toContain("Secure");
  expect(authenticated.setCookie).toContain("HttpOnly");
  expect(authenticated.setCookie).toContain("SameSite=Lax");

  const authenticatedPage = await pageFor(server, authenticated.cookie);
  expect(authenticatedPage.status).toBe(200);
  expect(authenticatedPage.html).toContain("Signed in as <strong>alice</strong>");
  expect(authenticatedPage.html).toContain("count 0");
  const csrf = csrfFrom(authenticatedPage.html);
  expect(csrf).toMatch(/^[0-9a-f]{64}$/);
  expect(csrf).not.toBe(beforeLogin.csrf);

  const fixedOldCookie = await event(server, beforeLogin.cookie, beforeLogin.csrf);
  expect(fixedOldCookie.status).toBe(401);
  expect(fixedOldCookie.body).toBe("authentication required");

  const missingCsrf = await event(server, authenticated.cookie, null);
  expect(missingCsrf.status).toBe(403);
  expect(missingCsrf.body).toBe("forbidden: missing CSRF token");

  const forgedCsrf = await event(
    server,
    authenticated.cookie,
    "a".repeat(64),
  );
  expect(forgedCsrf.status).toBe(403);
  expect(forgedCsrf.body).toBe("forbidden: invalid CSRF token");

  const crossOrigin = await event(server, authenticated.cookie, csrf, {
    origin: "https://attacker.example",
  });
  expect(crossOrigin.status).toBe(403);
  expect(crossOrigin.body).toBe(
    "forbidden: cross-origin state-changing request",
  );

  const valid = await event(server, authenticated.cookie, csrf);
  expect(valid.status).toBe(200);
  expect(valid.body).toContain("count 1");

  const missingLogoutCsrf = await logout(server, { cookie: authenticated.cookie });
  expect(missingLogoutCsrf.status).toBe(403);
  expect(missingLogoutCsrf.body).toBe("forbidden: missing CSRF token");

  const signedOut = await logout(server, {
    cookie: authenticated.cookie,
    csrf,
  });
  expect(signedOut.status).toBe(303);
  expect(signedOut.cookie).not.toBe(authenticated.cookie);
  const oldSessionAfterLogout = await event(server, authenticated.cookie, csrf);
  expect(oldSessionAfterLogout.status).toBe(401);
  const signedOutPage = await pageFor(server, signedOut.cookie);
  expect(signedOutPage.html).toContain(
    "<h1 id=\"nax-login-title\">Sign in</h1>",
  );
});

test("session reset preserves the user and rotates session and CSRF", async () => {
  const start = await openSession();
  const authenticated = await login(server, start);
  const page = await pageFor(server, authenticated.cookie);
  const csrf = csrfFrom(page.html);

  const missingCsrf = await reset(server, authenticated.cookie, null);
  expect(missingCsrf.status).toBe(403);
  expect(missingCsrf.body).toBe("forbidden: missing CSRF token");

  const rotated = await reset(server, authenticated.cookie, csrf);
  expect(rotated.status).toBe(200);
  expect(rotated.cookie).toMatch(/^[0-9a-f]{64}$/);
  expect(rotated.cookie).not.toBe(authenticated.cookie);
  expect(rotated.body).toContain("count 0");

  const rotatedPage = await pageFor(server, rotated.cookie);
  expect(rotatedPage.html).toContain("Signed in as <strong>alice</strong>");
  const newCsrf = csrfFrom(rotatedPage.html);
  expect(newCsrf).toMatch(/^[0-9a-f]{64}$/);
  expect(newCsrf).not.toBe(csrf);

  const staleCookie = await event(server, authenticated.cookie, csrf);
  expect(staleCookie.status).toBe(401);
  const staleCsrf = await event(server, rotated.cookie, csrf);
  expect(staleCsrf.status).toBe(403);
  expect(staleCsrf.body).toBe("forbidden: invalid CSRF token");

  const usable = await event(server, rotated.cookie, newCsrf);
  expect(usable.status).toBe(200);
  expect(usable.body).toContain("count 1");
});

test("browser login form, event, and logout work with auth pages", async ({
  page,
}) => {
  await page.goto(server.url);
  await expect(page).toHaveTitle(/Sign in/);
  await expect(page.locator('meta[name="theme-color"]')).toHaveAttribute(
    "content",
    "#101828",
  );
  await expect(page.locator('link[rel="manifest"]')).toHaveAttribute(
    "href",
    "/manifest.webmanifest",
  );
  await expect
    .poll(() => page.evaluate(() => window.__naxuiPwa?.status))
    .toBe("registered");
  await page.locator("#nax-username").fill(USER);
  await page.locator("#nax-password").fill(PASSWORD);
  await page.getByRole("button", { name: "Sign in" }).click();
  await page.waitForURL(server.url);
  await expect(page.getByText("Signed in as", { exact: false })).toContainText(
    USER,
  );

  await page.getByRole("button", { name: "+1" }).click();
  await expect(page.locator("#naxui-root")).toContainText("count 1");
  await expect
    .poll(() => page.evaluate(() => window.__naxuiPwa?.status))
    .toBe("registered");

  await page.getByRole("button", { name: "Sign out" }).click();
  await page.waitForURL(server.url);
  await expect(page).toHaveTitle(/Sign in/);
});

test("authenticated sessions survive a server restart", async () => {
  const dir = tempDir("naxui-web-restart-");
  let first;
  let second;
  try {
    first = await startAuth(dir);
    const start = await openSession(first);
    const authenticated = await login(first, start);
    const page = await pageFor(first, authenticated.cookie);
    const csrf = csrfFrom(page.html);
    const firstEvent = await event(first, authenticated.cookie, csrf);
    expect(firstEvent.status).toBe(200);
    expect(firstEvent.body).toContain("count 1");
    await first.stop();
    first = null;

    second = await startAuth(dir, false);
    const restored = await pageFor(second, authenticated.cookie);
    expect(restored.status).toBe(200);
    expect(restored.html).toContain("Signed in as <strong>alice</strong>");
    const afterRestart = await event(second, authenticated.cookie, csrf);
    expect(afterRestart.status).toBe(200);
    expect(afterRestart.body).toContain("count 1");
  } finally {
    if (first) await first.stop();
    if (second) await second.stop();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("users and sessions are private files with PBKDF2 password hashes", async () => {
  const usersPath = path.join(dataDir, "users.tsv");
  const sessionsPath = path.join(dataDir, "sessions.tsv");
  if (process.platform !== "win32") {
    expect(fs.statSync(dataDir).mode & 0o777).toBe(0o700);
    expect(fs.statSync(usersPath).mode & 0o777).toBe(0o600);
    expect(fs.statSync(sessionsPath).mode & 0o777).toBe(0o600);
  }

  const users = fs.readFileSync(usersPath, "utf8");
  expect(users).not.toContain(PASSWORD);
  const lines = users.trim().split("\n");
  expect(lines[0]).toBe("naxui-web-users-v1");
  const fields = lines.find((line) => line.startsWith(`${USER}\t`)).split("\t");
  expect(fields).toHaveLength(4);
  expect(fields[0]).toBe(USER);
  expect(Number(fields[1])).toBeGreaterThanOrEqual(ITERATIONS);
  expect(fields[2]).toMatch(/^[0-9a-f]{32}$/);
  expect(fields[3]).toMatch(/^[0-9a-f]{64}$/);

  const derived = crypto.pbkdf2Sync(
    PASSWORD,
    Buffer.from(fields[2], "hex"),
    Number(fields[1]),
    32,
    "sha256",
  );
  expect(derived.toString("hex")).toBe(fields[3]);
  expect(fs.readFileSync(sessionsPath, "utf8")).not.toContain(PASSWORD);
});
