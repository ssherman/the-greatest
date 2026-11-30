# Members-only custom rankings, and a rankings API for agents

Date: 2026-11-29. Status: draft for approval.

Builds on `docs/superpowers/specs/2026-09-12-user-ranking-configurations-design.md`
(the feature itself, PR #307) and `docs/features/user-ranking-configurations.md`.

## Intent

Building your own ranking is a power-user feature, and Shane wants it behind the paywall:
"Want to create and adjust your own rankings? Become a member!" Today it is free: any
signed-in user can create one (`RankingConfigurationPolicy#create?` is `user.present?`, and
the policy's own comment says the membership gate goes there later).

Second, members should be able to build and tune their rankings through the public API and
MCP server, so an agent can do it. The acceptance sentence, said to an agent connected to
`/api/mcp`:

> "Build me a ranking called 'Only critics' that only includes lists that are critic based,
> not user based."

The agent must be able to do that end to end (find the right lists, create the ranking,
wait for it to calculate, show the top books) without the member touching the website.

## Goals

1. Creating and changing a custom ranking requires membership, on the web and the API.
2. A non-member who lands on My Rankings sees an intro page that sells the feature and
   links to `/membership`.
3. A member can do over the API everything the My Rankings pages do: list, read, create,
   edit settings and penalties, add and remove lists, recalculate, delete, and read the
   results.
4. An agent can find "lists that are not critic based" by paging the lists once (each row
   carries its penalties), not by one call per list.

## Non-goals

- Music and games. Books only for now, **but nothing new may be books-specific** beyond
  what the existing registry pattern already scopes per domain (see "Domains" below).
  Shane: "in the future it will be games and music."
- Changing what a custom ranking can do (settings, caps, penalty catalogue rule).
- Paid API tiers. The API stays one membership benefit.
- A free trial or a partial free version of building rankings.
- Filtering lists by penalty, and other list filters, on the API or the web. Shane wants
  these, as a separate spec after this one. This spec only puts each list's penalties on the
  list rows (§6), which is enough for an agent to work without a filter.

## Anti-goals

- **Never delete or hide what someone already made.** A non-member's existing ranking stays
  viewable and shareable; it just stops being editable.
- **Never break a shared link.** A shared `/rc/<id>` page keeps opening for anyone, member
  or not. Shared rankings are the feature's advertising.
- **One rule in one place.** The web and the API must not be able to disagree about who may
  edit a ranking.

## Current state (facts the design rests on)

- 3 user-owned rankings exist in the dev copy of production (all books): #10 (Shane, a
  member), #12 "Critics only ranking" (user 68031, not a member, shared, trimmed to 534
  lists), #13 "Test List" (user 66953, not a member, private, 2 lists dropped). Production
  may hold more; the design does not depend on the count.
- A refresh took ~3 minutes on dev (three run concurrently on 2026-11-20). It runs on the
  `low` Sidekiq queue, strict priority behind `critical` and `default`.
- The public API serves only global rankings: `Api::V1::Books::BaseController#ranking_configuration`
  and `RankingConfigurationsController` both scope to `global.active`, so a user's own
  ranking is a 404 even to its owner. User rankings were explicitly cut from the API-parity
  spec; this design adds them.
- Every API response is already `no-store` (`Api::V1::BaseController` → `prevent_caching`).
- The critics/popularity signal exists as penalties tagged on lists: "Voters: not critics,
  authors, or experts" (58 active lists) and "Voters: a mix of experts and the public" (22).
  A keyword spot-check of untagged active lists (goodreads, reader, poll, vote, amazon,
  public, people…) found 17 hits, almost all editors' picks (PEOPLE Magazine, Amazon
  editors, libraries), so the tags are trustworthy enough for the acceptance sentence.
- The public API exposes penalties without ids (`PenaltyResource`: "Never ids, values…"),
  and a list's penalties only on `get_list` (the `:full` trait), one list per call.
- `Api::Scopes` already has the members-only library pattern (`books:library:read/write`,
  `READER` eligibility, `/api/v1/my/lists`), and MCP tools are generated from
  `config/api/v1/openapi.yaml` `x-mcp` blocks.

## Approaches considered

