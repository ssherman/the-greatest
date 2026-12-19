# Year rankings and year-end lists

Spec: `docs/superpowers/specs/2026-12-18-year-list-routing-design.md`. Books only. The `lists`
column is shared by every domain, but routing, prompts and the public pages are books-only.

Single-year lists ("The Best Books of 2024") stay out of the main ranking. Each year has its own
`Books::RankingConfiguration` (a year ranking). That year's lists are ranked there in isolation, and
the dynamic year lists generator (`Services::Lists::GenerateDynamicLists`) writes the result into two
rollup lists that feed the main ranking. Without that, hundreds of heavily penalised year lists would
swamp the main ranking, because presence beats position.

## `covered_year`

`lists.covered_year` is a nullable integer, 1900 to next year. Set means "this is a best-of list for
exactly this one year, and not a yearly award". It is not `year_published`: a "best of 2024" list
published in January 2025 has `covered_year` 2024 and `year_published` 2025.

- Cannot be set with `yearly_award: true` (an award is not a best-of list; awards stay on the main
  ranking with the flag).
- Never set on the generator's own output lists (`auto_generated_kind` `year_top` and
  `year_honorable_mention`).
- Years before 1970 have no year ranking, so a list for one is refused. Leave `covered_year` blank
  for those; they go on the main ranking with the usual single-year penalty.

## The placement rule

A books list with `covered_year` set belongs on that year's ranking and never on the main ranking.

- `RankedList` refuses to attach a list with `covered_year` to the books default primary
  configuration, so every path (admin UI, MCP, rake, console) is covered.
- `Services::Lists::PlaceByYear` moves the list when `covered_year` changes. It puts the list on the
  target year ranking (or the main ranking when `covered_year` is cleared), removes its placements on
  the main ranking and on any other year ranking, and leaves custom rankings alone. It refreshes every
  year ranking whose list set changed (active lists only); it never refreshes the main ranking. Callers:
  `Services::Lists::AdminUpdate` (MCP `update_admin_list`), the admin list form's update action,
  `Services::Lists::AdminCreate` (`create_admin_list` with `covered_year` creates the list on the year's
  ranking and refuses a `ranking_configuration_id` for another ranking), and
  `Services::Lists::Audits::Finish` (`finish_list_audit` on a claimed list activates onto the year
  ranking and refuses a disagreeing `ranking_configuration_id`).
- Moving an active list off the main ranking changes that ranking's inputs, so refresh the main
  ranking by hand afterwards, as after any list change.

The agent prompts (`unapproved_lists.md.erb`, `new_lists.md.erb`, `_list_year_ranking_rules`) tell the
agent to decide `covered_year` first. `get_admin_list` and `search_admin_lists` return it, and the latter
filters on it. See `list-audits.md`.

## Creating year rankings

- `Services::RankingConfigurations::CreateYear` builds the ranking for one year, copying settings and
  penalties from the most recently tuned year ranking (2025's settings today), else the main ranking.
  It is idempotent, and the admin "next year" action sits on top of it.
- `Services::RankingConfigurations::BackfillYears` sets `ranking_configurations.year` on legacy rows
  named "The Best Books of YYYY" and refuses a name it cannot parse.
- `bin/rails dynamic_lists:backfill_years` runs the backfill. `bin/rails dynamic_lists:create_years[from,to]`
  runs it first, then creates every missing year from 1970 (default) to the current year, newest first.
- `Books::EnsureCurrentYearRankingJob` (sidekiq-cron entry `books_ensure_current_year_ranking`, daily
  at "30 5 * * *") runs `BackfillYears` and then `CreateYear` for the current year. A missed January 1
  run recovers the next day, and a run that fires before the manual rollout step is safe. Creating an
  empty ranking never touches the main ranking.
- A unique index allows one global, unarchived books ranking per year.

New year rankings start unpublished (`published_at` nil). Public visibility does not depend on it.

## Empty years

A year with no active lists calculates to zero ranked books without error. The generator creates no
rollup lists for it, and `dynamic_lists:regenerate` skips such years quietly.

## Public visibility

A year ranking is public when it has at least one active list and at least one ranked book:
`Books::RankingConfiguration.public_year_rankings`. Everything below uses that one scope. A hidden year
returns 404 at `/rc/:id` and is left out of the public API and the public MCP.

## Public pages

- `/rankings/years`: the years with lists, newest first, with list and book counts.
- `/rankings/years/:year` (and `/page/:page`): the year's ranked books, a "Built from these lists"
  panel, indexable with a self-canonical. 404 when the year is not public.
- `Books::YearListsExplainerComponent` is the one explanation of how year-end lists feed the main
  ranking, in a full and a short form. It sits on the year pages, `/lists/year-end` and book pages,
  and links to the "Year-end lists" section of `/rankings` (`#year-end-lists`).
- `/lists/year-end`: a tab next to "All-time lists" on `/lists`, grouping year-end lists by
  `covered_year`, newest first, with search.
- Book pages show a "Year-end lists" group below the existing lists
  (`Books::YearListAppearancesComponent`).
- A year list's own `/lists/:id` page is indexable. Both sitemaps include the public year pages and
  their lists.

E2E: `web-app/e2e/tests/books/year-rankings.spec.ts` (and `lists.spec.ts`).

## Cleaning up lists already in the wrong place

- `bin/rails lists:backfill_covered_year` sets `covered_year` (and clears `yearly_award`) on lists that
  sit on exactly one year ranking and on no other ranking. It skips award-like names, lists on two or
  more year rankings and lists also on a non-year ranking, and prints `FAILED` for any list that fails
  validation. Idempotent.
- `bin/rails lists:year_candidates[path]` writes a read-only CSV of lists with no `covered_year`, one
  year in the name (1970 or later), sitting on the main ranking or on none. Work the CSV through
  `update_admin_list`: setting `covered_year` does the move. It is a judgement per list (award or
  best-of); there is no bulk auto-move.

## Production rollout

Run the one-off tasks in the web container.

1. Deploy (the migration adds `lists.covered_year` and the unique index).
2. `bin/rails dynamic_lists:create_years` (it runs the year backfill first, then creates 1970 to the
   current year). The daily job also runs `BackfillYears` before `CreateYear`, so a job that fires
   before this step is safe.
3. `bin/rails lists:backfill_covered_year`.
4. `bin/rails lists:year_candidates` and work the CSV.
5. Regenerate the years that changed (admin button or `dynamic_lists:regenerate`), then refresh the
   main ranking.
