#!/usr/bin/env bash
# test-paseo.sh IMAGE [gpu] — the image, statically and then started the way
# VICE starts it (UID 1000, IPLANT_USER and REDIRECT_URL set, one port).
#
# No registry, no credentials, no AI VERDE key. The second argument `gpu`
# adds the GPU checks; they are skipped when this host has no NVIDIA GPU
# (GPU=<index> picks the device, default 0).
#
# Requests go to the port Docker publishes on loopback, i.e. through the
# front proxy, as vice-proxy would send them. "inside" checks use docker exec.
set -uo pipefail
img="${1:?usage: test-paseo.sh IMAGE [gpu]}"
mode="${2:-}"
here="$(cd "$(dirname "$0")" && pwd)"
name="paseo-test-$$"; offline="paseo-test-offline-$$"; fail=0
ok()   { printf '  ok   %s\n' "$1"; }
bad()  { printf '  FAIL %s\n' "$1"; fail=1; }
note() { printf '  --   %s\n' "$1"; }
cleanup() { docker rm -f "$name" "$offline" >/dev/null 2>&1; }
trap cleanup EXIT
inside() { docker exec -u 1000 "$name" "$@"; }

gpu_args=()
if [ "$mode" = gpu ]; then
    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
        gpu_args=(--gpus "device=${GPU:-0}")
    else
        note "no NVIDIA GPU on this host: GPU checks skipped"; mode=gpu-nogpu
    fi
fi

echo "-- static (no network, UID 1000, entrypoint bypassed)"
docker run --rm -i --network none --user 1000 --entrypoint bash "$img" -s < "$here/static-checks.sh" || fail=1

echo "-- start as VICE does"
# A second copy with no network at all runs alongside: nothing at start-up may
# need the internet (relay and speech-model downloads are off).
docker run -d --name "$offline" --network none --user 1000 -e IPLANT_USER=paseotest "$img" >/dev/null || bad "offline container start"
docker run -d --name "$name" --user 1000 --pids-limit 4096 "${gpu_args[@]}" \
    -e IPLANT_USER=paseotest -e IPLANT_EXECUTION_ID=00000000-test \
    -e REDIRECT_URL=https://abc.cyverse.run -p 127.0.0.1::6767 "$img" >/dev/null || { bad "container start"; exit 1; }
started=$(date +%s)
port=$(docker port "$name" 6767/tcp | head -1 | sed 's/.*://')
url="http://127.0.0.1:$port"
code() { curl -s -o /dev/null -m 10 -w '%{http_code}' "$@"; }
wait_health() {
    local i
    for i in $(seq 1 "${1:-60}"); do
        [ "$(code "$url/api/health")" = 200 ] && return 0
        docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null | grep -q true || return 1
        sleep 2
    done
    return 1
}
if wait_health 90; then ok "daemon answers /api/health after $(( $(date +%s) - started )) s"; else
    bad "daemon did not answer"; docker logs "$name" 2>&1 | grep -v '^MESA_METRICS ' | tail -30; exit 1
fi

echo "-- what VICE and the browser need"
[ "$(code "$url/")" = 200 ] && ok "GET / is 200 (VICE readiness)" || bad "GET / is $(code "$url/")"
page=$(curl -s -m 10 -H 'Host: abc.cyverse.run' "$url/")
printf '%s' "$page" | grep -q '"useTls":true' && printf '%s' "$page" | grep -q '"listen":"abc.cyverse.run:443"' \
    && ok "web UI is told to connect to wss://abc.cyverse.run:443" \
    || bad "web UI connection hint: $(printf '%s' "$page" | grep -o '__PASEO_INITIAL_DAEMON_CONNECTION__[^<]*' | head -1)"
page=$(curl -s -m 10 "$url/")
printf '%s' "$page" | grep -q '"useTls":false' && ok "plain ws:// for a loopback host (local docker run)" || bad "loopback connection hint"
[ "$(code -H 'Host: evil.example' "$url/")" = 403 ] && ok "unknown Host is refused (403)" || bad "unknown Host: $(code -H 'Host: evil.example' "$url/")"
[ "$(code -H 'Host: xyz.cyverse.run' "$url/")" = 200 ] && ok "any *.cyverse.run Host is served" || bad "*.cyverse.run Host"

