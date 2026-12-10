# syntax=docker/dockerfile:1.29.0@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# MESA Paseo — Paseo (https://paseo.sh, getpaseo/paseo, Apache-2.0): a web UI
# that runs coding agents in parallel, layered on the MESA CLI image so it gets
# that image's agent CLIs, AI VERDE setup, MCP servers and Data Store tools.
# One Dockerfile, two images:
#
#   CPU: BASE_IMAGE = mesa-cli:latest  (`make build`)
#   GPU: BASE_IMAGE = mesa-cli:gpu     (`make build-gpu`; adds Ollama providers)
#
# The sandbox variants are built from ../sandbox on top of these. See README.md.
ARG BASE_IMAGE=harbor.cyverse.org/vice/mesa-cli:latest@sha256:bde67373748598c45aa4793d9d65d5c2ee01e56850414ecd84b15f893bea98f0
# Not used by this build: the pinned base of the GPU variant. The Makefile reads
# it for `make build-gpu`; relock.sh re-resolves both digests.
ARG GPU_BASE_IMAGE=harbor.cyverse.org/vice/mesa-cli:gpu@sha256:e5aad25a82a223b1469c36f522259c9cb9ac34d43541c98033ec96c07ce80a3d
# The tag and digest are in the ARG default above.
# hadolint ignore=DL3006
FROM ${BASE_IMAGE}

ARG BASE_IMAGE
ARG PASEO_VERSION=0.20.2
# Build revision of this image for one Paseo version (pinned tag PASEO_VERSION-REVISION)
ARG MESA_PASEO_REVISION=r2
# Must equal the Node the base image ships; the npm lock is made with it
ARG NODE_VERSION=22.23.4

LABEL org.opencontainers.image.title="MESA Paseo" \
      org.opencontainers.image.description="Paseo ${PASEO_VERSION} multi-agent web UI on the MESA CLI image for CyVerse VICE: AI VERDE models, MESA MCP servers, Data Store tools" \
      org.opencontainers.image.source="https://github.com/idss-mesa/paseo" \
      org.opencontainers.image.version="${PASEO_VERSION}-${MESA_PASEO_REVISION}" \
      org.opencontainers.image.base.name="${BASE_IMAGE}"

USER root
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# ---- Paseo daemon, CLI and web UI from the npm lock ------------------------
# No package script runs (--ignore-scripts); the three packages that have one
# are node-pty (ships a prebuilt binary, exercised below), esbuild and
# msgpackr-extract (not used at runtime). relock.sh fails if that set changes.
# The base sets HOME=/home/jovyan for root too, so the install gets a throwaway
# HOME and npm cache that are removed in the same layer.
COPY locks/npm/package.json locks/npm/package-lock.json /opt/paseo/
RUN --mount=type=bind,source=patches/opencode-ai-sdk-1.14.46.patch,target=/tmp/opencode-sdk.patch \
    export HOME=/tmp/paseo-build npm_config_cache=/tmp/paseo-build/.npm && mkdir -p "$HOME" && \
    test "$(node -p process.versions.node)" = "${NODE_VERSION}" && \
    cd /opt/paseo && npm ci --omit=dev --ignore-scripts --no-audit --no-fund && \
    test -z "$(find node_modules -maxdepth 3 -name '*-musl*' -print -quit)" && \
    S=/opt/paseo/node_modules/@getpaseo/server && \
    E="$S/dist/scripts/supervisor-entrypoint.js" && node --check "$E" && \
    mkdir -p /etc/mesa/paseo && printf '%s\n' "$E" > /etc/mesa/paseo/server-entry && \
    test -f "$S/dist/server/web-ui/index.html" && \
    test -f "$S/dist/server/terminal-worker/terminal-worker.mjs" && \
    test -f "$S/dist/server/server/agent/providers/opencode/bridge-plugin.bundle.mjs" && \
    test -f node_modules/node-pty/prebuilds/linux-x64/pty.node && \
    node -e "const p=require('/opt/paseo/node_modules/node-pty').spawn('/bin/sh',['-c','echo pty-ok'],{});let o='';p.onData(d=>o+=d);p.onExit(()=>process.exit(o.includes('pty-ok')?0:1))" && \
    # Upstream patches this SDK only in its source builds: an aborted event
    # stream otherwise ends in an unhandled promise rejection, which the daemon
    # treats as fatal. Drop the patch when Paseo moves past SDK 1.14.46.
    sdks=$(find /opt/paseo/node_modules -path '*/@opencode-ai/sdk/package.json') && \
    test "$(printf '%s\n' "$sdks" | wc -l)" = 1 && sdk=$(dirname "$sdks") && \
    test "$(node -p "require('$sdk/package.json').version")" = 1.14.46 && \
    ( cd "${sdk%/node_modules/@opencode-ai/sdk}" && git apply --check /tmp/opencode-sdk.patch && git apply /tmp/opencode-sdk.patch ) && \
    test "$(grep -rl 'reader.cancel().catch' "$sdk/dist" | wc -l)" = 2 && \
    ln -s /opt/paseo/node_modules/.bin/paseo /usr/local/bin/paseo && \
    paseo --version | grep -F "${PASEO_VERSION}" && \
    # Paseo shells out to procps `ps`
    ps -A -ww -o pid= -o ppid= -o sid= -o lstart= >/dev/null && \
    # Claude Code: Paseo refuses Claude sessions with MCP servers below a
    # minimum version, and it adds its own MCP server to every agent. The base
    # image's Claude Code can be older, so use the Claude Code binary that
    # Paseo's own dependency tree installs (the Agent SDK platform package) and
    # put it first on PATH (ENV below). The floor is read from the installed
    # Paseo, so a Paseo bump that raises it fails here.
    C=/opt/paseo/node_modules/@anthropic-ai/claude-agent-sdk-linux-x64/claude && test -x "$C" && \
    mkdir -p /opt/paseo/bin && ln -s "$C" /opt/paseo/bin/claude && \
    MIN=$(node -e "import('$S/dist/server/server/agent/providers/claude/model-manifest.js').then(m=>console.log(m.CLAUDE_MCP_SERVERS_VIA_INITIALIZE_MIN_VERSION))") && \
    V=$(/opt/paseo/bin/claude --version | sed -n 's/^\([0-9][0-9.]*\) (Claude Code).*/\1/p') && \
    echo "Claude Code $V (Paseo needs >= $MIN)" && test -n "$MIN" && test -n "$V" && \
    node -e "const [a,b]=process.argv.slice(1).map(s=>s.split('.').map(Number));process.exit((a[0]-b[0]||a[1]-b[1]||a[2]-b[2])>=0?0:1)" "$V" "$MIN" && \
    cd / && rm -rf /tmp/paseo-build

