# AGENTS.md

The Greatest — one Rails 8 app serving four sites (books, music, movies, games) from a single
codebase, switched by hostname. The Rails app lives in **`web-app/`**. This file is the canonical
guide for every coding agent; deeper detail lives in `docs/` (linked at the bottom). Claude Code
reads it via an `@AGENTS.md` import in `CLAUDE.md`. Put project guidance here, not there.

## Working directory (read first)

Run **all** Rails/yarn commands from `web-app/`. Docs live in `docs/` at the **project root**, not
`web-app/docs/`. When in doubt, `pwd` first.

```bash
cd web-app
```

## Commands

```bash
bin/dev                       # foreman: web + sidekiq + JS/CSS watchers. Needs a TTY; agents don't use it
bin/setup                     # install deps, prepare db, boot
bin/rails test                # unit/integration (Minitest)
bin/rails test test/models/music/   # scope to a namespace/dir
bin/rails db:test:prepare test   # what CI runs (no system tests)
bundle exec standardrb        # lint (Ruby Standard style, see .standard.yml); `--fix` autocorrects. NOT bin/rubocop (omakase — conflicting style)
yarn test:e2e                 # Playwright E2E (needs local dev server + e2e/.env)
yarn build:all                # JS (Rollup) + per-domain CSS (Tailwind)
```

Before claiming work is done, run `bin/rails test` (plus `test:system` for UI changes) and `bundle exec standardrb`, and add a Playwright E2E test for any new user-facing page/flow. The owner does **not** use brakeman — do not run it. CI runs `bin/rails test` and `standardrb` on every PR and blocks the merge if either fails; it also gates the image build, so a red suite on `main` means no deploy. CI does **not** run system tests or E2E — those stay local.

## Where code actually lives

```
web-app/app/
  models/<domain>/        # Music::Album, Books::Book, ...  (shared models like user.rb at root)
  lib/services/<domain>/  # business logic — services live HERE, NOT app/services/
  lib/data_importers/     # external-source importers (see docs/features/data_importers.md)
  lib/{search,rankings,item_rankings,actions,filters}/   # more domain logic
  sidekiq/                # background jobs (Sidekiq) — NOT app/jobs/
  components/             # ViewComponents
  policies/               # authorization
  controllers/            # + admin/ namespace
  javascript/             # {application,books,music,movies,games}.js entrypoints + Stimulus controllers/
  assets/stylesheets/<domain>/application.css  # built to assets/builds/ (no Rails asset pipeline)
web-app/test/             # mirrors app/, namespaced to match (module Music; class AlbumTest)
docs/                     # project root, NOT web-app/
```

## The Python data service (`data-sources/`)

Python lives in `data-sources/` at the project root, a **sibling of `web-app/`, never inside
it**. Run Python commands from `data-sources/` and Rails commands from `web-app/`. Dependencies
are `uv` with a committed lockfile — development and CI installs use `uv sync --locked --extra
fetcher --extra recommender --extra worldcat --extra wikidata` (the Open Library image deliberately does not: its own Dockerfile installs with `--no-dev`
and no `--extra`, so it never carries Camoufox). Every install form fails on drift instead of
silently resolving something new. The built artifact lives outside the
repo at `/home/shane/ol-data/versions/<dump-date>/` and is mounted into the service read-only. Four
boundaries, enforced structurally: it never writes to Rails; it holds nothing that is not
rebuildable from a dump; it is never on a public request path; no covers, no public search, no
serving. See `docs/features/open-library-data-service.md`.

`data-sources/` now holds four services with separate images: the Open Library API, the
**page fetcher** (`docs/features/page-fetcher-service.md`), which returns rendered HTML through one
Camoufox browser per fetch, the **WorldCat lookup API** (`docs/features/worldcat-data-service.md`), and
the **Wikidata lookup API** with its weekly build (`docs/features/wikidata-data-service.md`).
The page fetcher's dependencies are the `fetcher` extra. Development and CI install every extra with
`uv sync --locked --extra fetcher --extra recommender --extra worldcat --extra wikidata`. `recommender` is the
collaborative-filtering trainer: its own image, never in the OL or fetcher images. `worldcat` is the
build-only zstd reader for the artifact build; no image installs it. `wikidata` is the build's
dump reader (isal, orjson, pyyaml) for the Wikidata data service
(`docs/features/wikidata-data-service.md`); its own image installs it,
the OL and fetcher images never do.

