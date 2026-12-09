#!/usr/bin/env bash
# test-aiverde-live.sh — what the real AI VERDE gateway does with YOUR key.
#
# Run it yourself; it is the one test that needs a key, so nothing else runs it:
#
#     read -rs LLM_API_KEY && export LLM_API_KEY      # paste the key, Enter
#     tests/test-aiverde-live.sh [MODEL]
#
# It answers the questions the hermetic tests cannot: does the gateway's
# Anthropic Messages route work for a model (Claude Code needs it, with tool
# use and streaming), does its Responses route (Codex needs it), and which
# header carries the key. Each line is one request; nothing is written to disk
# and the key is never printed. Requests are tiny (a few tokens each).
#
# Read the result as:
#   chat completions ok           -> OpenCode and Goose work (the default path)
#   messages + tools + stream ok  -> advertise the "Claude Code (AI VERDE)" provider
#   responses + tools ok          -> advertise the "Codex (AI VERDE)" provider
# paseo-aiverde-sync runs the two plain probes itself and switches the
# providers on or off accordingly; this script shows the detail behind that.
set -uo pipefail
: "${LLM_API_KEY:?export LLM_API_KEY first (see the header of this script)}"
base="${LLM_URL:-https://llm-api.cyverse.ai}"; base="${base%/}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
auth=(-H "Authorization: Bearer $LLM_API_KEY")

# call NAME [curl args...] -> prints "NAME: HTTP <code> <short note>"
call() {
    local name=$1; shift
    local code
    code=$(curl -sS -m 90 -o "$tmp/body" -w '%{http_code}' "$@" 2>"$tmp/err") || code="000 $(head -c 120 "$tmp/err")"
    printf '  %-44s HTTP %s  %s\n' "$name" "$code" "$(python3 - "$tmp/body" <<'PY'
import json, sys
raw = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
try:
    d = json.loads(raw)
except ValueError:
    events = [l[7:] for l in raw.splitlines() if l.startswith("event: ")]
    data = sum(1 for l in raw.splitlines() if l.startswith("data: "))
    print(("stream: %d data lines; events: %s" % (data, ",".join(dict.fromkeys(events)))) if data else raw.strip()[:140].replace("\n", " "))
    sys.exit()
if isinstance(d, dict) and "error" in d:
    e = d["error"]; print("error: " + str(e.get("message", e) if isinstance(e, dict) else e)[:140].replace("\n", " "))
elif isinstance(d, dict) and d.get("object") == "list":
    print("%d models" % len(d.get("data", [])))
elif isinstance(d, dict) and d.get("type") == "message":
    print("stop_reason=%s blocks=%s" % (d.get("stop_reason"), [b.get("type") for b in d.get("content", [])]))
elif isinstance(d, dict) and "choices" in d:
    m = d["choices"][0].get("message", {}); print("finish=%s tool_calls=%d" % (d["choices"][0].get("finish_reason"), len(m.get("tool_calls") or [])))
elif isinstance(d, dict) and "output" in d:
    print("status=%s output=%s" % (d.get("status"), [o.get("type") for o in d.get("output", [])]))
else:
    print(str(d)[:140])
PY
)"
}

