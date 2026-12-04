import { spawn } from "node:child_process";
import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";

const require = createRequire(import.meta.url);
const { findFreePort, startServer } = require("../e2e/server.js");

const ELEMENT_KEY = "element-6066-11e4-a52e-4f735466cecf";
const browserName = process.argv[2];
const binDir = process.env.NAXUI_WEB_BIN_DIR;

if (!["safari", "firefox"].includes(browserName)) {
  throw new Error("usage: real-browser-smoke.mjs <safari|firefox>");
}
if (!binDir) {
  throw new Error("NAXUI_WEB_BIN_DIR must point at built Web server binaries");
}

function assert(condition, message) {
  if (!condition) throw new Error(message);
}

function sleep(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

async function waitFor(callback, label, timeout = 20_000) {
  const deadline = Date.now() + timeout;
  let last;
  while (Date.now() < deadline) {
    try {
      const value = await callback();
      if (value) return value;
      last = value;
    } catch (error) {
      last = error.message;
    }
    await sleep(100);
  }
  throw new Error(`timeout waiting for ${label}; last=${JSON.stringify(last)}`);
}

async function driverStatus(base) {
  try {
    const response = await fetch(`${base}/status`);
    if (!response.ok) return false;
    const body = await response.json();
    return body.value && body.value.ready === true;
  } catch (_error) {
    return false;
  }
}

async function waitForDriver(base, output, timeout = 20_000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (await driverStatus(base)) return;
    await sleep(100);
  }
  throw new Error(`WebDriver did not become ready at ${base}\n${output()}`);
}

function existingFile(candidate) {
  return candidate && fs.existsSync(candidate) ? candidate : "";
}

async function ensureSafariDriver() {
  const configured = process.env.SAFARIDRIVER_URL;
  if (configured) {
    await waitForDriver(configured, () => "configured SAFARIDRIVER_URL");
    return { base: configured, stop: async () => {} };
  }
  const localDefault = "http://127.0.0.1:7055";
  if (await driverStatus(localDefault)) {
    return { base: localDefault, stop: async () => {} };
  }
  const binary =
    existingFile(process.env.SAFARIDRIVER) ||
    "/System/Cryptexes/App/usr/bin/safaridriver";
  assert(fs.existsSync(binary), `safaridriver not found at ${binary}`);
  const port = await findFreePort();
  const child = spawn(binary, ["-p", String(port)], {
    stdio: ["ignore", "pipe", "pipe"],
  });
  let output = "";
  child.stdout.on("data", (chunk) => {
    output += chunk.toString();
  });
  child.stderr.on("data", (chunk) => {
    output += chunk.toString();
  });
  const base = `http://127.0.0.1:${port}`;
  await waitForDriver(base, () => output);
  return {
    base,
    stop: async () => {
      if (child.exitCode === null) {
        child.kill("SIGTERM");
      }
    },
  };
}

async function ensureGeckoDriver() {
  const binary =
    existingFile(process.env.GECKODRIVER) || "/opt/homebrew/bin/geckodriver";
  assert(
    fs.existsSync(binary),
    `geckodriver not found at ${binary}; install it with 'brew install geckodriver'`,
  );
  const port = await findFreePort();
  const child = spawn(binary, ["--port", String(port)], {
    stdio: ["ignore", "pipe", "pipe"],
  });
  let output = "";
  child.stdout.on("data", (chunk) => {
    output += chunk.toString();
  });
  child.stderr.on("data", (chunk) => {
    output += chunk.toString();
  });
  const base = `http://127.0.0.1:${port}`;
  await waitForDriver(base, () => output);
  return {
    base,
    stop: async () => {
      if (child.exitCode === null) {
        child.kill("SIGTERM");
      }
    },
  };
}

class WebDriver {
  constructor(base, sessionId, capabilities) {
    this.base = base;
    this.sessionId = sessionId;
    this.capabilities = capabilities;
  }

