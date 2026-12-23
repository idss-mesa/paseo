# MESA Paseo

[Paseo](https://paseo.sh/docs) ([getpaseo/paseo](https://github.com/getpaseo/paseo), Apache-2.0) as a
CyVerse VICE app. Paseo is a daemon with a web UI that runs coding agents side by side: Claude Code,
Codex, OpenCode, Goose, GitHub Copilot, Pi, Oh My Pi, Muse Code, each with its own terminal, git
worktree and schedule. This image puts it on
top of the [MESA CLI image](https://github.com/idss-mesa/cli), so the agents start with what that image
already has: CyVerse AI VERDE models, the MESA MCP servers (Data Store, mesa-mcp, DuckLake, Formation)
and the Data Store tools.

Image: `harbor.cyverse.org/vice/mesa-paseo` · port **6767** · linux/amd64 · Paseo **0.20.2**

| Tag | DE app | Base | For |
|---|---|---|---|
| `sandbox` | MESA Paseo Sandbox | `mesa-paseo:latest` + lockdown | **the default**: agents cannot become root |
| `gpu-sandbox` | MESA Paseo Sandbox (GPU) | `mesa-paseo:gpu` + lockdown | the same, with 1–4 NVIDIA GPUs and Ollama |
| `latest` | MESA Paseo | `mesa-cli:latest` | people who need `sudo` to change the environment |
| `gpu` | MESA Paseo (GPU) | `mesa-cli:gpu` | the same, with a GPU |

Every Paseo session is driven by agents, and Paseo offers them unattended schedules and
"bypass permissions" / "full access" modes. On `latest` and `gpu` an agent has passwordless `sudo`.
Use the Sandbox apps unless you need root yourself.

## Using it

1. Launch **MESA Paseo Sandbox** in the Discovery Environment. The Paseo UI opens in the browser tab.
2. Open a terminal in Paseo and run **`aiverde-setup`**. Paste your AI VERDE key (from
   <https://chat.cyverse.ai>, Course → API Key). You do this once per analysis; the key is kept in
   `~/.config/aiverde/env` (mode 600) inside the container and nowhere else.
3. Start an agent: provider **OpenCode**, a model named `aiverde/...` (or pick an *AI VERDE* profile).
4. For your own Data Store files run `cyverse-login` in a terminal first; public data needs nothing.

Where files live:

| Path | What | Kept when the analysis ends |
|---|---|---|
| `/data-store/iplant/home/<you>` | your Data Store (network mount) | yes |
| `~/data-store` | local working volume; `home` and `data` inside it link to the Data Store | only what is under the links |
| `~`, `~/work`, `~/.paseo` | container disk: agent history, worktrees, the AI VERDE key | no |

Clone repositories to `~/work/<name>` or `~/data-store/<name>`, not under `~/data-store/home/...`:
Paseo polls git and writes worktree metadata into `.git`, which is slow and fragile on the network
mount. Push to a remote to keep history, and copy results to the Data Store.

### Providers

| Provider in Paseo | Runs | Models from | On after |
|---|---|---|---|
| OpenCode | `opencode` | AI VERDE (`aiverde/...`); Ollama (`ollama/...`) on GPU images | `aiverde-setup` (GPU: from the start) |
| goose | `goose acp` | AI VERDE | `aiverde-setup` |
| Claude Code (AI VERDE) | `claude` | AI VERDE through its Anthropic Messages route | `aiverde-setup`, if that route answers for your key |
| Codex (AI VERDE) | `codex` | AI VERDE through its Responses route | `aiverde-setup`, if that route answers for your key |
| Claude Code (Ollama, local GPU) | `claude` | Ollama on the container's GPU | GPU images; run `ollama-setup` to pull a model |
| Claude, Codex, Antigravity | the stock CLIs | your own Anthropic / OpenAI / Google login | always; they never receive the AI VERDE key |
| Copilot, Pi, Oh My Pi, Muse Code | `copilot --acp`, `pi`, `omp`, `muse` | your own GitHub Copilot / model-provider / Meta sign-in | always; they never receive the AI VERDE key either |

The last row is installed by this image, not by `mesa-cli`. Sign in once in a Paseo terminal
(`copilot login`; `pi`, then `/login`; `omp login`; `muse login`; or the provider's API key in the
environment), then pick the provider when you start an agent; without a sign-in it has no models.
These four are not connected to AI VERDE, and **the MESA MCP servers below are not registered in
them yet**: that belongs in the base image, next to the other agents' configurations. Muse Code 1.4
cannot call Paseo's own MCP tools either (an upstream limitation, see Paseo's Muse Code page).

`aiverde-setup` ends with a summary of what was switched on and, for anything left off, why. Run
it again after changing your key. Agents that are already running keep their settings.

OpenCode's model list also contains its own `opencode/...` free models. Those are served by
OpenCode Zen, a third-party service outside CyVerse, not by AI VERDE; nothing here selects them
(the default model and Paseo's title generation are `aiverde/...`). To hide them, add
`"enabled_providers": ["aiverde", "ollama"]` to `~/.config/opencode/opencode.json`.

OpenCode and Goose use the gateway's OpenAI chat-completions API, which AI VERDE has always served;
that is the dependable path. Whether Claude Code and Codex work well depends on how the gateway
translates its models for those two protocols, which only a real key can show: run
`tests/test-aiverde-live.sh` (see [Tests](#tests)) to see it for your course's models.

Signing in with your own account: `codex login` and MCP server sign-ins that redirect the browser to
`localhost` or to the analysis URL with `?code=...` cannot complete inside VICE (vice-proxy consumes
that parameter). Use a device-code login or an API key.

### MCP servers

Nothing new is configured here: each agent CLI reads its own configuration, which the MESA CLI image
already fills in, and Paseo adds its own tools next to them.

| Server | What | Needs |
|---|---|---|
| `paseo` | Paseo's tools: create and message agents, terminals, schedules, worktrees | nothing |
| `irods` | CyVerse Data Store, anonymous public endpoint | nothing |
| `mesa` | mesa-mcp + mesa-ducklake (DuckDB 2): Data Store, ontology AVUs, DataCite, DuckLake history | `cyverse-login` for your own data |
| `filesystem` | `~/work` and `~/data-store` | nothing |
| `formation` | launch DE apps, manage analyses | a browser sign-in; shows as not authenticated until then. **Off in Goose** (see below) |
| `irods-auth` (Claude Code) | Data Store as you | `claude mcp login irods-auth` in a terminal |

Agents started by Paseo are headless and cannot complete a sign-in themselves. Goose goes further:
it waits for the `formation` sign-in before a session starts, so under Paseo it would never start.
The image therefore switches that one extension off in `~/.config/goose/config.yaml`; use Claude
Code, Codex or OpenCode for Formation.
`/etc/mesa/paseo/MESA-AGENTS.md` is installed as every agent's user-level instructions file and says
all of the above to the agents.

### Restarting, pairing a phone

- `paseo daemon restart` restarts the daemon and keeps terminals. `paseo daemon stop` is not useful
  here: the daemon is the app, so it is started again a few seconds later, but running agent turns
  are cut off.
- **Relay / pairing is off.** Paseo can pair a phone or desktop app through `relay.paseo.sh`. A
  pairing link or QR code is a password-free credential to this session's terminals and agents. It
  does not go through CyVerse sign-in, it keeps working until the analysis ends, and anyone you
  have shared the analysis with can create one (from a terminal, or from *Pair device* in the UI).
  If you want it anyway, set a daemon password first and then pair:

  ```bash
  paseo daemon set-password      # also closes the agent control endpoint to anything without it
  paseo daemon pair --relay      # plain `paseo daemon pair` refuses while relay is off
  paseo daemon config set daemon.relay.enabled false    # switch it off again
  ```

## How it is put together

```
browser ── Keycloak ── vice-proxy ──► 0.0.0.0:6767  paseo-front.mjs ──► 127.0.0.1:6768  Paseo daemon
                                       (tini is PID 1)                    web UI, /ws, /api
                                                                          ▲
                                         agents, terminals, MCP servers ──┘ loopback only (/mcp/agents)
```

`latest/Dockerfile` is one thin layer on a digest-pinned `mesa-cli`:

- **Paseo** from an npm lock (`latest/locks/npm`, `npm ci --ignore-scripts`) into `/opt/paseo`, with
  build-time checks that the daemon entry, web UI, terminal worker and a real pty all work.
- **OpenCode's plugin runtime from a second lock** (`latest/locks/opencode-plugin`). Paseo adds a
  plugin to OpenCode, and OpenCode then installs `@opencode-ai/plugin` from npm into
  `~/.config/opencode` and `~/.opencode` before answering anything: about 90 s in a fresh home,
  longer than Paseo waits, and never without a network. The image ships it, at the version of the
  OpenCode in the base image (the build fails if the two differ; `make relock` follows the base).
- **One vendored patch** (`latest/patches/`): upstream fixes an unhandled promise rejection in the
  OpenCode SDK only in its source builds; unpatched, an interrupted OpenCode stream restarts the daemon.
- **Claude Code from Paseo's own dependencies.** Paseo 0.20.2 refuses Claude sessions unless Claude
  Code is ≥ 2.1.326; `mesa-cli` currently ships 2.1.310. The Agent SDK package Paseo depends on
  contains the matching Claude Code binary, so it is linked as `/opt/paseo/bin/claude`, first on
  `PATH`. The build reads the minimum from the installed Paseo and fails if it is not met.
- **Four more agent CLIs**, none of which `mesa-cli` ships yet: GitHub Copilot and Pi
  from a third npm lock (`latest/locks/agents`, into `/opt/paseo-agents`), Oh My Pi and Muse Code
  as single executables. The two downloads are pinned by version and sha256 in
  `latest/Dockerfile`. The commands are in `/opt/paseo/bin`, first on `PATH`,
  so a later base image that brings its own copies is shadowed rather than mixed; drop them here
  then. Together they add about 1.2 GB to the image.
- **`paseo-entry`** (entrypoint): iRODS environment, seed config on first start, then
  `tini -- node paseo-front.mjs`. On the GPU base it first goes through `mesa-gpu-entrypoint`.
- **The MESA metrics beacon.** `paseo-entry` starts the base image's `/usr/local/bin/mesa-metrics.sh`
  in the background, as `mesa-cli`'s own entrypoint does (this image replaces that entrypoint, so it
  needs its own hook). One `MESA_METRICS v1 {...}` line every 10 s on the container log feeds the
  MESA Portal's Analyses → Monitor → Usage charts. The script itself is not in this repo: it comes
  with `mesa-cli` (2026-12-08 or later), and the build fails on a base without it.
  `MESA_METRICS_DISABLE=1` turns it off.
- **`paseo-front.mjs`**, the only exposed listener, described next.
- **Seed config** (`config.seed.{cpu,gpu}.json` → `~/.paseo/config.json` on first start): daemon on
  loopback, relay off, dictation and voice off (otherwise a 482 MB speech model is downloaded at
  every start), usage reporting off, the providers above. Both seeds are parsed with Paseo's own
  strict schema during the build.

### Why there is a proxy in front of the daemon

In VICE the daemon runs without a password, because vice-proxy does the sign-in. Paseo then treats
every request as the owner, and two things follow.

**The agent control endpoint would be open.** `/mcp/agents` lets a caller create agents, open
terminals and send keystrokes, and it does not check the `Origin` header. A page on any other VICE
analysis is *same-site* with this one (`cyverse.run` is not a public suffix), so the browser attaches
your vice-proxy cookie to requests that page makes here, and vice-proxy's CORS policy allows
`*.cyverse.run` with credentials. The front proxy therefore:

- answers **403 for `/mcp` and `/api/terminal-activity`** (after decoding, lower-casing and
  collapsing the path), whoever asks. Agents are not affected: they reach the daemon directly on
  loopback, which is also the only address the daemon listens on;
- answers **403 to any request whose `Origin` is not this analysis's own**, and to requests a
  browser marks (`Sec-Fetch-Site`) as started by another site or a sibling origin, except a
  top-level navigation, which is how you arrive from the DE. This covers WebSocket upgrades too;
- adds `X-Frame-Options: SAMEORIGIN`, and only tunnels a connection after the daemon has completed
  the upgrade.

**The UI would not find its WebSocket.** It uses `wss://` only when the daemon sees
`X-Forwarded-Proto: https` from a loopback proxy; vice-proxy does not send that header, and the
UI's fallback is the user's own `localhost`. The front proxy drops client-supplied `X-Forwarded-*`
and sets the header itself: `https` for the analysis's own host (from `REDIRECT_URL`) and any
`*.cyverse.run` host, `http` otherwise (a local `docker run`).

It also starts the daemon and starts it again if it exits. `tests/test-front.mjs` exercises all of
these rules against a stand-in upstream; `tests/test-paseo.sh` repeats them against the real daemon.
The front proxy is about 300 lines of Node standard library with one fixed upstream.

What it does not change:

- **The app port has no login of its own.** Like every VICE app (ttyd, Jupyter, RStudio run the
  same way), it trusts that requests arrive through vice-proxy, and it relies on the platform's
  NetworkPolicies (default-deny ingress between analysis pods, installed by vice-operator) to keep
  port 6767 unreachable from anything else. The image cannot verify this itself: the port must
  listen on the pod address for the kubelet readiness probe, and vice-proxy passes no identity
  header or secret to check. Anything that can connect to the port directly gets owner access,
  terminals included. Outside VICE, publish it on loopback only, as `make run*` does, or set a
  daemon password first (`paseo daemon set-password`).
- Someone you share the analysis with gets the same owner access as you, as in every VICE app.
- A folder named `public` in `~/data-store` is served by Paseo at `/public/`.

### How the AI VERDE key reaches an agent

Paseo gives agents the daemon's environment, and the daemon starts before you have typed a key. So:

- `aiverde-setup` is the MESA CLI script, unchanged, followed by **`paseo-aiverde-sync`**. The sync
  lists your models, makes one small request each to the gateway's Messages and Responses routes,
  writes the model list into OpenCode's `aiverde` provider, enables the providers that can work,
  points title/branch-name generation at the default model, reloads the daemon and makes it start a
  new OpenCode server.
- The AI VERDE providers run their CLI through **`aiverde-exec`**, which reads
  `~/.config/aiverde/env` at each launch and passes on only what that CLI needs:

  | CLI | Receives | Without a key |
  |---|---|---|
  | `opencode` | `LLM_API_KEY` | starts anyway (Ollama on GPU images) |
  | `claude` | `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL`; `ANTHROPIC_API_KEY` and `ANTHROPIC_MODEL` removed | exits with a hint |
  | `codex` | `OPENAI_API_KEY` | exits with a hint |
  | `goose` | `OPENAI_API_KEY`, `OPENAI_HOST`, `OPENAI_BASE_PATH`, `GOOSE_PROVIDER`, `GOOSE_MODEL` | exits with a hint |

The key is never in the image, in `~/.paseo/config.json`, or in any provider that does not use the
wrapper. (`codex-aiverde` carries the literal placeholder `set-by-aiverde-exec`: Paseo only tells
Codex to read `OPENAI_API_KEY` when the provider config has that name.) claude-code-router is not
used: its current release cannot be driven non-interactively and rewrites `~/.claude/settings.json`.

### Network

With the seed config the daemon contacts nothing at start-up: `tests/test-paseo.sh` runs a copy with
no network for a minute. On demand it can reach: your LLM endpoints (`llm-api.cyverse.ai`, or the
vendors' APIs for your own logins), `plugins.paseo.sh` when the plugin directory is opened, the
agent CLIs' own update checks, and `relay.paseo.sh` only after you enable pairing. The browser loads
the changelog from `raw.githubusercontent.com` when you open it.

## Build, test, publish

Needs Docker with buildx; the tests also need `curl`, `python3`, and Node 20+ for `test-front`.

```bash
make build build-sandbox            # :latest, :sandbox        (+ :0.20.2-r2, :0.20.2-r2-sandbox)
make build-gpu build-gpu-sandbox    # :gpu, :gpu-sandbox       (+ :0.20.2-r2-gpu, ...)
make test-all                       # front proxy rules, CPU image, key flow, sandbox
make test-gpu test-gpu-sandbox      # needs an NVIDIA GPU for the GPU checks (GPU=<index>)
make run-sandbox                    # http://127.0.0.1:6767, loopback only: no login outside VICE
make help
```

### Tests

| Command | What it proves | Needs |
|---|---|---|
| `make test-front` | the front proxy's rules, 54 cases, against a stand-in upstream | Node |
| `make test` (`ci/test-cpu.sh`) | static checks with no network (including each agent CLI's `--version`); then started as VICE starts it: readiness, `wss` hint, Host and Origin checks, `/mcp/agents` closed from outside and open on loopback, relay and speech off, a terminal runs, `paseo daemon stop` is survived, every process is UID 1000, the metrics beacon writes `MESA_METRICS` lines to the container log (one process), a copy with no network stays healthy | Docker |
| `make test-keyflow` | `aiverde-setup` against a mock gateway inside the container: providers switch on and off with what the gateway supports, the key is stored only in the env file, and one turn each of OpenCode, Goose, Claude Code and Codex reaches the mock carrying the key (never the placeholder); a changed key reaches OpenCode without a daemon restart | Docker |
| `make test-sandbox` | `sandbox/test-sandbox.sh` (no sudo, no setuid, no file capabilities, no root process), then the runtime test again | Docker |
| `tests/test-aiverde-live.sh` | what the **real** gateway does with your key: chat completions, Messages and Responses, with tools and streaming | **you**, with a key |

```bash
read -rs LLM_API_KEY && export LLM_API_KEY     # paste the key, press Enter
tests/test-aiverde-live.sh                     # prints one line per request, never the key
```

### Tags and revisions

Rolling tags `latest`, `gpu`, `sandbox`, `gpu-sandbox`, and pinned tags
`<paseo version>-r<revision>[-gpu|-sandbox|-gpu-sandbox]`, e.g. `0.20.2-r2-sandbox`. The DE pulls the
image at every launch, and a DE tool version must always mean the same image content. So when the
image changes without a Paseo bump (a base digest, a script, the seed config), **bump
`MESA_PASEO_REVISION` in `latest/Dockerfile`**, rebuild, `make de-specs`, push, and add the new tool
version to the existing DE app. Tags `v2.0.0*` are reserved for the signed release pipeline.

`make push push-sandbox push-gpu push-gpu-sandbox` publish to Harbor (`docker login harbor.cyverse.org`
first). Nothing else in this repo pushes anywhere.

### Updating Paseo or the base

```bash
# 1. latest/locks/npm/package.json: the two @getpaseo versions; latest/Dockerfile: PASEO_VERSION, revision r1
make relock          # base digests + the three npm locks; fails if a new package brings an install script
make build test-all
```

Copilot and Pi: change the exact versions in `latest/locks/agents/package.json`, then `make relock`.
Oh My Pi and Muse Code: change the `*_VERSION` and `*_SHA256` pair in `latest/Dockerfile`.
The checksums come from the publishers: `SHA256SUMS.txt` of the
[oh-my-pi release](https://github.com/can1357/oh-my-pi/releases); the `x86_linux` entry of the
release manifest that `https://api.meta.ai/muse-code/channels/muse-stable` points to. A bump of any of them is
a new image revision.

The build fails, on purpose, when: the new Paseo needs a newer Claude Code than its own Agent SDK
brings; the base image's OpenCode is not the version `latest/locks/opencode-plugin` was made for; the OpenCode SDK version changed (check whether upstream's patch is still needed, then update
or delete `latest/patches/`); a seed key is no longer in Paseo's schema; or the base image lost one
of the MCP servers or the metrics beacon script. `relock.sh` uses the shared helpers from a sibling `../mesa-updater` checkout
until this repo is synced.

## Discovery Environment

Tool specs are in `de/`; `make de-specs` writes the pinned tag into them.

| Setting | CPU apps | GPU apps |
|---|---|---|
| Image | `harbor.cyverse.org/vice/mesa-paseo:<pin>[-sandbox]` | `...:<pin>-gpu[-sandbox]` |
| Port | 6767 | 6767 |
| UID / working directory | 1000 / `/home/jovyan/data-store` | same |
| CPU | up to 32 cores | 4–32 cores |
| Memory | 8–128 GiB | 16–128 GiB |
| GPU | – | 1–4 × NVIDIA A16, `/dev/shm` 4 Gi |
| PIDs limit | 4096 | 4096 |
| Network / tmp | bridge / `skip_tmp_mount` | same |

The CPU, memory and GPU limits are those of the other MESA DE tools. If they change in the DE, change
`de/tool-*.json` too: a new tool version is created from these files, not from the live tool.

The PIDs limit is 4096 rather than the fleet's 1024 because Paseo runs many processes: with no agent
running the test container peaks around 700 tasks, and after one short turn each of four agents it
stood above 1000 (each agent is a CLI plus its MCP server children). `tests/test-paseo.sh` and
`tests/test-keyflow.sh` print the measured counts.

Registering (you run this; credentials come from your shell's environment, never from this repo):

```bash
# as a DE admin: every variant asks for more than the user tools API stores (over 16 GiB, or a GPU)
export VICE_INTEGRATOR_USERNAME=... VICE_INTEGRATOR_PASSWORD=... DE_IMPLEMENTOR_EMAIL=...
python3 de/register.py --admin --dry-run          # default: --variant sandbox
python3 de/register.py --admin                    # tool + private app "MESA Paseo Sandbox"
python3 de/register.py --admin --variant gpu-sandbox
python3 de/register.py --admin --variant cpu      # the sudo pair, when you want it
```

The same command moves the apps to a new image revision. After `make de-specs` and the pushes, it
creates the new tool version (e.g. `mesa-paseo-sandbox 0.20.2-r2-sandbox`) and adds it as a new
version of the existing app (the public one, else your private one), so the app id and its older
versions stay and new launches use the new one. Run it as a DE admin with `--all --admin`: the
tools need `/admin/tools`, and adding a version to a public app may be refused to other accounts.
Check with `--dry-run` first; it lists each app's versions and the tool its latest version runs.

Apps are created private. On the first launch of the private Sandbox app, check: the UI loads and
connects (no "add host" screen); a terminal opens; `aiverde-setup`; an OpenCode agent on an AI VERDE
model; a `mesa` MCP call against your Data Store; `cyverse-login`. Two things are worth noting then,
because the platform documentation does not say: what happens to the analysis if the container
exits, and whether the contents of `~/data-store` are uploaded when the analysis ends.

MESA Portal, after the apps are public: add `('paseo', '/static/images/apps/paseo.svg')` to
`APP_LOGO_MAP` and `paseo` to the development keywords in `portal/services/app_catalog.py`, add the
logo file, then `import_de_apps --category Sandboxes --featured --name "MESA Paseo Sandbox"` and
`link_app_variants` (it pairs `MESA Paseo Sandbox` with `MESA Paseo Sandbox (GPU)` by name).

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| The UI shows no host / an "add host" screen | The first connection attempt timed out (2.5 s), or your CyVerse session expired, which turns the WebSocket into a sign-in redirect. Reload the page. |
| "Paseo is starting…" page | The daemon is (re)starting; the page reloads itself. If it stays: `docker logs` / the analysis log shows why the daemon exits, usually a hand-edited `~/.paseo/config.json` that Paseo's schema rejects. |
| An agent fails with "Timed out refreshing OpenCode" | OpenCode is installing something at start-up. In this image that should not happen; check that `~/.config/opencode/node_modules/@opencode-ai/plugin` exists and matches `opencode --version`. |
| Goose never starts | An extension is waiting for a sign-in. `formation` is off for that reason; an extension you added may do the same. |
| An AI VERDE provider is missing or off | Run `aiverde-setup` (or `paseo-aiverde-sync`) and read the summary; `paseo provider ls` shows the state. |
| OpenCode agents fail with 401 after a key change | Run `paseo-opencode-refresh`; start a new agent. |
| "Update Claude Code to … or later" | `claude` on the daemon's `PATH` is not `/opt/paseo/bin/claude`. Do not put another `claude` ahead of it. |
| `formation` / `irods-auth` not authenticated | Sign in from a terminal; agents cannot. |
| `paseo` says the target is ambiguous | `PASEO_HOST` is set in your shell; unset it. |

## Release pipeline

The repo is laid out for the [mesa-updater](https://github.com/idss-mesa/mesa-updater) pipeline
(`mesa.env`, `VERSION`, `latest/locks`, `ci/test-cpu.sh`, `sandbox/`, hadolint and Trivy configs) but
is not on it yet: images are built and pushed from a workstation with the Makefile. To adopt it, run
`../mesa-updater/sync.sh` for this repo (fills `ci/`), add `ci/pins.tsv`, `sbom/` and the two
workflows. One change is needed in mesa-updater first: `release.py` assumes a repo's `gpu` variant
builds on that repo's own CPU image, while here it builds on `mesa-cli:gpu`.

## Licenses

This repository: MIT (see `LICENSE`). Paseo: Apache-2.0, © its authors; the file in
`latest/patches/` is copied from the Paseo repository under that license. The agent CLIs keep their
own licenses and terms.
