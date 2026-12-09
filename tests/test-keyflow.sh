#!/usr/bin/env bash
# test-keyflow.sh IMAGE — the AI VERDE key flow, end to end, without a real key.
#
# A mock gateway (tests/mock-aiverde.py) runs on loopback inside the test
# container. `aiverde-setup` is run against it the way a user would run it in
# a Paseo terminal, and the checks follow the key from there:
#
#   gate   the providers switch on and off with what the gateway supports,
#          the model list reaches Paseo, and the key is stored nowhere except
#          ~/.config/aiverde/env;
#   agents each AI VERDE provider is asked for one turn, and the mock's record
#          must show a request carrying the key (never the placeholder from
#          the Paseo config). KEYFLOW_AGENTS=report turns these into reports
#          instead of failures; KEYFLOW_AGENTS=skip skips them.
set -uo pipefail
img="${1:?usage: test-keyflow.sh IMAGE}"
agents="${KEYFLOW_AGENTS:-gate}"
here="$(cd "$(dirname "$0")" && pwd)"
name="paseo-keyflow-$$"; fail=0
ok()   { printf '  ok   %s\n' "$1"; }
bad()  { printf '  FAIL %s\n' "$1"; fail=1; }
note() { printf '  --   %s\n' "$1"; }
trap 'docker rm -f "$name" >/dev/null 2>&1' EXIT
inside() { docker exec -u 1000 "$name" "$@"; }
MOCK=http://127.0.0.1:18080
KEY=test-key-0001
KEY2=test-key-0002

docker run -d --name "$name" --user 1000 --pids-limit 4096 -e IPLANT_USER=keyflow -e REDIRECT_URL=https://abc.cyverse.run "$img" >/dev/null || { bad "container start"; exit 1; }
for _ in $(seq 1 60); do [ "$(inside curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:6767/api/health)" = 200 ] && break; sleep 2; done
docker cp "$here/mock-aiverde.py" "$name:/tmp/mock-aiverde.py" >/dev/null
docker exec -d -u 1000 "$name" python3 /tmp/mock-aiverde.py --port 18080 --log /tmp/mock.jsonl --key "$KEY" --key "$KEY2"
for _ in $(seq 1 20); do inside curl -fsS -m 2 "$MOCK/health/liveliness" >/dev/null 2>&1 && break; sleep 0.5; done
inside curl -fsS -m 2 "$MOCK/health/liveliness" >/dev/null 2>&1 || { bad "mock gateway did not start"; exit 1; }