  async request(method, endpoint, body) {
    const response = await fetch(`${this.base}${endpoint}`, {
      method,
      headers: { "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const text = await response.text();
    let payload;
    try {
      payload = text ? JSON.parse(text) : {};
    } catch (_error) {
      payload = { value: { error: "invalid-json", message: text } };
    }
    if (!response.ok || (payload.value && payload.value.error)) {
      throw new Error(
        `${method} ${endpoint} -> ${response.status}: ${text.slice(0, 1_000)}`,
      );
    }
    return payload.value;
  }

  navigate(url) {
    return this.request("POST", `/session/${this.sessionId}/url`, { url });
  }

  title() {
    return this.request("GET", `/session/${this.sessionId}/title`);
  }

  execute(script, args = []) {
    return this.request("POST", `/session/${this.sessionId}/execute/sync`, {
      script,
      args,
    });
  }

  async findElement(css) {
    const element = await this.request(
      "POST",
      `/session/${this.sessionId}/element`,
      { using: "css selector", value: css },
    );
    return element[ELEMENT_KEY];
  }

  async findElements(css) {
    const elements = await this.request(
      "POST",
      `/session/${this.sessionId}/elements`,
      { using: "css selector", value: css },
    );
    return elements.map((element) => element[ELEMENT_KEY]);
  }

  click(elementId) {
    if (browserName === "firefox") {
      return this.request(
        "POST",
        `/session/${this.sessionId}/element/${elementId}/click`,
        {},
      );
    }
    return this.request("POST", `/session/${this.sessionId}/actions`, {
      actions: [
        {
          type: "pointer",
          id: "mouse",
          parameters: { pointerType: "mouse" },
          actions: [
            {
              type: "pointerMove",
              duration: 0,
              origin: { [ELEMENT_KEY]: elementId },
              x: 0,
              y: 0,
            },
            { type: "pointerDown", button: 0 },
            { type: "pointerUp", button: 0 },
          ],
        },
      ],
    });
  }

  pressKey(value) {
    return this.request("POST", `/session/${this.sessionId}/actions`, {
      actions: [
        {
          type: "key",
          id: "keyboard",
          actions: [
            { type: "keyDown", value },
            { type: "keyUp", value },
          ],
        },
      ],
    });
  }

  async screenshot(file) {
    const base64 = await this.request(
      "GET",
      `/session/${this.sessionId}/screenshot`,
    );
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, Buffer.from(base64, "base64"));
  }

  bodyText() {
    return this.execute("return document.body.innerText");
  }

  async setWindow(width, height) {
    await this.request("POST", `/session/${this.sessionId}/window/rect`, {
      width,
      height,
    });
  }
}

async function createSession(driverBase) {
  let capabilities;
  if (browserName === "safari") {
    capabilities = { alwaysMatch: { browserName: "safari" } };
  } else {
    const firefox =
      existingFile(process.env.NAXUI_FIREFOX) ||
      "/Applications/Firefox.app/Contents/MacOS/firefox";
    assert(fs.existsSync(firefox), `Firefox not found at ${firefox}`);
    capabilities = {
      alwaysMatch: {
        browserName: "firefox",
        "moz:firefoxOptions": { binary: firefox, args: ["-headless"] },
      },
    };
  }
  const response = await fetch(`${driverBase}/session`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ capabilities }),
  });
  const text = await response.text();
  const payload = JSON.parse(text);
  if (!response.ok || payload.value.error) {
    throw new Error(`session creation failed: ${text}`);
  }
  return new WebDriver(
    driverBase,
    payload.value.sessionId,
    payload.value.capabilities,
  );
}

async function typeChars(driver, text, expectedValue, selector) {
  let expected = expectedValue.start;
  for (const character of text) {
    expected += character;
    await driver.pressKey(character === "\n" ? "\uE007" : character);
    await waitFor(async () => {
      const value = await driver.execute(`
        const el=document.querySelector(${JSON.stringify(selector)});
        return {property:el.value,attribute:el.getAttribute("value")};
      `);
      return value.property === expected && value.attribute === expected;
    }, `value ${selector} = ${JSON.stringify(expected)}`);
  }
  return expected;
}

async function activateFocusedButton(driver, selector) {
  const focused = await driver.execute(`
    const button=document.querySelector(${JSON.stringify(selector)});
    button.focus();
    return document.activeElement===button;
  `);
  assert(focused === true, `could not focus ${selector}`);
  await driver.pressKey("\uE007");
}

