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
make update-deps   # uv lock --upgrade and prek autoupdate --freeze, both with a seven-day wait (see below), then ./scripts/update-uv-version.sh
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

CI runs `nox -s lint` and `nox -s typing test-coverage`. Periodic CI adds `make update-deps` first, to catch breakage from new dependency releases. Because of the wait described below, it tests releases that are at least seven days old, and the newest release of the packages in `UV_COOLDOWN_EXEMPT`.

**Linting is prek, not pre-commit.** `prek` is a Rust reimplementation that reads the same `.pre-commit-config.yaml`; don't reintroduce `pre-commit` or `pre-commit-uv`.

**The hooks are pinned to commits.** Each hook repository in `.pre-commit-config.yaml` has `rev: <commit SHA>  # frozen: <tag>`, because a tag can be moved. Update the pins with `make update-deps`, which runs `prek autoupdate --freeze --cooldown-days 7` with the `--exclude-tag` patterns in `PREK_EXCLUDE_TAGS` in the `Makefile`: it moves each hook to its newest tag that is at least seven days old, skips pre-release tags, and updates the commit and the comment together. **Never run a plain `prek autoupdate`**, which puts tags back and takes pre-releases. The pin covers the hook repository only: a pinned hook still installs its tool (ruff, uv) from PyPI.

**`make update-deps` waits seven days.** It moves every package in `uv.lock`, every hook and uv itself (`UV_VERSION` in the workflows and the uv image in the `Dockerfile`, set by `scripts/update-uv-version.sh`) to the newest release that is at least seven days old. This is the same wait as the Dependabot cooldown. The packages that Rubin publishes are exempt, because we release them ourselves and want a new release right away: they are listed in `UV_COOLDOWN_EXEMPT` in the `Makefile` (`safir` and `safir-logging`), and the target takes their newest release. To exempt another package that Rubin publishes, add its name to that variable. The target runs `uv lock` twice on purpose: the first run records the cutoff in `uv.lock`, which makes `uv lock --check` and `uv sync --locked` fail, and the second run removes the record and keeps the versions. Don't set `exclude-newer` under `[tool.uv]` in `pyproject.toml`: it would also apply to Dependabot's uv runs and to every `uv sync`.

**When the wait blocks a release you need.** `make update-deps` cannot take a release that is less than seven days old unless the package is exempt. You see that in two ways:

- `pyproject.toml` requires such a release, because you or a Dependabot security update raised a requirement. `make update-deps` stops at the first `uv lock` with "No solution found", and the scheduled Periodic CI workflow, which runs the target, fails the same way until the release is seven days old.
- `uv.lock` holds such a release and `pyproject.toml` does not require it, for example after a Dependabot security update of a package that only the lock names. `make update-deps` moves the package back to an older release. `uv lock --upgrade-package <name>` after the target takes the newest release of that package, but only until the next run of the target.

To keep the release, exempt the package for now and pin it, in one commit:

1. In the `Makefile`, below the `UV_COOLDOWN_EXEMPT =` line:

   ```make
   # Temporary: example-package 1.2.3 (released 2027-01-05).
   # Remove with its constraint in pyproject.toml after 2027-01-12:
   # https://github.com/lsst-sqre/jira-data-proxy/issues/<number>
   UV_COOLDOWN_EXEMPT += example-package
   ```

2. In `pyproject.toml`, add a `[tool.uv]` table, which the file does not have yet:

   ```toml
   [tool.uv]
   # Temporary: see UV_COOLDOWN_EXEMPT in the Makefile.
   constraint-dependencies = ["example-package==1.2.3"]
   ```

   The pin is needed. An exempt package gets its newest release with no wait, so without the pin a later `make update-deps` could take a release that is newer than the one you checked.

3. Run `uv lock` and commit `uv.lock` with the two files. `uv.lock` records the constraint, and `uv lock --check` and `uv sync --locked` fail until it does.

4. Open an issue to remove both, and link it in the `Makefile` comment.

When the release is seven days old, delete the `+=` line with its comment and the constraint (the whole `[tool.uv]` table if nothing else is in it), and run `make update-deps`.

**Dependency updates.** Dependabot opens monthly grouped pull requests for the GitHub Actions, the Docker base image, `uv` (the dependencies that `pyproject.toml` names, which it updates together with `uv.lock`) and `pre-commit` (the hook pins, where it updates the commit and the `# frozen:` comment together). Each of these version updates waits seven days before it takes a release; Dependabot security updates don't wait. The `uv` updates don't cover a package that is only in `uv.lock` and not named in `pyproject.toml`: it moves with `make update-deps` or with a security update. `UV_VERSION` in the workflows and the uv image in the `Dockerfile` move only with `make update-deps`. A Dependabot pull request can raise the `uv` pin in `uv.lock`, or the `uv-lock` hook, past them. Nothing compares these versions, and the next `make update-deps` sets all of them to uv releases that are past the wait.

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
