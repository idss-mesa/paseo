#!/usr/bin/env python3
"""mock-aiverde.py — a stand-in for the AI VERDE gateway (LiteLLM), for tests.

    python3 mock-aiverde.py --port 18080 --log /tmp/mock.jsonl --key test-key [--key other-key]

Runs inside the test container on loopback. It answers just enough of the
OpenAI chat-completions, Anthropic Messages and OpenAI Responses routes for an
agent CLI to finish a one-word turn, and it records every request it receives:
which route, which model, and whether the request carried one of the accepted
keys (and which one). The tests assert on that record, not on agent output.

Routes
  GET  /v1/models              401 without an accepted key
  POST /v1/chat/completions    JSON, or SSE when "stream" is true
  POST /v1/messages            Anthropic Messages (JSON or SSE); 404 when switched off
  POST /v1/responses           OpenAI Responses (JSON or SSE); 404 when switched off
  POST /__mock/mode            {"messages": 200|404, "responses": 200|404}

The record holds no key material: only "ok:<index of the key>", "wrong" or
"none", and whether the value was the literal placeholder from the Paseo config.
Python standard library only.
"""
import argparse
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PLACEHOLDER = "set-by-aiverde-exec"
MODELS = ["mock-model", "mock/second", "text-embedding-mock"]
state = {"messages": 404, "responses": 404}
lock = threading.Lock()
args = None


def record(entry):
    entry["t"] = round(time.time(), 3)
    with lock, open(args.log, "a") as handle:
        handle.write(json.dumps(entry) + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def credential(self):
        """-> (verdict, scheme). verdict: ok:<n> | wrong | none"""
        bearer = self.headers.get("Authorization", "")
        api_key = self.headers.get("x-api-key", "")
        scheme, value = ("bearer", bearer[7:].strip()) if bearer.lower().startswith("bearer ") else ("x-api-key", api_key.strip())
        if not value:
            return "none", "", False
        placeholder = value == PLACEHOLDER
        if value in args.key:
            return "ok:%d" % args.key.index(value), scheme, placeholder
        return "wrong", scheme, placeholder

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            return json.loads(raw) if raw else {}
        except ValueError:
            return {}

    def send_json(self, status, value):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_sse(self, events):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        for name, data in events:
            text = ("event: %s\n" % name if name else "") + "data: %s\n\n" % (data if isinstance(data, str) else json.dumps(data))
            self.wfile.write(text.encode())
            self.wfile.flush()
        self.close_connection = True

    def note(self, body, verdict, scheme, placeholder, status):
        record({"method": self.command, "path": self.path.split("?")[0], "auth": verdict, "scheme": scheme,
                "placeholder": placeholder, "model": body.get("model"), "stream": bool(body.get("stream")),
                "tools": len(body.get("tools") or []), "status": status})

    def do_GET(self):
        verdict, scheme, placeholder = self.credential()
        path = self.path.split("?")[0]
        if path == "/v1/models":
            status = 200 if verdict.startswith("ok") else 401
            self.note({}, verdict, scheme, placeholder, status)
            if status == 200:
                self.send_json(200, {"object": "list", "data": [{"id": m, "object": "model", "owned_by": "mock"} for m in MODELS]})
            else:
                self.send_json(401, {"error": {"message": "Authentication Error", "type": "auth_error", "code": "401"}})
            return
        if path == "/health/liveliness":
            self.send_json(200, "I'm alive!")
            return
        self.note({}, verdict, scheme, placeholder, 404)
        self.send_json(404, {"error": {"message": "not found"}})

    def do_POST(self):
        body = self.body()
        path = self.path.split("?")[0]
        if path == "/__mock/mode":
            for key in ("messages", "responses"):
                if key in body:
                    state[key] = int(body[key])
            self.send_json(200, state)
            return
        verdict, scheme, placeholder = self.credential()
        model = body.get("model") or "mock-model"
        stream = bool(body.get("stream"))

        def refuse(status, message):
            self.note(body, verdict, scheme, placeholder, status)
            self.send_json(status, {"error": {"message": message, "type": "invalid_request_error", "code": str(status)}})

        if path in ("/v1/messages", "/v1/messages/count_tokens") and state["messages"] != 200:
            return refuse(404, "Not Found")
        if path == "/v1/responses" and state["responses"] != 200:
            return refuse(404, "Not Found")
        if path not in ("/v1/chat/completions", "/v1/messages", "/v1/messages/count_tokens", "/v1/responses"):
            return refuse(404, "Not Found")
        if not verdict.startswith("ok"):
            return refuse(401, "Authentication Error")
        self.note(body, verdict, scheme, placeholder, 200)

        if path == "/v1/messages/count_tokens":
            return self.send_json(200, {"input_tokens": 3})

        if path == "/v1/chat/completions":
            if not stream:
                return self.send_json(200, {
                    "id": "c1", "object": "chat.completion", "created": 0, "model": model,
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": "ok"}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}})
            chunk = {"id": "c1", "object": "chat.completion.chunk", "created": 0, "model": model}
            return self.send_sse([
                ("", dict(chunk, choices=[{"index": 0, "delta": {"role": "assistant", "content": "ok"}, "finish_reason": None}])),
                ("", dict(chunk, choices=[{"index": 0, "delta": {}, "finish_reason": "stop"}],
                          usage={"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2})),
                ("", "[DONE]"),
            ])

        if path == "/v1/messages":
            message = {"id": "msg_mock", "type": "message", "role": "assistant", "model": model,
                       "content": [{"type": "text", "text": "ok"}], "stop_reason": "end_turn", "stop_sequence": None,
                       "usage": {"input_tokens": 1, "output_tokens": 1}}
            if not stream:
                return self.send_json(200, message)
            return self.send_sse([
                ("message_start", {"type": "message_start", "message": dict(message, content=[], stop_reason=None)}),
                ("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "ok"}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
                ("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None},
                                   "usage": {"output_tokens": 1}}),
                ("message_stop", {"type": "message_stop"}),
            ])

        # /v1/responses
        item = {"id": "msg_mock", "type": "message", "role": "assistant", "status": "completed",
                "content": [{"type": "output_text", "text": "ok", "annotations": []}]}
        response = {"id": "resp_mock", "object": "response", "created_at": 0, "status": "completed", "model": model,
                    "output": [item], "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}}
        if not stream:
            return self.send_json(200, response)
        return self.send_sse([
            ("response.created", {"type": "response.created", "response": dict(response, status="in_progress", output=[])}),
            ("response.output_item.added", {"type": "response.output_item.added", "output_index": 0,
                                            "item": dict(item, status="in_progress", content=[])}),
            ("response.content_part.added", {"type": "response.content_part.added", "item_id": "msg_mock", "output_index": 0,
                                             "content_index": 0, "part": {"type": "output_text", "text": "", "annotations": []}}),
            ("response.output_text.delta", {"type": "response.output_text.delta", "item_id": "msg_mock", "output_index": 0,
                                            "content_index": 0, "delta": "ok"}),
            ("response.output_text.done", {"type": "response.output_text.done", "item_id": "msg_mock", "output_index": 0,
                                           "content_index": 0, "text": "ok"}),
            ("response.output_item.done", {"type": "response.output_item.done", "output_index": 0, "item": item}),
            ("response.completed", {"type": "response.completed", "response": response}),
        ])


def main():
    global args
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=18080)
    parser.add_argument("--log", default="/tmp/mock-aiverde.jsonl")
    parser.add_argument("--key", action="append", default=[], help="accepted key (repeatable)")
    args = parser.parse_args()
    if not args.key:
        args.key = ["test-key"]
    open(args.log, "a").close()
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
