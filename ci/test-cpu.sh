#!/usr/bin/env bash
# test-cpu.sh IMAGE — smoke test of the CPU image, under the name
# ci/mesa-ci.sh expects. No GPU, no registry, no credentials.
#
# It is tests/test-paseo.sh: the static checks with no network, then the image
# started as VICE starts it (UID 1000, one port), with the front-proxy rules,
# the WebSocket origin check, the seed defaults and the restart behaviour.
set -euo pipefail
img="${1:?usage: test-cpu.sh IMAGE}"
exec "$(cd "$(dirname "$0")/.." && pwd)/tests/test-paseo.sh" "$img"
