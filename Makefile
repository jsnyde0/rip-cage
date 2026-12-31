.DEFAULT_GOAL := help

PREFIX ?= $(HOME)/.local

# Every tracked shell file is linted, found by .sh extension or a bash/sh shebang, so a new one cannot land unlinted.
# The exclusion list below is the only way out; each entry carries its reason.
LINT_EXCLUDE := \
  tests/lib/fixtures/subshell-loop.sh
# tests/lib/fixtures/subshell-loop.sh  mutate.py timeout fixture (rip-cage-jqmj): shebang-less and a constant `[ 1 -eq 1 ]` on purpose
# Every test file is linted by glob (second leg), so it is filtered out of the first.
TEST_SCRIPTS := $(wildcard tests/test-*.sh)
ALL_SHELL := $(shell git ls-files | while read -r f; do if echo "$$f" | grep -q '[.]sh$$' || head -c 64 "$$f" 2>/dev/null | grep -qE '^[\#]!.*(bash|/sh)'; then echo "$$f"; fi; done)
BASH_SCRIPTS := $(filter-out $(LINT_EXCLUDE) $(TEST_SCRIPTS),$(ALL_SHELL))
PY_FILES := $(shell git ls-files '*.py')
RUFF := uvx ruff@0.14.6

.PHONY: help install uninstall build test lint

help: ## Show available targets
	@echo "Usage: make [target]"
	@echo ""
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-12s %s\n", $$1, $$2}'

install: ## Symlink rc to $(PREFIX)/bin/rc (default PREFIX=~/.local)
	@mkdir -p "$(PREFIX)/bin"
	@ln -sf "$(CURDIR)/rc" "$(PREFIX)/bin/rc"
	@echo "Installed: $(PREFIX)/bin/rc -> $(CURDIR)/rc"

uninstall: ## Remove the rc symlink from $(PREFIX)/bin
	@rm -f "$(PREFIX)/bin/rc"
	@echo "Removed: $(PREFIX)/bin/rc"

build: ## Build the rip-cage Docker image
	./rc build

# SC2329 ("function never invoked") is off for test files only: their trap and callback helpers are invoked indirectly.
lint: ## Run the bash-3.2 compat gate, shellcheck (pinned docker image) and ruff F,E9 (pinned) — matches CI
	bash tests/test-bash32-constructs.sh
	docker run --rm -v "$(CURDIR):/mnt" -w /mnt koalaman/shellcheck:v0.11.0 -x $(BASH_SCRIPTS)
	docker run --rm -v "$(CURDIR):/mnt" -w /mnt koalaman/shellcheck:v0.11.0 -x -e SC2329 $(TEST_SCRIPTS)
	$(RUFF) check --select F,E9 $(PY_FILES)

test: ## Run host-only test scripts (no container required)
	bash tests/test-prerequisites.sh
	bash tests/test-docker-daemon-hang.sh
	bash tests/test-rc-commands.sh
	bash tests/test-json-output.sh
