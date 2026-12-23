#!/bin/bash
# static-checks.sh — runs INSIDE the image (fed on stdin by test-paseo.sh):
#   docker run --rm -i --network none --user 1000 --entrypoint bash IMAGE -s < tests/static-checks.sh
# No daemon, no network. Checks what is installed and how aiverde-exec treats
# the environment. Prints one line per check; exits 1 if any failed.
fail=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; fail=1; }
t()   { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }

want=$(cat /etc/mesa/paseo/version 2>/dev/null)
paseo_version=${want%-r*}
t "version file ($want)" test -n "$want"
[ "$(paseo --version 2>/dev/null)" = "$paseo_version" ] && ok "paseo $paseo_version" || bad "paseo --version is '$(paseo --version 2>&1 | head -1)', expected $paseo_version"
t "node $(node --version 2>/dev/null)" node -e 'const [a,b]=process.versions.node.split(".").map(Number); process.exit(a>22||(a===22&&b>=16)?0:1)'

# Claude Code on PATH must meet the floor of the installed Paseo
S=/opt/paseo/node_modules/@getpaseo/server
min=$(node -e "import('$S/dist/server/server/agent/providers/claude/model-manifest.js').then(m=>console.log(m.CLAUDE_MCP_SERVERS_VIA_INITIALIZE_MIN_VERSION))" 2>/dev/null)
have=$(claude --version 2>/dev/null | sed -n 's/^\([0-9][0-9.]*\) (Claude Code).*/\1/p')
if [ -n "$min" ] && [ -n "$have" ] && node -e "const [a,b]=process.argv.slice(1).map(s=>s.split('.').map(Number));process.exit((a[0]-b[0]||a[1]-b[1]||a[2]-b[2])>=0?0:1)" "$have" "$min"; then
    ok "claude $have >= $min (Paseo's minimum), from $(command -v claude)"
else
    bad "claude '$have' does not meet Paseo's minimum '$min'"
fi
for cli in codex opencode goose; do
    v=$($cli --version 2>/dev/null | head -1)
    [ -n "$v" ] && ok "$cli: $v" || bad "$cli --version"
done
# The agent CLIs of the base image for Paseo's other built-in providers. Each
# runs with a throwaway HOME: a --version must not need a sign-in or a network.
# None may come from /opt/paseo: this image no longer installs its own copies.
for cli in copilot pi omp muse; do
    v=$(HOME=$(mktemp -d) timeout 30 "$cli" --version 2>/dev/null | head -1)
    case "$(command -v "$cli")" in /home/jovyan/.npm-global/bin/"$cli" | /home/jovyan/.local/bin/"$cli") from_base=1 ;; *) from_base=0 ;; esac
    [ -n "$v" ] && [ "$from_base" = 1 ] && ok "$cli: $v" || bad "$cli --version ('$v', from '$(command -v "$cli")')"
done
t "no agent CLI copies of this image left" test ! -e /opt/paseo-agents -a ! -e /opt/paseo/bin/omp -a ! -e /opt/paseo/bin/muse
t "MESA tools on PATH" command -v gocmd duckdb mesa-ducklake mesa-mcp cyverse-login gh git tini ps
t "base aiverde-setup kept" test -x /usr/local/lib/mesa/paseo/aiverde-setup-base
t "aiverde-setup is the wrapper" grep -q paseo-aiverde-sync /usr/local/bin/aiverde-setup
t "front proxy parses" node --check /usr/local/lib/mesa/paseo/paseo-front.mjs
t "daemon entry exists" test -f "$(cat /etc/mesa/paseo/server-entry)"
t "metrics beacon script from the base image, root-owned and executable" test "$(stat -c '%U %a' /usr/local/bin/mesa-metrics.sh)" = "root 755"
t "paseo-entry starts the beacon" grep -q '^if \[ -x /usr/local/bin/mesa-metrics.sh \]; then /usr/local/bin/mesa-metrics.sh </dev/null & fi$' /usr/local/bin/paseo-entry
t "OpenCode SDK patch applied (2 files)" test "$(grep -rl 'reader.cancel().catch' /opt/paseo/node_modules/@opencode-ai/sdk/dist | wc -l)" = 2

echo "-- seed configuration"
for v in cpu gpu; do
    d=$(mktemp -d); cp "/etc/mesa/paseo/config.seed.$v.json" "$d/config.json"
    t "config.seed.$v.json passes Paseo's schema" paseo daemon config get --home "$d" --json
    rm -rf "$d"
