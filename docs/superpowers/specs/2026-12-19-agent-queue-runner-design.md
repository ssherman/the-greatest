# Agent queue runner

Status: design, awaiting the owner's approval (2026-12-19).

## Intent

The owner works the books agent queues by hand: open an admin page, press Copy prompt, paste it into
Codex CLI, wait, restart Codex, repeat for the next queue. Several hundred sessions so far, often
four at once. The runner replaces that with one command: it asks the site which queues have work,
starts a fresh Codex session per batch with that queue's prompt, runs a few at a time in priority
order, keeps an eye on the Codex plan's usage, and stops when the queues are empty or the plan is
near its limit.

Two problems with the manual way shape the design:

- **Sessions grow too large.** A Copy prompt tells the agent to keep claiming until the queue is
  empty, so one session can run for 40 minutes, compact its context, and start its own sub-agents.
  Runs like that have used enough memory and CPU to crash WSL2.
- **Sessions run next to the owner's files.** Queue items include text written by the public
  (corrections, book submissions, list submissions). A session started in the repository can read
  everything the owner's account can read. The runner runs every session in a container that
  holds nothing but what the session needs.

## Goals

- One command starts it; it prints a live status and a summary, and exits when the work is done.
- Works the queues in dependency order (below) so earlier queues feed later ones.
- A few claims per session (default one, at the queue's batch size), then the session exits. No
  session compacts its context.
- A fixed number of sessions at once (default 4), and no session starts its own sub-agents.
- Every session runs in a container with no access to the host's files.
- Reads the Codex plan's usage before each launch, stops launching at a threshold, and says when
  the usage window resets ("wait or top up").
- The prompts stay on the site. The runner never keeps its own copy, so a prompt edited on the site
  is what the next session gets.

## Non-goals

- **Claude Code and other agents.** Codex only for now. The runner keeps the agent behind one small
  interface (start a session with a prompt, read its result and its usage) so a second agent is a
  local addition later, not a rewrite.
- **Always on.** The owner starts it and watches it. Moving it to the home server and running it on
  a timer is a later step; nothing in this design should make that harder.
- **Filling queues.** The runner works what is waiting. Fill stays on the admin page (fact check
  keeps its hourly fill).
- **Server-side tool limits per queue.** Every session uses one merge-scope token (section 4).
  Limiting each queue to its exact tools on the server is its own later piece of work.
- Push notifications, dashboards, run history in the database.

## Anti-goals

- Crashing WSL2 or the machine it runs on.
- Spending purchased Codex credits without the owner choosing to.
- A session that can read the host's files, SSH keys or environment files.
- Prompts that drift between the admin page and the runner.

## Constraints

- **Public repository.** The design, code and docs describe what the runner does, never a way to
  attack the site.
- **Codex CLI with the owner's ChatGPT Pro login**, model GPT-6.3-Astra, reasoning effort high.
  Pro has a weekly usage window and no five-hour window. Once the window is used up Codex spends
  purchased credits automatically; the owner holds none today.
- OpenAI's terms neither allow nor forbid unattended `codex exec` on a personal plan, and its docs
  recommend API keys for automation. The owner accepts this for the owner's own admin work.
- The queues already lease rows, so parallel sessions never share work and a crashed session's rows
  go back to the queue. The runner needs no queue of its own.
- The sessions research on the open web: in one session Codex ran curl about 450 times against
  bookshops, Goodreads, archive.org and PDFs, ran Python, and resized cover images.

## Approaches considered

| Approach | What it is | Why not / why |
|---|---|---|
| **A. A command the owner starts (chosen)** | A local runner that polls the site, launches sessions in a container, stops when empty or at the usage threshold | Chosen: the owner watches it for a while, and the same container can move to the home server later |
| B. Always on, on the home server | The same runner on a timer | Needs usage alerts, failure alerts and a Codex login kept on the server; mistakes run longer before anyone sees them. Later, once A is trusted |
| C. One master prompt | One pasted prompt that walks every queue | Least to build, but one ever-growing session, reader text carried from queue to queue, and it still runs next to the owner's files |

Off-the-shelf tools were researched (December 2026): no product polls an outside queue and drains it
with fresh sessions. Multica (mature, source-available), Agent Fleet, ORCH and NEEDLE assume git
worktrees or keep their own task list; Dagu is a good scheduler but does not report usage; Claude
routines and Codex Automations are tied to one vendor. The site's leases already do the hard part,
so the runner is small. Tools worth borrowing from later: CodexBar's CLI for reading plan usage of
several vendors.

## The design

### 1. The site: one endpoint that lists the queues

`GET /api/v1/admin/agent_queues` (books host), scope `books:admin:read`. It returns the queues in work
order. For each:

- `key` (`book_submissions`, `book_facts`, ...) and `label`;
- `waiting`: what a claim would hand out right now (pending rows with no live lease, not waiting for
  a person). The same number the Copy prompt counts;
- `lease_minutes`: how long one claim is held, so the runner can set a time limit per session;
- `batch_limit`: the claim size the single-batch prompt uses;
- `prompt`: the queue's prompt in its **single-batch** form (below).

The order is defined once, on the server, next to the code that knows why:

1. book submissions, corrections, unapproved lists: few rows, and they create or fix books the
   later queues read;
2. match decisions: rejecting a link re-runs an author's link step and can create duplicate pairs;
3. duplicates: merges shrink every later queue;
4. book facts: fills year, language and description, and is web-verified evidence for origin;
5. fact check: its candidates exclude books with an open book facts row, and some are queued by
   book facts conflicts;
6. author facts: fills the author countries that origin reads;
7. origin, then categories (the launch checklist's order);
8. covers.

List audits, repair verdicts and series are not leased queues and are not listed.

**Single-batch prompts.** The Copy prompts tell the agent to claim again until the queue is empty,
to keep watching when asked, and (the six enrichment prompts) to use sub-agents if it has them. The
endpoint returns each prompt with those three things changed: claim at the queue's batch size
(the size its Copy prompt already recommends: 5 for the enrichment queues, whose items each need
research inside a 30-minute lease; 10 for corrections, book submissions and match decisions; 25
for duplicates; 1 list for unapproved lists), work every row, claim again only up to the
session's claim limit, do not start sub-agents, then end with a structured report and stop. Everything else in the
prompt (the rules, the house rules, the tools) is the Copy prompt's text unchanged, and the Copy
prompt on the admin page does not change. (Design call, after the builder check.)

**Claims per session.** A setting, default 1, sent with the request for prompts. The owner's
own Codex history (324 queue sessions, November and December 2026) shows why a short session is
not much dearer: each session starts with about 30k tokens of prompt, tool list and instructions,
but every tool call already re-sends the whole conversation, so a long session pays for the prompt
on every turn too. Median input tokens per finished row: 131k for one-claim sessions, 115k for
sessions of 11 or more claims, about 14% apart; the long sessions also peaked near 220k tokens of
context, which is where compaction starts. The runner records tokens per row per queue in every
summary, so the setting can be raised for a queue whose numbers say it is worth it.

**The structured report.** Every single-batch session ends with one JSON object of a fixed shape,
enforced by Codex's output-schema option: the queue key, how many rows the claim returned, and how
many the agent finished, skipped (to a person, or closed as skipped) and could not finish, plus a
short free-text note. The runner reads its per-session and run totals from it. The free-text report
each prompt asks for today goes in the note field.

### 2. The runner

A new top-level folder, `queue-runner/`, a sibling of `web-app/` and `data-sources/`: Python, `uv`
with a committed lockfile, its own tests. It runs on the host and talks to Docker and to the site.

The loop:

1. Read Codex usage (section 3). At or over the threshold: launch nothing more.
2. `GET /agent_queues`.
3. Take the first queue in order with `waiting > 0`. A lower queue starts only when every queue
   above it reports 0 waiting; sessions already running may overlap.
4. Fill free slots (up to the concurrency limit, default 4) with sessions on that queue, at most
   one per claim's worth of waiting rows.
5. When a session ends, record its result and go back to 1.
6. When every queue reports 0 and no session is running: print the summary and exit. With
   `--watch`, wait 10 minutes and start again.

One session is one short-lived container (section 4) running `codex exec` with the queue's
prompt: JSON events on, `--ephemeral` and `--ignore-rules` (no session files kept, no rules loaded), the structured final report written to a file, no git repo needed, no stdin
(`< /dev/null`), and a time limit of the queue's lease plus a margin. Its event stream and final
report are saved outside the repository, one folder per run.

Failures:

- A session that exits with an error, reports a failed turn or hits its time limit counts as a
  failure. Two failures in a row on one queue drop that queue for the rest of the run, and the
  summary says so. Its rows go back to the queue when their leases lapse.
- The shared Codex-home volume is reset at the start of every run to `auth.json` (and its lock
  files) plus a freshly generated `config.toml`, and checked before every session start and at the
  end of the run (section 4). A failed check stops the run as `tampered`.
- A Codex usage-limit error stops all launching at once.
- Queues dropped for repeated failures make the run end as `all_failed`, which exits non-zero.
- The site answering 401 (token expired or revoked) stops the run with a message saying the token needs renewing; 403 says the token lacks its scope or the request was blocked.

### 3. Usage

Before each launch the runner reads Codex's rate limits through `codex app-server`
(`account/rateLimits/read`): used percent of the weekly window and when it resets. That method is
documented; the `rate_limits` lines in session files are not, and are not used.

- Default threshold: stop launching at 80% of the weekly window, configurable. The runner never
  launches at 100%, so it never reaches purchased credits unless the owner raises the threshold
  to allow it.
- The status line shows usage and the reset time; the summary shows usage at the start and the end
  of the run.
- When it stops for usage it says so plainly: the percentage, the reset time, and that topping up
  credits or waiting are the two ways on.

### 4. The containers

One container per session, started by the runner when the session starts and removed when it ends.
(Design call, after the builder check: in one shared container any session could read another
session's environment, and memory and CPU caps would apply to all sessions together.)

- **Image:** a pinned Codex CLI version, curl, Python 3, a PDF-to-text tool (poppler), image tools
  (libvips or ImageMagick). Runs as a non-root user. Built once, reused by every session.
- **Mounts:** an empty scratch folder of its own, and one named volume shared by every session for
  Codex's home (its login and config). No repository, no home directory, no host environment files.
- **Network:** open (the owner's decision, 2026-12-19), because research uses curl on arbitrary
  sites, PDFs and cover images. What an injected note could reach is therefore limited by what is
  inside the container: the Codex login on the shared volume and the site token.
- **Limits per session:** hard memory, CPU and process-count caps on each container, so a runaway
  session is killed on its own instead of starving the others or taking WSL2 down.
- **One shared Codex home.** OpenAI advises against several concurrent jobs sharing one login file,
  because a token refresh by one can invalidate the others. Whether four containers sharing one
  Codex home volume stay signed in is the first thing to prove (below). If they do not, the
  fallback is a lock the runner holds around Codex's token refresh, or a separate login per slot.
- **Codex config:** sub-agents switched off (the prompt also says not to start them), the admin MCP
  server configured by URL with its bearer token read from an environment variable, approvals not
  requested (the container is the boundary). A session can write to the shared volume, so no
  session reads its `config.toml`: each runs `codex exec --ignore-user-config` and gets every
  setting as a `-c key=value` override from the runner's config. The generated `config.toml` stays
  for login and the usage reader only.
- **Integrity check (owner decision, after review).** The volume cannot be read-only or per-session
  (see Findings 7), so the runner prevents and verifies. Every session container mounts read-only
  empty placeholders (a tiny tmpfs for directories; also on the usage reader and login containers) over `AGENTS.md`, `AGENTS.override.md`, `skills`, `prompts`, `rules`, `hooks`,
  `plugins` and `memories`, and `/dev/null` over `models_cache.json` (the apps feature is off). Before
  every session start and at the end of the run, a short container (volume read-only, no network, no
  token) prints the sha256 of `config.toml` and the top-level names with type and size. The check
  fails when the hash differs from what the runner wrote, or when a watched name (or any `memor*`
  name, any case) holds content; empty placeholders pass. On failure it stops every session, resets
  the volume and ends the run as `tampered`, naming the change and the sessions that ran since the
  last passing check. If the check cannot run, nothing launches; three failures in a row end the run
  as `check_unavailable`. The check sees the home only when it runs. Residual risk: a file Codex
  reads that is on no list; the lists are checked against 0.179.0 and re-checked on every version
  bump, including `models_cache.json` and the apps caches. The first attended run confirms the
  model resolves with `models_cache.json` unreadable (a model catalog fetch with the cache masked is expected, not yet shown). Codex's own `memories_<n>.sqlite` store is accepted by exact pattern; an unreadable listing counts as tampering. Codex cannot self-upgrade in the container.

**One site token.** The owner mints one personal token at `/developers/tokens` with
`books:admin:merge` (which includes write and read) and an expiry (admin tokens require one). The
runner passes it to each session in that session's container environment. It lives in the
runner's config on the host, never in the image or the shared volume. A split into a write-only
token for some queues was considered and dropped (the owner's decision, 2026-12-19): the queues
that carry the most public text need merging anyway, so the split protected little. Limiting each
queue to its own tools on the server remains the real answer, and is a non-goal here.

### 5. What the owner sees

```
$ queue-runner                      (example numbers)
Codex weekly 34% used, resets Tue 14:00 · stops at 80%

Book submissions     0
Duplicates          12 waiting   2 running
Book facts         240 waiting   2 running
Fact check          31 waiting   next
Origin               0

Finished 9 · skipped to a person 2 · failed 0
```

At the end: one line per session (queue, rows done, skipped, failed, path to its report), tokens
per row for each queue, and the usage change over the run.

## Prove first

The first task of the plan is a throwaway check of the parts the design rests on, on the Codex
version that will be pinned:

1. `codex exec` in the container calls admin MCP tools with no human approving them. (An open Codex
   issue reports exec cancelling MCP calls even with approvals off.)
2. Four `codex exec` sessions at once, in four containers sharing one Codex home volume, all stay
   signed in, including across a token refresh.
3. `account/rateLimits/read` through `codex app-server` returns the weekly window in the container.
4. Sub-agents can be switched off, and a session told to start some cannot.
5. A container's memory cap kills that session without affecting the others.
6. Codex's output-schema option produces the structured report at the end of an MCP-heavy session.

If 1 or 2 fails, the design changes before anything else is built.

### Findings (2026-12-21, Codex CLI 0.179.0)

Pinned version: **Codex CLI 0.179.0**, image based on `node:24-bookworm-slim` with curl, Python 3,
poppler-utils and libvips-tools, non-root user `agent` (uid 10001), `CODEX_HOME=/home/agent/.codex`.

1. **MCP without approval: passes.** `codex exec --json --skip-git-repo-check
   --dangerously-bypass-approvals-and-sandbox -m gpt-6.3-astra -c model_reasoning_effort="..."`
   with stdin from `/dev/null` called `list_enrichment_queues` and `claim_enrichment_items` (on an
   empty queue) to completion. MCP config: `[mcp_servers.admin] url = "<site>/api/mcp/admin"`,
   `bearer_token_env_var = "QUEUE_RUNNER_SITE_TOKEN"`. The books site is now
   `https://thegreatestbooks.org`; `new.thegreatestbooks.org` answers 301 there, and neither the
   MCP client nor the site client should rely on following it.
2. **Shared login: passes, refresh not observed.** Three rounds of four concurrent containers on one
   Codex-home volume all completed; `auth.json` did not change, so no token refresh happened during
   the check. The first real runs are the refresh test; the runner's failure and usage-unreadable
   rules are what catch a lost login.
3. **Usage: passes.** `codex app-server` over stdio JSON-RPC: `initialize` (with `clientInfo`),
   the `initialized` notification, then `account/rateLimits/read` returns
   `result.rateLimits.primary` with `usedPercent`, `windowDurationMins` (10080) and `resetsAt`
   (epoch seconds), plus `credits.hasCredits`, `planType` and `rateLimitReachedType`. It also
   lists `rateLimitResetCredits` (free full resets the account holds). Fixture:
   `queue-runner/tests/fixtures/rate_limits.json`.
4. **Sub-agents off: passes.** `[agents] enabled = false` with `[features] multi_agent_v2 = false`.
   (`[features] multi_agent` is deprecated and makes every session emit a warning item; do not set
   it.) Asked to start sub-agents, the model reported that `spawn_agent` is missing.
5. **Memory cap: passes.** `--memory 512m --memory-swap 512m`: the container that over-allocated
   exited 137 and the one beside it finished normally.
6. **Structured report: passes.** `--output-schema <schema> -o <file>` wrote a valid report with
   the six fields. Fixtures: `session_ok.jsonl`, `session_ok.report.json`. The usage-limit
   fixture `session_usage_limit.jsonl` is crafted from the documented message, not observed.

7. **Why one shared, writable Codex home.** Codex 0.179.0 saves the login by writing a temp file
   and renaming it over `$CODEX_HOME/auth.json`, and serialises refreshes with
   `$CODEX_HOME/auth.lock`. A single-file mount breaks the rename, and per-session copies race on
   refresh, so every session shares one directory. `codex exec --ignore-user-config` skips
   `config.toml` (auth still uses `CODEX_HOME`); `-c` is deprecated in 0.179.0 but works.

Review follow-up: exec cannot ask for approval, so `[mcp_servers.admin]` carries
`default_tools_approval_mode = "approve"`. Only non-destructive tools (list, claim) were checked
hands-on; the destructive-tool path is verified on the first attended run, with a dry-run merge.

Also found: the scratch folder is mounted into a container running as uid 10001, so the runner
must create it writable by that user (a bind-mount folder Docker creates is owned by root and the
session cannot write its report). `codex exec` prints "Reading additional input from stdin" to
stderr even with stdin closed; it is harmless. Event items seen: `error` (with `severity`
`warning`), `mcp_tool_call` (`server`, `tool`, `status`, `error`), `tool_call`, `agent_message`;
`turn.completed.usage` has `input_tokens`, `cached_input_tokens`, `output_tokens`,
`reasoning_output_tokens`.

## Left to the builder

- How the single-batch form is produced from the existing templates, as long as the Copy prompt
  output does not change.
- The exact Codex flags and config keys on the pinned version, the image's base, the memory and CPU
  numbers, the session time-limit margin.
- The runner's config file format and where run output is stored (outside the repository).
- The status display library.

## Documentation and tests

- A feature doc `docs/features/agent-queue-runner.md` with its `docs/manifest.yml` entry, and the
  queue order written there.
- Rails: tests for the endpoint (order, counts, fields, read scope required; each single-batch prompt
  has no claim-again, keep-watching or sub-agent instruction and asks for the structured report;
  the Copy prompts are unchanged). No E2E test: the change adds no page.
- Runner: pytest with a fake agent and a fake site: ordering, the concurrency limit, the usage
  stop, the two-failure drop, the 401 stop.
