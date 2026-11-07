# Outside the dev shell, each target re-runs itself inside `nix develop`, so
# local runs use the same tools as CI. NIX=0 uses whatever is on PATH instead.
NIX ?= 1
USE_NIX := $(if $(filter 1,$(NIX)),$(if $(IN_NIX_SHELL),,$(shell command -v nix)))

SHELL_FILES := scripts/*.sh tests/stubs/*
ACTIONLINT_IGNORE := label "ubuntu-[0-9]+\.[0-9]+" is unknown
RENOVATE_FILES := renovate/*.json renovate.json templates/default/renovate.json

.DEFAULT_GOAL := help
.PHONY: help check lint fmt test bootstrap

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

ifneq ($(USE_NIX),)

check lint fmt test bootstrap:
	nix develop --command $(MAKE) --no-print-directory $@ NIX=0 DIR='$(DIR)' ARGS='$(ARGS)'

else

check: lint test ## Run every linter and the test suite (what CI runs)

lint: ## shellcheck, shfmt, yamllint, actionlint, zizmor, Renovate presets
	shellcheck $(SHELL_FILES)
	shfmt -d $(SHELL_FILES)
	yamllint --strict .
	actionlint -ignore '$(ACTIONLINT_IGNORE)'
	actionlint -ignore '$(ACTIONLINT_IGNORE)' templates/default/.github/workflows/*.yml
	zizmor --offline .
	renovate-config-validator --strict --no-global $(RENOVATE_FILES)

fmt: ## Rewrite shell and nix files in place
	shfmt -w $(SHELL_FILES)
	nixfmt flake.nix templates/default/flake.nix

test: ## The bats suite; no token, no network
	bats --print-output-on-failure tests/

bootstrap: ## Set up a repo: make bootstrap DIR=../repo [ARGS='--scaffold --apply']
	@test -n '$(DIR)' || { echo 'usage: make bootstrap DIR=path/to/repo [ARGS=...]'; exit 2; }
	scripts/bootstrap.sh -C '$(DIR)' $(ARGS)

endif
