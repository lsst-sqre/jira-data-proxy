# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

jira-data-proxy is a **read-only** proxy of the Jira API for USDF RSP and [Times Square](https://github.com/lsst-sqre/times-square) report users. Callers authenticate with Gafaelfawr using ordinary Science Platform tokens; the proxy itself talks to Jira with a bot account's basic auth. Only `GET` is proxied, so the service cannot create or modify issues.

Deployed with Phalanx as the `jira-data-proxy` application.

**Stack:** Python 3.14 (pinned in `.python-version`, `requires-python = ">=3.14"`), FastAPI, Safir, Pydantic settings, uv for dependency management (a single committed `uv.lock`), nox as the task runner.

## Development commands

```bash
make init          # uv sync --frozen --all-groups; uv run prek install
make run           # dev server with auto-reload (nox -s run)
make update        # update-deps, then init
make update-deps   # uv lock --upgrade, prek autoupdate --freeze (see below), ./scripts/update-uv-version.sh
```

Everything else goes through nox, always invoked via the `nox` dependency group:

```bash
uv run --only-group=nox nox                          # default: lint, typing, test
uv run --only-group=nox nox -s lint                  # prek run --all-files
uv run --only-group=nox nox -s typing                # mypy src/jiradataproxy tests
uv run --only-group=nox nox -s test                  # pytest with coverage collected
uv run --only-group=nox nox -s test-coverage         # test, then coverage report
uv run --only-group=nox nox -s test -- tests/handlers/external_test.py
```

CI runs `nox -s lint` and `nox -s typing test-coverage`. Periodic CI adds `make update-deps` first, to catch breakage from new dependency releases.

**Linting is prek, not pre-commit.** `prek` is a Rust reimplementation that reads the same `.pre-commit-config.yaml`; don't reintroduce `pre-commit` or `pre-commit-uv`.

**The hooks are pinned to commits.** Each hook repository in `.pre-commit-config.yaml` has `rev: <commit SHA>  # frozen: <tag>`, because a tag can be moved. Update the pins with `make update-deps`, which runs `prek autoupdate --freeze --cooldown-days 7` with the `--exclude-tag` patterns in `PREK_EXCLUDE_TAGS` in the `Makefile`: it moves each hook to its newest tag that is at least seven days old, skips pre-release tags, and updates the commit and the comment together. **Never run a plain `prek autoupdate`**, which puts tags back and takes pre-releases. The pin covers the hook repository only: a pinned hook still installs its tool (ruff, uv) from PyPI.

**Dependency updates.** Dependabot opens monthly grouped pull requests for the GitHub Actions, the Docker base image and `pre-commit` (the hook pins, where it updates the commit and the `# frozen:` comment together). Each of these version updates waits seven days before it takes a release; Dependabot security updates don't wait. There is no Dependabot version update for the Python dependencies: `uv.lock` moves with `make update-deps`, where `uv lock --upgrade` takes the newest releases without the seven-day wait. After `make update-deps` or a Dependabot `pre-commit` update, the `uv-lock` hook can therefore be at a different uv release than `uv.lock`, `UV_VERSION` in the workflows and the uv image in the `Dockerfile`. The hook installs its own uv, and nothing compares the versions.

## Configuration and the JIRA_* env vars

`jiradataproxy.config` builds its `Configuration` object **at import time**, and `JIRA_USERNAME` / `JIRA_PASSWORD` have no defaults. Anything that imports the application therefore needs them in the environment first. Two places handle that, and both should stay:

- the root `conftest.py` `setdefault()`s them, so a bare `pytest` works;
- `noxfile.py`'s `_make_env_vars()` passes them explicitly to the `test` and `run` sessions.

Settings are read via `validation_alias`, so the env var names are not prefixed uniformly — `SAFIR_*` for the Safir-standard settings and bare `JIRA_*` for the Jira ones. See `src/jiradataproxy/config.py`.

## Architecture

Small enough to read end to end:

- `main.py` — app factory. Built at module import (the standard FastAPI-service pattern), mounts `internal_router` at `/` and `external_router` under `config.path_prefix`, adds `XForwardedMiddleware`, and closes Safir's shared HTTP client in the lifespan.
- `handlers/internal.py` — the unprefixed `/` metadata endpoint Phalanx and Gafaelfawr expect.
- `handlers/external.py` — the proxy itself: `resolve_jira_url()` plus a single catch-all `GET /{path:path}` handler.

### resolve_jira_url is a security boundary

This is the one piece of code in the repo that is subtle, and it is the fix for DM-55651. The proxy attaches the Jira bot account's credentials to the upstream request, so a path that resolves to some other host would hand those credentials away. `urllib.parse.urljoin` gives no containment on its own — it returns its second argument unchanged when that argument is absolute (`https://evil.example.org/`) or protocol-relative (`//evil.example.org/`).

So the joined URL is parsed as an `httpx2.URL` and checked against the base URL's `(scheme, host, port)` and path prefix, and **that same parsed object** is what gets sent upstream — validating with the parser that issues the request leaves no room for the two to disagree about which host a URL names. When you touch this function, keep that property: don't re-derive the request URL from the string after validating.

`tests/handlers/external_test.py` covers the escape attempts. Add to it rather than trimming it.

## Testing

pytest with `pytest-asyncio` in strict mode; the `httpx2_mock` fixture from `pytest-httpx2` mocks the upstream Jira responses and `asgi-lifespan` drives the app lifespan. Fixtures live in `tests/conftest.py`, shared constants in `tests/support/constants.py`.

The application and the test client use HTTPX2 (Safir's shared HTTP client is an `httpx2.AsyncClient`), but `httpx2_mock` is a `respx` router and `respx` still speaks HTTPX:

- Use `httpx2_mock`, never `respx_mock` or a bare `respx.mock`. Those patch HTTPX only, so they do not intercept the application's requests, which would then go to the real network.
- A mocked `return_value` must be an `httpx.Response`, which is why `httpx` and `respx` remain development dependencies.
- `httpx2_mock` fails a test that registers a route it never calls. The tests that assert a route was *not* called carry `@pytest.mark.httpx2(assert_all_called=False)`.
- `httpx` and `httpx2` classes are unrelated, and mypy does not flag a mix-up: an `except httpx.InvalidURL` that can never match an HTTPX2 error is not a type error, and `Depends()` returns `Any`, so the handler's `http_client` annotation is never checked against the client Safir provides. Keep `src/` on `httpx2` only.

## Releases

scriv changelog fragments in `changelog.d/`, collected into `CHANGELOG.md`, then a GitHub release; tagging triggers the Docker build and push to GHCR in `ci.yaml`. Deployment is a version bump in the Phalanx `jira-data-proxy` application.

Release tags are `X.Y.Z` with no `v` prefix. A tag ruleset and immutable releases protect them: once a version tag exists it cannot be moved, re-pushed or deleted, and the assets of a published release cannot be changed (its title and notes stay editable). The remedy for a tag or release made in error is the next version.

Write a changelog fragment for user-visible changes. Internal developer tooling (task runner, linting, lockfile mechanics) does not get one.

## Conventions

- Ruff for linting and formatting, configured by the vendored `ruff-shared.toml` plus project-specific overrides in `pyproject.toml`. Don't edit `ruff-shared.toml` by hand for project reasons — it is a fleet-shared file.
- mypy is strict: every function needs annotations.
- Work on `tickets/DM-XXXXX` branches and open a PR; never push to `main`. PR titles are `DM-XXXXX: Summary`.