**Where the membership rule lives**
- **A. In `RankingConfigurationPolicy` (chosen).** `create?`, `update?`, `manage_lists?` and
  `refresh?` become "member", or "owner and member" for an existing row. The web controllers
  and the new API controllers both authorize against this policy, so a lapsed member is
  refused everywhere at once, and the web views ask the same policy whether to show edit
  controls. Service accounts are not members and are refused, which is right: a ranking
  belongs to a person.
- B. A `MembershipGated` before-action in each web controller plus a separate check in the
  API. Two copies of one rule that will drift. Rejected.

**How an agent changes a ranking**
- **A. Targeted batch operations (chosen):** change these settings, set these penalties,
  add these lists, remove these lists, plus a create that takes the whole starting setup in
  one call. A ranking draws on ~600 lists and a tweak touches a handful; this mirrors the
  library API.
- B. Replace the whole ranking each time (send all ~600 list ids). Large requests, and one
  bad send wipes the member's choices. Rejected.

**Reading results**
- One sensible way: every existing endpoint that reads a ranking by id also accepts the
  caller's own rankings and anyone's shared ones. Duplicating those endpoints under `/my/`
  was the alternative and is pure duplication.

**Recalculation cap** (Shane chose B)
- A. Keep 5/day shared between web and API: too few looks for an agent to tune.
- **B. Raise the shared cap to 20/day (chosen; the number is Claude's call).** At ~3 minutes
  per run that is at most about an hour of `low`-queue work per member per day, and it only
  delays other users' recalculations, never the site.
- C. A separate API cap: two limits to explain for one feature.

## Design

### 1. The membership rule

`RankingConfigurationPolicy`:

| Permission | Rule |
|---|---|
| `index?` | signed in (unchanged; the page decides what to render) |
| `show?` | owner (unchanged) |
| `destroy?` | owner (unchanged; a non-member may always delete their own) |
| `create?` / `new?` | signed in **and** member |
| `update?` / `edit?` | owner **and** member |
| `update_details?` (new) | owner (no membership): name, description and shared/private only |
| `manage_lists?` | owner **and** member |
| `refresh?` | owner **and** member |
| `state?` | owner (unchanged; read-only status) |

`update_details?` exists so a lapsed member who shared a ranking can still make it private
(and rename or re-describe it). None of those fields changes the results, so they cost
nothing, and without it the only way to un-share would be deleting the ranking. A request
from a non-member that touches anything else (settings, penalties) is refused as a whole,
not partly applied.

`member?` means `user.member?`. Register a new `MembershipGate` key, generic in name and
description so music and games reuse it:

```ruby
custom_rankings: "Creating and changing your own rankings (viewing shared ones stays free)"
```

The policy is the enforcement point. The `MembershipGate` entry is the written record and
what views/helpers (`members_only?(:custom_rankings)`) read. The builder decides whether the
policy calls `MembershipGate.validate!(:custom_rankings)` or simply `user.member?`, as long as
the key exists in the registry and nothing else is a second source of truth.

Admin (`Admin::RankingConfigurationsController`) is unaffected: admins refresh and edit any
row through their own policy, as today.

`/rc/<id>` visibility (`RankingConfigurationGating`) is unchanged: global → everyone;
user-owned → shared or owner. Membership plays no part in viewing.

### 2. The web: intro page and read-only rankings

`/my/rankings` (`My::RankingConfigurationsController#index`) renders by case:

| Visitor | What they see |
|---|---|
| Signed out | The intro page, with a sign-in button (today it redirects to sign in) |
| Signed in, non-member, owns no rankings | The intro page, "Become a member" → `/membership` |
| Signed in, non-member, owns rankings | Their rankings, read-only, with the pitch above them |
| Member | Today's page |

Read-only for a non-member owner means: the manage page (`show`) renders the ranking's
status and link, and a small form for name, description and shared/private
(`update_details?`), but replaces Edit, Lists and Recalculate with one prompt: "Become a
member to keep tuning this ranking" → `/membership`. Delete stays. Direct hits on
`new`, `edit`, `update`, the lists pages and `refresh` redirect to `/my/rankings` with that
message (redirect, not 403, matching `MembershipGated`'s reasoning: show them how to join).
The results freeze at the last recalculation.

**Intro page content** (wording is the builder's; the structure is decided). Modelled on
`app/views/recommendations/books/_pitch.html.erb`:

```
  Build your own book ranking
  Don't agree with our list? Make your own.

  ┌ What you can change ───────────────────────┐
  │ • Which lists count (critics only, no      │
  │   bestseller lists, just one country…)     │
  │ • Penalties: switch each on or off, set    │
  │   its strength                             │
  │ • The math: how much a list's age and size │
  │   matter                                   │
  │ • Share it by link, or keep it private     │
  │ • Tune it with an AI assistant (API & MCP) │
  └────────────────────────────────────────────┘

   Membership includes this, plus [other perks].
        [ Become a member ]   (→ /membership)
```

The pitch is a per-domain partial (e.g. `app/views/my/ranking_configurations/books/_pitch.html.erb`,
the recommendations pattern) so music and games add their own copy later without touching
shared views. The page is per-user, so it stays uncached like the rest of `/my/rankings`.

**Two links in:**
- One line on the books membership story (`app/views/membership/_story_books.html.erb`),
  like the recommendations line already there.
- A "Build your own ranking" link near the top of the books rankings page. That page is
  edge-cached, so the link must be identical for everyone (it points at `/my/rankings`,
  which decides what to show). The exact placement is the builder's call.

The "My Rankings" nav item stays as it is (signed-in only).

### 3. Recalculation cap: 20 a day, shared by web and API

`REFRESH_LIMIT` becomes 20 per user per rolling 24 hours, and the web action and the API
action draw on **one** counter. Rails' `rate_limit` keys on `controller_path` by default;
both declarations must pass the same `scope:` and `name:` (or the cap moves into one shared
helper both call) so a member cannot get 20 on the web plus 20 over the API. The existing
behaviours stay: a request while a run is in flight is rejected before it counts; the
automatic run on create never counts. The API answers an exhausted cap with the standard
429 problem; the web keeps its flash message. The E2E spec's "do not run more than five
times a day" comment follows the new number.

### 4. API: the member's own rankings

New scope in `Api::Scopes`:

```ruby
"books:rankings:write" => Scope.new(
  name: "books:rankings:write", writes: true,
  description: "Create, change, recalculate and delete your own book rankings",
  admin: false, implies: ["books:read"], eligible: READER
)
```

Reading your own rankings needs only `books:read` (every member token has it). Writing needs
`books:rankings:write`. The policy still decides per request, so a service account holding
the scope is refused by `create?` (not a member). The new scope must also appear wherever
OAuth scopes are offered (the MCP sign-in consent screen and the token form), so existing
connections need re-approval to gain it; say so on `/developers`.

Endpoints, under the existing `/api/v1/my` scope on the books host (paths are proposals; the
builder may adjust naming to match the `my/lists` conventions):

| Operation | Purpose |
|---|---|
| `GET /api/v1/my/ranking_configurations` | The caller's rankings: id, name, description, shared, refresh status, `needs_refresh`, last refreshed, last error, list count, settings |
| `GET /api/v1/my/ranking_configurations/{id}` | One, plus its penalties with values (on/off), and `refreshes_remaining` |
| `POST /api/v1/my/ranking_configurations` | Create (see below); 422 at the 5-per-type cap |
| `PATCH /api/v1/my/ranking_configurations/{id}` | Change name, description, shared, any of the six settings, and/or a partial penalty map `{penalty_id: {enabled, value}}` |
| `DELETE /api/v1/my/ranking_configurations/{id}` | Delete |
| `POST /api/v1/my/ranking_configurations/{id}/lists` | Add a batch of list ids |
| `DELETE /api/v1/my/ranking_configurations/{id}/lists` | Remove a batch of list ids |
| `POST /api/v1/my/ranking_configurations/{id}/refresh` | Recalculate (shared 20/day cap; 409 while a run is in flight) |

**Create takes the whole starting setup in one call**, so the automatic first run (which
does not count against the cap) covers the agent's choices:

```json
{
  "name": "Only critics",
  "description": "...",
  "shared": false,
  "start": "official",              // or "scratch"
  "settings": { "...": "any of the six, optional" },
  "penalties": { "10": {"enabled": true, "value": 40} },
  "exclude_list_ids": [ ... ],      // with start=official: drop these from the seeded lists
  "list_ids": [ ... ]               // with start=scratch: the lists to start with
}
```

`settings` and `penalties` are **changes on top of the starting point**, never a complete
set. With `start: "official"`, every setting and every penalty starts at the official
ranking's value (what the web form pre-fills today via `new_defaults` /
`default_penalty_values`), and only the keys sent differ; a penalty is switched off with
`{"enabled": false}`. With `start: "scratch"`, the starting point is the model defaults and
no penalties. An agent sending one penalty, or none, therefore gets the official ranking
with one change, not every other penalty switched off. `Create` today treats a missing
penalty key as off (the web form sends the whole set); the API path does the merge before
calling it, or `Create` gains the merge, the builder's choice, as long as the web form's
behaviour is unchanged. PATCH follows the same rule: keys absent from the penalty map are
left as they are.

All-or-nothing: an unknown list id, a list outside the domain's active lists, or a penalty
outside `Registry.penalties_for(entry)` is a 4xx naming the bad ids, and nothing is created.
The builder extends `Services::RankingConfigurations::Create` (it already seeds lists and
applies penalties in one transaction) rather than writing a parallel path; the web form keeps
calling it with today's arguments.

Every write marks `needs_refresh` exactly as the web does (`Save`, `AddLists`, list removal).
Batch removal of lists becomes a service shared with the web's single-list removal, since it
is now a multi-row write. Batch sizes need a ceiling large enough to remove every list in
one call (the domain's active list count, ~620 today); the builder picks it.

Errors, paging, rate-limit headers and NUL-byte handling follow `Api::V1::BaseController`
and the `my/lists` controllers. A ranking the caller does not own is a 404 on every `/my/`
route, never a 403.

### 5. API: reading results of user rankings

`Api::V1::Books::BaseController#ranking_configuration` (and
`RankingConfigurationsController#show`) resolve an id to: a global active books
configuration, **or** a user-owned books configuration that is shared, **or** one owned by
the token's user. Anything else stays a 404. This opens, with no new endpoints:
`ranking_configurations/{id}/books`, `/books/{slug}`, `/books/{slug}/lists`, `/lists`,
`/lists/{list_id}`, `/categories/{slug}/books`, `/authors/{slug}/books`.

`GET /api/v1/ranking_configurations` (the index) stays global-only; the caller's own are at
`/my/ranking_configurations`. For a user-owned row, `RankingConfigurationResource` keeps its
public shape (no settings); the `/my/` resource carries the settings.

No search indexing changes: user rankings stay out of OpenSearch, as today.

### 6. API: seeing a list's penalties without a call per list

For the acceptance sentence the agent needs every list's penalty tags without calling
`get_list` 600 times. This spec does the minimum; **filtering lists by penalty (and other
list filters) is a separate spec Shane wants next**, and its filter will make the agent's job
shorter without changing anything here.

- `PenaltyResource` gains a stable `id` (the column id). This reverses the "never ids" note
  in the resource for the penalty catalogue; ids are needed to name a penalty in the create
  and PATCH bodies. `list_penalties` returns them.
- Compact list rows (`GET /api/v1/lists`, `GET /api/v1/ranking_configurations/{id}/lists`)
  gain the list's **tags**: the static penalties attached to the list (`ListPenalty`), as id
  and name, batched per page with no N+1. At the 100-per-page maximum, ~620 active lists is
  7 calls, which is acceptable for an agent building a ranking.
- Tags, not applied penalties, because "is this list critic-based" is a property of the
  list: tags are the same on every ranking and present before any calculation. The applied
  penalties (`get_list`'s existing `penalties`, from `Services::Lists::PenaltiesInEffect`)
  vary per ranking, are empty before the first calculation, and vanish on a ranking that
  switched the "not critics" penalty off, which is exactly when an agent re-checking its own
  ranking would need them. The new field gets its own name (e.g. `penalty_tags`) so it is
  never confused with `penalties`, whose meaning does not change; `get_list` gains the same
  field. Dynamic penalties (voter count etc.) are computed from list columns, are not tags,
  and are not on the rows.
- `get_ranking_configuration_list` / `list_ranking_configuration_lists` on a user ranking
  already answer "is this list in my ranking, at what weight".

Candidate lists for a user ranking are the domain's **active** lists (the same set the web
picker searches), not only the lists on the official ranking. `GET /api/v1/lists` serves
only lists already on a ranking, and the two sets do **not** coincide: on dev (2026-11-29)
758 books lists are active and 623 are on the official ranking; the 137 others are mostly
year lists ("The best books of 2024"). So the API adds one read,
`GET /api/v1/my/ranking_configurations/{id}/available_lists` (active lists of the kind not
yet on that ranking, optional `q`, paged, rows carrying `penalty_tags`), the API twin of the
web picker's search and "add missing".

### 7. MCP tools

Each new operation gets an `x-mcp` block, so tools are generated as for the library API.
Tool descriptions carry the operating rules an agent needs:

- Make all changes first, then recalculate once; each recalculation takes a few minutes and
  costs one of 20 a day (`refreshes_remaining` says what is left). Create's first run is free.
- After a recalculation, poll the ranking's status until it is `idle` (or `failed`) before
  reading results.
- To exclude a kind of list, find its penalty with `list_penalties`, then page the lists
  (each row carries its penalties) and collect the ones carrying it, then pass them as
  `exclude_list_ids` on create (or remove them in one batch).
- Destructive tools (delete, remove lists) are marked `destructive` and say to confirm with
  the user first, matching the library tools' tone.

The public MCP server's instructions text gets one line about rankings. The pin tests that
count public operations and tools (openapi controller, tool directory, admin catalog's public
count, developers controller) move with the additions.

### 8. Domains

Nothing new is books-specific beyond what the existing per-domain registries already scope:
the `MembershipGate` key, the policy and the services are generic; the pitch partial is
per-domain; the scope name and API paths are per-site like every other API resource
(`music:rankings:write` etc. arrive with those domains). Switching music or games on later
remains: registry entries, nav link, layout line, pitch partial, E2E spec, and that domain's
API resources.

## Acceptance

1. A non-member (signed in) opening `/my/rankings` sees the intro page; "Become a member"
   goes to `/membership`. A signed-out visitor sees it with a sign-in button.
2. User 68031's shared ranking #12 still opens at `/rc/12` for anyone; on their manage page
   only Delete and the member prompt remain; `edit`, lists and `refresh` URLs redirect.
3. A member's flow is unchanged, with 20 recalculations a day counted across web and API.
4. From an MCP client signed in as a member, the sentence "Build me a ranking called 'Only
   critics' that only includes lists that are critic based, not user based" produces a
   ranking with the 58 "not critics" lists excluded (the agent may ask about the 22 "mix"
   lists), calculates without spending a manual recalculation, and the agent reports its
   top books.
5. A non-member's token (or a lapsed member's) cannot create or change a ranking over the
   API; a service account cannot either.

## Testing notes

- Policy tests cover each row of the table in §1, for member, non-member, lapsed member,
  non-owner and service account.
- The existing E2E spec `e2e/tests/books/account/ranking-configurations.spec.ts` runs on the
  plain E2E account, which is presumably not a member: it must move to the member project
  (`e2e/tests/books/member/`) or the account must be made a member in `e2e:prepare`. New E2E:
  the intro page for a non-member, and the read-only manage page.
- Contract coverage (`test/integration/api/v1/contract_coverage_test.rb`) and the operation
  scope contract test cover every new operation.
- A test that the web and API share one refresh counter (spend on one, refused on the other).

## Left to the builder

- Intro page wording, layout details and the rankings-page link placement.
- Exact API paths, parameter and field names, within the shapes above and existing API
  conventions.
- Batch-size ceilings and how the shared refresh counter is implemented.
- Whether the policy reads `MembershipGate` or `user.member?` directly.
- Splitting the build into increments (a natural split: web gate + intro page; then the
  API).

## Calls Claude made (for Shane to check)

- The cap number: 20 a day.
- Read-only (not hidden) for non-member owners and lapsed members; delete always allowed.
- Signed-out visitors see the intro page instead of being redirected to sign in.
- Shared user rankings are readable by any member over the API, not only the owner (matches
  the web: shared means anyone with the link).
- A separate `books:rankings:write` scope rather than folding into `books:library:write`.
- Penalty ids become public.
- A non-member owner keeps name, description and shared/private (so they can un-share
  without deleting); everything that changes results is members-only.
- Create and PATCH take changes on top of the starting point, never a complete set.
- List rows carry each list's own penalty tags, under a new field name, not the penalties
  applied on a ranking.