ENV PATH=/opt/paseo/bin:${PATH}

# ---- Agent CLIs for Paseo's built-in providers that the base does not ship ---
# Paseo has a provider for each of these and only needs the command on PATH.
# All go to /opt/paseo/bin, which is first on PATH, so a copy that a later
# mesa-cli base brings is shadowed, not mixed (then drop the copy here).
# Every one uses the user's own sign-in; none receives the AI VERDE key.
#
# GitHub Copilot (`copilot --acp`) and Pi (`pi`) from an npm lock, with no
# package script run (relock.sh checks the set that has one).
COPY locks/agents/package.json locks/agents/package-lock.json /opt/paseo-agents/
RUN export HOME=/tmp/paseo-build npm_config_cache=/tmp/paseo-build/.npm && mkdir -p "$HOME" && \
    cd /opt/paseo-agents && npm ci --omit=dev --ignore-scripts --no-audit --no-fund && \
    test -z "$(find node_modules -maxdepth 3 -name '*musl*' -print -quit)" && \
    for cli in copilot pi; do \
        test -x "node_modules/.bin/$cli" && ln -s "/opt/paseo-agents/node_modules/.bin/$cli" "/opt/paseo/bin/$cli" || exit 1; \
    done && \
    copilot --version && pi --version && \
    cd / && rm -rf /tmp/paseo-build

# Oh My Pi (`omp`) and Muse Code (`muse`) are single executables; each download
# is checked against the sha256 its publisher lists (GitHub release
# SHA256SUMS.txt; the Muse release manifest, whose channel is public). Muse is
# installed without its launcher script, so it does not update itself.
ARG OMP_VERSION=19.4.11
ARG OMP_SHA256=677e13a5741fbb7b5485799f90e2c5493d3aec9cc22ccb98bd8fe81cdac344e7
ARG MUSE_VERSION=1.4.28-R10562.1
ARG MUSE_SHA256=987080744b3928c3dd9b6ad1165632991b089c044609af7daec1efcd303d4202
RUN export HOME=/tmp/paseo-build && mkdir -p "$HOME" && \
    curl -fsSL --proto '=https' --tlsv1.2 -o /opt/paseo/bin/omp \
        "https://github.com/can1357/oh-my-pi/releases/download/v${OMP_VERSION}/omp-linux-x64" && \
    echo "${OMP_SHA256}  /opt/paseo/bin/omp" | sha256sum -c - && \
    curl -fsSL --proto '=https' --tlsv1.2 -A 'muse-code/launcher-4' -o /opt/paseo/bin/muse \
        "https://lookaside.facebook.com/lookaside/muse/download/?channel=muse&version=${MUSE_VERSION}&file=muse-x86-linux" && \
    echo "${MUSE_SHA256}  /opt/paseo/bin/muse" | sha256sum -c - && \
    chmod 755 /opt/paseo/bin/omp /opt/paseo/bin/muse && \
    omp --version && muse --version && \
    cd / && rm -rf /tmp/paseo-build

