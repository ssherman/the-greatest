# Admin MCP: create books lists, with a copy prompt per ranking

Date: 2026-12-03. Size: small project. One API operation and MCP tool, one list column, a change to
how an audit finishes, one prompt and one Copy prompt button, plus tests and docs.

## Why

Shane adds books lists through the admin list wizard (Paste → Parse → Match → Review → Import). It
is slow and fiddly, especially its Review step. He has had Codex fix list rows through the admin MCP
server many times. He wants Codex to add whole new lists the same way, starting from a prompt he
copies from an admin page and pastes into Codex.

The first big use is close: **hundreds of "best books of 2026" lists** for a new "The Best Books of
2026" ranking configuration, built like the 2023, 2024 and 2025 ones. Lists for the main ranking
must work through the same path.

Shane's own workflow, which this design follows: "my normal workflow is always to create a list as
unapproved or approved. get all added and looking right, then set to active and refresh weights and
rankings."

## What exists today

- The admin MCP server can search, read and edit lists (`search_admin_lists`, `get_admin_list`,
  `update_admin_list`), attach and detach penalties, and add, relink, move and remove rows
  (`create_admin_list_item`, `update_admin_list_item`, `delete_admin_list_item`). `request_book`
  takes `list_id` and `position`, so a missing book lands on the list once it exists. It **cannot
  create a list**, change a list's `status`, or put a list on a ranking configuration.
- The list audit tools (`start_list_audit`, `finish_list_audit`, `release_list_audit`) and the
  audit copy prompt (`web-app/config/mcp/books/prompts/list_audit.md.erb`, rendered by
  `Services::AgentPrompts.for_list_audit`) carry Shane's research rules: voter counts, penalties,
  descriptions, `voter_details`, series, poets, ballots. `start_list_audit` with a `list_id` works on
  a list of any status. The audit queue (`Services::Lists::Audits::Queue`) serves only `active` and
  `approved` lists.
- **Year rankings are separate.** None of the 43 lists on "The Best Books of 2025" (dev, id 7) is
  on the main ranking. The year ranking's results become two generated lists ("The 100 Greatest
  Books of 2025" and its Honorable Mention list, `Services::Lists::GenerateDynamicLists`), and only
  those feed the main ranking. The year ranking has its own penalty set and its own median voter
  count (10 for 2025, against 24 on the main ranking). Shane creates each new one with the "Create
  Next Year's Configuration" action, which sets `year` and leaves out the `list_time_scope`
  penalties.
- **A ranking counts only `active` lists** (`ItemRankings::Calculator#prepare_lists`), and only
  active lists are public (`Books::ListsController`, `ListsQuery`, book pages).
- **Rankings refresh on their own.** Every book merge (`merge_book` over MCP, the Goodreads
  replay, repair verdicts) schedules a refresh, 5 minutes later, of each ranking that holds the
  merged books (`Books::Book::Merger#schedule_ranking_recalculation`). The refresh recalculates
  every list's weight first (`RankingConfigurations::RefreshJob`). An active list is never safe from
  being counted just because Shane has not pressed Refresh.
- **One URL often holds several lists, on purpose.** 18 URLs are shared in dev: the Guardian's 100
  best novels is 1150 (main) + 1151 (Runners-Up); Télérama is 947 + 948 (Honorable Mention); an
  Entertainment Weekly decade page is two lists; a National Post page is three (Best from Canada,
  its Honorable Mentions, Best not from Canada).
- The 2025 year lists all have `num_years_covered` blank, `yearly_award` false and
  `year_published` 2025. The penalties most often attached to them are "Voters: are mostly from a
  single country/location" (28 of 43) and "List: Creator of the list, sells the items on the list"
  (12).

## Goals

- Codex can create a books list through the admin MCP server, on a ranking configuration Shane
  chose, and fill it: fields, penalties, rows, missing books.
- A list Codex is building is never counted and never public. It goes active only when it is
  complete and verified, as Shane would do by hand.
- Shane copies one prompt from a ranking's admin page, pastes the lists he wants added at the
  bottom, and gives it to Codex. He clicks nothing per list. Afterwards he recalculates weights and
  refreshes the ranking, as he does today.
- Each list Codex adds is researched under the same rules as an audit and closed with a finished
  audit that records its sources.
- It works for a year ranking (2026 first) and for the main ranking.

## Non-goals

- Creating a ranking configuration over MCP. Shane runs "Create Next Year's Configuration".
- Any status change over MCP other than the one automatic activation described below. No tool sets
  `status`, and no tool removes a list from a ranking.
- Adding an existing list to a ranking over MCP.
- Codex finding lists on its own. Shane supplies what to add.
- Running the wizard's Open Library matching. Codex matches rows itself, as audits do.
- Any change to the wizard.