done
python3 - <<'PY' && ok "seed: relay off, speech off, web UI on, daemon on loopback, AI VERDE providers off until a key" || bad "seed defaults"
import json, sys
c = json.load(open("/etc/mesa/paseo/config.seed.json"))
d, f, p = c["daemon"], c["features"], c["agents"]["providers"]
assert d["relay"]["enabled"] is False
assert d["listen"] == "127.0.0.1:6768"
assert d["hostnames"] == [".cyverse.run"] and d["cors"]["allowedOrigins"] == []
assert f["dictation"]["enabled"] is False and f["voiceMode"]["enabled"] is False and f["webUi"]["enabled"] is True
for name in ("goose", "claude-aiverde", "codex-aiverde"):
    assert p[name]["enabled"] is False, name
for name in ("copilot", "pi", "omp", "muse"):
    assert p[name] == {"enabled": True}, name   # stock CLIs, the user's own sign-in, no AI VERDE wrapper
for name in ("opencode", "goose", "claude-aiverde", "codex-aiverde"):
    assert p[name]["command"][0] == "/usr/local/bin/aiverde-exec", name
text = json.dumps(c)
assert "auth" not in d and "password" not in text.lower()
PY
t "no Paseo state baked into the image" test ! -e /home/jovyan/.paseo

echo "-- agents"
for s in irods mesa formation filesystem; do
    grep -q "\"$s\"" ~/.claude.json && grep -q "\"$s\"" ~/.config/opencode/opencode.json \
        && grep -q "^\[mcp_servers\.$s\]" ~/.codex/config.toml && grep -q "^  $s:" ~/.config/goose/config.yaml \
        && ok "MCP server '$s' in the Claude Code, OpenCode, Codex and Goose configs" || bad "MCP server '$s' missing somewhere"
done
for f in .claude/CLAUDE.md .codex/AGENTS.md .config/opencode/AGENTS.md .gemini/GEMINI.md .config/goose/.goosehints; do
    cmp -s /etc/mesa/paseo/MESA-AGENTS.md "$HOME/$f" || { bad "agent notes missing: ~/$f"; continue; }
done
ok "agent notes checked (5 files)"
python3 - <<'PY' && ok "Goose: formation extension listed but off, the other three on" || bad "Goose extensions"
import re
text = open("/home/jovyan/.config/goose/config.yaml").read()
state = {}
for name in ("irods", "mesa", "formation", "filesystem"):
    block = re.search(r"(?m)^  %s:\n(?:    .*\n)+" % name, text).group(0)
    state[name] = "enabled: true" in block
assert state == {"irods": True, "mesa": True, "formation": False, "filesystem": True}, state
PY
t "~/work and ~/data-store exist (the filesystem MCP server needs both)" test -d ~/work -a -d ~/data-store
t "everything in the home belongs to UID 1000" test -z "$(find /home/jovyan -xdev ! -uid 1000 -print -quit)"

echo "-- aiverde-exec"
[ "$(aiverde-exec --version)" = "aiverde-exec $want" ] && ok "bare probe prints its own version" || bad "aiverde-exec --version"
out=$(aiverde-exec opencode --version 2>/dev/null)
printf '%s\n' "$out" | grep -Eq '^(opencode[[:space:]]+)?v?[0-9]+\.[0-9]+\.[0-9]+' && [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] \
    && ok "opencode --version through the wrapper is exactly the version line ($out)" || bad "opencode version line: '$out'"
aiverde-exec claude --version 2>/dev/null | grep -Eq '^[0-9.]+ \(Claude Code\)' && ok "claude --version through the wrapper, no key needed" || bad "claude --version through the wrapper"
aiverde-exec codex --version >/dev/null 2>&1 && ok "codex --version through the wrapper" || bad "codex --version through the wrapper"
out=$(aiverde-exec claude -p hi 2>/dev/null); code=$?
[ "$code" = 78 ] && [ -z "$out" ] && ok "claude without a key: exit 78, nothing on stdout" || bad "claude without a key: exit $code, stdout '$out'"
aiverde-exec claude -p hi 2>&1 >/dev/null | grep -q 'aiverde-setup' && ok "…and the hint on stderr names aiverde-setup" || bad "no hint on stderr"
aiverde-exec bash -c id >/dev/null 2>&1; [ $? = 64 ] && ok "refuses a CLI that is not an agent (exit 64)" || bad "ran an arbitrary command"

# What each CLI would receive: stand-in CLIs that print their environment.
d=$(mktemp -d)
for cli in claude codex opencode goose; do printf '#!/bin/bash\nenv\n' > "$d/$cli"; chmod +x "$d/$cli"; done
cat > "$d/env" <<'EOF'
export LLM_URL="http://gw.test/"
export LLM_API_KEY="key-123 with'quote"
export OPENAI_BASE_URL="http://gw.test/v1"
export OPENAI_API_KEY="key-123 with'quote"
export GOOSE_PROVIDER="openai"
export GOOSE_MODEL="m/one"
export OPENAI_HOST="http://gw.test"
export OPENAI_BASE_PATH="v1/chat/completions"
export GOOSE_DISABLE_KEYRING="1"
export AIVERDE_DEFAULT_MODEL="m/one"
export ANTHROPIC_BASE_URL="http://gw.test"
export ANTHROPIC_API_KEY="key-123 with'quote"
export ANTHROPIC_MODEL="anthropic/x"
export SOMETHING_ELSE="must-not-leak"
EOF
key="key-123 with'quote"
run() { AIVERDE_ENV_FILE="$d/env" PATH="$d:$PATH" "$@" aiverde-exec "$cli" serve; }
has()  { printf '%s\n' "$out" | grep -Fxq "$1"; }
lacks() { ! printf '%s\n' "$out" | grep -q "^$1="; }