echo "AI VERDE at $base"
call "GET /v1/models" "${auth[@]}" "$base/v1/models"
curl -sS -m 60 "${auth[@]}" "$base/v1/models" > "$tmp/models" 2>/dev/null
model="${1:-$(python3 -c 'import json,sys
try: ids=[m["id"] for m in json.load(open(sys.argv[1])).get("data",[])]
except Exception: ids=[]
chat=[i for i in ids if not any(w in i.lower() for w in ("embed","whisper","tts","rerank"))]
print(next((i for i in chat if not i.startswith("anthropic/")), chat[0] if chat else ""))' "$tmp/models")}"
[ -n "$model" ] || { echo "no model to test (is the key valid?)"; exit 1; }
python3 -c 'import json,sys; print("  models: " + ", ".join(m["id"] for m in json.load(open(sys.argv[1])).get("data",[])))' "$tmp/models" 2>/dev/null
echo "testing with model: $model"
# body JSON -> the same JSON with "model" set to the model under test
body() { python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d["model"]=sys.argv[2]; print(json.dumps(d))' "$1" "$model"; }
ask='[{"role":"user","content":"Reply with: ok"}]'
ask_tool='[{"role":"user","content":"What time is it? Use the tool."}]'
tool_a='{"name":"get_time","description":"Current time","input_schema":{"type":"object","properties":{},"required":[]}}'
tool_o='{"type":"function","function":{"name":"get_time","description":"Current time","parameters":{"type":"object","properties":{}}}}'
tool_r='{"type":"function","name":"get_time","description":"Current time","parameters":{"type":"object","properties":{}}}'
ct=(-H 'Content-Type: application/json')
av=(-H 'anthropic-version: 2023-06-01')

echo "-- OpenAI chat completions (OpenCode, Goose)"
call "chat" "${auth[@]}" "${ct[@]}" -d "$(body "{\"max_tokens\":16,\"messages\":$ask}")" "$base/v1/chat/completions"
call "chat + tool" "${auth[@]}" "${ct[@]}" -d "$(body "{\"max_tokens\":64,\"tools\":[$tool_o],\"messages\":$ask_tool}")" "$base/v1/chat/completions"
call "chat, stream" "${auth[@]}" "${ct[@]}" -d "$(body "{\"max_tokens\":16,\"stream\":true,\"messages\":$ask}")" "$base/v1/chat/completions"

echo "-- Anthropic Messages (Claude Code)"
call "messages, Authorization: Bearer" "${auth[@]}" "${ct[@]}" "${av[@]}" -d "$(body "{\"max_tokens\":16,\"messages\":$ask}")" "$base/v1/messages"
call "messages, x-api-key" -H "x-api-key: $LLM_API_KEY" "${ct[@]}" "${av[@]}" -d "$(body "{\"max_tokens\":16,\"messages\":$ask}")" "$base/v1/messages"
call "messages + tool" "${auth[@]}" "${ct[@]}" "${av[@]}" -d "$(body "{\"max_tokens\":128,\"tools\":[$tool_a],\"messages\":$ask_tool}")" "$base/v1/messages"
call "messages + tool, stream" "${auth[@]}" "${ct[@]}" "${av[@]}" -d "$(body "{\"max_tokens\":128,\"stream\":true,\"tools\":[$tool_a],\"messages\":$ask_tool}")" "$base/v1/messages"
call "messages + system + adaptive thinking" "${auth[@]}" "${ct[@]}" "${av[@]}" -d "$(body "{\"max_tokens\":2048,\"system\":\"You are terse.\",\"thinking\":{\"type\":\"adaptive\"},\"messages\":$ask}")" "$base/v1/messages"
call "messages/count_tokens" "${auth[@]}" "${ct[@]}" "${av[@]}" -d "$(body "{\"messages\":$ask}")" "$base/v1/messages/count_tokens"

echo "-- OpenAI Responses (Codex)"
call "responses" "${auth[@]}" "${ct[@]}" -d "$(body '{"input":"Reply with: ok","max_output_tokens":16}')" "$base/v1/responses"
call "responses + tool" "${auth[@]}" "${ct[@]}" -d "$(body "{\"input\":\"What time is it? Use the tool.\",\"max_output_tokens\":128,\"tools\":[$tool_r]}")" "$base/v1/responses"
call "responses, stream" "${auth[@]}" "${ct[@]}" -d "$(body '{"input":"Reply with: ok","max_output_tokens":16,"stream":true}')" "$base/v1/responses"

cat <<'EOF'

Next, in a MESA Paseo session (after aiverde-setup), one real turn each:
  paseo run --provider opencode --model aiverde/<model> "Reply with the single word ok"
  paseo run --provider claude-aiverde --model <model> "Reply with the single word ok"     # default mode
  paseo run --provider codex-aiverde --model <model> "Reply with the single word ok"
and look at what each did:  paseo ls -a ; paseo logs <id>
EOF