## Anti-goals

- A half-built list counted by a ranking or shown on the site.
- A list added twice. Codex searches before it creates, and a re-run of the same prompt resumes the
  list it finds instead of making a second one.
- Codex activating a list it did not create (a reader submission, a wizard draft).
- The new-list rules and the audit rules drifting apart. They share one text.

## Approaches

1. **A create tool plus a copy prompt per ranking (chosen).** `create_admin_list` creates the list
   on a ranking and opens its audit. Codex fills it in under the audit rules. Matching is Codex's job
   (search, then `request_book`).
2. **A tool that creates the list and runs the wizard on the server.** Matching would be as good as
   the wizard's, but it runs at about 12 seconds a row and stops at the wizard's Review step for any
   row it is unsure of, which is the part Shane wants to skip. It is also a much bigger build.
   Rejected.
3. A plain create with no audit was dropped early: Codex would fill the fields loosely, and the list
   would be audited again from the queue anyway.

How far Codex takes a list took four steps to decide:

- **A, stop at a draft.** Shane would activate each list and add it to the ranking. Chosen first,
  then dropped once it came out that a 2026 run means hundreds of lists.
- **A1, drafts activated in bulk from a review screen.** Rejected by Shane: "let's keep it simple".
- **A2, create lists active.** Chosen on the claim that nothing changes until Shane refreshes. The
  builder check showed the claim was wrong: merges refresh rankings on their own, and active lists
  are public.
- **Activate when finished (chosen).** Codex creates the list `unapproved` on the ranking. A
  verified, complete finish of its audit makes it active. This is Shane's own workflow done by
  Codex, with no clicks per list.

## Design

### The list column

A new boolean on `lists`, `activate_after_audit` (the builder may rename it), default false, not
null. `create_admin_list` sets it true. A verified, complete finish (below) activates the list and
sets it back to false. Nothing else sets it. Any save that moves the list's status away from
`unapproved` also clears it (a `before_save` on `List`), so a status Shane changes by hand is never
overridden by a later finish. That rule was added after the final review. The migration ships with
its annotaterb update.

### The API operation and MCP tool

`POST /api/v1/admin/lists` (operationId `createAdminList`, MCP tool `create_admin_list`), in
`web-app/config/api/v1/admin_openapi.yaml` with an `x-mcp` block like its neighbours. It sits on the
same controller as the list read and update (`Api::V1::Admin::Books::ListsController`), with scope
`books:admin:write`, and the token's owner must be allowed to create books lists
(`Books::ListPolicy`). Every refusal writes nothing.

- **Body:** `ranking_configuration_id` (required, an integer) and the same fields
  `update_admin_list` takes (`Services::Lists::AdminUpdate::FIELDS`, typed the same way), with
  `name` required. An unknown key is 422 naming the accepted ones. A missing `name` or
  `ranking_configuration_id`, or one of the wrong JSON type, is 400.
- **The ranking:** it must be a books ranking configuration that is global (no `user_id`) and not
  archived. Anything else is 422 (404 if it does not exist; the builder can pick, as long as the
  detail names the problem). The main ranking is allowed.
- **What it writes:** a `Books::List` with status `unapproved`, `activate_after_audit` true and
  `items_need_revision` true (a new list has no rows, so it cannot match its source; only a verified
  `finish_list_audit` with `rows_match_source: true` clears it), a `RankedList` joining it to that
  ranking, and an open audit on it for the token's owner (as `start_list_audit` with a `list_id`
  would open one). It never accepts `status`, `items_need_revision`, `raw_content`,
  `simplified_content`, `items_json`, `wizard_state`, `activate_after_audit` or the `submitted_*`
  columns. The ranking ignores the list while it is unapproved. Forcing `items_need_revision` was
  added after the final review: without it, an agent that left the flag out could activate a list
  with rows missing.
- **No URL check.** Shared URLs are legitimate (see above), so the server does not refuse one. The
  prompt does the duplicate check.
- **Response:** 201 with the list as `get_admin_list` returns it, the ranking's `id` and `name`,
  and the open audit as `start_list_audit` returns it.
- **`get_admin_list` gains `rankings`:** the global rankings the list is on (id and name), and
  `activate_after_audit`. Without `rankings`, a year list reads as "not on the main ranking" with a
  null weight, which tells Codex nothing about where the list counts. This changes only the read
  output, not the editable `FIELDS`, so the audit snapshot and diff are untouched.
- The create logic lives in a service (`Services::Lists::AdminCreate`, Result pattern). It reuses
  the audit start service for the audit. A log line follows the create-author one:
  `event=api_admin_list_create ... list_id= ranking_configuration_id=`.
