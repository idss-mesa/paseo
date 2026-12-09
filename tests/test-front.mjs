// test-front.mjs — the front proxy's rules, against a stand-in upstream.
// No Docker, no Paseo: `node tests/test-front.mjs` (Node 20+).
//
// A request the proxy must refuse must never reach the upstream, so every
// refusal is checked twice: the status the client gets, and the upstream's
// own request log.
import http from "node:http";
import net from "node:net";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));
const FRONT = join(here, "..", "latest", "paseo-front.mjs");

const seen = [];
const upstream = http.createServer((req, res) => {
  seen.push({ method: req.method, url: req.url, headers: req.headers });
  if (req.url === "/slow") {
    res.writeHead(200, { "content-type": "text/event-stream" });
    res.write("data: 1\n\n");
    setTimeout(() => res.end("data: 2\n\n"), 300);
    return;
  }
  let body = "";
  req.on("data", (chunk) => (body += chunk));
  req.on("end", () => {
    const answer = JSON.stringify({ url: req.url, proto: req.headers["x-forwarded-proto"], body });
    res.writeHead(200, { "content-type": "application/json", "set-cookie": ["a=1", "b=2"] });
    res.end(answer);
  });
});
upstream.on("upgrade", (req, socket) => {
  seen.push({ method: "UPGRADE", url: req.url, headers: req.headers });
  if (req.url === "/ws-refused") {
    socket.end("HTTP/1.1 403 Forbidden\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nno");
    return;
  }
  socket.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n");
  socket.on("data", (chunk) => socket.write(chunk)); // echo
  socket.on("end", () => socket.end());
  socket.on("error", () => {});
});

function freePort() {
  return new Promise((resolve) => {
    const probe = net.createServer().listen(0, "127.0.0.1", () => {
      const { port } = probe.address();
      probe.close(() => resolve(port));
    });
  });
}

let failures = 0;
function check(name, ok, detail = "") {
  console.log(`  ${ok ? "ok  " : "FAIL"} ${name}${ok || !detail ? "" : `  -> ${detail}`}`);
  if (!ok) failures += 1;
}

function request(port, { method = "GET", path = "/", headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ host: "127.0.0.1", port, method, path, headers, agent: false }, (res) => {
      let text = "";
      res.on("data", (chunk) => (text += chunk));
      res.on("end", () => resolve({ status: res.statusCode, headers: res.headers, text }));
    });
    req.on("error", reject);
    req.end(body);
  });
}

// Raw request line, for targets http.request would normalise or refuse.
function raw(port, text) {
  return new Promise((resolve) => {
    const socket = net.connect(port, "127.0.0.1", () => socket.write(text));
    let data = "";
    socket.on("data", (chunk) => (data += chunk));
    socket.on("close", () => resolve(data));
    socket.on("error", () => resolve(data));
    setTimeout(() => socket.destroy(), 1500);
  });
}

function upgrade(port, { path = "/ws", headers = {}, after } = {}) {
  return new Promise((resolve) => {
    const socket = net.connect(port, "127.0.0.1", () => {
      let text = `GET ${path} HTTP/1.1\r\n`;
      const all = {
        Host: "abc.cyverse.run",
        Connection: "Upgrade",
        Upgrade: "websocket",
        "Sec-WebSocket-Version": "13",
        "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
        ...headers,
      };
      for (const [name, value] of Object.entries(all)) text += `${name}: ${value}\r\n`;
      socket.write(`${text}\r\n`);
    });
    let data = "";
    let sent = false;
    socket.on("data", (chunk) => {
      data += chunk;
      if (after && !sent && data.includes("\r\n\r\n")) {
        sent = true;
        socket.write(after);
      }
    });
    socket.on("error", () => {});
    setTimeout(() => {
      socket.destroy();
      resolve(data);
    }, 700);
  });
}

const upstreamPort = await freePort();
const frontPort = await freePort();
upstream.listen(upstreamPort, "127.0.0.1");
await once(upstream, "listening");

const front = spawn(process.execPath, [FRONT], {
  stdio: ["ignore", "ignore", "pipe"],
  env: {
    ...process.env,
    MESA_PASEO_FRONT_NO_DAEMON: "1",
    MESA_PASEO_FRONT_HOST: "127.0.0.1",
    MESA_PASEO_FRONT_PORT: String(frontPort),
    MESA_PASEO_DAEMON_PORT: String(upstreamPort),
    REDIRECT_URL: "https://a1b2c3.other-vice.example/",
  },
});
let frontLog = "";
front.stderr.on("data", (chunk) => (frontLog += chunk));
for (let i = 0; i < 50 && !frontLog.includes("listening on"); i += 1) await new Promise((r) => setTimeout(r, 100));

