# Agent queue runner

Design: `docs/superpowers/specs/2026-12-19-agent-queue-runner-design.md` (its "Findings" section records what was proved on the pinned Codex version).

A command on the owner's machine, `queue-runner/` (a sibling of `web-app/` and `data-sources/`), that works the books agent queues without anyone pressing Copy prompt. It asks the site which queues have work, starts one short Codex session per batch in its own container, keeps a few going at once in priority order, watches the Codex plan's usage, and stops when the queues are empty or usage reaches a threshold. Python, `uv`, tests in `queue-runner/tests/`. Code is the source of truth; this page is the map.

The queues themselves are unchanged and still lease their rows, so parallel sessions never share work and a crashed session's rows return to the queue when the lease lapses. The runner keeps no queue of its own and never keeps its own copy of a prompt: every session gets the prompt the site returns at that moment.

## Why sessions run in containers

Queue items include text written by the public (corrections, book submissions, list submissions). A session started next to the owner's files could read everything the owner's account can read. Each session therefore runs in a container that holds only what the session needs. The network is open, because research uses curl on arbitrary bookshops, archives and PDFs, so what a session can reach is bounded by what is inside the container: the Codex login and the site token.

## The endpoint

`GET /api/v1/admin/agent_queues` (books host, scope `books:admin:read`; `Api::V1::Admin::Books::AgentQueuesController`, `Services::AgentQueues::Catalog`). It claims nothing. For each queue, in work order: `key`, `label`, `waiting` (what a claim would hand out now, the number the Copy prompt counts), `lease_minutes`, `batch_limit` and `prompt`. It is a REST endpoint only, not an MCP tool.

Query: `claims_per_session` (1 to 5, default 1) and `claims[<key>]` (1 to 5, known keys only) for per-queue overrides. A bad value is a 400.

The `prompt` is the queue's Copy prompt in its single-batch form: claim at the queue's batch size, work every row, claim again only up to the session's claim limit, no keep-watching, no sub-agents, and end with a structured report. Everything else (rules, tools) is the Copy prompt's text unchanged, and the Copy prompts on the admin pages do not change.

### Queue order

The order is defined once, in `Catalog::KEYS`:

| # | Queue | Batch | Lease |
|---|---|---|---|
| 1 | book submissions | 10 | 30 min |
| 2 | corrections | 10 | 30 min |
| 3 | unapproved lists | 1 | 180 min |
| 4 | match decisions | 10 | 60 min |
| 5 | duplicates | 25 | 60 min |
| 6 | book facts | 5 | 30 min |
| 7 | fact check | 5 | 30 min |
| 8 | author facts | 5 | 30 min |
| 9 | origin | 5 | 30 min |
| 10 | categories | 5 | 30 min |
| 11 | cover | 5 | 30 min |

Why: book submissions, corrections and unapproved lists have few rows and create or fix books the later queues read. Match decisions come next because rejecting a link re-runs an author's link step and can create duplicate pairs. Duplicates follow, since merges shrink every later queue. Book facts fill year, language and description and are web-verified evidence for origin. Fact check's candidates exclude books with an open book facts row, and some are queued by book facts conflicts. Author facts fill the author countries that origin reads. Origin then categories follow the launch checklist's order, and covers come last. List audits, repair verdicts and series are not leased queues and are not listed. Batch sizes are the sizes the Copy prompts already recommend: 5 for the enrichment queues, whose items each need research inside a 30 minute lease.

## Sessions

One session is one container running `codex exec` (JSON events, structured final report, no git repo, no stdin) with the queue's prompt, the configured model and reasoning effort (defaults `gpt-6.3-astra`, `high`). Its time limit is the queue's lease times its claims plus 10 minutes; past that the container is removed and the session counts as a failure.

**Claims per session.** Default 1, range 1 to 5, overridable per queue in the config (`[claims]`). The default is one because a short session is not much dearer than a long one, and a long one is what crashed WSL2. From the owner's Codex history (324 queue sessions, November and December 2026): every tool call re-sends the whole conversation, so a long session pays for the 30k-token prompt on every turn as well. Median input tokens per finished row were 131k for one-claim sessions and 115k for sessions of 11 or more claims, about 14% apart, and the long sessions peaked near 220k tokens of context, where compaction starts. Every summary lists input tokens per row per queue, so the setting can be raised for a queue whose numbers justify it.

