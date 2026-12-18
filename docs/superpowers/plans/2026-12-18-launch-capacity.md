# Launch Capacity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ready the production web server for the books launch: five Puma processes, a CPU and memory fence on
Sidekiq, and the manual steps (resize, Sidekiq thread drop, first-week checks) written into the launch todo.

**Architecture:** Configuration only. `WEB_CONCURRENCY` lives in the SOPS-encrypted `secrets/.env.production`,
which the deploy workflow decrypts to `.env` on the server; the worker's limits live in
`docker-compose.prod.yml`, which the same workflow applies with `docker compose up -d`. No Ruby changes: Puma 8
reads `WEB_CONCURRENCY` and `RAILS_MAX_THREADS` itself.

**Tech Stack:** Docker Compose, SOPS (age), Puma 8.2, Sidekiq.

**Spec:** `docs/superpowers/specs/2026-12-18-launch-capacity-design.md`

## Global Constraints

- `WEB_CONCURRENCY=5`; `RAILS_MAX_THREADS` stays `5`.
- Worker service: `cpus: 2`, `mem_limit: 6g`. No limits on `web`, `redis` or `nginx`.
- `SIDEKIQ_CONCURRENCY` is **not** changed in this branch. It goes 25 → 10 by hand after launch-todo section 5.1.
- `secrets/.env.production` is SOPS **binary** format: decrypt and encrypt with `--input-type binary
  --output-type binary`, never dotenv (it drops comment lines), never `sops set`. The re-encrypted file must
  decrypt to the original with exactly one line changed.
- Never write decrypted secrets inside the repo; use the session scratchpad and delete the file afterwards.
- Public repo: no IP addresses, zone ids or Cloudflare rule details in any committed file.
- Merging deploys. The PR is merged **only after** the web server runs on `g6-dedicated-8`.

## Review Focus

1. **Merged before the resize.** Five Puma processes (~0.8 GB each) plus the worker (~3.1 GB) on today's 8 GB
   box would swap or OOM. The PR description and the launch-todo step must both say "resize first, then merge".
2. **Worker hits `mem_limit`.** Docker kills the container; `restart: unless-stopped` brings it back, but jobs in
   flight are lost. 6 GB is about twice today's 3.1 GB. The first-week check must name worker memory against 6 GB.
3. **SOPS re-encryption damages the file.** Wrong format flags drop comments or reorder lines, and the next deploy
   writes a broken `.env` for every site. Task 2's diff check is the guard.
4. **Database connections.** 5 processes × 5 threads = 25 web connections at most (the pool is per process and only
   used up to the thread count), against `max_connections` 200. Nothing to change; the launch-todo note states it.
5. **Terraform state drift.** A resize done in the Linode control panel leaves `deployment/terraform` describing
   `g6-standard-4`. The launch-todo step says which way to do it and to keep the Terraform type in step.

---

### Task 1: Fence the Sidekiq worker

**Files:**
- Modify: `docker-compose.prod.yml` (the `worker` service)