const reached = (path) => seen.some((entry) => entry.url === path);
const VICE = { Host: "abc.cyverse.run" };

console.log("-- forwarding");
{
  const r = await request(frontPort, { path: "/api/health", headers: VICE });
  check("GET is forwarded", r.status === 200 && JSON.parse(r.text).url === "/api/health", r.text);
  check("X-Forwarded-Proto is https for a .cyverse.run host", JSON.parse(r.text).proto === "https", r.text);
  check("both Set-Cookie headers survive", (r.headers["set-cookie"] || []).length === 2);
  check("X-Frame-Options added", r.headers["x-frame-options"] === "SAMEORIGIN");
}
{
  const r = await request(frontPort, { path: "/", headers: { Host: "a1b2c3.other-vice.example" } });
  check("https for the REDIRECT_URL host on another VICE domain", JSON.parse(r.text).proto === "https", r.text);
}
{
  const r = await request(frontPort, { path: "/", headers: { Host: "127.0.0.1:6767", "X-Forwarded-Proto": "https" } });
  check("http for a loopback host; client X-Forwarded-Proto ignored", JSON.parse(r.text).proto === "http", r.text);
  const last = seen[seen.length - 1];
  check("Host header reaches the upstream unchanged", last.headers.host === "127.0.0.1:6767", last.headers.host);
}
{
  const r = await request(frontPort, {
    path: "/x",
    headers: { ...VICE, "X-Forwarded-For": "1.2.3.4", "X-Forwarded-Host": "evil.example", Forwarded: "for=1.2.3.4" },
  });
  const last = seen[seen.length - 1];
  check(
    "client X-Forwarded-* and Forwarded are dropped",
    r.status === 200 && !last.headers["x-forwarded-for"] && !last.headers["x-forwarded-host"] && !last.headers.forwarded,
  );
}
{
  const r = await request(frontPort, {
    method: "POST",
    path: "/echo?x=1",
    headers: { ...VICE, "Content-Type": "application/json", Origin: "https://abc.cyverse.run" },
    body: '{"a":1}',
  });
  check("same-origin POST with a body is forwarded", r.status === 200 && JSON.parse(r.text).body === '{"a":1}', r.text);
}
{
  const r = await request(frontPort, { path: "/slow", headers: VICE });
  check("streamed response arrives complete", r.status === 200 && r.text === "data: 1\n\ndata: 2\n\n", r.text);
}