## The queue runner (`queue-runner/`)

Python in `queue-runner/` at the project root, a **sibling of `web-app/` and `data-sources/`**, runs
the books agent queues with short Codex sessions, each in its own container. Run Python commands
from `queue-runner/` (`uv sync --locked`, `uv run pytest`, `uv run ruff check .`,
`uv run ruff format --check .`; CI runs the same in its `queue-runner` job). It talks to the site
through `GET /api/v1/admin/agent_queues` and holds one `books:admin:merge` token in its own config
file, never in the repository. See `docs/features/agent-queue-runner.md`.

## The development database is not disposable

**`bin/refresh-dev-db.sh` restores the whole production dump, books included.** It runs
`pg_restore` with no table or schema filters, so everything in the nightly backup comes back.
Production holds the books data — the dev database is itself an old restore of production, and
30,437 production users sit in the pre-Firebase V1 cohort alone (verified 2026-09-03).

Two earlier versions of this section were wrong about this. The first said the books data existed
**only in development**; the second kept the conclusion ("does not cover books") after removing the
premise. Between them they misled three sessions into believing a lost dev database costs an
hours-long `data_migration:all` re-run against the legacy DB. It does not — it costs a restore.

What a refresh does **not** bring back is anything created since the last nightly backup, and it
replaces the database wholesale rather than merging. So this is still not a database to treat as
disposable; the cost of losing it is just far lower than this section used to claim.

A refresh needs no E2E steps: `yarn test:e2e` runs `bin/rails e2e:prepare` itself, which rebuilds the
three Playwright accounts' roles, membership, seed data and Stripe sandbox plans from nothing.

