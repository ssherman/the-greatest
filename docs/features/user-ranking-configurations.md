# User-Owned Ranking Configurations

## Overview

Signed-in users create their own ranking configurations: name and describe
one, share it by link or keep it private, tune the eight algorithm settings,
switch each catalogue penalty on or off with its own value, choose which lists
feed it, and view the result on the public `/rc/<id>` pages. Weights and
rankings are recalculated in the background on creation and on demand.

Books only for now. The core is domain-generic; see "Switching on a domain".

Design: `docs/superpowers/specs/2026-09-12-user-ranking-configurations-design.md`;
members-only creation and the rankings API:
`docs/superpowers/specs/2026-11-29-members-only-rankings-and-api-design.md`.

## Data model

Everything lives on `ranking_configurations` (STI, `Books::RankingConfiguration`):

| Column | Meaning |
|---|---|
| `global` / `user_id` | `global: false` + `user_id` = user-owned (pre-existing columns) |
| `user_shared` | the owner has shared it by link |
| `refresh_status` | enum `idle / queued / running / failed` (`refresh_*?` predicates) |
| `needs_refresh` | a setting, penalty or list changed since the last successful run |
| `refresh_requested_at` | set when a run is claimed; runs older than an hour are treated as abandoned |
| `last_refreshed_at`, `last_refresh_error` | shown on the manage page |
| `inherited_from_id` | the official configuration it was copied from (nil when started from scratch) |

Rules for user-owned rows only: `min_list_weight` 0..100, `description` ≤ 1000,
never `primary`, at most `RankingConfiguration::MAX_PER_USER` (5) per user per
type. Model-wide: `max_list_dates_penalty_age` ≤ 200.

Two of the nine settings control the voter-count penalty.
`voter_count_full_credit` (integer 2..1,000,000, or blank) is the number of
voters at which a list stops paying that penalty; smaller panels pay more the
smaller they are. Blank means the ranking uses the median voter count of its
own lists. `voter_count_curve_exponent` (above 0, up to 10, default 1.5) sets how
quickly the penalty fades as panels grow, and only matters when a full-credit
number is set. Both appear on the member form; the show page lists the curve only when a number is set. They matter only while the voter-count penalty is switched on for the ranking. The
new-ranking form copies them from the official ranking.

`typical_list_length` (integer 2..10,000, or blank) sets how big the bonus for a
high position is; a higher number makes position matter less. Blank means the
median length of every list on the site, not only the lists in this ranking, so
a blank ranking moves when any list is added. Existing member rankings were left
blank when the setting was added; new ones started from the official ranking copy
its number. How it works: "Typical list length" in `rankings.md`.

A penalty is **on** when a `PenaltyApplication` row exists for it and **off**
when none does — the weight calculator already skips penalties without a row.

The penalties offered (`RankingConfigurations::Registry.penalties_for`) are the
ones that can change a result: every dynamic penalty, plus the static penalties
tagged (`ListPenalty`) on at least one **active** list of the domain's kind. A
static penalty no active list carries is inert whatever value it holds, so it
is hidden from the form and left out of the manage page's "N of M" count — and
a penalty deleted from the catalogue drops out automatically.

## Where the code is

- `app/lib/ranking_configurations/registry.rb` — one `Entry` per user-creatable
  configuration class: classes, penalty types, public path helpers.
- `app/lib/ranking_configurations/penalty_rows.rb`, `missing_lists_query.rb` —
  read-only helpers for the form and the lists page.
- `app/lib/services/ranking_configurations/{create,save,add_lists}.rb` — the
  transactional writes. `Create` locks the owner's `User` row so two
  simultaneous creates cannot both pass the per-user cap.
- `app/lib/services/ranking_configurations/request_refresh.rb` — one atomic
  `UPDATE … WHERE` that claims the lock and enqueues
  `RankingConfigurations::RefreshJob`; if the enqueue itself fails (Redis
  unreachable) it releases the claim into `failed` with the reason so the next
  click can retry instead of waiting out the stale window.
- `app/sidekiq/ranking_configurations/refresh_job.rb` — weights then rankings,
  queue `low`, `retry: false`; the outcome lands on the row.
- `app/controllers/my/ranking_configurations_controller.rb` and
  `my/ranking_configurations/lists_controller.rb` — global `/my/rankings`
  routes, domain from `Current.domain`, owner-only, never cached.
