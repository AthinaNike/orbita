SHELL := /bin/bash

# Default configuration
# The scheme for the CLI package is typically "osaurus-cli" (the package name)
SCHEME_CLI := osaurus-cli
SCHEME_APP := osaurus
CONFIG := Release
PROJECT := App/osaurus.xcodeproj
WORKSPACE := osaurus.xcworkspace
DERIVED := build/DerivedData
XCODEBUILD_FLAGS ?=
ifeq ($(CONFIG),Release)
XCODEBUILD_RELEASE_FLAGS := ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO GCC_OPTIMIZATION_LEVEL=3
else
XCODEBUILD_RELEASE_FLAGS :=
endif

.PHONY: help cli app install-cli serve status test ci-test clean

help:
	@echo "Targets:"
	@echo "  cli            Build CLI ($(SCHEME_CLI)) into $(DERIVED)"
	@echo "  app            Build app ($(SCHEME_APP)) and embed CLI"
	@echo "  install-cli    Install/update /usr/local/bin/osaurus symlink"
	@echo "  serve          Build CLI and start server (use PORT=XXXX, EXPOSE=1)"
	@echo "  status         Check if server is running"
	@echo "  test           Run OsaurusCore package tests via 'swift test'"
	@echo "  ci-test        Reproduce the CI test-core job locally (xcodebuild + xcbeautify)"
	@echo "  clean          Remove DerivedData build output"

cli:
	@echo "Building CLI ($(SCHEME_CLI))…"
	xcodebuild -workspace $(WORKSPACE) -scheme $(SCHEME_CLI) -configuration $(CONFIG) -derivedDataPath $(DERIVED) build -quiet $(XCODEBUILD_RELEASE_FLAGS) $(XCODEBUILD_FLAGS)

app: cli
	@echo "Building app ($(SCHEME_APP))…"
	xcodebuild -workspace $(WORKSPACE) -scheme $(SCHEME_APP) -configuration $(CONFIG) -derivedDataPath $(DERIVED) build -quiet $(XCODEBUILD_RELEASE_FLAGS) $(XCODEBUILD_FLAGS)
	@echo "Embedding CLI into App Bundle (Helpers)…"
	# Copy osaurus-cli to ORBITA.app/Contents/Helpers/osaurus
	mkdir -p "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers"
	cp "$(DERIVED)/Build/Products/$(CONFIG)/osaurus-cli" "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers/osaurus"
	chmod +x "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers/osaurus"
	@echo "Building plugin host helper (osaurus-plugin-host)…"
	xcodebuild -workspace $(WORKSPACE) -scheme osaurus-plugin-host -configuration $(CONFIG) -derivedDataPath $(DERIVED) build -quiet $(XCODEBUILD_RELEASE_FLAGS) $(XCODEBUILD_FLAGS)
	@echo "Embedding plugin host helper into App Bundle (Helpers)…"
	# Killable out-of-process native plugin host (see PluginProcessHost.swift).
	cp "$(DERIVED)/Build/Products/$(CONFIG)/osaurus-plugin-host" "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers/osaurus-plugin-host"
	chmod +x "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers/osaurus-plugin-host"
	@echo "Building workflow code-node helper (osaurus-js-host)…"
	xcodebuild -workspace $(WORKSPACE) -scheme osaurus-js-host -configuration $(CONFIG) -derivedDataPath $(DERIVED) build -quiet $(XCODEBUILD_RELEASE_FLAGS) $(XCODEBUILD_FLAGS)
	@echo "Embedding code-node helper into App Bundle (Helpers)…"
	# JavaScriptCore runner for workflow code nodes (see CodeNodeExecutor.swift).
	cp "$(DERIVED)/Build/Products/$(CONFIG)/osaurus-js-host" "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers/osaurus-js-host"
	chmod +x "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Helpers/osaurus-js-host"
	@echo "Bundling sandbox kernel (Resources/SandboxRuntime)…"
	./scripts/build/fetch_sandbox_kernel.sh "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app/Contents/Resources/SandboxRuntime"
	@echo "Stripping unused GPL LuxTTS G2P data…"
	./scripts/build/strip_luxtts_g2p.sh "$(DERIVED)/Build/Products/$(CONFIG)/ORBITA.app"

install-cli: cli
	@echo "Installing CLI symlink…"
	./scripts/release/install_cli_symlink.sh --dev

serve: install-cli
	@echo "Starting Osaurus server…"
	@if [[ -n "$(PORT)" ]]; then \
		ARGS="$$ARGS --port $(PORT)"; \
	fi; \
	if [[ "$(EXPOSE)" == "1" ]]; then \
		ARGS="$$ARGS --expose"; \
	fi; \
	osaurus serve $$ARGS

status:
	osaurus status

test:
	@echo "Running OsaurusCore tests…"
	swift test --package-path Packages/OsaurusCore

# Mirrors the CI `test-core` execution policy: one xctest worker, the same
# timeout allowances, xcbeautify pipe, and xcresult bundle. Run this locally
# to reproduce a failed CI run without Xcode's parallel-worker starvation.
# After it finishes (pass or fail) you can `open build/Tests.xcresult` to
# get the same Test Navigator UI as Xcode.
ci-test:
	@command -v xcbeautify >/dev/null 2>&1 || { \
		echo "xcbeautify not found. Install with: brew install xcbeautify"; \
		exit 1; \
	}
	@mkdir -p build
	@rm -rf build/Tests.xcresult
	@set -o pipefail; xcodebuild test \
		-workspace osaurus.xcworkspace \
		-scheme OsaurusCoreTests \
		-resultBundlePath build/Tests.xcresult \
		-quiet \
		-skipPackagePluginValidation \
		-skipMacroValidation \
		-enableCodeCoverage NO \
		-parallel-testing-enabled NO \
		-parallel-testing-worker-count 1 \
		-maximum-parallel-testing-workers 1 \
		-test-timeouts-enabled YES \
		-default-test-execution-time-allowance 180 \
		-maximum-test-execution-time-allowance 300 \
		COMPILER_INDEX_STORE_ENABLE=NO \
		SWIFT_COMPILATION_MODE=incremental \
		| xcbeautify --renderer terminal
	@echo ""
	@echo "Done. Inspect failures with: open build/Tests.xcresult"

clean:
	rm -rf $(DERIVED)
	@echo "Cleaned $(DERIVED)"