cli=opencode; out=$(run env)
has "LLM_API_KEY=$key" && lacks OPENAI_API_KEY && lacks ANTHROPIC_API_KEY && lacks ANTHROPIC_AUTH_TOKEN && lacks SOMETHING_ELSE && lacks GOOSE_MODEL \
    && ok "opencode gets LLM_API_KEY and nothing else from the file" || bad "opencode environment"
cli=opencode; out=$(AIVERDE_ENV_FILE="$d/none" PATH="$d:$PATH" aiverde-exec opencode serve); [ $? = 0 ] && lacks LLM_API_KEY \
    && ok "opencode starts without a key (Ollama on the GPU images)" || bad "opencode without a key"
cli=claude; out=$(run env ANTHROPIC_API_KEY=stale ANTHROPIC_MODEL=stale ANTHROPIC_BASE_URL=http://seed.test)
has "ANTHROPIC_AUTH_TOKEN=$key" && has "ANTHROPIC_BASE_URL=http://gw.test" && lacks ANTHROPIC_API_KEY && lacks ANTHROPIC_MODEL && lacks LLM_API_KEY && lacks OPENAI_API_KEY && lacks SOMETHING_ELSE \
    && ok "claude gets ANTHROPIC_AUTH_TOKEN + base URL; ANTHROPIC_API_KEY and ANTHROPIC_MODEL removed" || bad "claude environment"
cli=codex; out=$(run env OPENAI_API_KEY=set-by-aiverde-exec)
has "OPENAI_API_KEY=$key" && lacks LLM_API_KEY && lacks ANTHROPIC_AUTH_TOKEN && lacks SOMETHING_ELSE \
    && ok "codex gets OPENAI_API_KEY; the placeholder is overwritten" || bad "codex environment"
cli=goose; out=$(run env)
has "OPENAI_API_KEY=$key" && has "GOOSE_PROVIDER=openai" && has "GOOSE_MODEL=m/one" && has "OPENAI_HOST=http://gw.test" && has "OPENAI_BASE_PATH=v1/chat/completions" && has "GOOSE_DISABLE_KEYRING=1" && lacks LLM_API_KEY && lacks SOMETHING_ELSE \
    && ok "goose gets its OpenAI-compatible settings" || bad "goose environment"
rm -rf "$d"

echo "-- OpenCode starts without a download"
# As Paseo runs it: a plugin in OPENCODE_CONFIG_CONTENT. Without the plugin
# runtime in the image OpenCode would try to install it from npm and, with no
# network, never answer.
for d in ~/.config/opencode ~/.opencode; do
    [ "$(node -p "require('$d/node_modules/@opencode-ai/plugin/package.json').version" 2>/dev/null)" = "$(opencode --version)" ] \
        && ok "@opencode-ai/plugin $(opencode --version) is installed in ${d/#$HOME/\~}" || bad "@opencode-ai/plugin missing or wrong version in $d"
done
d=$(mktemp -d); printf 'export const P = async () => ({});\n' > "$d/noop.mjs"
( cd "$d" && OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_CONFIG_CONTENT="{\"plugin\":[[\"file://$d/noop.mjs\",{}]]}" \
    exec aiverde-exec opencode serve --hostname 127.0.0.1 --port 4999 >"$d/log" 2>&1 ) &
oc=$!
for _ in $(seq 1 20); do curl -s -o /dev/null -m 1 http://127.0.0.1:4999/ && break; sleep 0.5; done
t0=$(date +%s)
c=$(curl -s -o "$d/providers.json" -m 30 -w '%{http_code}' "http://127.0.0.1:4999/provider?directory=$d")
[ "$c" = 200 ] && ok "opencode serve with a plugin configured answers the provider list offline in $(( $(date +%s) - t0 )) s" \
    || { bad "opencode serve did not answer within 30 s without a network ($c)"; tail -3 "$d/log" | cut -c1-200; }
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if "aiverde" in [p["id"] for p in d["all"]] else 1)' "$d/providers.json" 2>/dev/null \
    && ok "…and it knows the aiverde provider" || bad "aiverde provider missing from OpenCode's list"
kill "$oc" 2>/dev/null; wait "$oc" 2>/dev/null; rm -rf "$d"

[ "$fail" = 0 ] || exit 1