Do not swing the other way on the production side either. **Production's books data is not live
user data yet, but it stops being disposable at the legacy-sync switch-over.** Books has not
launched and nobody signs in as those rows today. There is no pre-launch truncate any more
(`docs/features/books-legacy-sync.md`). Until `data_migration:sync_init` runs, the weekly
`data_migration:all` still overwrites books from legacy. After it (`LegacySyncWatermark.exists?`),
merges, deletes and edits made in production are kept: the catalog there is the master, and the
weekly `data_migration:sync` only adds what is new on legacy and re-matches legacy users' data.
Music and games ARE live on the same database, so a destructive command there is an outage. Any
books step you plan for production that runs downstream of the sync (uid write-backs, the Goodreads
replay's `apply`) is a **repeating** step: it re-runs after each sync and again in the final launch
sequence. Design those steps to be idempotent and then actually exercise that, rather than
scheduling them once.
One caveat on "nobody signs in": every domain's auth widget points at the **same**
Firebase project (`projectId` is hardcoded in `firebase_auth_service.js`; only `authDomain` varies),
so any account pushed into Firebase becomes signable-in on live music and games immediately,
whether or not books has launched.

- **Never run a destructive command against development.** A `PreToolUse` hook
  (`.claude/hooks/block-destructive-db.sh`) hard-blocks `create_fixtures`, `db:drop`/`db:reset`/
  `db:schema:load`, bulk `delete_all`/`destroy_all`/`update_all` in `rails runner`, and raw
  `DROP`/`TRUNCATE`/`DELETE FROM`, unless `RAILS_ENV=test` is explicit.
- **`ActiveRecord::FixtureSet.create_fixtures` TRUNCATES every table it names.** It is not a read.
  To inspect a fixture, read the YAML: `sed -n '/^name:/,/^$/p' test/fixtures/<file>.yml`.
- **Snapshot before bulk work:** `bin/snapshot-dev-db.sh --label pre-migration`, restore with
  `bin/snapshot-dev-db.sh --restore`. Turns an hours-long rebuild into a ~1 minute restore.
- `bin/refresh-dev-db.sh` restores **everything** in the production backup — music, games and
  books alike. `pg_restore` is invoked with no `-t`/`-T`/`-n` filters. Expect the counts to move:
  a refresh after the production migration took books from 126,330 to 157,806 and authors from
  58,247 to 70,973. Anything **derived** from the dev database is stale afterwards and has to be
  regenerated — the Open Library books export and its evaluation pool, for instance.
- **The legacy books DB (`the_greatest_books_legacy`) is the same script with `--legacy`**
  (both databases) or `--legacy-only` (leave `the_greatest_development` alone). It comes from
  the `postgres_tgb_backup_*` files in the same bucket: ~5 GB down, ~65 GB restored, ~25 minutes.
  Only the books data migration (`data_migration:*`) reads it. Annotaterb's post-`db:migrate`
  hook also connects to every development database in `database.yml`, so a missing legacy DB
  makes it error. The restore script sets `ANNOTATERB_SKIP_ON_DB_TASKS=1` because a restore runs
  no migration. Nothing else may set it (see "Schema annotations" below): if the hook errors on
  a missing legacy DB, restore it with `--legacy-only`.

**The test database is per-checkout.** `config/test_database_name.rb` names the test primary after
the directory the checkout lives in, so each git worktree gets its own
`the_greatest_test_<worktree>_<digest>_wt` plus the `_0..N` databases `parallelize` fans it out to.
The main checkout and CI keep the unchanged `the_greatest_test`. This is what makes it safe to run
`bin/rails test` in several worktrees at once — before it every worktree shared one set of databases,
and concurrent runs truncated each other's fixtures, producing phantom failures in a suite that was
actually green. Two parts of that name are load-bearing: the digest, because slugging is lossy and
`feature-x`/`feature_x` would otherwise share a database; and the `_wt` terminator, because worker
databases end in `_<digit>`, so without it worktree `feature-1` would claim the database worktree
`feature` uses for its worker 1. Override with `TEST_DATABASE` if you need to — the prune script
leaves any name it did not derive alone. Deleting a worktree leaves ~165 MB behind:
`bin/prune-worktree-test-dbs.sh` (`--list` to look first) drops the databases whose worktree is gone.

## Running agents in parallel (worktrees)

Several agents work this repo at once, each in its own git worktree. Test databases are already
isolated per checkout (see above) — `bin/rails test` is safe to run concurrently.

**Starting the app: `yarn build:all`, then `bin/rails server`.** Not `bin/dev` — it needs a TTY,
and its Sidekiq and file-watcher processes are not wanted for a test run.

**Port 3000 is shared, and this silently corrupts E2E results.** Caddy proxies every dev hostname
to `localhost:3000` regardless of which worktree is listening, and Playwright targets those
hostnames. If another worktree holds the port, your E2E run tests ITS code and reports the result
as yours — green when you are broken, red when you are fine, with nothing in the output to show
it. Before `yarn test:e2e`, confirm the port is yours:

```bash
pid=$(ss -ltnpH 'sport = :3000' | grep -oP 'pid=\K[0-9]+' | head -1)
[ -n "$pid" ] && readlink /proc/$pid/cwd || echo "port 3000 is free"
```

If it prints another checkout, stop and tell the user — do not kill their server, and do not run on
another port to work around it (routes are host-constrained, so `localhost:<port>` 404s everywhere).
There is deliberately no per-worktree port or hostname; do not propose adding one.

**A worktree needs five gitignored files git will not bring:** `.env`, `web-app/.env`,
`web-app/config/master.key`, `web-app/e2e/.env`, `web-app/node_modules`. Claude Code's worktree tool
copies them in; a hand-made worktree goes in `.worktrees/<name>` and must copy all five from the main
checkout (`git worktree list --porcelain | head -1 | cut -d' ' -f2`) or the app will not boot.

## Non-negotiable conventions

- **Use Rails generators** — never hand-create models/controllers/jobs/components. Generators create
  the matching test file. Jobs: `bin/rails generate sidekiq:job music/foo` (NOT `generate job`).
- **Namespace all media code** (`Books::`, `Movies::`, `Games::`, `Music::`); shared models (`User`,
  `List`, `RankingConfiguration`) stay in the global namespace. Tests must mirror the namespace.
- **Skinny models, fat services.** Models hold only validations/associations/scopes. Business logic
  goes in service objects under `app/lib/services/<domain>/` using the Result pattern:
  `Result = Struct.new(:success?, :data, :errors, keyword_init: true)` (`keyword_init` is kept on
  purpose — a Standard cop is disabled for it).
- **Rails 8 enum syntax:** `enum :status, { active: 0 }` (colon prefix), never `enum status: {...}`.
- **Schema annotations: ALWAYS run annotaterb.** Every migration and every new or changed model
  ships with its annotation update in the same commit. `bin/rails db:migrate` runs annotaterb by
  itself, and `bundle exec annotaterb models` runs it by hand. Never set
  `ANNOTATERB_SKIP_ON_DB_TASKS`, never put it in a plan or a subagent brief, and never hand-write
  a `# == Schema Information` block. Skipped runs pile up into huge one-off annotation PRs, which
  is exactly what the tool exists to prevent. The dev database is shared between worktrees, so it
  can hold another branch's columns (`bin/rails db:migrate:status` lists that branch's migrations
  as `NO FILE`). Check the annotation diff and delete only the lines for columns your branch's
  `schema.rb` does not have. Never skip the run to avoid them.