console.log("-- loopback-only paths");
for (const path of [
  "/mcp",
  "/mcp/agents",
  "/mcp/agents?callerAgentId=x",
  "/MCP/Agents",
  "/mcp/agents/",
  "//mcp//agents",
  "/%6dcp/agents",
  "/%256dcp/agents",
  "/x/../mcp/agents",
  "/x/%2e%2e/mcp/agents",
  "/./mcp/agents",
  "/mcp%2fagents",
  "/mcp\\agents",
  "/api/terminal-activity",
  "/API/terminal-activity/",
]) {
  const before = seen.length;
  const data = await raw(frontPort, `POST ${path} HTTP/1.1\r\nHost: abc.cyverse.run\r\nContent-Length: 0\r\nConnection: close\r\n\r\n`);
  check(`POST ${path} -> 403, not forwarded`, data.startsWith("HTTP/1.1 403") && seen.length === before, data.split("\r\n")[0]);
}
{
  const before = seen.length;
  const data = await raw(frontPort, "POST http://abc.cyverse.run/mcp/agents HTTP/1.1\r\nHost: abc.cyverse.run\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
  check("absolute-form target -> 400, not forwarded", data.startsWith("HTTP/1.1 400") && seen.length === before, data.split("\r\n")[0]);
}
{
  const before = seen.length;
  const data = await raw(frontPort, "GET /%zz HTTP/1.1\r\nHost: abc.cyverse.run\r\nConnection: close\r\n\r\n");
  check("malformed percent-encoding -> 400, not forwarded", data.startsWith("HTTP/1.1 400") && seen.length === before, data.split("\r\n")[0]);
}
{
  const r = await request(frontPort, { path: "/mcpx/agents", headers: VICE });
  check("/mcpx/... is not caught by the /mcp rule", r.status === 200);
}

console.log("-- cross-origin requests");
for (const [name, headers, expected] of [
  ["sibling analysis Origin", { Origin: "https://other.cyverse.run" }, 403],
  ["foreign Origin", { Origin: "https://evil.example" }, 403],
  ["Origin: null", { Origin: "null" }, 403],
  ["Origin with another port", { Origin: "https://abc.cyverse.run:8443" }, 403],
  ["same Origin (https)", { Origin: "https://abc.cyverse.run" }, 200],
  ["same Origin (http)", { Origin: "http://abc.cyverse.run" }, 200],
  ["same Origin, upper case", { Origin: "HTTPS://ABC.cyverse.run" }, 200],
  ["Sec-Fetch-Site same-site, fetch", { "Sec-Fetch-Site": "same-site", "Sec-Fetch-Mode": "no-cors", "Sec-Fetch-Dest": "empty" }, 403],
  ["Sec-Fetch-Site cross-site, image", { "Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "no-cors", "Sec-Fetch-Dest": "image" }, 403],
  ["Sec-Fetch-Site cross-site, iframe navigation", { "Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "iframe" }, 403],
  ["Sec-Fetch-Site cross-site, top-level navigation", { "Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document" }, 200],
  ["Sec-Fetch-Site same-origin", { "Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "cors", "Sec-Fetch-Dest": "empty" }, 200],
  ["Sec-Fetch-Site none (typed URL)", { "Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document" }, 200],
]) {
  const before = seen.length;
  const r = await request(frontPort, { path: "/api/status", headers: { ...VICE, ...headers } });
  const forwarded = seen.length > before;
  check(`${name} -> ${expected}`, r.status === expected && forwarded === (expected === 200), `got ${r.status}, forwarded=${forwarded}`);
}
{
  const before = seen.length;
  const r = await request(frontPort, {
    method: "POST",
    path: "/api/anything",
    headers: { ...VICE, "Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document" },
    body: "x=1",
  });
  check("cross-site form POST navigation -> 403", r.status === 403 && seen.length === before, String(r.status));
}

console.log("-- WebSocket upgrades");
{
  const data = await upgrade(frontPort, { headers: { Origin: "https://abc.cyverse.run" }, after: "ping-1" });
  check("same-origin upgrade -> 101 and bytes flow both ways", data.startsWith("HTTP/1.1 101") && data.endsWith("ping-1"), data.slice(0, 40));
  const last = seen[seen.length - 1];
  check("upgrade carries X-Forwarded-Proto https", last.headers["x-forwarded-proto"] === "https");
}
for (const [name, headers] of [
  ["sibling analysis Origin", { Origin: "https://other.cyverse.run" }],
  ["foreign Origin", { Origin: "https://evil.example" }],
  ["cross-site Sec-Fetch-Site", { Origin: "https://abc.cyverse.run", "Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "websocket" }],
]) {
  const before = seen.length;
  const data = await upgrade(frontPort, { headers });
  check(`upgrade with ${name} -> 403, not forwarded`, data.startsWith("HTTP/1.1 403") && seen.length === before, data.slice(0, 40));
}
{
  const before = seen.length;
  const data = await upgrade(frontPort, { path: "/mcp/agents", headers: { Origin: "https://abc.cyverse.run" } });
  check("upgrade on /mcp/agents -> 403, not forwarded", data.startsWith("HTTP/1.1 403") && seen.length === before, data.slice(0, 40));
}
{
  // The upstream refuses the handshake but keeps its side open. Whatever the
  // client sends next must not be relayed as a second, unchecked request.
  const before = seen.length;
  const data = await upgrade(frontPort, {
    path: "/ws-refused",
    headers: { Origin: "https://abc.cyverse.run" },
    after: "POST /mcp/agents HTTP/1.1\r\nHost: abc.cyverse.run\r\nContent-Length: 0\r\n\r\n",
  });
  check("refused handshake is passed on", data.startsWith("HTTP/1.1 403"), data.slice(0, 40));
  check("no second request reaches the upstream on that connection", seen.length === before + 1 && !reached("/mcp/agents"));
}

console.log("-- upstream down");
upstream.close();
upstream.closeAllConnections?.();
await new Promise((resolve) => setTimeout(resolve, 200));
{
  const r = await request(frontPort, { path: "/", headers: { ...VICE, Accept: "text/html" } });
  check("503 with a reloading page while the daemon is down", r.status === 503 && r.text.includes("http-equiv=\"refresh\""), String(r.status));
  const data = await upgrade(frontPort, { headers: { Origin: "https://abc.cyverse.run" } });
  check("upgrade -> 503 while the daemon is down", data.startsWith("HTTP/1.1 503"), data.slice(0, 40));
}

front.kill("SIGTERM");
const [code] = await once(front, "exit");
check("front exits 0 on SIGTERM", code === 0, String(code));
check("/mcp/agents never reached the upstream", !reached("/mcp/agents"));

console.log(failures === 0 ? "PASS front proxy" : `FAIL front proxy (${failures})`);
process.exit(failures === 0 ? 0 : 1);
