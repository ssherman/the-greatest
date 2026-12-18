# Launch capacity: web server size, Puma and Sidekiq

Short design. Approved by Shane 2026-12-18, for the books launch that weekend.

## Why

The books site's traffic moves onto the new app's web server at launch. Shane wants a good first impression,
not a slow site, and would rather start with too much power and size down once the site has shown it copes.

## What was measured (2026-12-18)

- **Traffic the new site inherits.** About 1.6M requests a day reach the legacy books site's server: a flat
  15–22 requests per second, around the clock, about three quarters of them likely human. The legacy site is
  already struggling: median ~200 ms, but the slowest 5% take 5–40 s in every hour.
- **The new web server has never had real load.** Music and games send it about 80k requests a day, mostly
  answered from the edge cache. Load average 0.07, no CPU steal. Shared 4 CPUs / 8 GB; Sidekiq runs on the
  same box (worker ~3.1 GB, web ~0.9 GB).
- **Puma is the limit, not the box.** Production runs `WEB_CONCURRENCY=1`, `RAILS_MAX_THREADS=5`: one Ruby
  process, which can use about one CPU. At the new site's response times (median 45–170 ms) that tops out
  around 10 requests per second, below what the legacy site receives.
- **Postgres does not need resizing.** About 30% CPU on average over 40 days. The legacy site causes about 97%
  of its query time (mean 6.5 ms a query, against 0.55 ms for the new app), and that load leaves at
  cutover. Resizing it would take music and games down.
- **Edge caching already covers the books apex.** Books pages send 6- or 24-hour cache headers, and the apex
  and `www` cache what the origin says is cacheable, as `new.` does. The cache starts empty at launch, so the
  first hours send more to the server than later ones.

## Approaches considered

1. **Bigger web server, more Puma processes, Sidekiq fenced (chosen).** Little change, done in a day.
2. **Bigger web server and bigger Postgres.** More margin than the numbers call for, and a Postgres resize is
   an outage for the live sites.
3. **Only change Puma on the current box.** Free, but four processes on four shared CPUs compete with
   Sidekiq, the opposite of "more power at first".
4. **Sidekiq on its own server.** Redis is solvable (stays on the web box behind password, TLS and the IP
   allowlist pattern Postgres and OpenSearch use), but a second server, a two-box deploy and networked Redis
   cannot be done safely in two days. A compose CPU and memory limit gives launch the same protection. Left
   as a possible post-launch project.

## Design

1. **Resize the web server to `g6-dedicated-8`** (8 dedicated CPUs, 16 GB, $144/month, from $48). Dedicated
   because the books load is steady, and it is cheaper than the 8-CPU shared plan ($192, 32 GB). The IP is
   kept; music and games are down for a few minutes while the disk moves. Shane runs it at a quiet hour
   before launch day, from the Linode control panel or Terraform's `instance_type`.
2. **One PR, merged after the resize:**
   - `WEB_CONCURRENCY` 1 → 5 in `secrets/.env.production` (SOPS binary format), `RAILS_MAX_THREADS` stays 5.
     Puma 8 reads both, so no `config/puma.rb` change. At most 25 web database connections; Postgres allows
     200, and the legacy site's connections go away.
   - On the `worker` service in `docker-compose.prod.yml`: `cpus: 2` and `mem_limit: 6g`. Puma can never
     lose more than two CPUs to a bulk job, and a runaway job cannot take the box's memory.
3. **`SIDEKIQ_CONCURRENCY` 25 → 10**, a one-line SOPS change after the cutover-day steps (launch-todo
   section 5.1), before the hostname switch. Those steps lean on Sidekiq; afterwards the lower count means
   fewer concurrent queries on the shared Postgres and less memory. The fixed one-thread and four-thread
   capsules are unchanged.
4. **`docs/launch-todo.md`** gets the steps above in order, a first-week check (CPU and memory per container
   with `docker stats`, Puma worker count, origin response times in Cloudflare analytics), and when it is
   safe to size down (a couple of quiet weeks with CPU well below half).

## Non-goals

- Splitting Sidekiq onto its own server.
- Resizing Postgres or OpenSearch (OpenSearch was not measured; search pages are never edge-cached).
- Any Cloudflare rule change.

## Left to the builder

- Exact wording and placement of the launch-todo steps.
- Whether `deployment/ENV.md` needs its example values updated.