async function runCounter(driver, url, project) {
  await driver.navigate(url);
  await waitFor(
    async () => (await driver.title()) === "NaxUI Web Counter",
    "counter title",
  );
  await waitFor(
    async () => (await driver.bodyText()).includes("NaxUI · Web Counter"),
    "counter heading",
  );

  const initial = Number(
    await driver.execute(
      "return document.querySelector('[data-path=\"0.2.0\"]').textContent",
    ),
  );
  assert(Number.isFinite(initial), "counter did not render a number");
  const plus = await driver.findElement('button[aria-label="+1"]');
  await driver.click(plus);
  await waitFor(async () => {
    const value = await driver.execute(
      "return document.querySelector('[data-path=\"0.2.0\"]').textContent",
    );
    return Number(value) === initial + 1;
  }, "counter increment");
  const reset = await driver.findElement('button[aria-label="Reset"]');
  await driver.click(reset);
  await waitFor(async () => {
    const value = await driver.execute(
      "return document.querySelector('[data-path=\"0.2.0\"]').textContent",
    );
    return value === "0";
  }, "counter reset");

  const inputSelector = 'input[aria-label="你的名字"]';
  const input = await driver.findElement(inputSelector);
  await driver.click(input);
  await typeChars(driver, "NaxUI", { start: "" }, inputSelector);
  await waitFor(
    async () =>
      (await driver.bodyText()).includes("你好，NaxUI！"),
    "controlled input greeting",
  );
  await driver.execute(`
    const el=document.querySelector(${JSON.stringify(inputSelector)});
    el.focus();
    el.setSelectionRange(2,2);
    return el.selectionStart;
  `);
  await driver.pressKey("X");
  await waitFor(async () => {
    return (
      (await driver.execute(
        `return document.querySelector(${JSON.stringify(inputSelector)}).value`,
      )) === "NaXxUI"
    );
  }, "mid-string input");
  const focus = await driver.execute(`
    const el=document.querySelector(${JSON.stringify(inputSelector)});
    return {
      active: document.activeElement===el,
      start: el.selectionStart,
      end: el.selectionEnd,
      value: el.value
    };
  `);
  assert(focus.active === true, "input focus was not restored");
  assert(focus.start === 3 && focus.end === 3, "caret was not restored");
  assert(focus.value === "NaXxUI", "typed value did not round trip");

  const centering = await driver.execute(`
    const node=document.querySelector('[data-path="0.2.0"]');
    const card=document.querySelector('[data-path="0.2"]');
    const nr=node.getBoundingClientRect();
    const cr=card.getBoundingClientRect();
    return {
      delta: Math.abs(nr.left+nr.width/2-(cr.left+cr.width/2)),
      textAlign: getComputedStyle(node).textAlign,
      display: getComputedStyle(card).display
    };
  `);
  assert(centering.display === "flex", "counter card is not a flex container");
  assert(centering.textAlign === "center", "counter text is not centered");
  assert(centering.delta <= 1.5, `counter center delta ${centering.delta}`);

  await driver.screenshot(
    path.resolve("test-results", "real-browser", `${project}-counter.png`),
  );
}

async function runTodo(driver, url, project) {
  await driver.navigate(url);
  await waitFor(
    async () => (await driver.title()) === "NaxUI Todo",
    "todo title",
  );
  await waitFor(
    async () => (await driver.bodyText()).includes("3 项 · 2 项未完成"),
    "todo initial totals",
  );
  await driver.execute(`
    window.__naxuiRequests=[];
    window.__naxuiResponses=[];
    window.__naxuiFetchErrors=[];
    const originalFetch=window.fetch;
    window.fetch=function(url,options){
      try { window.__naxuiRequests.push(String(options && options.body)); } catch (_error) {}
      return originalFetch.call(window, url, options).then(
        function(response){
          window.__naxuiResponses.push({status:response.status,url:String(url)});
          return response;
        },
        function(error){
          window.__naxuiFetchErrors.push(String(error));
          throw error;
        }
      );
    };
    return true;
  `);

  const checkboxSelector = 'input[aria-label="写一个计数器"]';
  const checkbox = await driver.findElement(checkboxSelector);
  await driver.click(checkbox);
  try {
    await waitFor(
      async () => (await driver.bodyText()).includes("3 项 · 1 项未完成"),
      "todo checked state",
    );
  } catch (error) {
    const diagnostics = await driver.execute(`
      const el=document.querySelector(${JSON.stringify(checkboxSelector)});
      return {
        body:document.body.innerText,
        checked:el.checked,
        active:document.activeElement===el,
        requests:window.__naxuiRequests,
        responses:window.__naxuiResponses,
        fetchErrors:window.__naxuiFetchErrors
      };
    `);
    throw new Error(`${error.message}\n${JSON.stringify(diagnostics)}`);
  }
  assert(
    (await driver.execute(
      `return document.querySelector(${JSON.stringify(checkboxSelector)}).checked`,
    )) === true,
    "todo checkbox did not stay checked",
  );

  const draftSelector = 'input[aria-label="要做什么？"]';
  const draft = await driver.findElement(draftSelector);
  await driver.click(draft);
  await typeChars(driver, "Safari", { start: "" }, draftSelector);
  await activateFocusedButton(driver, 'button[aria-label="添加"]');
  try {
    await waitFor(
      async () => (await driver.bodyText()).includes("4 项 · 2 项未完成"),
      "todo add",
    );
  } catch (error) {
    const diagnostics = await driver.execute(`
      return {
        body:document.body.innerText,
        draft:document.querySelector('input[aria-label="要做什么？"]').value,
        requests:window.__naxuiRequests
      };
    `);
    throw new Error(`${error.message}\n${JSON.stringify(diagnostics)}`);
  }
  assert(
    (await driver.bodyText()).includes("Safari"),
    "new todo is missing",
  );

  const removeButtons = await driver.findElements('button[aria-label="删除"]');
  assert(removeButtons.length === 4, "expected four remove buttons");
  const removeFocused = await driver.execute(`
    const buttons=document.querySelectorAll('button[aria-label="删除"]');
    buttons[buttons.length-1].focus();
    return document.activeElement===buttons[buttons.length-1];
  `);
  assert(removeFocused === true, "could not focus the last remove button");
  await driver.pressKey("\uE007");
  await waitFor(
    async () => (await driver.bodyText()).includes("3 项 · 1 项未完成"),
    "todo remove",
  );
  assert(
    !(await driver.bodyText()).includes("Safari"),
    "removed todo is still rendered",
  );

  await driver.screenshot(
    path.resolve("test-results", "real-browser", `${project}-todo.png`),
  );
}

