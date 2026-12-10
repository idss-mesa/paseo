#!/bin/bash
# paseo-entry — container entrypoint of the MESA Paseo image.
#
#   tini -> paseo-front.mjs (0.0.0.0:6767) -> Paseo daemon (127.0.0.1:6768)
#
# Runs as UID 1000 with no sudo, so it is the same in the sandbox variants.
# Deliberately no `set -e` / `set -u`: a failing optional step (conda hook,
# .gitconfig copy) must not stop the app from starting. Arguments are ignored.

: "${HOME:=/home/jovyan}"
: "${PASEO_HOME:=$HOME/.paseo}"
export HOME PASEO_HOME
# With PASEO_HOME set, a PASEO_HOST makes every `paseo` call fail as ambiguous.
unset PASEO_HOST

# GPU base: go once through its entrypoint prefix (CUDA forward-compat
# environment, Ollama autostart), which execs back into this script.
if [ -x /usr/local/bin/mesa-gpu-entrypoint ] && [ -z "${MESA_PASEO_GPU_WRAPPED:-}" ]; then
    export MESA_PASEO_GPU_WRAPPED=1
    exec /usr/local/bin/mesa-gpu-entrypoint bash /usr/local/bin/paseo-entry
fi

# MESA analysis-monitor beacon: a MESA_METRICS line every 10 s on the container log
# (the script is the base image's; this entrypoint replaces the one that starts
# it there). After the GPU re-exec above, so it is started once.
if [ -x /usr/local/bin/mesa-metrics.sh ]; then /usr/local/bin/mesa-metrics.sh </dev/null & fi

# iRODS environment for gocmd / mesa-mcp, as the MESA CLI entrypoint writes it
# (`cyverse-login` replaces it later; do not clobber that on a restart).
mkdir -p "$HOME/.irods"
if [ ! -s "$HOME/.irods/irods_environment.json" ]; then
    printf '{"irods_host": "data.cyverse.org", "irods_port": 1247, "irods_user_name": "%s", "irods_zone_name": "iplant"}\n' \
        "${IPLANT_USER:-}" > "$HOME/.irods/irods_environment.json"
fi

# git identity from the Data Store, if the user keeps one there. ~/.aws and
# ~/.ssh are deliberately not copied (MESA 2026-10 security review).
if [ -n "${IPLANT_USER:-}" ] && [ -f "/data-store/iplant/home/$IPLANT_USER/.gitconfig" ] && [ ! -e "$HOME/.gitconfig" ]; then
    cp "/data-store/iplant/home/$IPLANT_USER/.gitconfig" "$HOME/.gitconfig"
fi

# First start: install the seed configuration. Paseo only writes config.json
# when it is missing, so an existing file (a restart) is left alone.
mkdir -p "$PASEO_HOME" && chmod 700 "$PASEO_HOME"
if [ ! -f "$PASEO_HOME/config.json" ]; then
    install -m 600 /etc/mesa/paseo/config.seed.json "$PASEO_HOME/config.json"
fi
# A lock left by a killed container names a PID of the old PID namespace.
[ "$$" = 1 ] && rm -f "$PASEO_HOME/paseo.pid"

# Host allowlist: the seed has .cyverse.run; add this analysis's own host so
# the image also works on a DE whose VICE domain is something else. Values
# from the environment are merged with the config file's.
vice_host=$(printf '%s' "${REDIRECT_URL:-}" | sed -E 's#^[A-Za-z][A-Za-z0-9+.-]*://##; s#[/:?\#].*$##')
case "$vice_host" in
    ''|*[!A-Za-z0-9.-]*) ;;
    *) export PASEO_HOSTNAMES="${PASEO_HOSTNAMES:+$PASEO_HOSTNAMES,}$vice_host" ;;
esac

# Agents get the image's default environment, which is conda `base` (Python
# with duckdb; /opt/conda/bin is on PATH) — the same one a Paseo terminal and a
# MESA CLI terminal start in. MESA_PASEO_CONDA_ENV=geospatial makes the daemon,
# and so every agent, start in another conda env instead.
conda_env=${MESA_PASEO_CONDA_ENV-}
if [ -n "$conda_env" ] && [ -r /opt/conda/etc/profile.d/conda.sh ]; then
    # shellcheck source=/dev/null
    . /opt/conda/etc/profile.d/conda.sh
    conda activate "$conda_env" 2>/dev/null || echo "[mesa-paseo] conda env '$conda_env' not activated" >&2
fi
unset conda_env vice_host

# node by absolute path: a conda activation may have changed PATH.
exec /usr/bin/tini -- /usr/local/bin/node /usr/local/lib/mesa/paseo/paseo-front.mjs
