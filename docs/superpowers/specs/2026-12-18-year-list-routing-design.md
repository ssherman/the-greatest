# Year List Routing — Design

Date: 2026-12-18
Status: Draft, awaiting Shane's approval (builder check done)
Scope: Books. The `lists` column is shared by every domain (STI), but routing, prompts and
the public page are books-only.

## Why

Single-year lists ("Best Books of 2024") are kept out of the main ranking. Each year has its
own `RankingConfiguration`. That year's lists are ranked there in isolation, and the dynamic
year lists generator (`Services::Lists::GenerateDynamicLists`, spec
`2026-08-31-dynamic-year-lists-design.md`) writes the result into two lists (a top 100 and an
overflow) that feed the main ranking. Hundreds of heavily-penalised year lists would otherwise
swamp the main ranking, because presence beats position.

Agents now add lists through the admin MCP server: the unapproved-lists queue
(`claim_unapproved_lists` → `finish_list_audit`) and the new-lists prompt
(`create_admin_list`). Today the agent decides which ranking a list goes on by reading a
table of rankings in its prompt. It works for 2023–2025: all 96 verified "…of 2023/24/25"
lists on production sit on their year rankings. It fails everywhere else:

- Only 2023, 2024 and 2025 have year rankings. The prompt rule is "a one-year list with no
  year ranking goes on the main ranking", so every 2026 best-of list (the season is now) and
  every older year goes onto the main ranking.
- `ranking_configurations.year` is NULL on all three production year rankings (5 = 2024,
  6 = 2023, 7 = 2025). The agent recognises them by name. `CreateNextYearConfiguration` looks
  for the latest ranking with a `year`, finds none, and would build a 2026 ranking copied from
  the main one instead of 2025.
- Agent judgement drifts. List #614 "100 Notable Books of 2022" (NYT) was verified but sits
  `approved` on no ranking, with `yearly_award: true` set under a prompt rule meant for awards.
- The queue is mostly year lists: in the dev copy, 192 of 310 unapproved lists have a year in
  the name (70 from 2024, 47 from 2023, 11 from 2025, ~45 spread across 2022 back to 1970).

Shane will research lists year by year. He wants routing to be automatic, and a public page
showing the year rankings.

## Goals

1. A list says which single year it covers, in a field, and that field alone decides its
   ranking: the year's ranking, never the main one.
2. A year ranking exists for every year from 1970 to the current year, and the next year's
   appears on its own on January 1.
3. A public page lists the year rankings that have lists, and each year has a public page.
   Year lists themselves are shown and indexed on the public site, with a plain explanation
   of how they feed the main ranking.
4. Empty year rankings are invisible to the public and harmless to the main ranking.
5. Lists already in the wrong place (single-year lists on the main ranking or on no ranking)
   can be found and moved.

## Non-goals

- Music, games and movies. They keep the capability they have; no routing, prompt or page.
- Automatic regeneration of year rollups. Regeneration stays a deliberate act (button or
  `dynamic_lists:regenerate`), as the dynamic year lists spec decided.
- Re-tuning year ranking settings (exponent, bonus pool, penalty values).
- Yearly awards (Booker, Pulitzer). They cover one year but stay on the main ranking with
  `yearly_award: true`, as today.

## Anti-goals

- A single-year list reaching the main ranking because of an agent mistake. The server must
  refuse it, not the prompt.
- Empty pages or empty lists visible to the public: no "The 100 Greatest Books of 2014" with
  nothing in it.
- Changes to the main ranking as a side effect of creating year rankings.

## Approaches considered

- **A. Agent picks the ranking, with better information.** Backfill `year`, show all 57
  rankings in the prompt table. Least code, but keeps the failing step (agent judgement) and
  nothing catches a wrong pick.
- **B. A `covered_year` field on lists; the server routes.** Chosen by Shane. Routing
  becomes a rule the server enforces; the field is visible to admins, the public page, filters
  and the cleanup pass.
- **C. Agent passes `year:` to `finish_list_audit` instead of an id.** Simpler than A, but
  the year lives only in the call, so nothing afterwards can read a list's year except through
  its ranking membership.

## Design

### 1. Data

**`lists.covered_year`**: nullable integer. Set means "this is a best-of list for exactly
this one year, and not a yearly award". It is distinct from `year_published` (when the list
appeared): a "best of 2024" list published in January 2025 has `covered_year 2024`,
`year_published 2025`.

- Validation: integer, 1900..(current year + 1). (My call: wide enough for any real list;
  routing still needs a ranking to exist.)
