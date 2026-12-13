# Unapproved books lists: an agent queue and copy prompts

Date: 2026-12-13. Status: draft, awaiting Shane's approval.

## Intent

Books lists that are not active yet sit in admin waiting for a person. There are 315 unapproved
books lists in the dev copy of production: 112 submitted by readers, 203 older import backlog.
Turning one into a live list today means the list wizard, which Shane finds complicated. He wants
to paste a prompt into Codex or Claude Code and have agents do the work through the admin MCP
server instead: research the list on the web (with `fetch_page` for pages their own fetch cannot
open), fill its fields and penalties, add its books, and either make it live or reject it.

He also wants the "add a new list" prompt easy to reach from the lists admin page. That prompt
already exists (`Services::AgentPrompts.for_new_lists`, on each global ranking's admin page).

Many unapproved lists already carry the books they name, typed by the submitter. That text must
reach the agent, and the agent must start from it.

## Goals

1. Unapproved books lists become a queue on the shared `Services::WorkQueue` core (today used only
   by corrections). Several agents can work it at once without sharing a list.
2. The agent decides: a list it verifies, with every row in place, goes live on a ranking; a clear
   duplicate or a non-list is rejected; anything else goes to a person with a reason.
3. The MCP shows the list's own books text (`simplified_content`, and `raw_content` as text).
4. Copy prompts on the books admin lists page: one that works the queue, one that adds new lists.
   A one-list copy prompt on an unapproved list's admin page.
5. Every list prompt tells the agent about `fetch_page` in its rules, not only in the tool list.

## Non-goals

- Removing or changing the list wizard.
- Music, games or movies. The admin MCP server is books only.
- Rejecting a list for low quality. Weak sources are what penalties are for; a weak list goes live
  with its penalties.
- Copying a duplicate's extra information (a voter count, say) onto the list it duplicates. The
  agent names it in the rejection note.
- Emailing a submitter when their list is accepted or rejected.
- Moving the list audit queue (active and approved lists) onto `WorkQueue`. It stays as it is.

## Anti-goals

- A list going active with books still missing, or with a book request still pending.
- A list going active on no ranking, or a "best of <year>" list landing on the main ranking.
- An agent editing the status of a list it does not hold.
- The same list worked by two agents at once.

## Approaches

- **A. Extend the list audit**: a second queue inside `start_list_audit`. Rejected by Shane in
  favour of the shared queue core.
- **B. The shared `WorkQueue` core (picked).** Shane: "we did build a general purpose queue ... we
  should use that queue." The claim, lease, give-up-after-three-claims and lease-checked writes
  already exist and are tested; lists become its second user.
- **C. Prompt plus letting `update_admin_list` change status.** Rejected: it skips the verified
  finish gate, so an agent could activate a list with books missing.

## Design

### The queue

Lists are the queue's rows. `lists` gains the columns the core needs: `lease_token`,
`lease_expires_at`, `claimed_by_id` (FK to users) and `claims` (integer, default 0), plus
`needs_human_at` (datetime) for lists the agents handed to a person. *(My call: columns on `lists`
rather than a separate intake table, so every unapproved books list is in the queue whichever path
created it, with no rows to keep in step.)*

`Services::Lists::Intake::Queue` (working name) defines the queue for the core:

- **claimable:** `Books::List`, `status: unapproved`, `auto_generated_kind: nil`,
  `needs_human_at: nil`, `activate_after_audit: false` (lists `create_admin_list` made belong to
  the new-lists prompt, which resumes them itself), `wizard_state` empty (a person is mid-wizard;
  none today), and no live in-progress `ListAudit` at all. Every agent signs in as the same admin,
  so "held by someone else" cannot be told apart from "held by me"; any live audit blocks.
- **order:** reader submissions first, then the backlog by id. A reader submission is
  `submitted_at` or `submitted_by_id` present: the public form sets `submitted_at`, but the legacy
  migration carried only `submitted_by_id` (112 lists match either; 111 have `submitted_at`).
  Submissions oldest first by `COALESCE(submitted_at, created_at)`. *(My call: a reader is waiting.)*
- **lease_duration:** 3 hours, the same as a list audit. A list is long work: research, dozens of
  rows, book requests that take minutes.
- **give_up:** after 3 unanswered claims, set `needs_human_at` and record "abandoned by agents"
  (see "Where the reasons live").
- Claims are small: `limit` 1 to 3, default 1. *(My call: one list is a session's worth of work.)*

### What claiming does

Claiming a list, inside the claim transaction:

1. Opens a `ListAudit` on it for the claiming user, as `start_list_audit` does, so every field and
   row change is recorded and `finish_list_audit` works unchanged. The audit's lease and the queue
   lease both run 3 hours from the claim.
   Any expired audit on the list is released first ("lease expired"), as `Audits::Start` does.
2. Sets `items_need_revision: true`, as `create_admin_list` does; a verified finish with
   `rows_match_source: true` clears it.

Claiming does **not** set `activate_after_audit`. That flag stays the new-lists prompt's marker for
"an agent run created this and may resume it". An intake list is activated because the finish
comes with its live intake lease token (below), not because of the flag. *(My call, after review:
setting the flag would make skipped and abandoned lists look resumable to the new-lists prompt,
and would drop a list from this queue the moment its lease expired.)*

Claiming does not put the list on a ranking. The agent chooses the ranking at the finish (below).

### The intake lease and the audit tools

Every agent is the same admin account, so the audit's own "same user" check cannot keep two agents
apart. For a list under a live intake lease:

- `start_list_audit`, `finish_list_audit` and `release_list_audit` take a new `lease_token` and
  refuse with 409 without the matching live token. A list with no live intake lease behaves exactly
  as today.
- New tool `renew_list_claim` (`list_id`, `lease_token`) extends the intake lease and the open
  audit's lease by 3 hours from now, for work that runs long (book requests waiting).
- A finish, reject or skip after the intake lease expired is a 409. The list is claimable again;
  the agent claims it once more (the one-list claim, below) and finishes. Its earlier changes are
  kept in the released audit's record.

### Closing a list

Three ways out, each needs the live lease token through the API (the admin UI needs none, as with
corrections):

- **Activate:** the existing `finish_list_audit`, extended for a list held by an intake lease. It
  takes `lease_token` and a new optional `ranking_configuration_id`. On a `verified` finish with
  `rows_match_source: true` and no pending book requests, it activates the list (the existing rule,
  with "holds the live intake lease" standing in for `activate_after_audit`) and adds it to the
  given ranking, or to `Books::RankingConfiguration.default_primary` when none is given, if it is
  not on that ranking already. Rankings the list is already on are kept: only 2 of the 315 sit on
  any ranking today (789 and 886, on live rankings), so the agent names any it finds in the note
  rather than the finish moving them. *(My call.)* The ranking must be a global,
  unarchived books ranking, checked before anything is written (same refusal as `create_admin_list`).
  A finish that does not activate (unverifiable, rows missing) sets `needs_human_at`: the agent
  did what it could, and re-serving the list would repeat the same work. Either way the queue lease
  is cleared.
- **Reject:** new tool `reject_list` (`list_id`, `lease_token`, `reason`, optional
  `duplicate_of_list_id`). Sets `status: rejected`, clears the lease, and closes the open audit
  with the reason as its note. `duplicate_of_list_id` must name an existing books list other than
  this one. Allowed reasons are spelled out in the prompt: a duplicate of a list we already hold
  (same source and same ranking, any status but rejected); not a books list or not a ranking of
  books at all; spam or a test.
- **Skip to a person:** new tool `skip_list` (`list_id`, `lease_token`, `reason`). Sets
  `needs_human_at`, clears the lease, releases the open audit with the reason as its note.

None of the three touch `activate_after_audit`.

### Where the reasons live

In the list's `ListAudit` notes, which the list's admin page already shows in its audits section.
`reject_list` and `skip_list` close the audit with their reason; `give_up` releases it with
"abandoned by agents". No new note column. *(My call.)*

### The list's own books text, through the MCP

`get_admin_list` (the full list resource) gains two fields: `simplified_content` as stored, and
`raw_content_text`, `raw_content` reduced to plain text. Each is capped at 100,000 characters (the
public submission cap) with a `_truncated: true` companion when cut. Only the full resource carries
them; search results do not. The existing `has_raw_content` stays. *(My call, after review: both,
not either/or. Saving `raw_content` through the admin form or the wizard overwrites
`simplified_content` with a sanitized copy of it, so on those lists `simplified_content` is not
the submitter's text; only 2 unapproved lists have both today.)*

`simplified_content` holds the old site's "Formatted Books" field: one entry per line, roughly
`position -- title -- author`, with a blank position on an unranked list, typed by hand and often
loose (`1. Title - - Author`). New-site submissions put the pasted list in `raw_content`, one entry
per line. On a list saved through the admin form, `simplified_content` may instead be a sanitized
copy of `raw_content`. The prompt describes all three cases and says: this is what the submitter
says the list contains;
start from it, check it against the source, and the source wins where they disagree.

### The MCP tools

- `claim_unapproved_lists` (`limit`, optional `list_id`): returns each claimed list in full (as
  `get_admin_list`), with `lease_token`, `lease_expires_at`, the open audit's id, and
  `meta.remaining`.
- `reject_list`, `skip_list`, `renew_list_claim`: as above.
- `finish_list_audit`: gains `ranking_configuration_id` and `lease_token`; `start_list_audit` and
  `release_list_audit` gain `lease_token`.
- Everything else the agent needs exists: list fields, penalties, rows, `request_book`,
  `get_book_submission`, `search_admin_lists`, `list_admin_penalties`, `fetch_page`.

Tool descriptions and `config/mcp/books/admin_instructions.md` / `admin_usage.md` get the new
tools, as for the corrections tools.

### The prompts

All three render from `config/mcp/books/prompts/` through `Services::AgentPrompts`, sharing the
existing partials (`_list_research_rules`, `_list_series_rule`, `_list_poets_rule`,
`_list_request_rules`, `_list_request_wait_rules`) and adding `_page_reading_rule` to each.

- **`unapproved_lists.md.erb`, the queue prompt.** Shows the counts (waiting, reader submissions
  among them, handed to a person). Loop: claim one, check for duplicates (`search_admin_lists` by
  URL and name), read `submitted_content`, find the source on the web, decide reject / skip / work
  it; to work it, research and fill fields and penalties under the research rules, make the rows
  match the source in its order with its positions, request missing books, wait for requests, then
  `finish_list_audit`. Choosing the ranking: the main ranking, unless the list covers one year and
  a global year ranking for that year exists, in which case that one and the year-ranking field
  rules from `new_lists.md.erb` apply (move them into a shared partial). A one-year list with no
  year ranking goes on the main ranking. A list already on a ranking keeps it. Report per list:
  id, name, outcome, ranking, row count, what is left. End by reminding Shane to recalculate list
  weights and refresh the ranking.
- **The one-list variant** (an unapproved list's admin page): the same prompt with that list's
  current state in a data block, as the one-list audit prompt does, starting from
  `claim_unapproved_lists` with that `list_id`. A one-list claim is an admin saying "do this one",
  so it ignores `needs_human_at` and the claim counter: it clears `needs_human_at`, resets `claims`
  to 0, and claims the list if it is unapproved and has no live lease or live audit. That means it
  cannot go through `WorkQueue::Claim`'s `claimable` as is; the builder adds a narrow path (a
  separate claimable for the one-id case, or a reset before the claim). On an unapproved list's
  page this button **replaces** "Copy audit prompt", whose plain audit never activates a list and
  would block the queue. *(My call.)*
- **The new-lists prompt** (exists): also shown on the lists admin page, for the main ranking.
  Gains `_page_reading_rule`. The ranking page keeps its own button.
- **The list audit prompt:** gains `_page_reading_rule`.

### Admin UI

- Books admin lists page: two Copy prompt buttons, "Process unapproved lists" and "Add new lists",
  in the same style as the other admin queue pages.
- A "Needs a person" filter on the lists page (lists with `needs_human_at`), and the flag shown on
  the list's page. An admin clears it by hand (a button on the list page that clears
  `needs_human_at`), which puts the list back in the queue.
- An unapproved list's page: a Copy prompt button for the one-list prompt, in place of the audit
  prompt button.

## Constraints

- The development database is shared and not disposable: the migration adds columns only.
- Run annotaterb with the migration; `lists` is a shared STI table, so the annotation touches every
  list model.
- Tests: the queue definition, claim side effects, each close path (including the ranking refusal
  and a pending book request blocking activation), `submitted_content` in the resource, the prompt
  renders, controller behaviour. A Playwright test for the two Copy prompt buttons on the lists
  page and the one on a list page.
- Merging deploys to production. Music and games lists share the `lists` table but are untouched:
  the queue is `Books::List` only, and the new columns default to empty.

## Left to the builder

- Tool names, the exact JSON shapes, and file layout.
- Plain-text reduction of `raw_content` (an existing sanitizer, or `Html::SimplifierService`).
- How the claim's audit open shares code with `Lists::Audits::Start`.
- Copy and layout of the admin buttons.
