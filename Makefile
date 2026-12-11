# Build entry points used by CI (docs/architecture.md "Build outputs").
#   make oci        toolbox-oci:$(VERSION)
#   make wsl        dist/toolbox-wsl-$(VERSION).wsl (+ .sha256)
#   make packages   dist/packages/*.deb
#   make test       tests/image/ against toolbox-oci:$(VERSION) and the exported rootfs
#   make lint       shellcheck on every shell script
#   make clean      remove dist/ and the local images of this version
#
# Optional variables:
#   BUILD_CA=<pem>          extra CA bundle for a TLS-intercepting proxy (build-time secret only)
#   BUILD_NETWORK=host      docker build network (needed when the proxy listens on localhost)
#   APT_BASE_URL=<url>      snapshot mirror (default http://snapshot.ubuntu.com/ubuntu)
#   ORG_CONFIG_DIR=<dir>    build devbox-org-config from this config/ folder (IT variant)
#   HTTPS_PROXY / https_proxy are forwarded as build arguments when set.

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c

VERSION := $(shell cat VERSION)
GIT_SHA := $(shell git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)
SOURCE_DATE_EPOCH ?= $(shell git log -1 --format=%ct 2>/dev/null || echo 0)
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
DOCKER_BUILD := DOCKER_BUILDKIT=1 $(DOCKER) build -f build/Containerfile $(BUILD_ARGS)

.PHONY: all oci wsl packages test lint clean

all: oci wsl packages

oci:
	$(DOCKER_BUILD) --target toolbox-oci -t $(OCI_IMAGE) .

packages:
	rm -rf dist/packages
	$(DOCKER_BUILD) --target packages --output type=local,dest=dist/.packages-out .
	mkdir -p dist/packages
	mv dist/.packages-out/out/*.deb dist/packages/
	rm -rf dist/.packages-out
	(cd dist/packages && sha256sum *.deb > SHA256SUMS)
	ls -l dist/packages

wsl:
	$(DOCKER_BUILD) --target toolbox-wsl -t $(WSL_IMAGE) .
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

lint:
	shellcheck -x $$(grep -rlE '^#!/bin/(ba)?sh|shellcheck shell=' build packages tests/image | grep -vE '\.(py|md)$$')

clean:
	rm -rf dist
	-$(DOCKER) rmi $(OCI_IMAGE) $(WSL_IMAGE) 2>/dev/null