- `app/policies/ranking_configuration_policy.rb` — ownership and membership. Every
  `authorize` passes `policy_class:` explicitly because Pundit's default for a
  `Books::RankingConfiguration` is the admin policy.
- `app/controllers/concerns/ranking_configuration_gating.rb` — `/rc/:id`
  visibility: global → everyone; user-owned → shared or owner, else 404.
- `Cacheable#cache_for_*` — return `prevent_caching` for a user-owned
  configuration, so no page under `/rc/` for one is ever edge-cached.
- `app/views/shared/_custom_ranking_banner.html.erb` — rendered by the domain
  layout when the gating concern set `@custom_ranking_configuration`.

## Membership

Creating and tuning your own rankings is a members-only feature
(`MembershipGate` key `custom_rankings`); viewing shared rankings stays free.
`RankingConfigurationPolicy`:

| Action | Who |
|---|---|
| `index?` | any signed-in user (signed-out visitors get the pitch) |
| `create?` / `new?` | member |
| `show?`, `destroy?`, `state?` | owner, member or not |
| `update?` / `edit?` / `refresh?` / `manage_lists?` | owner and member |
| `update_details?` | owner (member not required) |

Non-members get a read-only experience. `/my/rankings` is public and shows a
pitch (a membership link when signed in, a sign-in button when signed out).
Tuning actions redirect a non-member with "Become a member to keep tuning this
ranking." A lapsed member keeps their rankings: the show page is read-only with
a members prompt, but they can still un-share and delete.

`PATCH /my/rankings/:id/details` (`update_details`) changes only name,
description and the shared flag, so a non-member can still un-share. A request
that also carries settings or penalties is refused whole, never partly applied.

## Refresh throttling

- A refresh request during a run is rejected before the rate limit sees it.
- At most `RankingConfigurations::RefreshCap::LIMIT` (20) manual refreshes per
  user per rolling 24 hours, counted on the shared Redis store
  (`config/initializers/rate_limit_store.rb`). The web and API share one
  counter.
- The automatic run on create never passes through the controller action, so
  it does not count.
- `low` is strict-priority behind `critical` and `default` (`config/sidekiq.yml`).
- Admin bypasses all of this: `Admin::RankingConfigurationsController`'s
  bulk actions run against every row of the type, user-owned included, when no
  ids are selected, and its per-row "Refresh Rankings" action goes through
  `Services::RankingConfigurations::RequestRefresh` like the member's button, so it respects the
  same claim and updates `refresh_status`. Bulk admin actions (`BulkCalculateWeights`) still run
  against every row of the type.

## API and MCP

A member with the `books:rankings:write` scope can create, change, list-edit, recalculate and delete their own rankings over the REST API and the MCP server, under the same membership rule and the same 20-a-day refresh counter as the web. Operations, penalty ids and tags, and which ranking ids the read endpoints accept are in `docs/features/public-api.md`, "My rankings".

## Search indexing

Nothing indexes a user-owned configuration: `Books::Book#primary_ranked_item`
is scoped to `default_primary`, `Books::ReindexRankedFieldsJob` loads the
primary itself, and the refresh job enqueues no reindex. `RankingConfigurations::RefreshJob`
only requests author rankings and the reindex for the books default primary.

## Switching on a domain

Add the domain's entries to `RankingConfigurations::Registry::ENTRIES` (two for
music — albums and songs — which turns on the kind chooser on `new`), a "My
Rankings" nav link, the banner `render` line in that domain's layout, and an E2E
spec under `e2e/tests/<domain>/`. No controller, model, job or policy changes.

## Testing

- Model, registry, query, service, job and policy tests under `test/`.
- `test/controllers/my/**` covers CRUD, refresh, the cap, the state endpoint,
  lists, search, Turbo Stream replies, frame-trapped links, and an N+1 guard.
- `test/controllers/books/*` pins `/rc/` gating and cache headers for every
  books controller that resolves a configuration.
- `e2e/tests/books/member/ranking-configurations.spec.ts` — owner flow as the
  comped member; uses one of the 20 daily refreshes per run.
- `e2e/tests/books/account/ranking-configurations-pitch.spec.ts` — non-member
  and signed-out views (pitch, no "New ranking", redirect with the members
  message).
