# queue-runner

Polls the books admin agent-queue endpoint and runs Codex sessions in containers to work the queues, stopping before the weekly usage window runs out. See `docs/features/agent-queue-runner.md` at the project root. Run Python commands from this folder with `uv`.
