SHELL := /bin/bash

VERSION ?= dev
DIST_DIR ?= dist
APP_VERSION := $(if $(filter dev,$(VERSION)),0.0.0,$(VERSION))

.PHONY: help test build check site-check install-local clean release-tag release-mac

help:
	@echo "griphook command runner"
	@echo ""
	@echo "  make check                    - tests, a signed app build, docs check"
	@echo "  make build                    - build dist/Griphook.app for this Mac"
	@echo "  make install-local            - link ~/.local/bin/griphook to the local build"
	@echo "  make release-tag VERSION=x.y.z - tag and push; GitHub Actions publishes"
	@echo "  make release-mac VERSION=x.y.z - publish a pushed tag from this Mac"

test:
	@swift test

build:
	@GRIPHOOK_VERSION=$(APP_VERSION) apps/build.sh $(DIST_DIR)/Griphook.app

site-check:
	@cd docs && bun run check

check: test build site-check
	@git diff --check

install-local: build
	@mkdir -p $$HOME/.local/bin
	@ln -sfn "$(CURDIR)/$(DIST_DIR)/Griphook.app/Contents/MacOS/griphook" $$HOME/.local/bin/griphook
	@echo "Linked griphook into $$HOME/.local/bin"

clean:
	@rm -rf $(DIST_DIR) .build

release-tag:
	@test -n "$(VERSION)" && test "$(VERSION)" != "dev" || (echo "Usage: make release-tag VERSION=x.y.z" && exit 1)
	@git tag "v$(VERSION)"
	@git push origin "v$(VERSION)"

release-mac:
	@scripts/release-mac.sh "$(VERSION)"