- **Polymorphic associations** use the `_able` suffix (`reviewable`, `listable`). In fixtures use
  `listable: dark_side (Music::Album)` — never set `_type` manually.
- **DataImporters:** for identifiers always `find_or_initialize_by`, never `build` (avoids dupes on
  provider re-runs). See `docs/features/data_importers.md`.
- **AI response schemas are `OpenAI::BaseModel` subclasses.** `to_json_schema` is a **class** method —
  `schema.new.to_json_schema` raises `NoMethodError`. There is no `RubyLLM::Schema` in this app.
- **Build OpenSearch clients through `Search::Shared::Client.instance`**, never `OpenSearch::Client.new`.
  It carries the serializer that avoids multi_json's deprecated API; the serializer only needs
  configuring in one place, and the three separately-constructed clients this replaced (`Search::Base::Index`,
  `Search::Base::Search`, and the shared client) were three places that had to be kept in sync.

## Testing (Minitest + fixtures + Mocha)

- 100% coverage of public methods; never test private methods. Stub all external APIs (Mocha).
- **Check actual fixture names** before referencing — they are semantic (`regular_user`), not `one`/`two`.
- Auth in integration tests: `sign_in_as(@user, stub_auth: true)`. JSON requests use `as: :json`.
- Controller tests assert **behavior** (status codes, params, no errors) — never HTML/CSS/copy. If a
  designer could change it freely, don't test it.
- **Every new user-facing page/flow needs a Playwright E2E test** in `web-app/e2e/tests/`. Add
  `data-testid` (kebab-case) only when role/text/label can't target an element.
