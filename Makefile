SHELL := /usr/bin/env bash
VERSION ?= $(shell tr -d '[:space:]' < VERSION)

.PHONY: help dev format lint build test perf check probe probe-paired probe-isolated hooks clean app dmg release render editor check-editor canvas check-canvas tokens check-tokens audit-chat
ORCA_REPO ?= $(if $(wildcard ../orca-repo/src/shared),../orca-repo,$(HOME)/code/opensources/orca-repo)

help:
	@echo "Forcas (v$(VERSION)) — macOS companion for Orca"
	@echo ""
	@echo "Quality & Verification:"
	@echo "  make dev           Run Forcas in hot-reload dev mode (Vite HMR + Swift rebuild)"
	@echo "  make format        Format all Swift sources with swift-format"
	@echo "  make lint          Run swift-format lint (--strict)"
	@echo "  make build         Build Forcas and its libraries (-warnings-as-errors)"
	@echo "  make app           Package and verify dist/Forcas.app"
	@echo "  make dmg           Create a disk image"
	@echo "  make release       Verify and publish a DMG to GitHub Releases (DRY_RUN=1 to build only)"
	@echo "  make render        Render light and dark views offscreen under /tmp/forcas-v2-verify"
	@echo "  make editor        Rebuild the offline CodeMirror bundle (npm)"
	@echo "  make check-editor  Rebuild the editor bundle elsewhere and compare it (npm)"
	@echo "  make canvas        Rebuild the chat page from Web/canvas (npm)"
	@echo "  make check-canvas  Rebuild the chat page elsewhere, compare it and test it (npm, elyx)"
	@echo "  make tokens        Regenerate colors and icons from design/elyx (npm, elyx)"
	@echo "  make check-tokens  Regenerate colors and icons elsewhere and compare them (npm, elyx)"
	@echo "  make audit-chat    Check chat fields, RPCs and the registry against ORCA_REPO"
	@echo "  make probe         Read the local runtime inventory over the Unix socket"
	@echo "  make probe-isolated  Test PTY, port and workspace RPCs on a private loopback Orca runtime"
	@echo "  make test          Run Swift 6 strict concurrency XCTest suites"
	@echo "  make perf          Run release XCTest performance benchmarks (ForcasPerformanceTests)"
	@echo "  make check         Chat audit, lint, Swift 6 -warnings-as-errors and all tests"
	@echo "  make probe-paired  Read existing paired hosts and reconnect to them (counts only)"
	@echo "  make hooks         Install .githooks/pre-commit into local git config"
	@echo "  make clean         Remove .build/ and dist/"

dev:
	@./Scripts/dev.sh

format:
	@./Scripts/format.sh

lint:
	@./Scripts/lint.sh

build:
	@source Scripts/resolve-developer-dir.sh && swift build -Xswiftc -warnings-as-errors

test:
	@./Scripts/run-tests.sh

perf:
	@source Scripts/resolve-developer-dir.sh && swift test -c release -Xswiftc -warnings-as-errors --filter ForcasPerformanceTests

check: audit-chat lint build test

app:
	@./Scripts/build-app.sh

dmg: app
	@./Scripts/build-dmg.sh

release:
	@./Scripts/release.sh

render:
	@FORCAS_RENDER_DIR=/tmp/forcas-v2-verify ./Scripts/run-tests.sh --filter OffscreenTests

editor:
	@./Scripts/build-editor.sh

check-editor:
	@./Scripts/build-editor.sh --check

canvas:
	@./Scripts/build-canvas.sh

check-canvas:
	@./Scripts/build-canvas.sh --check
	@cd Web && npm ci --ignore-scripts --no-audit --no-fund && npm test && npm run --silent contract

tokens:
	@cd Web && npm ci --ignore-scripts --no-audit --no-fund && npm run --silent tokens

check-tokens:
	@cd Web && npm ci --ignore-scripts --no-audit --no-fund && npm run --silent tokens -- --check

audit-chat:
	@python3 Scripts/audit-chat-protocol.py "$(ORCA_REPO)"

probe:
	@source Scripts/resolve-developer-dir.sh && FORCAS_LOCAL_PROBE=read-only swift test -Xswiftc -warnings-as-errors --filter LocalRuntimeProbe

probe-isolated:
	@source Scripts/resolve-developer-dir.sh && python3 Scripts/probe-isolated.py

probe-paired:
	@source Scripts/resolve-developer-dir.sh && FORCAS_PAIRED_PROBE=read-only swift test -Xswiftc -warnings-as-errors --filter 'Paired(Workspace|Companion)Probe'

hooks:
	@./Scripts/install-hooks.sh

clean:
	@rm -rf .build dist
