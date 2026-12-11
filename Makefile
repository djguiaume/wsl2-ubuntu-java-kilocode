# Build entry points used by CI (docs/architecture.md "Build outputs").
#   make oci        toolbox-oci:$(VERSION)
#   make wsl        dist/toolbox-wsl-$(VERSION).wsl (+ .sha256)
#   make packages   dist/packages/*.deb
#   make test       tests/image/ against toolbox-oci:$(VERSION) and the exported rootfs (reuses dist/)
#   make bundle     dist/devbox-bundle-$(VERSION).zip (reuses dist/, does not rebuild)
#   make lint       shellcheck on every shell script
#   make clean      remove dist/ and the local images of this version
#
# CI runs: make packages; make oci; make wsl; make test; make bundle (in that order).
#
# Optional variables:
#   BUILDX_FLAGS=<flags>    appended to every `docker buildx build` (CI: cache, labels, --metadata-file)
#   GIT_SHA, SOURCE_DATE_EPOCH  taken from the environment when set (default: from git)
#   BUILD_CA=<pem>          extra CA bundle for a TLS-intercepting proxy (build-time secret only)
#   BUILD_NETWORK=host      docker build network (needed when the proxy listens on localhost)
#   APT_BASE_URL=<url>      snapshot mirror (default http://snapshot.ubuntu.com/ubuntu)
#   ORG_CONFIG_DIR=<dir>    build devbox-org-config from this config/ folder (IT variant)
#   HTTPS_PROXY / https_proxy are forwarded as build arguments when set.

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c

VERSION := $(shell cat VERSION)
BUILDX_FLAGS ?=
ifeq ($(origin GIT_SHA),undefined)
GIT_SHA := $(shell git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)
endif
ifeq ($(origin SOURCE_DATE_EPOCH),undefined)
SOURCE_DATE_EPOCH := $(shell git log -1 --format=%ct 2>/dev/null || echo 0)
endif
BUILD_DATE := $(shell date -u -d @$(SOURCE_DATE_EPOCH) +%Y-%m-%dT%H:%M:%SZ)
BASE_IMAGE := ubuntu:26.04@sha256:$(shell sed -n 's/^BASE_IMAGE_SHA256=//p' build/versions.env)

DOCKER ?= docker
OCI_IMAGE ?= toolbox-oci:$(VERSION)
WSL_IMAGE ?= toolbox-wsl:$(VERSION)
WSL_FILE := dist/toolbox-wsl-$(VERSION).wsl

comma := ,
PROXY := $(or $(https_proxy),$(HTTPS_PROXY))
BUILD_ARGS := --build-arg VERSION=$(VERSION) --build-arg GIT_SHA=$(GIT_SHA) \
	--build-arg BUILD_DATE=$(BUILD_DATE) --build-arg SOURCE_DATE_EPOCH=$(SOURCE_DATE_EPOCH) \
	$(if $(PROXY),--build-arg https_proxy=$(PROXY)) \
	$(if $(APT_BASE_URL),--build-arg APT_BASE_URL=$(APT_BASE_URL)) \
	$(if $(BUILD_CA),--secret id=build_ca$(comma)src=$(BUILD_CA)) \
	$(if $(BUILD_NETWORK),--network $(BUILD_NETWORK)) \
	$(if $(ORG_CONFIG_DIR),--build-context orgconfig=$(ORG_CONFIG_DIR) --build-arg ORG_BUILD=1)
# `docker buildx build` works with the default docker driver and with docker-container (CI);
# --load puts the image into the local docker store in both cases.
DOCKER_BUILD = $(DOCKER) buildx build -f build/Containerfile $(BUILD_ARGS)
BUNDLE_NAME := devbox-bundle-$(VERSION)
BUNDLE_ZIP := dist/$(BUNDLE_NAME).zip

.PHONY: all oci wsl packages test bundle lint clean

all: packages oci wsl test bundle

oci:
	$(DOCKER_BUILD) --target toolbox-oci -t $(OCI_IMAGE) --load $(BUILDX_FLAGS) .

packages:
	rm -rf dist/packages
	$(DOCKER_BUILD) --target packages --output type=local,dest=dist/.packages-out $(BUILDX_FLAGS) .
	mkdir -p dist/packages
	mv dist/.packages-out/out/*.deb dist/packages/
	rm -rf dist/.packages-out
	(cd dist/packages && sha256sum *.deb > SHA256SUMS)
	ls -l dist/packages

wsl:
	$(DOCKER_BUILD) --target toolbox-wsl -t $(WSL_IMAGE) --load $(BUILDX_FLAGS) .
	mkdir -p dist
	cid=$$($(DOCKER) create $(WSL_IMAGE)); \
	trap '$(DOCKER) rm -f $$cid >/dev/null' EXIT; \
	$(DOCKER) export $$cid | $(DOCKER) run --rm -i --network none \
		-e SOURCE_DATE_EPOCH=$(SOURCE_DATE_EPOCH) -e OUT_UID=$$(id -u) -e OUT_GID=$$(id -g) \
		-v $(CURDIR)/build/scripts/normalise-rootfs.sh:/normalise-rootfs.sh:ro \
		-v $(CURDIR)/dist:/out $(BASE_IMAGE) /normalise-rootfs.sh /out/$(notdir $(WSL_FILE))
	cat $(WSL_FILE).sha256

test:
	VERSION=$(VERSION) OCI_IMAGE=$(OCI_IMAGE) WSL_FILE=$(WSL_FILE) BASE_IMAGE=$(BASE_IMAGE) \
		SOURCE_DATE_EPOCH=$(SOURCE_DATE_EPOCH) TEST_CA=$(BUILD_CA) TEST_PROXY=$(PROXY) \
		TEST_NETWORK=$(BUILD_NETWORK) tests/image/run.sh

# Offline installation bundle (docs/architecture.md "Bundle"). Uses the .wsl already in dist/.
bundle:
	test -f $(WSL_FILE) || { echo "missing $(WSL_FILE): run make wsl first" >&2; exit 1; }
	rm -rf dist/.bundle $(BUNDLE_ZIP)
	mkdir -p dist/.bundle/$(BUNDLE_NAME)
	cp installer/Install-DevBox.ps1 installer/DevBox.psm1 installer/Seal-DevBoxBundle.ps1 dist/.bundle/$(BUNDLE_NAME)/
	cp $(WSL_FILE) dist/.bundle/$(BUNDLE_NAME)/
	cp -R schemas dist/.bundle/$(BUNDLE_NAME)/schemas
	cp -R config-templates dist/.bundle/$(BUNDLE_NAME)/config
	cd dist/.bundle/$(BUNDLE_NAME) && find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort \
		| xargs -d '\n' sha256sum > SHA256SUMS
	find dist/.bundle -exec touch -h -d @$(SOURCE_DATE_EPOCH) {} +
	cd dist/.bundle && find $(BUNDLE_NAME) -print | LC_ALL=C sort | TZ=UTC zip -X -q -D -@ ../$(BUNDLE_NAME).zip
	rm -rf dist/.bundle
	(cd dist && sha256sum $(BUNDLE_NAME).zip > $(BUNDLE_NAME).zip.sha256)
	ls -l $(BUNDLE_ZIP)

lint:
	ci/shellcheck.sh build packages tests

clean:
	rm -rf dist
	-$(DOCKER) rmi $(OCI_IMAGE) $(WSL_IMAGE) 2>/dev/null
