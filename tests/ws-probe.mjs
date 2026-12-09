// ws-probe.mjs — one WebSocket handshake against the app, with a chosen Host
// and Origin; prints the HTTP status the client gets. Runs inside the
// container with the image's own node (no `ws` module needed):
//
//   docker exec -i -e HOSTHDR=abc.cyverse.run -e ORIGIN=https://abc.cyverse.run \
//       NAME node --input-type=module - < tests/ws-probe.mjs
//
// 101 = upgrade accepted. The daemon accepts the upgrade before any
// application message, so a bare handshake is enough to test admission.
import http from "node:http";

const headers = {
  Host: process.env.HOSTHDR || "127.0.0.1:6767",
  Connection: "Upgrade",
  Upgrade: "websocket",
  "Sec-WebSocket-Version": "13",
  "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
};
if (process.env.ORIGIN) headers.Origin = process.env.ORIGIN;

const request = http.request({
  host: "127.0.0.1",
  port: Number(process.env.PORT || 6767),
  path: process.env.WSPATH || "/ws",
  headers,
});
const done = (text, code = 0) => {
  console.log(text);
  process.exit(code);
};
request.on("upgrade", (response, socket) => {
  socket.destroy();
  done(String(response.statusCode));
});
request.on("response", (response) => done(String(response.statusCode)));
request.on("error", (error) => done(`ERR ${error.message}`, 2));
setTimeout(() => done("ERR timeout", 2), 8000);
request.end();
