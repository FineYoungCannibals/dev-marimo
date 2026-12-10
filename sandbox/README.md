# Sandbox image (marimohub notebook kernels)

This directory builds the **sandbox image** for a [marimohub](https://github.com/marimo-team/marimohub)
deployment: the per-notebook-kernel container that marimohub starts for each
running notebook. It is *not* the hub server image and not the current
single-instance marimo server image (the repo-root `Dockerfile`) — those stay
as they are until/unless the migration proceeds.

## What it is

A thin layer on top of marimohub's published reference sandbox image,
`ghcr.io/marimo-team/marimo-sandbox:py3.13-marimo0.26.1`, which already provides:

- Python 3.13 (upstream deliberately holds the reference image at 3.13)
- marimo pinned at **0.26.1** (satisfies this repo's `marimo>=0.25.1`; the pin
  here wins — the Dockerfile does not install marimo, and marimohub's startup
  sync passes `--no-install-package marimo` to protect it)
- `uv` and `git` on PATH, a non-root user, a writable `/workspace`, and the
  env/config marimohub expects (`UV_PROJECT_ENVIRONMENT=/opt/marimohub/venv`,
  token-file conventions, marimo-pair skill, DuckDB extensions)

On top of that, `Dockerfile` installs this team's notebook dependencies
(the list from `pyproject.toml`: pandas, polars, langchain, pydantic-ai,
trino, pyapiary, DB drivers, etc.) into that same environment with bytecode
compiled, so kernel startup is a no-op for the common case.

> **Python version note:** this repo declares `requires-python >= 3.14`, but
> the reference sandbox image ships Python 3.13. Verified: every dependency
> above installs and imports cleanly on 3.13, so nothing in the current list
> genuinely requires 3.14. Notebooks that use 3.14-only syntax will fail here;
> if that becomes a real need, the fallback is a from-scratch image on
> `python:3.14-slim` following marimohub's `examples/sandbox-image` (it loses
> the maintained image's bridge preinstall and DuckDB extension caching, which
> the hub mostly compensates for at launch, but is more work to maintain).

## Build

```sh
docker build -t <registry>/dev-marimo-sandbox:py3.13-marimo0.26.1 sandbox/
```

Tag convention (from marimohub docs): encode the Python and marimo versions in
the tag so images stay traceable. If you bump the base image tag (which bumps
the pinned marimo), rename the tag to match.

## How it gets used

Point the hub at the image (per-deployment, e.g. in the marimohub stack env):

```sh
MARIMOHUB_COMPUTE_IMAGE=<registry>/dev-marimo-sandbox:py3.13-marimo0.26.1
```

marimohub then copies each notebook into a container from this image and runs
the kernel itself (`uv sync --inexact --no-install-package marimo` followed by
`uv run --no-sync marimo ... --headless`) — no `CMD`/entrypoint of ours is
involved. Kernels need PyPI egress at runtime for any deps not pre-installed
here (or declared inline via PEP 723 in the notebook).

## Updating deps

1. Edit the `uv pip install` list in `Dockerfile` to match `pyproject.toml`
   (minus `marimo`). This file is the source of truth for the image; it does
   not read `pyproject.toml`/`uv.lock` at build time.
2. Rebuild with the same tag (or a new one) and redeploy the hub stack.
3. To change the marimo version, change the `FROM` tag to a newer published
   `ghcr.io/marimo-team/marimo-sandbox:py3.13-marimoX.Y.Z` and update the tag
   suffix here. Check the published tags first:
   `ghcr.io/marimo-team/marimo-sandbox` (all current tags are py3.13).

## Verifying locally

```sh
docker build -t dev-marimo/marimo-sandbox:py3.13-marimo0.26.1 sandbox/
docker run --rm dev-marimo/marimo-sandbox:py3.13-marimo0.26.1 \
  sh -lc 'marimo --version && python -c "import pandas, polars, langchain, pydantic_ai, trino; print(\"ok\")"'
```