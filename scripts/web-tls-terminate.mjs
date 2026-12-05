#!/usr/bin/env node

import { readFileSync } from "node:fs";
import { request as httpRequest } from "node:http";
import { createServer } from "node:https";
import { parseArgs } from "node:util";

function usage() {
  console.error(
    "usage: node scripts/web-tls-terminate.mjs --cert cert.pem --key key.pem " +
      "--listen-port 8443 --upstream-port 8080 " +
      "[--listen-host 127.0.0.1] [--upstream-host 127.0.0.1] [--hsts-max-age 15552000]",
  );
}

let parsed;
try {
  parsed = parseArgs({
    options: {
      cert: { type: "string" },
      key: { type: "string" },
      "listen-host": { type: "string", default: "127.0.0.1" },
      "listen-port": { type: "string" },
      "upstream-host": { type: "string", default: "127.0.0.1" },
      "upstream-port": { type: "string" },
      "hsts-max-age": { type: "string" },
    },
    strict: true,
  }).values;
} catch (error) {
  console.error(error.message);
  usage();
  process.exit(2);
}

if (!parsed.cert || !parsed.key || !parsed["listen-port"] || !parsed["upstream-port"]) {
  usage();
  process.exit(2);
}

const listenPort = Number(parsed["listen-port"]);
const upstreamPort = Number(parsed["upstream-port"]);
if (!Number.isInteger(listenPort) || listenPort < 1 || listenPort > 65535) {
  console.error("invalid --listen-port");
  process.exit(2);
}
if (!Number.isInteger(upstreamPort) || upstreamPort < 1 || upstreamPort > 65535) {
  console.error("invalid --upstream-port");
  process.exit(2);
}

let hstsMaxAge = 0;
if (parsed["hsts-max-age"] !== undefined) {
  hstsMaxAge = Number(parsed["hsts-max-age"]);
  if (!Number.isInteger(hstsMaxAge) || hstsMaxAge < 0) {
    console.error("invalid --hsts-max-age");
    process.exit(2);
  }
}

const cert = readFileSync(parsed.cert);
const key = readFileSync(parsed.key);
const listenHost = parsed["listen-host"];
const upstreamHost = parsed["upstream-host"];

const server = createServer(
  {
    cert,
    key,
    minVersion: "TLSv1.2",
  },
  (req, res) => {
    const headers = { ...req.headers };
    headers.host = req.headers.host || `${listenHost}:${listenPort}`;
    headers["x-forwarded-proto"] = "https";
    delete headers.connection;
    delete headers["proxy-connection"];
    delete headers["keep-alive"];

    const upstream = httpRequest(
      {
        host: upstreamHost,
        port: upstreamPort,
        method: req.method,
        path: req.url,
        headers,
      },
      (upstreamResponse) => {
        const responseHeaders = { ...upstreamResponse.headers };
        if (hstsMaxAge > 0) {
          responseHeaders["strict-transport-security"] =
            `max-age=${hstsMaxAge}; includeSubDomains`;
        }
        res.writeHead(
          upstreamResponse.statusCode || 502,
          upstreamResponse.statusMessage,
          responseHeaders,
        );
        upstreamResponse.pipe(res);
      },
    );
    upstream.setTimeout(30_000, () => upstream.destroy(new Error("upstream timeout")));
    upstream.on("error", (error) => {
      console.error(`TLS terminator upstream error: ${error.message}`);
      if (!res.headersSent) {
        res.writeHead(502, { "content-type": "text/plain; charset=utf-8" });
      }
      res.end("bad gateway\n");
    });
    req.pipe(upstream);
  },
);

server.on("clientError", (error, socket) => {
  console.error(`TLS terminator client error: ${error.message}`);
  socket.destroy();
});

server.listen(listenPort, listenHost, () => {
  console.log(
    `TLS terminator listening on https://${listenHost}:${listenPort} ` +
      `-> http://${upstreamHost}:${upstreamPort}`,
  );
});

let shuttingDown = false;
function shutdown() {
  if (shuttingDown) return;
  shuttingDown = true;
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 5_000).unref();
}

process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);