# ---- MESA integration: entrypoint, front proxy, AI VERDE wiring -------------
COPY --chmod=755 paseo-entry.sh /usr/local/bin/paseo-entry
COPY --chmod=644 paseo-front.mjs /usr/local/lib/mesa/paseo/paseo-front.mjs
COPY --chmod=755 bin/aiverde-exec bin/paseo-aiverde-sync bin/paseo-opencode-refresh /usr/local/bin/
COPY --chmod=755 bin/aiverde-setup bin/ollama-setup /usr/local/lib/mesa/paseo/wrappers/
COPY --chmod=644 config.seed.cpu.json config.seed.gpu.json /etc/mesa/paseo/
COPY --chmod=644 agents/MESA-AGENTS.md /etc/mesa/paseo/MESA-AGENTS.md
COPY --chmod=755 motd-paseo.sh /etc/mesa/motd-paseo.sh

# aiverde-setup (and ollama-setup on the GPU base) keep their names: the base
# scripts move aside unchanged and a wrapper runs them, then tells Paseo.
# The seed config is the GPU one when the base has Ollama. Both seeds are
# parsed with Paseo's own strict schema, so an unknown key fails the build.
RUN W=/usr/local/lib/mesa/paseo/wrappers && \
    mv /usr/local/bin/aiverde-setup /usr/local/lib/mesa/paseo/aiverde-setup-base && \
    mv "$W/aiverde-setup" /usr/local/bin/aiverde-setup && \
    if [ -x /usr/local/bin/ollama-setup ]; then \
        variant=gpu && \
        mv /usr/local/bin/ollama-setup /usr/local/lib/mesa/paseo/ollama-setup-base && \
        mv "$W/ollama-setup" /usr/local/bin/ollama-setup; \
    else \
        variant=cpu; \
    fi && rm -rf "$W" && \
    ln -s "config.seed.${variant}.json" /etc/mesa/paseo/config.seed.json && \
    printf '%s\n' "${PASEO_VERSION}-${MESA_PASEO_REVISION}" > /etc/mesa/paseo/version && \
    export HOME=/tmp/paseo-build && mkdir -p "$HOME" && \
    for v in cpu gpu; do \
        d=$(mktemp -d) && cp "/etc/mesa/paseo/config.seed.$v.json" "$d/config.json" && \
        paseo daemon config get --home "$d" --json > "$d/out.json" && \
        python3 -c "import json,sys; c=json.load(open(sys.argv[1])); d=c['daemon']; f=c['features']; assert d['relay']['enabled'] is False and d['listen']=='127.0.0.1:6768' and f['dictation']['enabled'] is False and f['voiceMode']['enabled'] is False and f['webUi']['enabled'] is True, 'seed defaults'" "$d/config.json" && \
        rm -rf "$d" || exit 1; \
    done && \
    aiverde-exec --version && test "$(aiverde-exec opencode --version | wc -l)" = 1 && \
    aiverde-exec claude --version | grep -F '(Claude Code)' && \
    node --check /usr/local/lib/mesa/paseo/paseo-front.mjs && bash -n /usr/local/bin/paseo-entry && \
    python3 -m py_compile /usr/local/bin/paseo-aiverde-sync && rm -rf /usr/local/bin/__pycache__ && \
    cd / && rm -rf /tmp/paseo-build

# ---- Agents: MESA notes as each CLI's user-level instructions file ----------
# The MCP servers (irods, mesa, formation, filesystem) are the base image's;
# the check fails the build if a base bump drops one from any agent config.
RUN for f in .claude/CLAUDE.md .codex/AGENTS.md .config/opencode/AGENTS.md .gemini/GEMINI.md .config/goose/.goosehints; do \
        install -D -m 644 -o 1000 -g 100 /etc/mesa/paseo/MESA-AGENTS.md "/home/jovyan/$f" || exit 1; \
    done && \
    for s in irods mesa formation filesystem; do \
        grep -q "\"$s\"" /home/jovyan/.claude.json && \
        grep -q "\"$s\"" /home/jovyan/.config/opencode/opencode.json && \
        grep -q "^\[mcp_servers\.$s\]" /home/jovyan/.codex/config.toml && \
        grep -q "^  $s:" /home/jovyan/.config/goose/config.yaml || { echo "MCP server $s missing from an agent config" >&2; exit 1; }; \
    done && \
    test -d /home/jovyan/work && test -d /home/jovyan/data-store

