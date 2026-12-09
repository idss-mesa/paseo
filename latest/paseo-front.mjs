// paseo-front — the only listener the MESA Paseo container exposes.
//
//   vice-proxy -> 0.0.0.0:6767 (this file) -> 127.0.0.1:6768 (Paseo daemon)
//
// Why it exists. In VICE the daemon runs without a password: vice-proxy
// (Keycloak) is the login. Paseo then treats every request as the owner, and
// two things follow that it does not handle itself:
//
//  1. Its agent control endpoint (/mcp/agents: create agents, open terminals,
//     send keys) accepts any POST and does not look at the Origin header. A
//     page on another VICE analysis is same-site with this one, so the
//     browser sends the user's vice-proxy cookie with its requests. This proxy
//     refuses those paths from outside and refuses every request a browser
//     marks as coming from another origin. Agents inside the container are
//     not affected: they talk to the daemon on loopback, not through here.
//  2. The web UI picks wss:// only when the daemon sees X-Forwarded-Proto:
//     https from a loopback proxy. vice-proxy does not set that header, so it
//     is set here from the request's Host.
//
// It also starts the daemon's supervisor and starts it again if it exits
// (`paseo daemon stop`, a config edit the daemon rejects), so those do not end
// the analysis.
//
// Node standard library only. Not a general-purpose proxy: one fixed upstream.
import http from "node:http";
import net from "node:net";
import { spawn } from "node:child_process";
import { readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const FRONT_HOST = process.env.MESA_PASEO_FRONT_HOST || "0.0.0.0";
const FRONT_PORT = Number(process.env.MESA_PASEO_FRONT_PORT || 6767);
const DAEMON_HOST = "127.0.0.1";
const DAEMON_PORT = Number(process.env.MESA_PASEO_DAEMON_PORT || 6768);
const PASEO_HOME = process.env.PASEO_HOME || join(process.env.HOME || "/home/jovyan", ".paseo");
// Tests run the proxy alone against a stand-in upstream.
const START_DAEMON = process.env.MESA_PASEO_FRONT_NO_DAEMON !== "1";

// Hosts served over https by VICE: the analysis's own host, and any host
// under a VICE domain. Anything else (127.0.0.1 in a local `docker run`, the
// pod IP of a kubelet probe) is plain http.
const TLS_SUFFIXES = (process.env.MESA_PASEO_TLS_SUFFIXES ?? ".cyverse.run")
  .split(",")
  .map((s) => s.trim().toLowerCase())
  .filter(Boolean);
const PUBLIC_HOST = hostOfUrl(process.env.REDIRECT_URL);

// MESA_PASEO_FETCH_METADATA=off turns the Sec-Fetch-* rule off (debugging only).
const FETCH_METADATA = (process.env.MESA_PASEO_FETCH_METADATA || "on").toLowerCase() !== "off";

// Paths that only processes inside the container may call.
const LOOPBACK_ONLY = ["/mcp", "/api/terminal-activity"];

const HOP_BY_HOP = new Set([
  "connection",
  "keep-alive",
  "proxy-authenticate",
  "proxy-authorization",
  "proxy-connection",
  "te",
  "trailer",
  "transfer-encoding",
  "upgrade",
]);

function log(message) {
  process.stderr.write(`[mesa-paseo-front] ${message}\n`);
}

function hostOfUrl(value) {
  if (!value) return "";
  try {
    return new URL(value).hostname.toLowerCase();
  } catch {
    return "";
  }
}

// "abc.cyverse.run:443" -> "abc.cyverse.run"; "[::1]:6767" -> "[::1]"
function hostnameOf(hostHeader) {
  const host = String(hostHeader || "").trim().toLowerCase();
  if (host.startsWith("[")) return host.slice(0, host.indexOf("]") + 1);
  const colon = host.lastIndexOf(":");
  return colon === -1 ? host : host.slice(0, colon);
}

function isTlsHost(hostHeader) {
  const name = hostnameOf(hostHeader);
  if (!name) return false;
  if (PUBLIC_HOST && name === PUBLIC_HOST) return true;
  return TLS_SUFFIXES.some((suffix) => name.endsWith(suffix));
}

// The path as any router could read it: decoded (repeatedly), lower-cased,
// backslashes and repeated slashes collapsed, dot segments resolved.
// Returns null when the target is not a plain origin-form path.
export function normalizePath(target) {
  if (typeof target !== "string" || !target.startsWith("/")) return null;
  let path = target.split("?")[0].split("#")[0];
  for (let i = 0; i < 4; i += 1) {
    let decoded;
    try {
      decoded = decodeURIComponent(path);
    } catch {
      return null;
    }
    if (decoded === path) break;
    path = decoded;
  }
  if (/[\0-\x1f\x7f]/.test(path)) return null;
  const segments = [];
  for (const segment of path.replace(/\\/g, "/").toLowerCase().split("/")) {
    if (segment === "" || segment === ".") continue;
    if (segment === "..") segments.pop();
    else segments.push(segment);
  }
  return `/${segments.join("/")}`;
}

function single(value) {
  return Array.isArray(value) ? value.join(",") : value;
}

// Returns null to forward the request, or { status, reason } to refuse it.
export function refusal(req, { upgrade = false } = {}) {
  const path = normalizePath(req.url);
  if (path === null) return { status: 400, reason: "bad request target" };
  for (const prefix of LOOPBACK_ONLY) {
    if (path === prefix || path.startsWith(`${prefix}/`)) {
      return { status: 403, reason: `${prefix} is only reachable inside the container` };
    }
  }

  const host = String(single(req.headers.host) || "").trim().toLowerCase();
  const origin = single(req.headers.origin);
  if (origin !== undefined) {
    const value = String(origin).trim().toLowerCase();
    if (!host || (value !== `https://${host}` && value !== `http://${host}`)) {
      return { status: 403, reason: "cross-origin request" };
    }
  }

  // Fetch metadata, sent by every current browser: requests another site or a
  // sibling origin starts are refused, except a top-level navigation (how the
  // user arrives from the DE or from the sign-in redirect). This also covers
  // requests that carry no Origin header, such as a cross-origin GET.
  const site = single(req.headers["sec-fetch-site"]);
  if (FETCH_METADATA && site !== undefined) {
    const value = String(site).trim().toLowerCase();
    if (value !== "same-origin" && value !== "none") {
      const mode = String(single(req.headers["sec-fetch-mode"]) || "").toLowerCase();
      const dest = String(single(req.headers["sec-fetch-dest"]) || "").toLowerCase();
      const navigation =
        !upgrade && (req.method === "GET" || req.method === "HEAD") && mode === "navigate" && dest === "document";
      if (!navigation) return { status: 403, reason: `${value} request` };
    }
  }
  return null;
}

let refusalsLogged = 0;
setInterval(() => {
  refusalsLogged = 0;
}, 60_000).unref();

function logRefusal(req, verdict) {
  refusalsLogged += 1;
  if (refusalsLogged > 20) return;
  const origin = single(req.headers.origin);
  log(
    `refused ${verdict.status} ${req.method} ${String(req.url).split("?")[0].slice(0, 120)}: ${verdict.reason}` +
      (origin ? ` (origin ${String(origin).slice(0, 120)})` : ""),
  );
}

// Request headers for the daemon: hop-by-hop and client-supplied forwarding
// headers dropped, X-Forwarded-Proto set here and nowhere else.
function upstreamHeaders(req) {
  const headers = {};
  for (const [name, value] of Object.entries(req.headers)) {
    if (HOP_BY_HOP.has(name) || name === "forwarded" || name.startsWith("x-forwarded-") || name === "expect") {
      continue;
    }
    headers[name] = value;
  }
  headers["x-forwarded-proto"] = isTlsHost(req.headers.host) ? "https" : "http";
  return headers;
}

const STARTING_PAGE =
  '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="3">' +
  "<title>MESA Paseo</title><body style=\"font:16px system-ui;margin:3rem\">" +
  "<p>Paseo is starting&hellip; this page reloads by itself.</p>";

function unavailable(req, res) {
  if (res.headersSent) {
    res.destroy();
    return;
  }
  const html = String(req.headers.accept || "").includes("text/html");
  const body = html ? STARTING_PAGE : "Paseo daemon is not answering yet\n";
  res.writeHead(503, {
    "content-type": html ? "text/html; charset=utf-8" : "text/plain; charset=utf-8",
    "content-length": Buffer.byteLength(body),
    "cache-control": "no-store",
    "retry-after": "3",
  });
  res.end(body);
}

const server = http.createServer((req, res) => {
  const verdict = refusal(req);
  if (verdict) {
    logRefusal(req, verdict);
    const body = `${verdict.status === 400 ? "Bad request" : "Forbidden"}\n`;
    res.writeHead(verdict.status, {
      "content-type": "text/plain; charset=utf-8",
      "content-length": Buffer.byteLength(body),
      "cache-control": "no-store",
    });
    res.end(body);
    req.resume();
    return;
  }

  const upstream = http.request({
    host: DAEMON_HOST,
    port: DAEMON_PORT,
    method: req.method,
    path: req.url,
    headers: upstreamHeaders(req),
    agent: false,
  });
  upstream.on("response", (answer) => {
    const headers = {};
    for (const [name, value] of Object.entries(answer.headers)) {
      if (!HOP_BY_HOP.has(name)) headers[name] = value;
    }
    // The UI is never meant to be framed by another origin (clickjacking).
    if (headers["x-frame-options"] === undefined) headers["x-frame-options"] = "SAMEORIGIN";
    res.writeHead(answer.statusCode || 502, answer.statusMessage, headers);
    res.flushHeaders();
    answer.pipe(res);
    answer.on("error", () => res.destroy());
  });
  upstream.on("error", () => unavailable(req, res));
  res.on("close", () => {
    if (!res.writableFinished) upstream.destroy();
  });
  req.on("error", () => upstream.destroy());
  req.pipe(upstream);
});

// WebSocket (and any other Upgrade): the request head is written out again
// with the same header rules, then bytes are piped both ways untouched.
server.on("upgrade", (req, socket, head) => {
  socket.on("error", () => {});
  const verdict = refusal(req, { upgrade: true });
  if (verdict) {
    logRefusal(req, verdict);
    socket.write(
      `HTTP/1.1 ${verdict.status} ${verdict.status === 400 ? "Bad Request" : "Forbidden"}\r\n` +
        "Connection: close\r\nContent-Length: 0\r\n\r\n",
    );
    socket.destroySoon();
    return;
  }
  const upstream = net.connect(DAEMON_PORT, DAEMON_HOST);
  upstream.on("connect", () => {
    let text = `${req.method} ${req.url} HTTP/1.1\r\n`;
    for (let i = 0; i < req.rawHeaders.length; i += 2) {
      const name = req.rawHeaders[i];
      const lower = name.toLowerCase();
      if (lower === "forwarded" || lower.startsWith("x-forwarded-")) continue;
      text += `${name}: ${req.rawHeaders[i + 1]}\r\n`;
    }
    text += `X-Forwarded-Proto: ${isTlsHost(req.headers.host) ? "https" : "http"}\r\n\r\n`;
    upstream.write(text);
    if (head && head.length) upstream.write(head);
    socket.setNoDelay(true);
    upstream.setNoDelay(true);
    socket.setKeepAlive(true, 30_000);
    socket.pipe(upstream);
    // Only a completed upgrade turns this into a raw tunnel. Any other answer
    // is passed on and the connection closed, so nothing a client sends after
    // a refused handshake reaches the daemon unchecked.
    upstream.once("data", (first) => {
      if (first.subarray(0, 12).toString("latin1") === "HTTP/1.1 101") {
        socket.write(first);
        upstream.pipe(socket);
        return;
      }
      socket.unpipe(upstream);
      socket.write(first);
      upstream.destroy();
    });
  });
  upstream.on("error", () => {
    if (!upstream.connecting && upstream.bytesWritten > 0) {
      socket.destroy();
      return;
    }
    socket.write("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
  });
  // destroySoon: flush what is queued for the client (a refusal, the tail of
  // a stream), then close. Client sockets here are half-open capable, so a
  // plain end() would wait for the client to close its side.
  upstream.on("close", () => socket.destroySoon());
  socket.on("close", () => upstream.destroy());
});

// Long-lived streams and uploads: no request deadline. vice-proxy keeps idle
// connections for 90 s, so keep ours open longer than that.
server.requestTimeout = 0;
server.timeout = 0;
server.keepAliveTimeout = 120_000;
server.headersTimeout = 125_000;

// ---- daemon supervisor -----------------------------------------------------
let child = null;
let stopping = false;
let restarts = 0;
let startedAt = 0;
let retryTimer = null;

// The supervisor's lock file names its PID. A lock whose PID is gone is left
// over from a crash; a live one that is not ours is a daemon the user started
// by hand (`paseo daemon start`), which we leave alone and wait for.
function foreignDaemonRunning() {
  const lockPath = join(PASEO_HOME, "paseo.pid");
  let pid;
  try {
    pid = JSON.parse(readFileSync(lockPath, "utf8")).pid;
  } catch {
    return false;
  }
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    rmSync(lockPath, { force: true });
    return false;
  }
}

function startDaemon() {
  retryTimer = null;
  if (stopping) return;
  if (foreignDaemonRunning()) {
    retryTimer = setTimeout(startDaemon, 5_000);
    return;
  }
  const entry = readFileSync("/etc/mesa/paseo/server-entry", "utf8").trim();
  startedAt = Date.now();
  child = spawn(process.execPath, [entry], {
    stdio: "inherit",
    env: {
      ...process.env,
      PASEO_LISTEN: `${DAEMON_HOST}:${DAEMON_PORT}`,
      PASEO_WEB_UI_ENABLED: "true",
    },
  });
  child.on("error", (error) => log(`cannot start the Paseo daemon: ${error.message}`));
  child.on("exit", (code, signal) => {
    child = null;
    if (stopping) {
      process.exit(code ?? 0);
      return;
    }
    if (Date.now() - startedAt > 60_000) restarts = 0;
    restarts += 1;
    const delay = restarts <= 5 ? 2_000 : 15_000;
    log(`Paseo daemon exited (${signal || code}); starting it again in ${delay / 1000} s (restart ${restarts})`);
    retryTimer = setTimeout(startDaemon, delay);
  });
}

function shutdown(signal) {
  if (stopping) return;
  stopping = true;
  log(`${signal}: stopping`);
  if (retryTimer) clearTimeout(retryTimer);
  server.close();
  server.closeAllConnections?.();
  if (!child) {
    process.exit(0);
    return;
  }
  child.kill("SIGTERM");
  // The supervisor gives its worker 10 s before it kills it.
  setTimeout(() => {
    if (child) child.kill("SIGKILL");
    process.exit(1);
  }, 20_000).unref();
}

const isMain = Boolean(process.argv[1]) && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isMain) {
  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("SIGINT", () => shutdown("SIGINT"));
  server.on("error", (error) => {
    log(`cannot listen on ${FRONT_HOST}:${FRONT_PORT}: ${error.message}`);
    process.exit(1);
  });
  server.listen(FRONT_PORT, FRONT_HOST, () => {
    log(
      `listening on ${FRONT_HOST}:${FRONT_PORT} -> ${DAEMON_HOST}:${DAEMON_PORT}` +
        (PUBLIC_HOST ? `; public host ${PUBLIC_HOST}` : ""),
    );
    if (START_DAEMON) startDaemon();
  });
}
