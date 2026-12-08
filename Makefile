SHELL := /bin/bash

VERSION ?= dev
DIST_DIR ?= dist
APP_VERSION := $(if $(filter dev,$(VERSION)),0.0.0,$(VERSION))

.PHONY: help test build package check site-check install-local clean release-tag

help:
	@echo "griphook command runner"
	@echo ""
	@echo "  make check                    - tests, a signed app build, docs check"
	@echo "  make build                    - build dist/Griphook.app for this Mac"
	@echo "  make package VERSION=x.y.z    - release tarball + .sha256 (Apple silicon)"
	@echo "  make install-local            - symlink the local build into ~/.local/bin"
	@echo "  make release-tag VERSION=x.y.z"

test:
	@swift test

build:
	@GRIPHOOK_VERSION=$(APP_VERSION) apps/build.sh $(DIST_DIR)/Griphook.app

package: build
	@test "$$(lipo -archs $(DIST_DIR)/Griphook.app/Contents/MacOS/griphook)" = arm64
	@tar -C $(DIST_DIR) -czf $(DIST_DIR)/griphook-darwin-arm64.tar.gz Griphook.app
	@cd $(DIST_DIR) && shasum -a 256 griphook-darwin-arm64.tar.gz > griphook-darwin-arm64.tar.gz.sha256
	@cat $(DIST_DIR)/griphook-darwin-arm64.tar.gz.sha256

site-check:
	@cd docs && bun run check

check: test build site-check
	@git diff --check

install-local: build
	@mkdir -p $$HOME/.local/bin
	@ln -sfn "$(CURDIR)/$(DIST_DIR)/Griphook.app" $$HOME/.local/bin/Griphook.app
	@ln -sfn "$$HOME/.local/bin/Griphook.app/Contents/MacOS/griphook" $$HOME/.local/bin/griphook
	@echo "Linked griphook into $$HOME/.local/bin"

clean:
	@rm -rf $(DIST_DIR) .build

release-tag:
	@test -n "$(VERSION)" && test "$(VERSION)" != "dev" || (echo "Usage: make release-tag VERSION=x.y.z" && exit 1)
	@git tag "v$(VERSION)"
	@git push origin "v$(VERSION)"