# ---- OpenCode's plugin runtime, from a lock ----------------------------------
# When a plugin is configured (Paseo always adds its bridge plugin), OpenCode
# installs @opencode-ai/plugin at its own version into ~/.config/opencode and
# ~/.opencode before it answers its first request. In a fresh home that is an
# unpinned npm download taking about 90 s, longer than Paseo waits for the
# provider (and it never ends without a network). Installed here from a lock,
# OpenCode finds it and starts in a second or two.
COPY locks/opencode-plugin/package.json locks/opencode-plugin/package-lock.json /etc/mesa/paseo/opencode-plugin/
RUN export HOME=/tmp/paseo-build npm_config_cache=/tmp/paseo-build/.npm && mkdir -p "$HOME" && \
    have=$(opencode --version) && \
    want=$(python3 -c "import json; print(json.load(open('/etc/mesa/paseo/opencode-plugin/package.json'))['dependencies']['@opencode-ai/plugin'])") && \
    if [ "$have" != "$want" ]; then \
        echo "the base image has OpenCode $have, latest/locks/opencode-plugin is for $want: run 'make relock'" >&2; exit 1; \
    fi && \
    for d in /home/jovyan/.config/opencode /home/jovyan/.opencode; do \
        cp /etc/mesa/paseo/opencode-plugin/package.json /etc/mesa/paseo/opencode-plugin/package-lock.json "$d/" && \
        (cd "$d" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund) && \
        test "$(node -p "require('$d/node_modules/@opencode-ai/plugin/package.json').version")" = "$want" || exit 1; \
    done && \
    cd / && rm -rf /tmp/paseo-build

# ---- Goose: the Formation extension is off -----------------------------------
# Goose loads its extensions when a session starts, and for `formation` it
# opens a browser sign-in and waits for it. Paseo starts Goose headless, so
# the session would never start (Paseo gives up after 120 s). The entry stays
# in the file, switched off; the other agents handle a signed-out server.
RUN python3 - /home/jovyan/.config/goose/config.yaml <<'PY'
import re, sys
path = sys.argv[1]
text = open(path).read()
block = re.search(r"(?m)^  formation:\n(?:    .*\n)+", text)
assert block, "no formation extension in the Goose config"
new = re.sub(r"(?m)^    enabled: true$", "    enabled: false", block.group(0))
assert new != block.group(0) and new.count("enabled:") == 1, block.group(0)
open(path, "w").write(text.replace(block.group(0), new))
PY

# Landing screen: ~/.bashrc runs /etc/motd in every interactive shell, so every
# Paseo terminal shows it. Keep the base splash and append the Paseo panel.
RUN if [ -e /etc/mesa/motd-base ]; then \
        printf '/etc/mesa/motd-paseo.sh\n' >> /etc/motd; \
    else \
        mv /etc/motd /etc/mesa/motd-base && \
        printf '#!/bin/bash\n/etc/mesa/motd-base\n/etc/mesa/motd-paseo.sh\n' > /etc/motd && chmod 755 /etc/motd; \
    fi

# Nothing above may leave state in the home: an existing ~/.paseo/config.json
# would stop the entrypoint from installing the seed. The metrics beacon that
# paseo-entry starts comes with the base image (mesa-cli from 2026-12-08 on).
RUN test ! -e /home/jovyan/.paseo && test -x /usr/local/bin/mesa-metrics.sh && \
    find /home/jovyan -xdev ! -uid 1000 -exec chown -h 1000:100 {} +

# Declared after the last RUN that runs `paseo`. PASEO_LISTEN, relay and speech
# are deliberately not ENV: the listen address is set by the front proxy for
# the daemon it starts, and relay/speech live in the seed config so a user can
# change them (an env value would override the file and block the opt-in).
ENV PASEO_HOME=/home/jovyan/.paseo \
    MESA_PASEO_VERSION=${PASEO_VERSION}-${MESA_PASEO_REVISION}

USER jovyan
WORKDIR /home/jovyan/data-store
EXPOSE 6767

# The inherited HEALTHCHECK polls the base image's terminal port. VICE and
# Kubernetes ignore Docker HEALTHCHECK either way.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD ["sh", "-c", "curl -fsS -o /dev/null http://127.0.0.1:6767/api/health || exit 1"]

# tini -> front proxy (0.0.0.0:6767) -> Paseo daemon (127.0.0.1:6768)
ENTRYPOINT ["bash", "/usr/local/bin/paseo-entry"]
CMD []