- **Minitest is 6.x.** `assert_equal nil, x` is a **hard failure**, not a warning — use `assert_nil`, or
  compare tuples (`assert_equal [a, b], [x, y]`) when the intent is "these did not change" and one of
  them may be nil. Also gone in 6: `assert_send`, `minitest/mock` (its own gem now — we don't use it),
  the `MiniTest` namespace, and spec expectations on `Object`.
- **Sidekiq test mode is `Sidekiq.testing!(:inline)`** (set globally in `test_helper.rb`); never
  `require "sidekiq/testing"`, which Sidekiq 9 removes. `Sidekiq::Testing.fake! { }` blocks still work
  and are how you stop a job from running inline inside one test.
- **A clean `bin/rails test` emits no warnings** beyond two known upstream sources (`weighted_list_rank`'s
  position `puts`, and npm/yarn during `test:prepare`). A new warning line is a regression — fix the
  cause, don't filter the output. ~190 lines of noise accumulated once because nobody was watching.

## Frontend

Server-first + progressive enhancement: Turbo Frames, minimal Stimulus controllers, ViewComponents,
DaisyUI 5 on Tailwind CSS 4. JS bundled by Rollup into per-domain IIFE bundles; CSS built per domain.
No Rails asset pipeline — builds are served from `public/`.

**Page layout:** new and changed pages use `PageComponent` (shape `:wide` or `:narrow`),
`PageHeaderComponent` and `PanelComponent`, and never add their own `container` (the layout's `<main>`
provides it; `test/lint/page_container_test.rb` enforces this). See `docs/guides/style-guide.md`.
This covers the public and account pages, not admin: admin pages have their own layout and card
style (`card bg-base-100 shadow-xl`), and the lint skips `app/views/admin/` and `app/components/admin/`.

**DaisyUI is 5.7.x, Tailwind is v4.** These classes were removed in v5 and fail **silently** — absent
from the compiled CSS, no build error, no visual change: `form-control`, `label-text`,
`label-text-alt`, `input-bordered`, `select-bordered`, `textarea-bordered`, `file-input-bordered`,
`input-disabled`, `table-hover`, `tabs-boxed`. Use `fieldset` + `fieldset-legend`, `label`, and bare
`input`/`select`/`checkbox` instead. `.select` is single-line only — on `<select multiple>` it sets
`display:inline-flex` and renders the options as an unreadable row; there is no daisyUI multi-select.
**A branch-wide sweep already removed every occurrence of these ten classes from the codebase**, so
copying form markup from a neighbouring view or component is safe again — for anything new or
unfamiliar, `docs/external-libraries/daisyui-llms.txt` (pinned at the installed version) remains the
authority. `test/lint/daisyui_v4_classes_test.rb` scans `app/views/**`, `app/components/**`,
`app/javascript/**`, and `app/helpers/**` for the removed classes and fails on any new occurrence; its
allowlist is empty and is meant to stay that way — the fix when it fails is to remove the class, not
to add an entry.

**Turbo Frames trap links.** Every `<a>` inside a `turbo_frame_tag` navigates *that frame*, so a
link to another page renders "Content missing". Put `target: "_top"` on any frame whose contents
link off-page, and opt pagination back in with
`@pagy.series_nav(anchor_string: 'data-turbo-frame="<frame_id>"')`. The
`assert_no_frame_trapped_links` integration assertion guards this.
`target: "_top"` releases **forms** inside the frame as well as links; a form that must update the
frame in place needs `data: {turbo_frame: "<frame_id>"}`. The guard checks anchors only.

## Specs and planning

**Use the superpowers defaults. Specs go in `docs/superpowers/specs/`**, named
`YYYY-MM-DD-<topic>-design.md`. Plan non-trivial work there via the `superpowers:brainstorming` →
`superpowers:writing-plans` flow. That is the only live spec location.

**`docs/specs/` and `docs/spec-instructions.md` are the OLD way and are archived data.** They
describe a numbered-spec workflow (`060-album-merge-feature.md`, a `templates/` dir, a `completed/`
dir) that this project no longer follows. Read them for historical context on shipped features —
never add to them, never follow their instructions, and do not treat `docs/spec-instructions.md` as
current guidance. It still says to create specs in `docs/specs/`; that instruction is dead.

This note exists because the previous wording here actively told agents to plan in `docs/specs/`,
and CLAUDE.md overrides skill defaults — so every agent correctly obeyed it and put specs in the
wrong place.

## Deeper docs

- **`docs/manifest.yml` — start here.** The index of every doc in `docs/features/`,
  `docs/data-quality/` and `docs/guides/`: a short summary of what each covers, plus `domains`
  (books/music/games/shared) and `kind` tags. Read it first when you need to understand a part
  of the system, then open the docs it points you to. `shared` marks one implementation serving
  several sites, so when working on one site, read its entries and the `shared` ones. Adding, renaming or substantially
  rewriting one of those docs means adding or updating its entry;
  `web-app/test/lint/docs_manifest_test.rb` fails on a missing or dead entry, but cannot tell
  when a summary has gone stale.
- `docs/dev-core-values.md` — full development principles
- `docs/testing.md` — complete testing guide · `docs/features/e2e-testing.md` — Playwright
- `docs/summary.md` — architecture & goals · `docs/dev_setup.md` — local setup
- `docs/features/` — feature docs, listed in `docs/manifest.yml`
- `docs/data-quality/` — measured findings about the data we already hold, with the script
  that produced them. Regenerate before acting: the numbers describe a moment, not a rule.
- `docs/documentation.md` — documentation philosophy. **Code is the source of truth: there is no
  per-class documentation FILE** (the old `docs/models/`, `docs/lib/` tree is gone and must not come
  back). Features go in `docs/features/`, data models in `docs/object_models/`. This rule is about
  files under `docs/`, not about comments: a class-header or method comment that explains *why* the
  code is shaped the way it is belongs in the source and is welcome. Never flag such a comment as
  "class-level documentation".
