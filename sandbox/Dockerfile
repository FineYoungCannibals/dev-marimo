# syntax=docker/dockerfile:1
#
# marimohub sandbox image for this team's notebooks (MARIMOHUB_COMPUTE_IMAGE).
# The per-kernel container, not the server image. marimohub copies each notebook
# in and launches the kernel itself using the pre-installed environment
# (UV_PROJECT_ENVIRONMENT=/opt/marimohub/venv); see marimohub docs/sandbox-image.md.
#
# Base is marimohub's published reference sandbox image: Python 3.13-slim with
# marimo pinned (0.26.1), uv, git, the marimo-pair skill, DuckDB extensions, and
# the env/marimo config the hub expects. Version-stamped tag rather than :latest
# so rebuilds don't silently upgrade marimo — bump it deliberately (see README).

FROM ghcr.io/marimo-team/marimo-sandbox:py3.13-marimo0.26.1

# Team dependencies (from pyproject.toml) layered on top of the base.
# marimo itself is intentionally NOT installed here: the base image pins it, and
# the hub's startup sync passes --no-install-package marimo to preserve that pin.
# Bytecode is compiled at build time via the flag (never via UV_COMPILE_BYTECODE,
# which uv rejects when the hub's startup sync passes --no-compile-bytecode).
RUN uv pip install --compile-bytecode \
      "faiss-cpu" \
      "httpx" \
      "jq" \
      "langchain" \
      "langchain-community" \
      "langchain-text-splitters" \
      "jmespath" \
      "matplotlib" \
      "nest-asyncio" \
      "ollama" \
      "pandas" \
      "plotly" \
      "psycopg2-binary" \
      "pymongo" \
      "pymysql" \
      "pyvis" \
      "requests" \
      "sqlalchemy" \
      "tabulate" \
      "trino" \
      "pyapiary>=2.5.0" \
      "polars>=1.44.1" \
      "pydantic-ai>=2.40.0" \
      "tomlkit>=0.13.2"