- Not settable together with `yearly_award: true`. An award is not a best-of list.
- Never set on the generator's own output lists (`auto_generated_kind` `year_top` /
  `year_honorable_mention`). Those carry `year_published = year` and sit on the main ranking
  by design. `GenerateDynamicLists#assert_fields` asserts `covered_year: nil`.

**`ranking_configurations.year`**: backfilled on 5 → 2024, 6 → 2023, 7 → 2025 (a data
migration or one-off task; match by name, refuse if a name doesn't parse).

**One year ranking per year.** Routing needs exactly one target: the global, unarchived,
non-primary books configuration with that `year`. Add a partial unique index on
`(type, year) WHERE global AND NOT archived AND year IS NOT NULL`. The generator's comment
says competing configurations for one year are "legitimate", but the generator already
refuses to run when two exist, and archiving one frees the slot. **Limited to
`type = 'Books::RankingConfiguration'`**: music and games are live and unchecked, and a
duplicate there would fail the migration on deploy. (My call.)

### 2. The placement rule

One rule, enforced by the server:

> A books list with `covered_year` set belongs on that year's ranking and not on the main
> ranking.

- **`RankedList` validation:** a list with `covered_year` cannot be attached to the domain's
  `default_primary` configuration. This catches every path: admin UI, MCP, rake, console.
- **Setting `covered_year` moves the list.** A service (`Services::Lists::PlaceByYear`, name
  is the builder's) runs whenever `covered_year` changes. Two callers: `AdminUpdate` (MCP
  `update_admin_list`) and the admin list form's update action, which does **not** go through
  `AdminUpdate` today and must call the service itself. The admin form shows the field.
  (My call: Shane may research in the admin UI. A service called from both, not a model
  callback, per the services convention.) The service removes the list's `RankedList` on the
  main ranking and ensures one on the year's ranking, in one transaction.
- **Clearing `covered_year`** takes the list off the year ranking and puts it on the main
  ranking, whatever its status. (My call. `AdminCreate` attaches a list to a ranking at
  creation, and `Audits::Finish` only attaches lists claimed from the queue, so a list left on
  no ranking would activate onto nothing: the #614 failure.)
- **The year ranking recalculates on a move.** After a list is placed on, moved to or
  activated on a year ranking, the service requests a refresh of **that year ranking only**
  (`Services::RankingConfigurations::RequestRefresh`). A year refresh takes under a second
  and changes nothing on the main ranking. Writing the rollup into the main ranking
  (regeneration) stays a deliberate act. (My call. Without it, the year's public page would
  show lists but no books until someone recalculated.)
- **No year ranking for that year** (before 1970, or a future year): the update is refused
  with an error naming the range that exists. The prompt tells the agent to leave
  `covered_year` blank for years before 1970 (those lists go on the main ranking with the
  usual single-year penalty, as today).
- **Moving an active list off the main ranking** changes the main ranking's inputs. The move
  does not refresh the main ranking. The admin regenerates the year and refreshes the main
  ranking, as after any list change today. The response says which rankings were touched.

### 3. MCP and agent flow

- `update_admin_list` accepts `covered_year` (added to `AdminUpdate::FIELDS`) and returns
  the rankings the list ended up on.
- `get_admin_list` and `search_admin_lists` return `covered_year`. `search_admin_lists`
  gains a `covered_year` filter.
- `create_admin_list` accepts `covered_year`. When set, the list is created on that year's
  ranking regardless of `ranking_configuration_id`. A `ranking_configuration_id` naming a
  different year's ranking, or the main ranking, is refused, so the agent learns about the
  mismatch.
- `finish_list_audit` (queue path): when the list has `covered_year`, activation puts it on
  the year's ranking, and `ranking_configuration_id` is not needed. Passing one that disagrees
  is refused. Without `covered_year`, behaviour is unchanged (main ranking, or the id given).
- The weight fields `get_admin_list` returns describe the main ranking (null for year lists)
  as today. The prompts already say so.

**Prompts** (`unapproved_lists.md.erb`, `new_lists.md.erb`, `_list_year_ranking_rules`):

- Replace "choose the ranking first" with "decide `covered_year` first". Set it for a
  best-of / favourites list of one calendar year, 1970 or later. Leave it blank for all-time
  or multi-year lists, for yearly awards (those keep `yearly_award: true` and go on the main
  ranking), and for years before 1970.
- The ranking table loses its year rows (the agent no longer picks a year ranking). It keeps
  only non-year global rankings, i.e. the main ranking today.
- The year-ranking field rules stay (`num_years_covered` blank, `yearly_award` false on a
  year list).
- The closing reminder names the years touched, so Shane knows which years to regenerate.
- `new_lists.md.erb` for a year ranking tells the agent to set `covered_year` to that year
  on create.

### 4. Creating the year rankings

- **Generalise `CreateNextYearConfiguration`** into a service that creates the ranking for
  any given year. The source of settings and penalties is the nearest existing year ranking
  (later years preferred), falling back to the main ranking; the penalty-copy rule
  (time-scope category and `num_years_covered` dynamic penalty excluded, main's missing
  penalties added) stays as it is. The admin action keeps its "next year" behaviour on top of
  it.
  - Which settings to copy is a real choice: 2023/2024 use exponent 1.5 and bonus 2.0, 2025
    uses 3.0 and 6.0. **My call: copy from 2025**, the most recently tuned, for every new year.
    Nearest-year-first would give 1970–2022 the 2023 settings and 2026 the 2025 settings.
- **One-off backfill task** (`dynamic_lists:create_years[from,to]`, idempotent): creates
  every missing year from 1970 to the current year. 54 new rankings on production. Run
  after the `year` backfill, so 2023–2025 are recognised and skipped.
- **January 1 cron** (`config/schedule.yml`, sidekiq-cron is already in use): creates the
  new year's ranking if missing. Creating an empty ranking has no effect on the main ranking,
  so this is not the "deliberate act" regeneration is.
- New year rankings start unpublished (`published_at` nil), as today. Public visibility comes
  from having lists (section 6), not from `published_at`.

### 5. Empty year rankings

- **Ranking calculation:** a year ranking with no active lists must calculate to zero ranked
  items without error. Add tests for `calculate_rankings` and `BulkWeightCalculator` on an
  empty configuration.
- **Generator:** when a year has no active source lists, `GenerateDynamicLists` creates no
  output lists and returns success with a "nothing to generate" note. If output lists already
  exist (the year once had lists), it empties them as it does today. (Builder: whether an
  emptied output list should also leave the main ranking is minor; emptying is enough since an
  empty list contributes nothing, but it would be publicly visible at `/lists/:id`. Decide and
  note it.)
- **`dynamic_lists:regenerate`** skips empty years quietly, so running it across 57 years
  doesn't create 108 empty lists.
- **Thin years** weigh themselves down automatically: the generator sets the output lists'
  `number_of_voters` to the count of active source lists, so a year built from 3 lists pays a
  heavy voter penalty on the main ranking.

### 6. Public UI

A year ranking is **public when it has at least one active list and at least one ranked
book** ("has lists"). One scope, used everywhere below. The ranked-book condition covers the
gap between a list going active and the year's refresh finishing. (My call.)

- **"The Best Books by Year"** page at `/rankings/years`: year rankings with lists, newest
  first. Each row shows the name, active list count and ranked book count, and links to the
  year page. Built like the Past rankings page (`PageComponent`, same link spots: the footer of
  the main ranking, "How Our Rankings Work", and the Past rankings page). Edge-cached like it.

  ```
                   The Best Books by Year

    The Best Books of 2025          43 lists · 946 books
    The Best Books of 2024          60 lists · 1,242 books
    The Best Books of 2023          30 lists · 799 books

              Past rankings · See the current ranking
  ```

- **Year page** at `/rankings/years/:year`: the year ranking's ranked books, using the same
  card layout and pagination as the main ranking, titled "The Best Books of 2025", with a line
  "Ranked from 43 year-end lists". Below the books, a "Built from these lists" section listing
  the year's active lists (name, source, link to `/lists/:id`). 404 when the year has no
  public ranking. **Indexable** with a self-canonical, unlike `/rc/` pages (Shane: useful to
  search engines).
  - Filters (category, country) on the year page are out of scope. The builder may reuse the
    ranked-items view if it can do so without the filter UI; otherwise a small dedicated view.
- **`/rc/:id`** for a year ranking with no lists returns 404. With lists it keeps working as
  today (noindex). It may redirect to the clean year URL. (Builder's call.)
- **Public API and public MCP** (`/api/v1/ranking_configurations`,
  `list_ranking_configurations`): year rankings without lists are left out of the index and
  404 on show.
- **Sitemap:** year pages with lists are added (`app/lib/sitemaps/`).
- E2E: a Playwright spec for the index and one year page.

### 6b. Year lists on the public site

Shane: single-year lists are useful to readers and to search engines, so show them, and
explain what they are and how they feed the main ranking so nobody is confused.

Today three public pages show only lists on the main ranking, so every list on a year
ranking (about 130 already, from 2023–2025) is missing from them and is noindex:

- `/lists`: `Books::ListsQuery` reads the main ranking's `ranked_lists`.
- The book page's lists section: `Books::BookListingsQuery` with `fed_only: true`.
- `/lists/:id`: `@indexable = @ranked_list.present?` against the main ranking.
- Also the list sitemap (`Sitemaps::RankedLists`: active lists on the primary ranking).

What changes:

- **One explanation, written once and reused.** A short block, used on every surface below
  (a partial or component). Wording is the builder's, in plain language, e.g.:
  > **Year-end lists** cover the books of a single year, like "The Best Books of 2024". We
  > rank each year's lists together in The Best Books of 2024. That combined ranking then
  > counts toward the main ranking as one list, so a busy year can't crowd out the classics.

  A fuller "Year-end lists" section on "How Our Rankings Work" (`/rankings`), which the short
  block links to.
- **`/lists`:** gains a second view, "Year-end lists", next to the current one (which keeps
  its meaning: lists that feed the main ranking directly). The year-end view groups lists by
  `covered_year`, newest year first. Each group is headed by the year, its list count and a
  link to that year's page. Within a year, lists sort by their weight on the year ranking.
  Search works in both views. The explanation block sits at the top of the year-end view.

  ```
    All-time lists | Year-end lists

    [explanation block]

    2025 · 43 lists                         The Best Books of 2025 →
      100 Notable Books of 2025 (NY Times)
      The 100 Must-Read Books of 2025 (Time)
      ...
    2024 · 60 lists                         The Best Books of 2024 →
      ...
  ```

- **Book page:** a separate "Year-end lists" group below the existing lists, e.g. "On 12
  year-end lists for 2024", listing them with a link to the year page and the explanation's
  short form. The existing group is unchanged.
- **`/lists/:id` for a year list:** indexable, with the explanation block naming its year
  and linking to the year page. Weight and rank details the page shows come from the year
  ranking's `ranked_list` rather than the main one. Builder checks every place the page reads
  `@ranked_list`.
- **Sitemap:** active lists on any public year ranking are added alongside the main
  ranking's.
- **Year index and year page** (section 6) open with the same explanation.
- **Public API list endpoints** are unchanged: `/api/v1/ranking_configurations/:id/lists`
  already serves a year ranking's lists.
- E2E: the year-end view on `/lists`, a year list's page, and a book page showing the
  year-end group.

### 7. Cleaning up what's already there

- **Backfill `covered_year`** on every list attached to a year ranking (5, 6, 7), from the
  ranking's year. Mechanical; no judgement needed.
- **Candidate report** (`lists:year_candidates`, read-only, CSV): lists with no
  `covered_year` whose name contains exactly one year from 1970 on, and which sit on the main
  ranking or on no ranking, with status, `yearly_award`, `num_years_covered` and current
  rankings. It finds #614 and the single-year best-of lists on the main ranking.
- Acting on the report is a judgement per list (award vs best-of). It goes through
  `update_admin_list` (an agent pass, or Shane), and setting `covered_year` does the move. No
  bulk auto-move. Unapproved lists in the queue need nothing: the updated prompt handles them
  as they're claimed.

## Order of work (suggested)

1. Migration (`covered_year`, unique index) and the `year` backfill.
2. Placement rule: validation, the move service, `AdminUpdate`, `AdminCreate`, `Finish`.
3. Year creation service, backfill task, January cron.
4. Empty handling in the generator and regenerate task.
5. MCP schema and prompt changes.
6. Public page, year page, API/MCP filtering, `/rc/` 404, E2E.
7. Year lists on `/lists`, book pages, list pages, sitemap; the explanation block and the
   `/rankings` section.
8. `covered_year` backfill and candidate report.
9. Docs: `docs/features/` entry for year rankings (update the dynamic year lists doc and
   `list-audits.md`), `docs/manifest.yml`.

## Production rollout (for `docs/books-launch-todo` or the PR's deploy notes)

1. Deploy (migrations run).
2. `year` backfill (if a task rather than a migration), then `dynamic_lists:create_years[1970,2026]`.
3. `covered_year` backfill on lists already on year rankings.
4. Run the candidate report; work it.
5. Regenerate the years that changed, refresh the main ranking.

## Left to the builder

- Names of services, tasks and routes beyond the ones fixed above.
- Whether the `year` backfill is a data migration or a task.
- How the year page shares code with the ranked-items page.
- Edge cases marked "Builder" above.
