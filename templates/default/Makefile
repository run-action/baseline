# Outside the dev shell, each target re-runs itself inside `nix develop`, so
# local runs use the same tools as CI. NIX=0 uses whatever is on PATH instead.
NIX ?= 1
USE_NIX := $(if $(filter 1,$(NIX)),$(if $(IN_NIX_SHELL),,$(shell command -v nix)))

SHELL_FILES := $(shell git ls-files '*.sh' '*.bash')
# Renovate bumps runner labels before actionlint may know them.
ACTIONLINT_IGNORE := label "ubuntu-[0-9]+\.[0-9]+" is unknown

.DEFAULT_GOAL := help
.PHONY: help check lint fmt test

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

ifneq ($(USE_NIX),)

check lint fmt test:
	nix develop --command $(MAKE) --no-print-directory $@ NIX=0

else

check: lint test ## Run the linters and the tests (what CI runs)

lint: ## shellcheck, shfmt, yamllint, actionlint, zizmor
ifneq ($(SHELL_FILES),)
	shellcheck $(SHELL_FILES)
	shfmt -d $(SHELL_FILES)
endif
	yamllint --strict .
	actionlint -ignore '$(ACTIONLINT_IGNORE)'
	zizmor --offline .

fmt: ## Rewrite shell files in place
ifneq ($(SHELL_FILES),)
	shfmt -w $(SHELL_FILES)
endif

test: ## Your test suite; replace this recipe
	@echo "No tests yet; edit the test target in the Makefile."

endif