- [ ] **Step 1: Add the limits** to the `worker` service, next to `stop_grace_period`, with a short comment:
  why (a bulk job can never take more than two CPUs from Puma, or the box's memory) and that 6 GB is about
  twice the worker's measured 3.1 GB.

```yaml
    cpus: 2
    mem_limit: 6g
```

- [ ] **Step 2: Verify the file renders with the limits**

Run (from the worktree root): `docker compose -f docker-compose.prod.yml --env-file /dev/null config 2>/dev/null | sed -n '/^  worker:/,/^  [a-z]/p' | grep -E 'cpus|mem_limit'`
Expected: `cpus: 2` and `mem_limit: "6442450944"` (Compose normalises `6g` to bytes). If `config` fails on a
missing `.env`, run it with `touch .env` in a scratch copy instead; never decrypt the real one into the repo.

- [ ] **Step 3: Commit**

```bash
git add docker-compose.prod.yml
git commit -m "Fence the Sidekiq worker to 2 CPUs and 6 GB"
```

### Task 2: Five Puma processes

**Files:**
- Modify: `secrets/.env.production` (SOPS binary)
- Modify: `deployment/ENV.md` (`WEB_CONCURRENCY` entry and the example block)

- [ ] **Step 1: Decrypt to the scratchpad**

Run: `sops -d --input-type binary --output-type binary secrets/.env.production > "$SCRATCH/env.before"` and
`cp "$SCRATCH/env.before" "$SCRATCH/env.after"`, where `$SCRATCH` is the session scratchpad.

- [ ] **Step 2: Change the one line** in `env.after`: `WEB_CONCURRENCY=1` → `WEB_CONCURRENCY=5`.

- [ ] **Step 3: Re-encrypt**

Run: `sops -e --input-type binary --output-type binary --filename-override secrets/.env.production "$SCRATCH/env.after" > secrets/.env.production`

- [ ] **Step 4: Verify exactly one line changed**

Run: `diff <(sops -d --input-type binary --output-type binary secrets/.env.production) "$SCRATCH/env.before"`
Expected: exactly `< WEB_CONCURRENCY=5` / `> WEB_CONCURRENCY=1`, nothing else. Then `rm "$SCRATCH"/env.*`.

- [ ] **Step 5: Correct `deployment/ENV.md`.** The `WEB_CONCURRENCY` entry says the default is `2`; Puma's
  real default when unset is single mode (no workers). State that production runs 5 on 8 dedicated CPUs with 5
  threads each. Set the example block to `RAILS_MAX_THREADS=5`, `WEB_CONCURRENCY=5`, `SIDEKIQ_CONCURRENCY=10`.

- [ ] **Step 6: Commit**

```bash
git add secrets/.env.production deployment/ENV.md
git commit -m "Run five Puma processes in production"
```

### Task 3: Launch-todo steps

**Files:**
- Modify: `docs/launch-todo.md` (section 4 "Before cutover, once", section 5.1 "Cutover day", section 5.3 "After launch")

Each step is written in the todo's existing voice and marked as Shane's (it changes production). Link the spec.

- [ ] **Step 1: Section 4, a new step "Web server for launch"**, in this order:
  1. Resize the web server to `g6-dedicated-8` (8 dedicated CPUs, 16 GB) at a quiet hour, not on launch day.
     Music and games are down for a few minutes while the disk moves; the IP is kept. Either way, leave
     `deployment/terraform` saying `g6-dedicated-8`.
  2. Then, and only then, merge the launch-capacity PR (five Puma processes, worker fenced to 2 CPUs and 6 GB).
     Merging before the resize would overload the 8 GB box.
  3. Check after the deploy: `docker stats --no-stream` shows the worker's limit at 6 GiB, and the web
     container runs five Puma workers (Puma's boot lines in `docker logs the-greatest-web` include
     `Workers: 5`; the image has no `ps`).
- [ ] **Step 2: Section 5.1, a new last step "Lower Sidekiq's threads"**: after every step above,
  `SIDEKIQ_CONCURRENCY` 25 → 10 in `secrets/.env.production` (the file is SOPS binary: spell out `--input-type binary --output-type binary` when decrypting and encrypting),
  merge, deploy. The fixed capsule threads do not change.
- [ ] **Step 3: Section 5.3, "First week on the bigger server"**: daily for a week, `docker stats --no-stream`
  (web CPU and memory, worker memory against its 6 GB limit), `uptime` load against 8 CPUs, and origin response
  times for the books apex in Cloudflare analytics. Database connections stay well inside Postgres's 200
  (25 web at most). Size down after two quiet weeks with CPU well below half: `g6-dedicated-4`, and
  `WEB_CONCURRENCY` 3 in the same change.
  Do the size-down as a Terraform rebuild on `linode/ubuntu26.04` (the web server is the last on 24.04;
  Postgres and OpenSearch are on 26.04), not a resize: one planned change on a quiet week. A rebuild means a
  new IP, so certificates, DNS and the Postgres and OpenSearch allowlists move with it.
- [ ] **Step 4: Verify** `cd web-app && bin/rails test test/lint/` passes (the docs manifest lint and others
  scan `docs/`).
- [ ] **Step 5: Commit**

```bash
git add docs/launch-todo.md
git commit -m "Launch todo: web server resize, Puma processes, Sidekiq threads"
```