echo "-- the agent control endpoint is not reachable through the app port"
rpc='{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
mcp() { code -X POST -H 'Host: abc.cyverse.run' -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' "$@" -d "$rpc"; }
[ "$(mcp -H 'Origin: https://other.cyverse.run' "$url/mcp/agents")" = 403 ] && ok "POST /mcp/agents from a sibling analysis origin: 403" || bad "sibling origin reached /mcp/agents"
[ "$(mcp "$url/mcp/agents")" = 403 ] && ok "POST /mcp/agents with no Origin: 403" || bad "/mcp/agents open without Origin"
[ "$(mcp -H 'Origin: https://abc.cyverse.run' "$url/mcp/agents")" = 403 ] && ok "POST /mcp/agents even same-origin: 403" || bad "/mcp/agents open same-origin"
for p in /MCP/agents /mcp/agents/ //mcp/agents /%6dcp/agents '/x/..%2fmcp/agents' /api/terminal-activity; do
    c=$(mcp --path-as-is "$url$p")
    [ "$c" = 403 ] && ok "POST $p: 403" || bad "POST $p: $c"
done
c=$(inside curl -s -o /dev/null -m 10 -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$rpc" http://127.0.0.1:6768/mcp/agents)
case "$c" in 403|404|000) bad "agents inside the container cannot reach the daemon's /mcp/agents ($c)" ;; *) ok "inside the container the daemon's own /mcp/agents answers ($c): agents keep their Paseo tools" ;; esac
c=$(docker run --rm --network "container:$name" --entrypoint curl "$img" -s -o /dev/null -m 5 -w '%{http_code}' "http://$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name"):6768/api/health" 2>/dev/null)
[ "$c" = 000 ] && ok "the daemon itself listens on loopback only (pod IP :6768 refused)" || bad "daemon reachable on the container IP: $c"

