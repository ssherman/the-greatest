FROM node:24-bookworm-slim

ARG CODEX_VERSION=0.179.0

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        curl ca-certificates python3 poppler-utils libvips-tools \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g "@openai/codex@${CODEX_VERSION}" \
    && npm cache clean --force

# The base image ships a node user at uid 1000; the agent user is its own account.
RUN useradd --uid 10001 --create-home --shell /bin/bash agent \
    # A named volume first mounted on a path that exists in the image inherits that
    # path's ownership, so both mount points are created here, owned by agent.
    && mkdir -p /home/agent/.codex /work \
    && chown agent:agent /home/agent/.codex /work

ENV CODEX_HOME=/home/agent/.codex
USER agent
WORKDIR /work
