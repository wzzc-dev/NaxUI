const { spawn } = require("node:child_process");
const fs = require("node:fs");
const net = require("node:net");
const path = require("node:path");

function findFreePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.unref();
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

async function startServer(name, binDir, extraArgs = [], options = {}) {
  let binary = path.join(binDir, name);
  if (!fs.existsSync(binary) && process.platform === "win32") {
    const withExe = `${binary}.exe`;
    if (fs.existsSync(withExe)) binary = withExe;
  }
  if (!fs.existsSync(binary)) {
    throw new Error(`missing Web server binary: ${binary}`);
  }

  const port = await findFreePort();
  const env = options.env ? { ...process.env, ...options.env } : process.env;
  const child = spawn(binary, [String(port), ...extraArgs], {
    env,
    stdio: ["ignore", "pipe", "pipe"],
  });
  let output = "";
  child.stdout.on("data", (chunk) => {
    output += chunk.toString();
  });
  child.stderr.on("data", (chunk) => {
    output += chunk.toString();
  });

  const url = `http://127.0.0.1:${port}/`;
  const deadline = Date.now() + 15_000;
  let healthy = false;
  while (Date.now() < deadline) {
    if (child.exitCode !== null) {
      throw new Error(`${name} exited before becoming healthy:\n${output}`);
    }
    try {
      const response = await fetch(`${url}health`);
      if (response.ok && (await response.text()) === "ok") {
        healthy = true;
        break;
      }
    } catch (_error) {
      // The server has not bound the socket yet.
    }
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  if (!healthy) {
    child.kill("SIGKILL");
    throw new Error(`${name} did not become healthy on ${url}:\n${output}`);
  }

  let stopping = null;
  async function stop() {
    if (child.exitCode !== null) return;
    if (!stopping) {
      stopping = new Promise((resolve) => {
        const timeout = setTimeout(() => child.kill("SIGKILL"), 3_000);
        child.once("exit", () => {
          clearTimeout(timeout);
          resolve();
        });
      });
      child.kill("SIGTERM");
    }
    await stopping;
  }

  return {
    name,
    binary,
    port,
    url,
    output: () => output,
    stop,
  };
}

module.exports = { findFreePort, startServer };