**The report.** Codex's `--output-schema` makes every session end with one JSON object: the queue key, rows claimed, finished, skipped (handed to a person or closed as skipped), unfinished, and a short note. The runner's totals come from it.

### The container

Image built from `queue-runner/docker/Dockerfile`: a pinned Codex CLI, curl, Python 3, poppler (PDF to text) and libvips tools, running as a non-root user (uid 10001). One container per session, removed when it ends (a shared container would let one session read another's environment, and its memory cap would apply to all sessions together).

- **Mounts:** the Codex-home named volume, only at `/home/agent/.codex` (login and generated config), and the session's scratch folder at `/work`. No repository, no home directory, no host environment files. The scratch folder is created writable by uid 10001 (Docker would otherwise create it owned by root), and `codex exec` runs under `umask 000` so what the container writes there stays deletable by the host owner.
- **Limits per container:** memory (swap equal, so no swapping), CPUs and a process cap (defaults 4g, 2 CPUs, 512 pids), so a runaway session is killed alone.
- **Sub-agents off:** every session gets `agents.enabled=false` and `features.multi_agent_v2=false` as `-c` overrides (the older `multi_agent` key is deprecated and makes every session warn; do not set it). The prompt also says not to start them.
- **MCP:** the `mcp_servers.admin` override points at `<site_url>/api/mcp/admin`, with the bearer token read from the `QUEUE_RUNNER_SITE_TOKEN` environment variable. The token is passed to the container by name, so it is never in a command line, the image or the volume. Approvals are bypassed; the container is the boundary. `mcp_servers.admin.default_tools_approval_mode="approve"` stops `codex exec` cancelling destructive admin tools (merges, rejects, untags) that it cannot ask anyone to approve. Only non-destructive tools were checked hands-on; the destructive path is verified on the first attended run with a dry-run merge.
- **Settings never come from the shared config.** A session can write to the shared volume, so a note that talks it into editing `config.toml` (the MCP server address, say) would reach every later session. So every session runs `codex exec --ignore-user-config` and receives its settings as `-c key=value` overrides built from the runner's config (`codex_overrides`): reasoning effort, `agents.enabled=false`, `features.multi_agent_v2=false`, the `mcp_servers.admin` url, token variable and `default_tools_approval_mode="approve"`, `check_for_update_on_startup=false`, and `features.memories`, `features.hooks`, `features.plugins` and `features.apps` set to false (the features that read or cache state in the Codex home). The generated `config.toml` is only for login and the usage reader. `-c` is marked deprecated in Codex 0.179.0 but works on the pinned version; replace it if a later version drops it. `--ephemeral`, `--ignore-rules` and `--no-subagents` stay.
- **The volume is reset every run and checked around every session.** `prepare` deletes everything in the volume except `auth.json` (and its `auth*.lock` files) and writes a fresh `config.toml`; login and the usage reader still read that file, sessions do not. Sessions must keep sharing one Codex home: Codex saves a login by renaming a temp file over `auth.json` and serialises refreshes with `auth.lock`, so single-file mounts break the rename and per-session copies race on refresh.
- **Prevention.** Every session container mounts read-only empty placeholders over the names Codex loads: `/dev/null` over `AGENTS.md` and `AGENTS.override.md`, and a tiny read-only tmpfs over `skills`, `prompts`, `rules`, `hooks`, `plugins` and `memories`, so a session cannot plant them (writes to the `/dev/null` files vanish; the directories refuse writes). `/dev/null` is also mounted over `models_cache.json`, a cache every session rewrites that carries model instructions; Codex should still fetch the server's model catalog with the cache masked, and nothing persists; that is expected, not yet shown, and the first attended run must confirm the model still resolves. The usage reader and `queue-runner login` get the same placeholder mounts, so Codex cannot install its own skills or memory files into the real volume through them. Codex also logs a harmless-looking "failed to install system skills: read-only file system" at startup; confirm on that run that it does not fail the session.
- **Integrity check.** Before every session start, and once at the end of the run, a short container (the volume read-only at `/home/agent/.codex` only, `--network none`, no token, `--rm`, a unique name) prints the sha256 of `config.toml` and the top-level names with their type and size. The runner fails on a changed or missing `config.toml`, or on a watched name (`AGENTS.md`, `AGENTS.override.md`, `skills`, `prompts`, `plugins`, `hooks`, `rules`, or anything starting `memor`, any case, except Codex's own `memories_<n>.sqlite` store and its `-wal`/`-shm` files) that holds content: an empty directory or empty file is accepted, as that is what a placeholder leaves. A failed check stops every running session, resets the volume with `prepare`, and ends the run with stop kind `tampered`, naming what changed and the sessions that had run since the last passing check. If the check cannot run, nothing launches that round; three in a row end the run as `check_unavailable`. If only the end-of-run check cannot run, or Ctrl-C skips it, the stop reason says so and the exit code is unchanged. A listing that cannot be read in full (a find error, a malformed record) counts as tampering with the reason "Codex home could not be listed"; only a failure to start the check container is `check_unavailable`. The check sees the home only at the moment it runs.
- **Residual risk and upgrades.** Files every session writes legitimately cannot be policed by presence: `models_cache.json` (mounted over) and the apps caches (`cache/codex_apps_tools`, `codex-apps-tools-cache.json`, `codex-app-directory-cache.json`; the feature is off). `WATCHED_NAMES` and these files were checked against Codex 0.179.0 only: re-check all of them, the `memories_<n>.sqlite` pattern accepted as Codex's own state, and the `-c` keys, on every Codex version bump. A file Codex reads that is on neither list is not covered.
- **No self-upgrade.** Codex in the container cannot upgrade itself (the image is pinned, the user is non-root, and `check_for_update_on_startup=false` is set in both the overrides and the generated config), so a run never changes version mid-way.
- **Shared login.** Concurrent sessions share one Codex login in the volume. Four concurrent containers stayed signed in during the proof, but no token refresh happened during it, so the first real runs are the refresh test. A lost login shows up as failed sessions.

## The site token

One token, scope `books:admin:merge` (which includes write and read), minted at `/developers/tokens` with an expiry (admin tokens require one). It lives only in the runner's config file, mode 600; the runner refuses a config that others can read. A write-only token for some queues was considered and dropped: the queues that carry the most public text need merging anyway, so the split protected little. Limiting each queue to its own tools on the server is the real answer and is not built.

When the site answers 401 the run stops with a message that the token is missing, wrong or expired and needs renewing. A 403 stops it with a different message: the token lacks `books:admin:merge`, or the request was blocked (with a short snippet of the response).

## The scheduler

`scheduler.next_launches` is pure; `Runner` drives it.

- A **lower queue starts only when every queue above it reports 0 waiting**. A queue that has work but needs no more sessions right now (its sessions are already running) still holds the lower queues back. Sessions already running may overlap a queue change.
- Per queue, at most `ceil(waiting / (batch_limit * claims))` sessions, where `claims` is the queue's claims per session (its `[claims]` override, else `default_claims`), minus that queue's sessions launched less than 120 seconds ago (they may not have claimed their rows yet, so `waiting` still counts them), capped by free slots (concurrency, default 4).
- A launch round runs when a session ends and also every 60 seconds while slots are free.
- **Failures:** a session that exits non-zero, reports a failed turn or times out is a failure. Two in a row on one queue drop that queue for the rest of the run. Two sessions in a row on a queue that claimed nothing drop it for the current pass only (a `--watch` run tries it again next pass).
- **Site:** a 5xx, 429 or network error is retried after 30, 60 and 120 seconds, then the run stops.
- **Usage:** unreadable three times in a row stops the run. A usage-limit error from Codex stops all launching at once.
- **Stop kinds**, in the summary's "Stopped" line: done, all queues dropped, usage threshold, usage limit, token rejected, site unavailable or erroring, usage unreadable, Codex-home check unreadable (`check_unavailable`), Codex home changed (`tampered`), agent or folder error, interrupted. Ctrl-C kills the running sessions and always wins as the kind. "All queues dropped" splits in two: when every queue with work was dropped only for claiming nothing it is a normal stop (exit 0); when any was dropped for repeated failures the kind is `all_failed` and the run exits 1. Done, all dropped, usage threshold and interrupted exit 0; the rest, `tampered` included, exit 1. A `tampered` stop outranks any earlier reason.

## Usage

Before each launch round the runner reads the plan's limits through `codex app-server` (`account/rateLimits/read`, documented; the `rate_limits` lines in session files are not). Pro has only a weekly window. At or above the threshold (default 80%, `usage_threshold` or `--threshold`) nothing more launches. Once the window is used up Codex spends purchased credits automatically, and the threshold keeps the runner from ever getting there unless the owner raises it. The status line and summary show the percentage and the reset time, and a usage stop says that topping up credits or waiting are the two ways on.

## Run output

Outside the repository, under `run_root` (default `~/queue-runner/runs`), one folder per run named `<YYYYMMDD-HHMMSS>`:

```
<n>-<queue>.jsonl            Codex's event stream
<n>-<queue>.stderr           the container's stderr
<n>-<queue>-scratch/         mounted as /work; holds report.json (the structured report)
summary.txt                  the end-of-run summary
```

`<n>` counts sessions from 1. The summary lists usage at the start and end, the stop reason, dropped queues, one line per session (rows finished, skipped, unfinished, or the failure, and the report path) and input tokens per row per queue.

## Setup

1. Mint a token at `/developers/tokens` with scope `books:admin:merge` and an expiry.
2. Write `~/.config/queue-runner/config.toml` and `chmod 600` it:

   ```toml
   site_url = "https://thegreatestbooks.org"
   token = "tg_..."
   image = "queue-runner:latest"
   ```

   Optional keys: `concurrency` (4), `usage_threshold` (80), `default_claims` (1), `[claims]` per-queue overrides, `model`, `reasoning_effort`, `codex_home_volume`, `memory`, `cpus`, `pids_limit`, `run_root`, `watch_interval_s` (600). `site_url` must be an absolute `https://` address (`http://` only for localhost) with no path beyond an optional `/`. Unknown keys are an error.
3. `queue-runner build-image`.
4. `queue-runner login`: Codex device-code sign-in, stored in the Codex-home volume. ChatGPT's Security Settings must allow device-code sign-in for Codex.
5. `queue-runner usage`: prints the weekly usage and the reset time; a quick check that the login works.
6. First run, attended: `queue-runner run --concurrency 1`. Watch one session per queue type finish, read its report, then raise the concurrency.

From `queue-runner/`: `uv sync --locked`, then `uv run queue-runner ...`. `run --watch` keeps checking every `watch_interval_s` instead of exiting when the queues are empty. `run --follow` prints, above the status table, what each running session's agent does as it happens, one line per event and prefixed with the session id: its messages, each admin tool call with its key arguments and result (a failure shows the error), web searches and page opens, and failed turns. It reads the session's own `<n>-<queue>.jsonl` event log, so it changes nothing about how sessions run; lease tokens are left out of the printed arguments.

## Findings agents file

Agents in every queue file the catalogue problems they find with `file_correction` (`docs/features/mcp-server.md`, "Agent-filed corrections"). The runner needs no change for this: corrections is second in the queue order, so filed findings show up in `waiting` and are worked in the runner's next round. `queue-runner findings-from-sessions` only reads old session files for the one-off backlog sweep.

## Not built

Claude Code or other agents (the agent sits behind a small protocol, so a second one is a local addition), running always-on on the home server, filling queues (fill stays on the admin page), per-queue tool limits on the server, notifications and run history.

Tests: `uv run pytest` in `queue-runner/` (fake agent and fake site: ordering, concurrency, usage stop, drops, 401 stop); the endpoint's Rails tests are in `test/controllers/api/v1/admin/books/agent_queues_controller_test.rb`. CI runs the `queue-runner` job (`uv sync --locked`, ruff, pytest).