- The tool's MCP description says the list stays unapproved, and is not counted or shown, until a
  verified finish of its audit with every row in place activates it. It is used only when the admin
  asked for a list to be added.

### Activation at finish

`finish_list_audit` (`Services::Lists::Audits::Finish`) activates the list, in the same transaction
as the finish, when all of these hold:

- the verdict is `verified`;
- the list has `activate_after_audit` true;
- the list is still `unapproved`. If Shane changed its status by hand meanwhile, his choice stands;
- after the finish, `items_need_revision` is false. In practice that means the finish passed
  `rows_match_source: true`, which needs no pending book requests.

Activation sets `status` to `active` (the model stamps `activated_at`) and `activate_after_audit`
to false. The finish response says `activated: true` or `false`.

Every other finish leaves the list unapproved, with the marker still set: `unverifiable`, rows still
missing, or a request still pending. A later verified, complete audit of the same list activates it.
A normal audit of any other list never changes its status.

### The copy prompt

- **Where:** a Copy prompt button on the books ranking configuration admin page
  (`app/views/admin/ranking_configurations/show.html.erb`, shared across domains). It is shown only
  when `Services::AgentPrompts` returns a prompt, which it does for a books ranking that is global
  and not archived. Music and games pages get no button. Same `clipboard-copy` markup and
  `data-testid="copy-agent-prompt"` as the list audit page.
- **What it carries:** the MCP URL, the ranking's id and name, whether it is a year ranking
  (`year` present) and its year, and its median voter count as the calculator computes it now
  ("not calculated yet" when there is none; it moves as lists are added).
- **The slot:** the prompt ends with a "Lists to add" heading and nothing under it. Shane pastes
  below it, one list per line or paragraph: a URL, or for a print source or a scan, the list's text
  with a line saying where it came from. He may add a note to an entry ("main list only").
- **New file:** `web-app/config/mcp/books/prompts/new_lists.md.erb`, rendered by a new
  `Services::AgentPrompts.for_new_lists(ranking_configuration:)`.

### Shared rules

The research rules (sources, burden of proof, voter counts, penalties, descriptions,
`voter_details`, series, poets, rows, request handling) move out of `list_audit.md.erb` into a
shared partial that both prompts render. The audit prompt's rendered text must not change. A test
compares it with the current output for a fixed list and for the queue form.

Lines that name "the main ranking" take the ranking as a local: the audit prompt passes the main
ranking (its behaviour today), and the new-list prompt passes the chosen ranking. The builder picks
the mechanism (an ERB partial rendered into a local, or a method on `AgentPrompts`). The test above
is the constraint.

### What the new-list prompt tells Codex to do

For each entry under "Lists to add":

1. **Look first.** `search_admin_lists` with the URL, then with the list's name, and read any
   match with `get_admin_list`.
   - The same list, on this ranking, with `activate_after_audit` true: a run that stopped
     part way. Resume it with `start_list_audit` (list_id) and carry on at step 4.
   - The same list, already active on this ranking: skip it and say so in the report.
   - The same list anywhere else (unapproved without the marker, such as a reader submission or a
     wizard draft; on another ranking; on no ranking): do not create a second one. Skip it, and
     name its id and status in the report so Shane can decide.
   - A list from the same page that is a **different** ranking on that page (runners-up, another
     category) is not a duplicate.
2. **Split the page into its lists.** When a page holds more than one ranking (main plus
   runners-up or honorable mentions, fiction and nonfiction, separate regions or categories), create
   one list per ranking, unless Shane's note on the entry says otherwise. Name each extra list as
   the source names that part ("… (Runners-Up)", "… (Honorable Mentions)", "… (Fiction)"). The
   honorable-mention penalty is attached by its guidance, as in an audit.
3. **Create the list** with `create_admin_list`: the ranking's id, `name`, `source`, `url`,
   `year_published`. It starts flagged `items_need_revision`, and its audit opens with it. Every other field is
   set with `update_admin_list` inside the audit, so the audit's recorded changes show each value
   Codex set, and the note says why.
4. **Research and fill** under the shared rules: description, `voter_details`, voter count and its
   flags, the scope flags, penalties.
5. **Rows.** Add every entry the source names, in its order, with the position the source prints
   (no position for an unranked list). Search before requesting, and use `request_book` with the
   list id and position for a book the catalogue lacks. The series and poets rules apply. Codex
   never tallies ballots for a new list: it uses the source's own list. Wait for every request to
   finish, as the audit rules say.
