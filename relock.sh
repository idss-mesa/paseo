#!/usr/bin/env bash
# Regenerate the pins of this repo (`make relock`): the two mesa-cli base
# digests in latest/Dockerfile, the npm lock for Paseo, the npm lock for the
# agent CLIs this image adds (Copilot, Pi), and the npm lock for the plugin
# runtime of the OpenCode that the base image ships.
#
# Not regenerated here: the Oh My Pi and Muse Code downloads. Their
# version and sha256 are ARGs in latest/Dockerfile (README "Updating").
#
# The helpers are the shared mesa-updater ones. Until this repo is synced
# (mesa-updater/sync.sh copies them into ci/), they are read from a sibling
# checkout; set MESA_UPDATER to point somewhere else. Needs docker; crane is
# used when installed, `docker buildx imagetools` otherwise.
set -euo pipefail
cd "$(dirname "$0")"

lib=ci/relock-lib.sh
[ -r "$lib" ] || lib="${MESA_UPDATER:-../mesa-updater}/ci/relock-lib.sh"
[ -r "$lib" ] || { echo "relock: no relock-lib.sh in ci/ or ${MESA_UPDATER:-../mesa-updater}/ci/" >&2; exit 1; }
# shellcheck source=/dev/null
. "$lib"
export MESA_ARCHES=amd64

if ! command -v crane >/dev/null 2>&1; then
  # relock-lib only calls `crane digest IMAGE`
  crane() {
    [ "$1" = digest ] || { echo "relock: crane $1 needs the real crane" >&2; return 2; }
    docker buildx imagetools inspect "$2" | awk '/^Digest:/ {print $2; exit}'
  }
fi

base_digest latest/Dockerfile BASE_IMAGE
base_digest latest/Dockerfile GPU_BASE_IMAGE

# The lib's npm_lock wants linux/arm64 binaries in the lock as well; the lock
# covers every platform whatever MESA_ARCHES says, so that check holds.
npm_lock latest/locks/npm "$(dockerfile_arg latest/Dockerfile NODE_VERSION)"
# Copilot and Pi: the versions are the exact ones in latest/locks/agents/package.json
npm_lock latest/locks/agents "$(dockerfile_arg latest/Dockerfile NODE_VERSION)"

# OpenCode's plugin runtime (see latest/Dockerfile): @opencode-ai/plugin at
# exactly the version of the OpenCode in the base image, which is asked.
base=$(dockerfile_arg latest/Dockerfile BASE_IMAGE)
opencode_version=$(docker run --rm --network none --user 1000 --entrypoint opencode "$base" --version | tr -d '[:space:]')
case "$opencode_version" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "relock: could not read the OpenCode version from $base (got '$opencode_version')" >&2; exit 1 ;;
esac
mkdir -p latest/locks/opencode-plugin
printf '{\n  "name": "mesa-paseo-opencode-plugin",\n  "private": true,\n  "dependencies": {\n    "@opencode-ai/plugin": "%s"\n  }\n}\n' \
  "$opencode_version" > latest/locks/opencode-plugin/package.json
npm_lock latest/locks/opencode-plugin "$(dockerfile_arg latest/Dockerfile NODE_VERSION)"
echo "npm    @opencode-ai/plugin $opencode_version (OpenCode in the base image)"

# The image is installed with `npm ci --ignore-scripts`. That is only sound
# while the packages that have an install script are the ones the Dockerfile
# deals with: node-pty (prebuilt binary, tested at build), esbuild and
# msgpackr-extract (not used at runtime); for the agent CLIs, protobufjs (its
# script only prints a version note).
python3 - <<'PY'
import json, sys
expected = {
    "latest/locks/npm/package-lock.json": ["esbuild", "msgpackr-extract", "node-pty"],
    "latest/locks/agents/package-lock.json": ["protobufjs"],
    "latest/locks/opencode-plugin/package-lock.json": ["msgpackr-extract"],
}
for path, want in expected.items():
    lock = json.load(open(path))
    scripts = sorted({k.rsplit("node_modules/", 1)[-1] for k, v in lock["packages"].items() if v.get("hasInstallScript")})
    print("npm    install scripts in %s (ignored at build): %s" % (path.split("/")[2], ", ".join(scripts)))
    if scripts != want:
        sys.exit(f"relock: the packages with install scripts changed in {path} (expected {want}); "
                 "read the new ones and update latest/Dockerfile and this check")
PY
