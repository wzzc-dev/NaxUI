const cdpPort = process.env.NAXUI_CDP_PORT || "9223";
const pageUrl = process.env.NAXUI_WEB_URL || "http://127.0.0.1:8090/";

const targets = await (await fetch(`http://127.0.0.1:${cdpPort}/json`)).json();
const page = targets.find((target) => target.type === "page");
if (!page) throw new Error("no Chrome page target");

const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  ws.addEventListener("open", resolve);
  ws.addEventListener("error", reject);
});

let nextId = 0;
const pending = new Map();
ws.addEventListener("message", (event) => {
  const msg = JSON.parse(event.data);
  if (msg.id && pending.has(msg.id)) {
    pending.get(msg.id)(msg);
    pending.delete(msg.id);
  }
});

function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    const id = ++nextId;
    pending.set(id, (msg) =>
      msg.error ? reject(new Error(JSON.stringify(msg.error))) : resolve(msg.result),
    );
    ws.send(JSON.stringify({ id, method, params }));
  });
}

async function evaluate(expression) {
  const result = await send("Runtime.evaluate", {
    expression,
    awaitPromise: true,
    returnByValue: true,
  });
  if (result.exceptionDetails) throw new Error(JSON.stringify(result.exceptionDetails));
  return result.result.value;
}

await send("Page.enable");
await send("Page.navigate", { url: pageUrl });

let ready = false;
for (let i = 0; i < 100; i += 1) {
  ready = await evaluate(
    'document.readyState === "complete" && !!document.querySelector(\'[data-path="0.1"]\')',
  );
  if (ready) break;
  await new Promise((resolve) => setTimeout(resolve, 100));
}
if (!ready) throw new Error("scroll container did not render in the browser");

const before = await evaluate("document.body.innerText");
if (!before.includes("scroll-total 0")) {
  throw new Error("initial scroll-total marker is missing");
}

await evaluate('document.querySelector(\'[data-path="0.1"]\').scrollTop = 40');
let observed = false;
for (let i = 0; i < 100; i += 1) {
  const text = await evaluate("document.body.innerText");
  if (text.includes("scroll-total 40")) {
    observed = true;
    break;
  }
  await new Promise((resolve) => setTimeout(resolve, 100));
}
if (!observed) throw new Error("browser scroll event did not advance scroll-total");

const scrollTop = await evaluate(
  'document.querySelector(\'[data-path="0.1"]\').scrollTop',
);
if (scrollTop !== 40) {
  throw new Error(`scrollTop was not restored after rerender: ${scrollTop}`);
}

ws.close();
console.log("browser-smoke scroll-total=0->40 scrollTop=40");
