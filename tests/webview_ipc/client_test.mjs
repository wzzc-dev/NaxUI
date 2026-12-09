import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { TextEncoder } from "node:util";
import vm from "node:vm";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const CLIENT_PATH = join(ROOT, "webview/generated/naxui-webview-client.js");
const TYPES_PATH = join(ROOT, "webview/generated/naxui-webview-client.d.ts");
const SOURCE = readFileSync(CLIENT_PATH, "utf8");

function loadApi() {
  const context = {
    TextEncoder,
    setTimeout,
    clearTimeout,
    console,
    Date,
    Promise,
    Object,
    Array,
    JSON,
    Error,
    Math,
    unescape,
    encodeURIComponent
  };
  context.globalThis = context;
  vm.createContext(context);
  vm.runInContext(SOURCE, context, { filename: CLIENT_PATH });
  return context.NaxUIWebView;
}

const api = loadApi();

function makeClient(options = {}) {
  const sent = [];
  let client;
  const transport = (message) => {
    const envelope = JSON.parse(message);
    sent.push(envelope);
    if (
      options.autoRespondEvents &&
      envelope.kind === "request" &&
      envelope.method.startsWith("events.")
    ) {
      queueMicrotask(() => {
        client.receive({
          naxui: 1,
          kind: "response",
          id: envelope.id,
          ok: true,
          result: { subscribed: true }
        });
      });
    }
  };
  client = new api.NaxUIWebViewClient({
    transport,
    timeoutMs: options.timeoutMs || 1000
  });
  return { client, sent };
}

function tick() {
  return new Promise((resolvePromise) => setTimeout(resolvePromise, 0));
}

test("generated client and declarations expose the schema", () => {
  assert.ok(api);
  assert.equal(api.PROTOCOL_VERSION, 1);
  assert.equal(api.MAX_MESSAGE_BYTES, 65536);
  assert.equal(api.METHODS.length, 13);
  assert.equal(api.EVENTS.length, 14);
  assert.ok(api.METHODS.includes("navigation.navigate"));
  assert.ok(api.METHODS.includes("host.ping"));
  assert.ok(api.EVENTS.includes("files.dropped"));

  const types = readFileSync(TYPES_PATH, "utf8");
  for (const method of api.METHODS) {
    assert.ok(types.includes(JSON.stringify(method)), method);
  }
  for (const event of api.EVENTS) {
    assert.ok(types.includes(JSON.stringify(event)), event);
  }
  assert.ok(types.includes("export class NaxUIWebViewClient"));
  assert.ok(types.includes('request<M extends keyof MethodMap>'));
});

test("generated client never uses eval or Function dispatch", () => {
  assert.equal(/\beval\s*\(/.test(SOURCE), false);
  assert.equal(/\bFunction\s*\(/.test(SOURCE), false);
});

test("unknown methods fail closed without transport traffic", async () => {
  const { client, sent } = makeClient();
  await assert.rejects(client.request("host.missing", {}), (error) => {
    assert.equal(error.code, "UNKNOWN_METHOD");
    return true;
  });
  assert.equal(sent.length, 0);
});

test("invalid request ids fail closed without transport traffic", async () => {
  const { client, sent } = makeClient();
  for (const id of ["", "bad id", "slash/id", "x".repeat(65), 42]) {
    await assert.rejects(
      client.request("bridge.info", {}, { id }),
      (error) => {
        assert.equal(error.code, "INVALID_ID");
        return true;
      }
    );
  }
  assert.equal(sent.length, 0);
  assert.equal(client.pendingCount(), 0);
});

test("oversized messages fail closed before dispatch", async () => {
  const { client, sent } = makeClient();
  await assert.rejects(
    client.request("host.echo", { text: "x".repeat(70000) }),
    (error) => {
      assert.equal(error.code, "MESSAGE_TOO_LARGE");
      return true;
    }
  );
  assert.equal(sent.length, 0);
  assert.equal(client.pendingCount(), 0);
});

test("duplicate pending ids are rejected without a second send", async () => {
  const { client, sent } = makeClient();
  const first = client.request("bridge.info", {}, { id: "dup" });
  await assert.rejects(
    client.request("bridge.info", {}, { id: "dup" }),
    (error) => {
      assert.equal(error.code, "DUPLICATE_REQUEST");
      return true;
    }
  );
  assert.equal(sent.length, 1);
  assert.equal(client.pendingCount(), 1);
  client.receive({
    naxui: 1,
    kind: "response",
    id: "dup",
    ok: true,
    result: { stable: true }
  });
  assert.deepEqual(await first, { stable: true });
});

test("request envelopes are stable JSON without string concatenation", async () => {
  const { client, sent } = makeClient();
  const pending = client.request(
    "host.echo",
    { text: 'quote " and newline\n' },
    { id: "stable-1" }
  );
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0], {
    naxui: 1,
    kind: "request",
    id: "stable-1",
    method: "host.echo",
    payload: { text: 'quote " and newline\n' }
  });
  client.receive({
    naxui: 1,
    kind: "response",
    id: "stable-1",
    ok: true,
    result: { text: "ok" }
  });
  assert.deepEqual(await pending, { text: "ok" });
});

