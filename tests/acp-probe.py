#!/usr/bin/env python3
"""acp-probe.py COMMAND... — start an ACP agent and open one session.

    docker exec -i -u 1000 NAME python3 - aiverde-exec goose acp < tests/acp-probe.py

Sends `initialize` and `session/new` over stdio, the first two calls Paseo
makes, and prints how long each took. Exit 0 when both were answered in time
(LIMIT seconds for the session, default 60), 1 otherwise. No model is called.
"""
import json
import os
import select
import subprocess
import sys
import time

limit = float(os.environ.get("LIMIT", "60"))
agent = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         cwd=os.path.expanduser("~/work"))


def call(ident, method, params, seconds):
    agent.stdin.write((json.dumps({"jsonrpc": "2.0", "id": ident, "method": method, "params": params}) + "\n").encode())
    agent.stdin.flush()
    start, buffer = time.time(), b""
    while time.time() - start < seconds:
        ready, _, _ = select.select([agent.stdout], [], [], 0.5)
        if not ready:
            continue
        chunk = os.read(agent.stdout.fileno(), 65536)
        if not chunk:
            return None, "the agent exited"
        buffer += chunk
        for line in buffer.split(b"\n"):
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if isinstance(message, dict) and message.get("id") == ident:
                if "result" in message:
                    return time.time() - start, ""
                return None, "error: " + json.dumps(message.get("error"))[:200]
    return None, "no answer in %d s" % seconds


status = 1
try:
    took, why = call(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {
        "fs": {"readTextFile": False, "writeTextFile": False}, "terminal": False}}, 30)
    if took is None:
        print("initialize: " + why)
    else:
        took2, why = call(2, "session/new", {"cwd": os.path.expanduser("~/work"), "mcpServers": []}, limit)
        if took2 is None:
            print("session/new: " + why)
        else:
            print("initialize %.1f s, session/new %.1f s" % (took, took2))
            status = 0
finally:
    agent.kill()
    if status:
        tail = agent.stderr.read().decode("utf-8", "replace").strip().splitlines()[-3:]
        for line in tail:
            print("  stderr: " + line[:200])
sys.exit(status)