echo "-- cross-origin requests"
[ "$(code -H 'Host: abc.cyverse.run' "$url/api/status")" = 200 ] && ok "GET /api/status: 200" || bad "GET /api/status"
[ "$(code -H 'Host: abc.cyverse.run' -H 'Origin: https://other.cyverse.run' "$url/api/status")" = 403 ] && ok "GET /api/status from a sibling origin: 403" || bad "sibling origin read /api/status"
[ "$(code -H 'Host: abc.cyverse.run' -H 'Sec-Fetch-Site: same-site' -H 'Sec-Fetch-Mode: no-cors' -H 'Sec-Fetch-Dest: empty' "$url/api/status")" = 403 ] && ok "same-site no-cors fetch (no Origin header): 403" || bad "same-site fetch allowed"
[ "$(code -H 'Host: abc.cyverse.run' -H 'Sec-Fetch-Site: cross-site' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: document' "$url/")" = 200 ] && ok "arriving from the DE (cross-site top-level navigation): 200" || bad "navigation from the DE refused"
ws() { docker exec -i -u 1000 -e HOSTHDR="$1" -e ORIGIN="$2" "$name" node --input-type=module - < "$here/ws-probe.mjs"; }
r=$(ws abc.cyverse.run https://abc.cyverse.run);   [ "$r" = 101 ] && ok "WebSocket, same origin: 101" || bad "WebSocket same origin: $r"
r=$(ws abc.cyverse.run https://other.cyverse.run); [ "$r" = 403 ] && ok "WebSocket, sibling analysis origin: 403" || bad "WebSocket sibling origin: $r"
r=$(ws abc.cyverse.run https://evil.example);      [ "$r" = 403 ] && ok "WebSocket, foreign origin: 403" || bad "WebSocket foreign origin: $r"
r=$(ws evil.example https://evil.example);         [ "$r" = 403 ] && ok "WebSocket, unknown Host: 403" || bad "WebSocket unknown Host: $r"

# Paseo's own client, pointed at the app port instead of the daemon: a whole
# session (hello, requests, a terminal) through the front proxy.
via_front() { docker exec -u 1000 -e PASEO_HOST=127.0.0.1:6767 "$name" env -u PASEO_HOME paseo "$@"; }
via_front daemon status 2>/dev/null | grep -q 'connectedDaemon: reachable' && ok "a full client session works through the app port (paseo daemon status)" || bad "client session through the app port"
vt=$(via_front terminal create --cwd /home/jovyan/work --name via-front -q 2>/dev/null | tail -1)
via_front terminal send-keys "$vt" 'echo via-front-$((6*7))' Enter >/dev/null 2>&1; sleep 2
via_front terminal capture "$vt" -S 2>/dev/null | grep -q 'via-front-42' && ok "…including a terminal: keystrokes in, output back" || bad "terminal through the app port"
via_front terminal kill "$vt" >/dev/null 2>&1

echo "-- defaults"
r=$(inside paseo daemon config get daemon.relay.enabled --json 2>/dev/null | tr -d ' \n')
printf '%s' "$r" | grep -q '"value":false' && ok "relay is off" || bad "relay setting: $r"
inside paseo daemon status --json 2>/dev/null | tr -d ' \n' | grep -q '"relay":{"enabled":false' && ok "the running daemon reports relay disabled" || bad "daemon status relay"
[ -z "$(inside sh -c 'find "$PASEO_HOME" \( -iname "*parakeet*" -o -iname "*sherpa*" -o -iname "*.onnx" \) -print -quit')" ] && ok "no speech model was downloaded" || bad "speech model files in ~/.paseo"
inside sh -c 'test "$(stat -c %a "$PASEO_HOME/config.json")" = 600 && test "$(stat -c %a "$PASEO_HOME")" = 700' && ok "~/.paseo is 700, config.json 600" || bad "~/.paseo permissions"
inside sh -c 'grep -q "\"irods_user_name\": \"paseotest\"" ~/.irods/irods_environment.json' && ok "iRODS environment written for IPLANT_USER" || bad "irods_environment.json"
providers=$(inside paseo provider ls --json 2>/dev/null)
enabled() { printf '%s' "$providers" | python3 -c 'import json,sys; want=sys.argv[1]; print(next((p["enabled"] for p in json.load(sys.stdin) if p["provider"]==want), "absent"))' "$1" 2>/dev/null; }
[ "$(enabled claude)" = Enabled ] && [ "$(enabled codex)" = Enabled ] && ok "plain claude and codex providers enabled (own login)" || bad "claude/codex providers: $(enabled claude)/$(enabled codex)"
[ "$(enabled copilot)" = Enabled ] && [ "$(enabled pi)" = Enabled ] && [ "$(enabled omp)" = Enabled ] && [ "$(enabled muse)" = Enabled ] \
    && ok "Copilot, Pi, Oh My Pi and Muse Code providers enabled (own sign-in)" || bad "copilot/pi/omp/muse providers: $(enabled copilot)/$(enabled pi)/$(enabled omp)/$(enabled muse)"
status_of() { printf '%s' "$providers" | python3 -c 'import json,sys; want=sys.argv[1]; print(next((p["status"] for p in json.load(sys.stdin) if p["provider"]==want), "absent"))' "$1" 2>/dev/null; }
note "provider status with no sign-in: copilot=$(status_of copilot) pi=$(status_of pi) omp=$(status_of omp) muse=$(status_of muse)"
[ "$(enabled claude-aiverde)" = Disabled ] && [ "$(enabled codex-aiverde)" = Disabled ] && [ "$(enabled goose)" = Disabled ] \
    && ok "AI VERDE providers are off until aiverde-setup has run" || bad "AI VERDE providers before a key: $(enabled claude-aiverde)/$(enabled codex-aiverde)/$(enabled goose)"
case "$mode" in
    gpu*) [ "$(enabled opencode)" = Enabled ] && [ "$(enabled claude-ollama)" = Enabled ] && ok "GPU seed: opencode and claude-ollama enabled" || bad "GPU providers: $(enabled opencode)/$(enabled claude-ollama)" ;;
    *)    [ "$(enabled opencode)" = Disabled ] && ok "CPU seed: opencode off until a key exists" || bad "opencode before a key: $(enabled opencode)" ;;
esac

echo "-- terminal"
tid=$(inside paseo terminal create --cwd /home/jovyan/work --name mesa-test -q 2>/dev/null | tail -1)
if [ -n "$tid" ]; then
    inside paseo terminal send-keys "$tid" 'echo mesa-$((40+2))-$CONDA_DEFAULT_ENV-$(command -v claude)' Enter >/dev/null 2>&1
    sleep 3
    cap=$(inside paseo terminal capture "$tid" -S 2>/dev/null)
    printf '%s' "$cap" | grep -q 'mesa-42-base-/opt/paseo/bin/claude' && ok "a Paseo terminal runs commands (conda base, Paseo's claude first on PATH)" \
        || bad "terminal output: $(printf '%s' "$cap" | grep 'mesa-42' | tail -1)"
    printf '%s' "$cap" | grep -q 'PASEO' && ok "the MESA landing screen with the Paseo panel is shown" || bad "motd panel missing in the terminal"
    inside paseo terminal kill "$tid" >/dev/null 2>&1
else
    bad "paseo terminal create"
fi

if [ "$mode" = gpu ]; then
    echo "-- GPU"
    inside nvidia-smi -L >/dev/null 2>&1 && ok "GPU visible: $(inside nvidia-smi --query-gpu=name --format=csv,noheader | head -1)" || bad "nvidia-smi in the container"
    for _ in $(seq 1 20); do inside curl -fsS -m 2 http://127.0.0.1:11434/api/version >/dev/null 2>&1 && break; sleep 2; done
    inside curl -fsS -m 2 http://127.0.0.1:11434/api/version >/dev/null 2>&1 && ok "Ollama answers on 127.0.0.1:11434 (started by the GPU entrypoint)" || bad "Ollama is not answering"
    models=$(inside timeout 120 paseo provider models opencode --json 2>/dev/null)
    printf '%s' "$models" | grep -q 'ollama/' && ok "OpenCode lists ollama/... models before any AI VERDE key" || bad "no ollama/ models from OpenCode: $(printf '%s' "$models" | head -c 200)"
fi

echo "-- the daemon comes back after 'paseo daemon stop'"
pid1=$(inside sh -c 'python3 -c "import json,os;print(json.load(open(os.environ[\"PASEO_HOME\"]+\"/paseo.pid\"))[\"pid\"])"' 2>/dev/null)
inside paseo daemon stop >/dev/null 2>&1
sleep 1
for _ in $(seq 1 30); do [ "$(code "$url/api/health")" = 200 ] || break; sleep 0.5; done
c=$(code -H 'Accept: text/html' "$url/"); note "while the daemon is down, GET / answers $c"
if wait_health 45; then
    pid2=$(inside sh -c 'python3 -c "import json,os;print(json.load(open(os.environ[\"PASEO_HOME\"]+\"/paseo.pid\"))[\"pid\"])"' 2>/dev/null)
    [ -n "$pid1" ] && [ -n "$pid2" ] && [ "$pid1" != "$pid2" ] && ok "restarted by the front proxy (supervisor $pid1 -> $pid2), container still running" || bad "daemon PID did not change ($pid1 -> $pid2)"
else
    bad "daemon did not come back after 'paseo daemon stop'"
fi
inside paseo daemon restart >/dev/null 2>&1; wait_health 45 && ok "'paseo daemon restart' works" || bad "'paseo daemon restart'"

echo "-- processes"
inside sh -c '[ "$(cat /proc/1/comm)" = tini ]' && ok "PID 1 is tini" || bad "PID 1 is $(inside cat /proc/1/comm)"
others=$(inside sh -c 'for p in /proc/[0-9]*; do awk "/^Uid:/ && \$2!=1000 {print \"$p\"}" "$p/status" 2>/dev/null; done' | wc -l)
[ "$others" = 0 ] && ok "every process runs as UID 1000" || bad "$others process(es) run as another UID"
cg=$(inside sh -c 'for f in /sys/fs/cgroup/pids.current /sys/fs/cgroup/pids/pids.current; do [ -r "$f" ] && { echo "current=$(cat "$f") peak=$(cat "${f%current}peak" 2>/dev/null || echo n/a)"; break; }; done')
note "tasks in the container with no agent running: ${cg:-unknown} (pids limit 4096)"

echo "-- metrics beacon (MESA Portal: Analyses, Monitor, Usage)"
# paseo-entry starts /usr/local/bin/mesa-metrics.sh before tini; its lines must
# reach the container log, which is all the portal reads.
beacon=""
for _ in $(seq 1 15); do
    beacon=$(docker logs "$name" 2>&1 | grep '^MESA_METRICS v1 {' | tail -1) || true
    [ -n "$beacon" ] && break
    sleep 2
done
[ -n "$beacon" ] && ok "MESA_METRICS v1 lines in the container log: $(printf '%s' "$beacon" | cut -c1-70)…" \
    || bad "no MESA_METRICS v1 line in the container log within 30 s"
printf '%s' "$beacon" | grep -Eq '"cpu_us":[1-9][0-9]*,.*"mem":[1-9][0-9]*,' && ok "the sample has CPU time and memory (cgroup files readable)" \
    || bad "cpu_us or mem is null or 0 in: $beacon"
# The beacon's own shell only: its short-lived $(...) subshells share its
# command line, so a match whose parent is itself a beacon is left out.
beacons() {
    docker top "$name" -eo uid,pid,ppid,args | awk 'NR > 1 && $4 == "/bin/sh" && $5 == "/usr/local/bin/mesa-metrics.sh" {
        u[$2] = $1; pp[$2] = $3 } END { for (k in pp) if (!(pp[k] in pp)) print u[k] }'
}
b=$(beacons); [ "$(printf '%s\n' "$b" | grep -c .)" = 1 ] || { sleep 3; b=$(beacons); }
[ "$b" = 1000 ] && ok "exactly one beacon process, UID 1000" || bad "beacon processes (one UID per line): '$(printf '%s' "$b" | tr '\n' ' ')'"
if [ "$mode" = gpu ]; then
    printf '%s' "$beacon" | grep -q '"gpus":\[{"util":' && ok "the sample lists the GPU" || bad "no GPU in the sample: $beacon"
fi

echo "-- offline copy (no network since start)"
elapsed=$(( $(date +%s) - started )); [ "$elapsed" -lt 60 ] && sleep $(( 60 - elapsed ))
c=$(docker exec -u 1000 "$offline" curl -s -o /dev/null -m 5 -w '%{http_code}' http://127.0.0.1:6767/api/health 2>/dev/null)
[ "$c" = 200 ] && ok "healthy after 60 s without any network" || bad "offline container health: $c"
log=$(docker logs "$offline" 2>&1)
printf '%s' "$log" | grep -q 'Paseo daemon exited' && bad "the daemon exited in the offline container" || ok "the daemon never exited"
printf '%s\n' "$log" | grep -q '^MESA_METRICS v1 {' && ok "the beacon writes without a network too" || bad "no MESA_METRICS line in the offline log"
n=$(printf '%s\n' "$log" | grep -Eic 'ENOTFOUND|EAI_AGAIN|fetch failed|getaddrinfo')
note "$n network-error line(s) in the offline log"
[ "$n" -gt 0 ] && printf '%s\n' "$log" | grep -Ei 'ENOTFOUND|EAI_AGAIN|fetch failed|getaddrinfo' | head -3 | cut -c1-300

echo "-- shutdown"
t0=$(date +%s); docker stop -t 30 "$name" >/dev/null; t1=$(date +%s)
rc=$(docker inspect -f '{{.State.ExitCode}}' "$name")
[ "$rc" = 0 ] && [ $((t1 - t0)) -lt 25 ] && ok "SIGTERM: clean exit in $((t1 - t0)) s" || bad "docker stop: exit $rc after $((t1 - t0)) s"

[ "$fail" = 0 ] && echo "PASS $img" || { echo "FAIL $img"; exit 1; }
