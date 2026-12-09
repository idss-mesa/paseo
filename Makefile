# MESA Paseo images. `latest/` builds the CPU image on mesa-cli:latest and the
# GPU image on mesa-cli:gpu (one Dockerfile, the base swapped); `sandbox/`
# layers the AI Sandbox lockdown on either. linux/amd64 only.
platform = linux/amd64
repo = harbor.cyverse.org/vice/mesa-paseo

# Pinned tags are <paseo version>-<revision>[-variant]. Bump `revision` in
# latest/Dockerfile on every push of changed content for the same Paseo
# version: a DE tool version must never point at different image content.
paseo_version := $(shell sed -n 's/^ARG PASEO_VERSION=//p' latest/Dockerfile)
revision := $(shell sed -n 's/^ARG MESA_PASEO_REVISION=//p' latest/Dockerfile)
pin = $(paseo_version)-$(revision)

# Digest-pinned bases, both kept in latest/Dockerfile (`make relock` re-resolves them)
cpu_base := $(shell sed -n 's/^ARG BASE_IMAGE=//p' latest/Dockerfile)
gpu_base := $(shell sed -n 's/^ARG GPU_BASE_IMAGE=//p' latest/Dockerfile)

.PHONY: help relock pull-base de-specs
help:             ## list the targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*## /\t/' | expand -t 20

relock:           ## re-resolve the base digests and regenerate the npm lock; needs docker and a ../mesa-updater checkout
	./relock.sh

pull-base:        ## fetch the two pinned mesa-cli bases
	docker pull "$(cpu_base)"
	docker pull "$(gpu_base)"

de-specs:         ## write the pinned tag into de/tool-*.json (version and image tag)
	python3 de/set-version.py "$(pin)"

# ---- images ----------------------------------------------------------------
.PHONY: build build-gpu build-sandbox build-gpu-sandbox build-all
build:            ## CPU image -> :latest and :<pin>
	docker buildx build --rm --platform "$(platform)" -t "$(repo):latest" -t "$(repo):$(pin)" --load latest/

build-gpu:        ## GPU image (mesa-cli:gpu base) -> :gpu and :<pin>-gpu
	docker buildx build --rm --platform "$(platform)" --build-arg BASE_IMAGE="$(gpu_base)" \
		-t "$(repo):gpu" -t "$(repo):$(pin)-gpu" --load latest/

build-sandbox:    ## :sandbox from the local :latest
	docker buildx build --rm --platform "$(platform)" --build-arg BASE_IMAGE="$(repo):latest" \
		-t "$(repo):sandbox" -t "$(repo):$(pin)-sandbox" --load sandbox/

build-gpu-sandbox: ## :gpu-sandbox from the local :gpu
	docker buildx build --rm --platform "$(platform)" --build-arg BASE_IMAGE="$(repo):gpu" \
		-t "$(repo):gpu-sandbox" -t "$(repo):$(pin)-gpu-sandbox" --load sandbox/

build-all: build build-sandbox build-gpu build-gpu-sandbox ## all four images

# ---- tests (no registry, no credentials; see README "Tests") ----------------
.PHONY: test test-gpu test-sandbox test-gpu-sandbox test-keyflow test-keyflow-gpu test-front test-all
sandbox_env = SANDBOX_PORT=6767 SANDBOX_PATH=/

test-front:       ## front proxy rules against a stand-in upstream (host node, no docker)
	node tests/test-front.mjs

test:             ## CPU image: static checks, then started as VICE starts it
	ci/test-cpu.sh "$(repo):latest"

test-gpu:         ## GPU image: the same, plus the GPU checks when a GPU is present (GPU=<index>)
	tests/test-paseo.sh "$(repo):gpu" gpu

test-sandbox:     ## lockdown checks, then the full runtime test on :sandbox
	$(sandbox_env) sandbox/test-sandbox.sh "$(repo):sandbox"
	tests/test-paseo.sh "$(repo):sandbox"

test-gpu-sandbox: ## the same on :gpu-sandbox
	$(sandbox_env) sandbox/test-sandbox.sh "$(repo):gpu-sandbox"
	tests/test-paseo.sh "$(repo):gpu-sandbox" gpu

test-keyflow:     ## aiverde-setup -> providers, against a mock gateway inside the container (IMAGE=... to pick one)
	tests/test-keyflow.sh "$(or $(IMAGE),$(repo):latest)"

test-all: test-front test test-keyflow test-sandbox ## everything that needs no GPU

# ---- publish (Harbor login required; not run by any other target) -----------
.PHONY: push push-gpu push-sandbox push-gpu-sandbox
push:
	docker push "$(repo):$(pin)"
	docker push "$(repo):latest"

push-gpu:
	docker push "$(repo):$(pin)-gpu"
	docker push "$(repo):gpu"

push-sandbox:
	docker push "$(repo):$(pin)-sandbox"
	docker push "$(repo):sandbox"

push-gpu-sandbox:
	docker push "$(repo):$(pin)-gpu-sandbox"
	docker push "$(repo):gpu-sandbox"

# ---- run locally -------------------------------------------------------------
# Loopback only: outside VICE (whose vice-proxy does the login) the UI has no
# login at all. Remote host: ssh -L 6767:127.0.0.1:6767 <host>, then http://127.0.0.1:6767
.PHONY: run run-sandbox run-gpu
run:              ## :latest on http://127.0.0.1:6767
	docker run --rm --stop-timeout 30 -p 127.0.0.1:6767:6767 -e IPLANT_USER=$$USER "$(repo):latest"

run-sandbox:      ## :sandbox on http://127.0.0.1:6767
	docker run --rm --stop-timeout 30 --user 1000 -p 127.0.0.1:6767:6767 -e IPLANT_USER=$$USER "$(repo):sandbox"

run-gpu:          ## :gpu on http://127.0.0.1:6767
	docker run --rm --stop-timeout 30 --gpus all -p 127.0.0.1:6767:6767 -e IPLANT_USER=$$USER "$(repo):gpu"

# ---- mesa-updater pipeline (after `mesa-updater/sync.sh` has filled ci/) -----
.PHONY: ci-check ci-build ci-test ci-sbom
ci-check ci-build ci-test ci-sbom:
	@test -x ci/mesa-ci.sh || { echo "ci/mesa-ci.sh is not here yet: run ../mesa-updater/sync.sh $(CURDIR) (README 'Release pipeline')"; exit 1; }
	ci/mesa-ci.sh $(@:ci-%=%)