test("native error responses reject with code and request id", async () => {
  const { client } = makeClient();
  const pending = client.request("navigation.navigate", {
    url: "https://evil.example/"
  }, { id: "nav-error" });
  client.receive({
    naxui: 1,
    kind: "response",
    id: "nav-error",
    ok: false,
    error: { code: "NAVIGATION_DENIED", message: "origin denied" }
  });
  await assert.rejects(pending, (error) => {
    assert.equal(error.code, "NAVIGATION_DENIED");
    assert.equal(error.message, "origin denied");
    assert.equal(error.requestId, "nav-error");
    return true;
  });
});

test("timeouts reject and late responses are counted", async () => {
  const { client } = makeClient({ timeoutMs: 5 });
  const pending = client.request("bridge.info", {}, { id: "timeout-1" });
  await assert.rejects(pending, (error) => {
    assert.equal(error.code, "TIMEOUT");
    return true;
  });
  assert.equal(client.pendingCount(), 0);
  assert.equal(client.stats().timedOut, 1);
  assert.equal(client.receive({
    naxui: 1,
    kind: "response",
    id: "timeout-1",
    ok: true,
    result: {}
  }), true);
  assert.equal(client.stats().late, 1);
});

test("duplicate responses after completion are ignored as late", async () => {
  const { client } = makeClient();
  const pending = client.request("bridge.info", {}, { id: "late-1" });
  const response = {
    naxui: 1,
    kind: "response",
    id: "late-1",
    ok: true,
    result: { first: true }
  };
  assert.equal(client.receive(response), true);
  assert.deepEqual(await pending, { first: true });
  assert.equal(client.receive({ ...response, result: { second: true } }), true);
  assert.equal(client.stats().late, 1);
  assert.equal(client.pendingCount(), 0);
});

test("events subscribe, deliver, unsubscribe, and stop delivery", async () => {
  const { client, sent } = makeClient({ autoRespondEvents: true });
  const received = [];
  const unsubscribe = client.on("host.event", (payload) => {
    received.push(payload);
  });
  await tick();
  assert.equal(sent.length, 1);
  assert.equal(sent[0].method, "events.subscribe");
  assert.deepEqual(sent[0].payload, { event: "host.event" });

  assert.equal(client.receive({
    naxui: 1,
    kind: "event",
    event: "host.event",
    payload: { value: 1 }
  }), true);
  assert.deepEqual(received, [{ value: 1 }]);

  unsubscribe();
  await tick();
  assert.equal(sent[1].method, "events.unsubscribe");
  assert.equal(client.receive({
    naxui: 1,
    kind: "event",
    event: "host.event",
    payload: { value: 2 }
  }), true);
  assert.deepEqual(received, [{ value: 1 }]);
});

test("once unsubscribes after the first event", async () => {
  const { client } = makeClient({ autoRespondEvents: true });
  const received = [];
  client.once("host.event", (payload) => received.push(payload));
  await tick();
  client.receive({
    naxui: 1,
    kind: "event",
    event: "host.event",
    payload: { value: 1 }
  });
  client.receive({
    naxui: 1,
    kind: "event",
    event: "host.event",
    payload: { value: 2 }
  });
  assert.deepEqual(received, [{ value: 1 }]);
});

test("unknown events and malformed messages fail closed", () => {
  const { client } = makeClient();
  assert.throws(() => client.on("host.missing", () => {}), (error) => {
    assert.equal(error.code, "UNKNOWN_EVENT");
    return true;
  });
  assert.throws(() => client.emit("host.missing", {}), (error) => {
    assert.equal(error.code, "UNKNOWN_EVENT");
    return true;
  });
  assert.equal(client.receive("{"), false);
  assert.equal(client.receive({ naxui: 2, kind: "event" }), false);
  assert.equal(client.receive({ naxui: 1, kind: "other" }), false);
  assert.equal(client.receive({ naxui: 1, kind: "response", id: 42 }), true);
});

test("typed convenience methods use the schema method names", async () => {
  const { client, sent } = makeClient();
  const pending = client.navigationNavigate({
    url: "https://allowed.example/"
  }, { id: "wrapper-1" });
  assert.equal(sent[0].method, "navigation.navigate");
  client.receive({
    naxui: 1,
    kind: "response",
    id: "wrapper-1",
    ok: true,
    result: { url: "https://allowed.example/" }
  });
  assert.deepEqual(await pending, { url: "https://allowed.example/" });
  const ping = client.hostPing({ value: "ping" }, { id: "wrapper-2" });
  assert.equal(sent[1].method, "host.ping");
  client.receive({
    naxui: 1,
    kind: "response",
    id: "wrapper-2",
    ok: true,
    result: { value: "pong" }
  });
  assert.deepEqual(await ping, { value: "pong" });
});

test("generator output is loadable as a browser-style global", () => {
  const require = createRequire(import.meta.url);
  require(CLIENT_PATH);
  assert.ok(globalThis.NaxUIWebView);
  assert.equal(globalThis.NaxUIWebView.PROTOCOL_VERSION, 1);
});
