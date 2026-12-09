# MESA Paseo — agent notes

You are running inside **MESA Paseo**, a CyVerse VICE app: the Paseo daemon and web UI on the MESA CLI image, as user `jovyan` (UID 1000). Paseo started you; other agents may be running next to you in the same container.

## Documentation

MESA documentation is indexed for agents at **https://idss-mesa.github.io/docs/llms.txt** (the whole corpus in one file: https://idss-mesa.github.io/docs/llms-full.txt). Read it before answering questions about the MESA Portal, the MESA apps, the MCP servers, CyVerse credentials or troubleshooting. If `*.github.io` is blocked, the raw sources are at `https://raw.githubusercontent.com/idss-mesa/docs/main/docs/<path>.md`.

Paseo: https://paseo.sh/docs (CLI: `paseo --help`).

## Where files live

| Path | What it is | Kept after the analysis ends? |
| --- | --- | --- |
| `/data-store/iplant/home/$IPLANT_USER` | the user's CyVerse Data Store (iRODS, network mount) | yes |
| `~/data-store` | local working volume of this analysis; `~/data-store/home` and `~/data-store/data` link into the Data Store | only what is under the links |
| `~` (home), `~/work`, `~/.paseo` (Paseo state, worktrees) | container disk | no |

- Write results that must be kept under `/data-store/iplant/home/$IPLANT_USER/`, or copy them there with `gocmd put`.
- Clone git repositories onto local disk (`~/work/<name>` or `~/data-store/<name>`), **not** under `~/data-store/home/...`: that is a network mount, and Paseo polls git and writes worktree metadata into `.git`. Push to a remote to keep the history.
- Paseo worktrees are under `~/.paseo/worktrees` (local disk).

## MCP servers registered here

| Server | What it does | Needs |
| --- | --- | --- |
| `paseo` | Paseo's own tools: create and message other agents, terminals, schedules, worktrees | nothing |
| `irods` | CyVerse Data Store, anonymous public endpoint (public data under `/iplant/home/shared`) | nothing |
| `mesa` | mesa-mcp + mesa-ducklake: Data Store, ontology AVUs, DataCite, DuckLake metadata history (DuckDB 2) | the user's data: `cyverse-login` in a terminal first |
| `filesystem` | files under `~/work` and `~/data-store` | nothing |
| `formation` | CyVerse's hosted Formation server: launch DE apps, manage analyses | a browser sign-in the user does from a terminal; shows as unauthenticated until then. Switched off in Goose, which would wait for the sign-in and never start |
| `irods-auth` (Claude Code) | Data Store with the user's identity | `claude mcp login irods-auth` from a terminal |

Agents started by Paseo are headless: you cannot complete an OAuth sign-in yourself. If a server reports that it is not authenticated, tell the user which command to run in a Paseo terminal.

## Tools on PATH

`gocmd` (iRODS), `cyverse-login`, `duckdb`, `mesa-ducklake`, `gh`, `git`, `aws`; `paseo` is the Paseo CLI.

Python: the default is conda `base` (`python`, with the `duckdb` module). GDAL, PDAL and GeoPandas are in the `geospatial` conda environment, which is not active by default: run `conda run -n geospatial <command>`, or `source /opt/conda/etc/profile.d/conda.sh && conda activate geospatial` in a shell.

## Models

- **AI VERDE** (CyVerse's LLM gateway, `https://llm-api.cyverse.ai`): the user runs `aiverde-setup` once in a terminal. That enables the Paseo providers `opencode` (models `aiverde/...`), `goose`, and, when the gateway supports them for the user's key, `claude-aiverde` and `codex-aiverde`. The key is in `~/.config/aiverde/env` (mode 600). Never print it, copy it, or put it in a file, commit, log or prompt.
- **Local GPU models** (GPU images only): `ollama-setup` pulls a model; providers `opencode` (models `ollama/...`) and `claude-ollama`.
- The plain `claude` and `codex` providers use the user's own Anthropic / OpenAI login.

## Rules of this image

- Do **not** run `paseo daemon stop`. The daemon is this app; it is started again automatically, but every running agent turn is cut off. `paseo daemon restart` restarts it and keeps terminals.
- Do not enable the Paseo relay, create pairing links, or change `daemon.relay`, `daemon.hostnames`, `daemon.cors` or the daemon password in `~/.paseo/config.json` unless the user asks for exactly that. A pairing link gives its holder this session without the CyVerse sign-in.
- On the images whose name does not end in `Sandbox`, `sudo` works without a password. Do not use it unless the user asks. On the Sandbox images (`MESA_SANDBOX=1`) there is no sudo and no way to become root.
- Port 6767 is the app (a small proxy in front of the daemon on 127.0.0.1:6768). Other ports of this container are not reachable from the user's browser.