6. **Finish** with `finish_list_audit`: verdict, note, sources, and `rows_match_source: true` when
   every entry is on the list and no request is pending. A verified finish with every row in place
   makes the list active. Anything less leaves it unapproved and flagged for Shane, and the note
   says what is missing. If Codex cannot finish a list, it calls `release_list_audit` with a note.
   The list stays unapproved, the audit queue never serves it, and a re-run resumes it at step 1.
7. **Report** each list's id, name, verdict, whether it was activated, its row count, and anything
   left undone. End by reminding Shane to recalculate list weights and refresh the ranking.

Year-ranking rules, included only when the ranking has a `year`:

- Leave `num_years_covered` blank and `yearly_award` false. Every list here covers that one year,
  the year ranking leaves out the time-scope penalties, and the 2025 lists are all set this way.
  This overrides the shared rule that a yearly list is `yearly_award` true.
- `year_published` is the year the list was published, which for a "best of 2026" list is
  normally the ranking's year.
- Add the list only to this ranking. A year list never goes on the main ranking.

A list from pasted text with no findable web source cannot finish `verified` (the finish needs an
http(s) source), so it finishes `unverifiable` and stays unapproved for Shane. One with no URL at all
is created with `url` blank.

## Running hundreds of lists

Shane splits the URLs across Codex sessions himself, so two sessions never get the same entry. The
search in step 1 makes a re-run safe: a list already made is resumed or skipped, never duplicated.
Two sessions given the same URL at the same moment could still both create it. That risk is
accepted, because Shane controls the input.

Shane finds unfinished lists with `search_admin_lists status=unapproved` (and
`items_need_revision=true`), or on the ranking's page.

## Testing

- **Migration and model:** the column, its default, annotations updated.
- **Request tests** for `POST /api/v1/admin/lists`:
  - 201 writes an unapproved list with the marker, its `RankedList` and an open audit for the
    token's owner.
  - 400s: missing name, missing ranking, wrong JSON types.
  - 422s: unknown key, `status`, `items_need_revision` or `activate_after_audit` sent, a user ranking, an archived ranking,
    a non-books ranking.
  - 403: a token without write scope or permission.
  - A failed validation writes nothing (no list, no `RankedList`, no audit).
- **Service tests** for `Services::Lists::AdminCreate`.
- **`Audits::Finish`:**
  - It activates on a verified finish that leaves `items_need_revision` false, on a marked,
    unapproved list.
  - It does not activate on `unverifiable`, with rows missing, with a request pending, on a list
    whose status Shane changed, or on an unmarked unapproved list.
  - The response's `activated` is right in each case.
- **`get_admin_list`'s new fields:** `rankings` lists only global rankings, and
  `activate_after_audit` is shown.
- **MCP:** the tool is listed and dispatches. The catalogue-count pin tests (the admin catalogue and
  tool directory tests) are bumped.
- **`AgentPrompts`:**
  - The new-list prompt renders for a year ranking and for the main ranking. The year rules appear
    only for the year ranking.
  - Nil for a user ranking, an archived ranking, and music or games.
  - The audit prompt's output is unchanged.
- **Controller test:** the ranking page answers 200 with and without a prompt. No HTML assertions.
- **Playwright E2E** (`web-app/e2e/tests/books/admin/`): the books ranking page's Copy prompt button
  copies a prompt containing the ranking's id.

## Docs

- `docs/features/mcp-server.md`: the new tool and the new `get_admin_list` fields.
- `docs/features/list-audits.md`: the new-list prompt, its shared rules, where the button is, and
  activation at finish.

## Found along the way (not in scope)

- In dev, the 2023, 2024 and 2025 rankings (5, 6, 7) have `year` NULL, so a prompt copied from
  those pages would leave out the year rules. The 2026 ranking gets its year from "Create Next
  Year's Configuration". If production is the same, setting `year` on the old ones fixes it.
- The 43 lists of 2025 are active and have never been audited, so the audit queue will reach them.
  Its prompt quotes the main ranking's median and would set `yearly_award` true on them. The
  shared-rules change makes a year-aware audit prompt easy later.
- List 1152 (unapproved, "The 100 best novels of all time — The Guardian") looks like a duplicate of
  1150.
- A ranking's median voter count includes its unapproved lists (`RankingConfiguration#
  median_voter_count` reads every ranked list), so a list Codex is still building can nudge it.
  This is minor, and true of Shane's hand-built drafts today.

## Left to the builder

- How the shared rules are rendered (ERB partial, string local, or method), and the final prompt
  wording, within the rules above.
- The marker column's name.
- 404 vs 422 for a ranking that does not exist.
- Exact placement of the button on the ranking page.
- Whether `config/mcp/books/admin_instructions.md` needs a line about `create_admin_list`.