# The two helpers below evaluate a Python expression. The expressions are the
# literals written in this file, run inside the throwaway test container; no
# input from outside the script reaches eval.
# mocklog FILTER -> number of recorded requests matching a python expression over `e`
mocklog() { inside python3 -c 'import json,sys
n=0
for line in open("/tmp/mock.jsonl"):
    e=json.loads(line)
    if eval(sys.argv[1]): n+=1
print(n)' "$1"; }
providers() { inside paseo provider ls --json 2>/dev/null; }
enabled() { providers | python3 -c 'import json,sys; want=sys.argv[1]; print(next((p["enabled"] for p in json.load(sys.stdin) if p["provider"]==want), "absent"))' "$1" 2>/dev/null; }
cfg() { inside python3 -c 'import json,os,sys
c=json.load(open(os.environ["PASEO_HOME"]+"/config.json"))
print(eval(sys.argv[1]))' "$1" 2>&1; }

echo "-- before a key"
[ "$(enabled opencode)" = Disabled ] || [ "$(inside sh -c 'command -v ollama')" != "" ] && ok "opencode is off (CPU) or serves only Ollama (GPU)" || bad "opencode before a key: $(enabled opencode)"
inside aiverde-setup wrong-key >/dev/null 2>&1 && bad "aiverde-setup accepted a wrong key" || ok "a wrong key is rejected by aiverde-setup"
inside test -e /home/jovyan/.config/aiverde/env && bad "a rejected key was saved" || ok "…and nothing was saved"
[ "$(enabled goose)" = Disabled ] && ok "…and no provider was switched on" || bad "goose enabled after a rejected key"

echo "-- aiverde-setup, gateway without Messages/Responses routes"
out=$(inside env LLM_URL="$MOCK" aiverde-setup "$KEY" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "aiverde-setup exits 0" || { bad "aiverde-setup exit $rc"; printf '%s\n' "$out" | tail -15; }
printf '%s\n' "$out" | sed -n '/MESA Paseo:/,$p' | sed 's/^/       /'
printf '%s' "$out" | grep -q "$KEY" && bad "the key is printed by aiverde-setup or the sync" || ok "the key is not echoed"
[ "$(mocklog 'e["path"]=="/v1/models" and e["auth"]=="ok:0"')" -ge 2 ] && ok "mock saw the key on GET /v1/models (setup, then sync)" || bad "GET /v1/models with the key"
[ "$(inside stat -c %a /home/jovyan/.config/aiverde/env)" = 600 ] && ok "~/.config/aiverde/env is mode 600" || bad "env file mode"
[ "$(enabled opencode)" = Enabled ] && [ "$(enabled goose)" = Enabled ] && ok "opencode and goose are enabled" || bad "opencode/goose: $(enabled opencode)/$(enabled goose)"
[ "$(enabled claude-aiverde)" = Disabled ] && [ "$(enabled codex-aiverde)" = Disabled ] && ok "claude-aiverde and codex-aiverde stay off (their routes answer 404)" \
    || bad "claude-aiverde/codex-aiverde: $(enabled claude-aiverde)/$(enabled codex-aiverde)"
printf '%s' "$out" | grep -q 'Messages route' && printf '%s' "$out" | grep -q 'Responses route' && ok "the summary says why they are off" || bad "no reason in the summary"
models=$(inside timeout 180 paseo provider models opencode --json 2>&1)
printf '%s' "$models" | grep -q 'aiverde/mock-model' && printf '%s' "$models" | grep -q 'aiverde/mock/second' && ok "Paseo lists aiverde/mock-model and aiverde/mock/second for OpenCode" \
    || bad "OpenCode models in Paseo: $(printf '%s' "$models" | tr -d '\n' | head -c 300)"
printf '%s' "$models" | grep -q 'embedding' && bad "the embedding model is offered as a chat model" || ok "the embedding model is not offered"
n=$(printf '%s' "$models" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len([m for m in d if not str(m.get("id","")).startswith(("aiverde/","ollama/"))]))' 2>/dev/null)
note "OpenCode models that are neither aiverde/ nor ollama/: ${n:-?}"

echo "-- where the key is"
for f in '$PASEO_HOME/config.json' '$HOME/.config/opencode/opencode.json' '$HOME/.codex/config.toml' '$HOME/.claude.json' '$HOME/.config/goose/config.yaml' '$PASEO_HOME/daemon.log'; do
    inside sh -c "grep -q '$KEY' $f 2>/dev/null" && bad "the key is in $f" || ok "not in $f"
done
[ "$(cfg 'c["agents"]["providers"]["codex-aiverde"]["env"]["OPENAI_API_KEY"]')" = set-by-aiverde-exec ] && ok "the Paseo config holds only the placeholder for Codex" || bad "codex-aiverde OPENAI_API_KEY in config"

echo "-- gateway with Messages and Responses routes"
inside curl -fsS -m 5 -X POST -H 'Content-Type: application/json' -d '{"messages":200,"responses":200}' "$MOCK/__mock/mode" >/dev/null
out=$(inside paseo-aiverde-sync 2>&1); rc=$?
[ "$rc" = 0 ] && ok "paseo-aiverde-sync exits 0" || { bad "paseo-aiverde-sync exit $rc"; printf '%s\n' "$out" | tail -15; }
[ "$(enabled claude-aiverde)" = Enabled ] && [ "$(enabled codex-aiverde)" = Enabled ] && ok "claude-aiverde and codex-aiverde are enabled" \
    || bad "claude-aiverde/codex-aiverde: $(enabled claude-aiverde)/$(enabled codex-aiverde)"
[ "$(mocklog 'e["path"]=="/v1/messages" and e["auth"]=="ok:0" and e["status"]==200')" -ge 1 ] && [ "$(mocklog 'e["path"]=="/v1/responses" and e["auth"]=="ok:0" and e["status"]==200')" -ge 1 ] \
    && ok "both routes were probed with the key" || bad "route probes"
[ "$(cfg 'c["agents"]["providers"]["claude-aiverde"]["env"]["ANTHROPIC_BASE_URL"]')" = "$MOCK" ] && [ "$(cfg 'c["agents"]["providers"]["codex-aiverde"]["env"]["OPENAI_BASE_URL"]')" = "$MOCK/v1" ] \
    && ok "provider base URLs follow LLM_URL" || bad "provider base URLs"
[ "$(cfg '[m["id"] for m in c["agents"]["providers"]["claude-aiverde"]["models"]]')" = "['mock-model', 'mock/second']" ] \
    && [ "$(cfg 'all(m["thinkingOptions"]==[] for m in c["agents"]["providers"]["claude-aiverde"]["models"])')" = True ] \
    && ok "claude-aiverde models: the chat models, each with no thinking options" || bad "claude-aiverde models: $(cfg 'c["agents"]["providers"]["claude-aiverde"]["models"]')"
[ "$(cfg 'c["agents"]["metadataGeneration"]["providers"][-1]')" = "{'provider': 'opencode', 'model': 'aiverde/mock-model'}" ] && ok "title/branch generation uses the AI VERDE default model" || bad "metadataGeneration: $(cfg 'c["agents"]["metadataGeneration"]')"
[ "$(cfg 'sorted(p["id"] for p in c["daemon"].get("agentProfiles",[]) if p["id"].startswith("mesa-aiverde-"))')" = "['mesa-aiverde-claude', 'mesa-aiverde-codex', 'mesa-aiverde-opencode']" ] && ok "AI VERDE agent profiles added" || bad "profiles: $(cfg 'c["daemon"].get("agentProfiles")')"
[ "$(cfg 'c["daemon"]["relay"]["enabled"], c["daemon"]["listen"]')" = "(False, '127.0.0.1:6768')" ] && ok "relay and listen settings untouched" || bad "sync changed daemon settings"
before=$(cfg 'json.dumps(c, sort_keys=True)'); inside paseo-aiverde-sync >/dev/null 2>&1; after=$(cfg 'json.dumps(c, sort_keys=True)')
[ "$before" = "$after" ] && ok "running the sync again changes nothing" || bad "the sync is not idempotent"
inside sh -c "grep -q '$KEY' \$PASEO_HOME/config.json" && bad "the key is in the Paseo config after the second sync" || ok "the key is still not in the Paseo config"

echo "-- Goose can open a session"
# Goose opens its extensions when a session starts; one that waits for a
# browser sign-in would hang it for good (Paseo allows 120 s).
r=$(docker exec -i -u 1000 -e LIMIT=60 "$name" python3 - aiverde-exec goose acp < "$here/acp-probe.py" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "goose acp: $r" || bad "goose acp: $(printf '%s' "$r" | tr '\n' ' ' | cut -c1-300)"

if [ "$agents" != skip ]; then
    echo "-- one turn per provider (the key must reach the gateway through aiverde-exec)"
    verdict() { if [ "$agents" = gate ]; then bad "$1"; else note "NOT PROVEN: $1"; fi; }
    turn() {  # provider model route
        local provider=$1 model=$2 route=$3 mark n leak
        mark=$(inside sh -c 'wc -l < /tmp/mock.jsonl')
        inside timeout 240 paseo run --provider "$provider" --model "$model" --cwd /home/jovyan/work --wait-timeout 150s \
            "Reply with the single word ok. Do not use any tools." >"/tmp/keyflow-$$-$provider.out" 2>&1
        n=$(inside python3 -c 'import json,sys
rows=[json.loads(l) for l in open("/tmp/mock.jsonl")][int(sys.argv[1]):]
print(len([e for e in rows if e["path"]==sys.argv[2] and e["auth"].startswith("ok") and e["status"]==200]))' "$mark" "$route")
        leak=$(inside python3 -c 'import json,sys
rows=[json.loads(l) for l in open("/tmp/mock.jsonl")][int(sys.argv[1]):]
print(len([e for e in rows if e["placeholder"] or e["auth"]=="wrong"]))' "$mark")
        if [ "${n:-0}" -ge 1 ] && [ "${leak:-1}" = 0 ]; then
            ok "$provider: $n request(s) on $route with the key"
        else
            verdict "$provider: $n keyed request(s) on $route, $leak with a wrong key or the placeholder"
            tail -5 "/tmp/keyflow-$$-$provider.out" | cut -c1-240 | sed 's/^/       /'
        fi
        rm -f "/tmp/keyflow-$$-$provider.out"
    }
    turn opencode aiverde/mock-model /v1/chat/completions
    turn goose mock-model /v1/chat/completions
    turn claude-aiverde mock-model /v1/messages
    turn codex-aiverde mock-model /v1/responses

    echo "-- a new key reaches OpenCode without restarting the daemon"
    inside env LLM_URL="$MOCK" aiverde-setup "$KEY2" >/dev/null 2>&1
    mark=$(inside sh -c 'wc -l < /tmp/mock.jsonl')
    inside timeout 240 paseo run --provider opencode --model aiverde/mock-model --cwd /home/jovyan/work --wait-timeout 150s "Reply with the single word ok. Do not use any tools." >/dev/null 2>&1
    n=$(inside python3 -c 'import json,sys
rows=[json.loads(l) for l in open("/tmp/mock.jsonl")][int(sys.argv[1]):]
print(len([e for e in rows if e["path"]=="/v1/chat/completions" and e["auth"]=="ok:1"]), len([e for e in rows if e["path"]=="/v1/chat/completions" and e["auth"]=="ok:0"]))' "$mark")
    case "$n" in
        "0 "*) verdict "OpenCode did not use the new key ($n = new, old)" ;;
        *" 0") ok "OpenCode requests carry the new key, none the old one (new server generation)" ;;
        *)     verdict "OpenCode still sent the old key ($n = new, old)" ;;
    esac
fi

echo "-- state of the daemon"
docker logs "$name" 2>&1 | grep -q 'Paseo daemon exited' && bad "the daemon exited during the test" || ok "the daemon never exited"
n=$(docker logs "$name" 2>&1 | grep -c 'Unhandled promise rejection' || true)
[ "$n" = 0 ] && ok "no unhandled promise rejection in the daemon log" || bad "$n unhandled promise rejection(s)"
cg=$(inside sh -c 'for f in /sys/fs/cgroup/pids.current /sys/fs/cgroup/pids/pids.current; do [ -r "$f" ] && { echo "current=$(cat "$f") peak=$(cat "${f%current}peak" 2>/dev/null || echo n/a)"; break; }; done')
note "tasks in the container after the agent turns: ${cg:-unknown} (pids limit 4096)"

[ "$fail" = 0 ] && echo "PASS key flow $img" || { echo "FAIL key flow $img"; exit 1; }