async function runFixture(driver, url, project) {
  await driver.navigate(url);
  await waitFor(
    async () => (await driver.title()) === "NaxUI Web E2E",
    "fixture title",
  );
  await driver.execute(`
    window.__naxuiErrors=[];
    window.addEventListener("error",function(event){
      window.__naxuiErrors.push(String(event.message || event.error));
    });
    window.addEventListener("unhandledrejection",function(event){
      window.__naxuiErrors.push("unhandledrejection "+String(event.reason));
    });
    return true;
  `);

  const disabledState = await driver.execute(`
    const button=document.querySelector('button[aria-label="Disabled action"]');
    const input=document.querySelector('input[aria-label="Disabled input"]');
    return {button:button.disabled,input:input.disabled};
  `);
  assert(disabledState.button === true, "disabled button is not disabled");
  assert(disabledState.input === true, "disabled input is not disabled");
  await driver.execute(
    'document.querySelector(\'button[aria-label="Disabled action"]\').click(); return true;',
  );
  await waitFor(
    async () => (await driver.bodyText()).includes("disabled-clicks 0"),
    "disabled button must not fire",
  );

  const checkboxSelector = 'input[aria-label="Done checkbox"]';
  const checkbox = await driver.findElement(checkboxSelector);
  await driver.click(checkbox);
  await waitFor(
    async () => (await driver.bodyText()).includes("checkbox on"),
    "fixture checkbox checked",
  );
  assert(
    (await driver.execute(
      `return document.querySelector(${JSON.stringify(checkboxSelector)}).checked`,
    )) === true,
    "fixture checkbox checked state did not survive rerender",
  );
  assert(
    (await driver.execute(
      `return document.querySelector(${JSON.stringify(checkboxSelector)}).getAttribute("aria-description")`,
    )) === "toggle done",
    "checkbox aria-description is missing",
  );

  const notesSelector = 'textarea[aria-label="Notes field"]';
  const notes = await driver.findElement(notesSelector);
  await driver.click(notes);
  await driver.pressKey("a");
  await driver.pressKey("b");
  await driver.pressKey("\uE007");
  await driver.pressKey("c");
  await driver.pressKey("d");
  await waitFor(
    async () => (await driver.bodyText()).includes("notes length 5"),
    "multiline input round trip",
  );
  assert(
    (await driver.execute(
      `return document.querySelector(${JSON.stringify(notesSelector)}).value`,
    )) === "ab\ncd",
    "multiline value did not round trip",
  );

  const a11y = await driver.execute(`
    const group=document.querySelector('[data-key="state-card"]');
    const progress=document.querySelector('[role="progressbar"]');
    const divider=document.querySelector('[role="separator"]');
    return {
      groupRole:group.getAttribute("role"),
      groupLabel:group.getAttribute("aria-label"),
      groupHint:group.getAttribute("aria-description"),
      progressNow:progress.getAttribute("aria-valuenow"),
      progressHint:progress.getAttribute("aria-description"),
      dividerLabel:divider.getAttribute("aria-label")
    };
  `);
  assert(a11y.groupRole === "group", "group role is missing");
  assert(a11y.groupLabel === "Controls", "group label is missing");
  assert(a11y.groupHint === "state controls", "group hint is missing");
  assert(a11y.progressNow === "42", "progress aria-valuenow is missing");
  assert(
    a11y.progressHint === "forty two percent",
    "progress aria-description is missing",
  );
  assert(a11y.dividerLabel === "Divider", "divider label is missing");

  await driver.execute(`
    const el=document.querySelector('[data-scroll]');
    el.scrollTop=40;
    return el.scrollTop;
  `);
  await waitFor(
    async () => (await driver.bodyText()).includes("scroll-total 40"),
    "fixture scroll callback",
  );
  await sleep(700);
  const scrollState = await driver.execute(`
    const el=document.querySelector('[data-scroll]');
    return {top:el.scrollTop,text:document.body.innerText.match(/scroll-total \\d+/)[0]};
  `);
  assert(scrollState.top === 40, `scrollTop was not restored: ${scrollState.top}`);
  assert(
    scrollState.text === "scroll-total 40",
    `scroll advanced twice: ${scrollState.text}`,
  );
  await driver.execute(`
    document.querySelector('[data-scroll]').scrollTop=80;
    return true;
  `);
  await waitFor(
    async () => (await driver.bodyText()).includes("scroll-total 80"),
    "fixture second scroll",
  );
  await sleep(700);
  const secondScroll = await driver.execute(`
    const el=document.querySelector('[data-scroll]');
    return {top:el.scrollTop,text:document.body.innerText.match(/scroll-total \\d+/)[0]};
  `);
  assert(secondScroll.top === 80, "second scrollTop was not restored");
  assert(
    secondScroll.text === "scroll-total 80",
    `second scroll advanced twice: ${secondScroll.text}`,
  );

  const alignment = await driver.execute(`
    const card=document.querySelector('[data-key="alignment-card"]');
    const text=card.querySelector(".nax-text");
    const row=card.querySelector(".nax-row");
    const cr=card.getBoundingClientRect();
    const tr=text.getBoundingClientRect();
    const rr=row.getBoundingClientRect();
    return {
      textDelta:Math.abs(tr.left-(cr.left+(cr.width-tr.width)/2)),
      rowDelta:Math.abs(rr.left-(cr.left+(cr.width-rr.width)/2)),
      textAlign:getComputedStyle(text).textAlign
    };
  `);
  assert(alignment.textAlign === "center", "text alignment is not centered");
  assert(
    alignment.textDelta <= 1.5,
    `text center delta ${alignment.textDelta}`,
  );
  assert(alignment.rowDelta <= 1.5, `row center delta ${alignment.rowDelta}`);

  const pageErrors = await driver.execute("return window.__naxuiErrors");
  assert(
    Array.isArray(pageErrors) && pageErrors.length === 0,
    `page errors: ${JSON.stringify(pageErrors)}`,
  );

  await driver.screenshot(
    path.resolve("test-results", "real-browser", `${project}-fixture.png`),
  );
}

async function main() {
  const driverService =
    browserName === "safari"
      ? await ensureSafariDriver()
      : await ensureGeckoDriver();
  let driver;
  let counter;
  let todo;
  let fixture;
  try {
    driver = await createSession(driverService.base);
    await driver.setWindow(1000, 900);
    counter = await startServer("web_counter", binDir);
    todo = await startServer("todo", binDir);
    fixture = await startServer("web_e2e", binDir);

    await runCounter(driver, counter.url, browserName);
    await runTodo(driver, todo.url, browserName);
    await runFixture(driver, fixture.url, browserName);

    const browserVersion =
      driver.capabilities.browserVersion ||
      driver.capabilities.version ||
      "unknown";
    console.log(
      `${browserName} real-browser smoke passed (${browserVersion}); screenshots in test-results/real-browser`,
    );
  } finally {
    if (driver) {
      await driver
        .request("DELETE", `/session/${driver.sessionId}`)
        .catch(() => undefined);
    }
    await Promise.all(
      [counter, todo, fixture]
        .filter(Boolean)
        .map((server) => server.stop()),
    );
    await driverService.stop();
  }
}

main().catch((error) => {
  console.error(error.stack || error.message);
  process.exit(1);
});
