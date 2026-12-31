.PHONY: help
help:
	@echo "Make targets for jira-data-proxy"
	@echo "make init - Set up dev environment"
	@echo "make run - Start a local development instance"
	@echo "make update - Update pinned dependencies and run make init"
	@echo "make update-deps - Update pinned dependencies and prek hooks (hooks: releases at least 7 days old)"

.PHONY: init
init:
	uv sync --frozen --all-groups
	uv run prek install

.PHONY: run
run:
	uv run --only-group=nox nox -s run

.PHONY: update
update: update-deps init

# Tag patterns for pre-releases, such as v4.0.0-alpha.8, 10.0.0b4, 1.0rc1 and
# 1.0.dev1. "make update-deps" does not move a prek hook to a tag that
# matches one of these patterns.
PREK_EXCLUDE_TAGS = '*-{alpha,beta,rc}*' '*[0-9]{a,b,rc}[0-9]*' '*.dev[0-9]*'

# Updates every package in uv.lock to its newest release, and every prek hook
# to its newest tag that is at least seven days old. The hooks wait seven
# days, like the Dependabot updates in .github/dependabot.yml; uv.lock does
# not wait.
#
# "--freeze" keeps each prek hook pinned to a commit in
# .pre-commit-config.yaml. Without it, "prek autoupdate" replaces the commits
# with tags.
#
# The "--exclude-tag" options keep the hooks off pre-release tags. Without
# them, "prek autoupdate" takes a pre-release when it is the newest tag.
#
# scripts/update-uv-version.sh sets UV_VERSION in the workflows and the uv
# image in the Dockerfile to the newest uv release. Because the hooks wait
# seven days, the uv-lock hook can be at an older uv release than these.
.PHONY: update-deps
update-deps:
	uv lock --upgrade
	uv run --only-group=lint prek autoupdate --freeze --cooldown-days 7 \
	    $(foreach tag,$(PREK_EXCLUDE_TAGS),--exclude-tag $(tag))
	./scripts/update-uv-version.sh
