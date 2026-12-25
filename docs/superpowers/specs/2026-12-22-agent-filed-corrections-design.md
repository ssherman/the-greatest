# Agent-filed corrections

Status: design, agreed with the owner in conversation on 2026-12-21; this document awaits approval.

## Intent

Agents working the books queues often notice catalogue problems outside the task in front of them:
an editor linked to the wrong person who shares their name, a misspelled author, a year that
contradicts the book's ISBN, a single volume catalogued as the whole collection, two records for
one book. The enrichment queues deliberately fill blanks only, so the agent lists these under
"Other catalogue issues" in its final report and stops. Today the owner reads that report and tells
Codex, by hand, to research and fix each item with the admin tools.

With the queue runner (`docs/features/agent-queue-runner.md`) those reports land in run folders
nobody reads. This change gives the findings a home: the agent files each one as a correction, and
the corrections queue, which the runner works near the top of its order, researches and fixes it.
The owner wants this in place before the runner's first real run, so no findings are lost.

## Goals

- An agent can file a correction against a book through a new admin MCP tool, with what is wrong,
  what it should be and the sources it found.
- Every queue prompt tells the agent to file such findings instead of only listing them, and not to
  fix them itself (enrichment stays blanks-only).
- The corrections agent knows an agent-filed correction from a reader's and treats it accordingly.
- The admin corrections pages show which corrections an agent filed and from which queue.

## Non-goals

- Corrections on authors. Only `Books::Book` is correctable today; an author problem is filed against
  one of that author's books, naming the author (the corrections agent already holds `update_author`,
  `merge_author` and the book-author tools).
- Proposed field values from agents. Agent-filed corrections are notes only; the corrections agent
  makes the change with the existing tools, as it already does for reader notes.
- Any change to the queue runner's scheduling. Corrections already sits second in its work order.
  (The sweep adds one read-only export command to it.)
- Music and games.

## Anti-goals

- Agents fixing out-of-scope problems in the middle of another queue's work.
- A correction loop: an agent filing a correction about the book it is correcting.
- The same problem filed again and again while one is already open.
- Agent findings looking like reader reports, to the agent or on the admin page.

## Approaches considered

| Approach | Why not / why |
|---|---|
| A. Loosen the prompts so agents fix what they find | Grows every session's scope, risks overrunning the claim's lease, and undoes the blanks-only rule enrichment relies on. |
| B. The runner starts a follow-up "fix these" session from each report | Closest to the manual habit, but findings live only in run folders: no admin record, no dedupe. |
| **C. File them as corrections (chosen by the owner)** | Reuses the corrections queue's research, record-keeping and "needs a person" handover; gives an admin record of every finding; needs no runner change. |

## The design

### Data

`corrections` gains two columns (one migration, with the annotaterb run):

- `source` — integer enum `{reader: 0, agent: 1}`, default `reader`, not null. Existing rows and
  everything the public form and the legacy sync create stay `reader`.
- `source_queue` — string, nullable: the queue key the filing agent was working (one of
  `Services::AgentQueues::Catalog::KEYS`), or nil when an agent filed outside a queue run.

An agent-filed correction records `user` as the token's owner (as every admin write does) but is
never presented as a reader's.

### The tool: `file_correction`

`POST /api/v1/admin/corrections` on the books host, scope `books:admin:write`, an MCP tool
(`x-mcp`) named `file_correction`. Body:

- `book_id` (integer, required) — the book the problem is on (for an author problem, a book by
  that author);
- `notes` (string, required) — what is wrong and what it should be, 20 to `Correction::MAX_NOTES_LENGTH`
  characters;
- `sources` (array of 1 to 10 absolute http(s) URLs, required);
- `queue` (string, optional) — the filing agent's queue or prompt key: one of
  `Services::AgentQueues::Catalog::KEYS`, or `list_audit`, `new_lists` or `series` for those Copy
  prompts; anything else is 400. (Design call after the builder check.)

The stored `notes` is the agent's text followed by a "Sources:" list of the URLs, so the corrections
agent and the admin page see both in the field they already read.

Rules, in order:

1. The book must exist and be live in this domain (404 otherwise).
2. **No filing on a book under work.** If any correction on that book is held under a live lease,
   the call is refused (409, "this book's correction is being worked; mention the issue in that
   correction's note instead"). This stops a corrections session filing on its own book.
3. **No duplicate open agent correction.** If the book already has a `pending` agent-filed
   correction that is not leased, the new notes and sources are appended to it (separated by a dated
   line naming the queue) instead of creating a second row; the response says `appended: true` and
   returns that correction's id. If none exists, a new pending correction is created. A
   `needs_human` agent correction is never appended to (no agent would see the new finding); a new
   pending row is created beside it. (Design call after the builder check.)
4. Responses: 201 with `{id, appended}` (200 when appended), 400 for a malformed body, 404, 409 as
   above, 422 for notes or sources that fail validation.

The service is `Services::Corrections::AgentFiling` (Result pattern), used by the controller only.

### What the agent sees

`Api::V1::Admin::CorrectionResource` adds `source` (`"reader"` or `"agent"`) and `source_queue`;
`submitted_by_reader` becomes true only for `source: reader` rows that have a user. The OpenAPI
schema documents both fields.

### Prompts

A shared partial `config/mcp/books/prompts/_file_findings_rule.md.erb`, rendered into every queue
prompt that does research (book submissions, match decisions, duplicates, unapproved lists, list
audits, new lists, series, the six enrichment prompts, and corrections), Copy prompt and
single-batch form alike. The Goodreads repair prompts (repair verdicts, author verdicts, row moves)
are left out: their queues are drained and only the old-site repair refills them. (Design call
after the builder check.)

> If your research turns up a problem with a book that is not part of your task — the wrong person
> linked as an author or editor, a misspelled name, a year or title that contradicts the edition's
> ISBN, a single volume catalogued as a whole collection, two records for one book, a description
> that states something a reliable source contradicts — do not fix it
> here. Call `file_correction` once per book with what is wrong, what it should be, and the sources
> that show it (for an author problem, use one of that author's books and name the author). Pass
> `queue: "<key>"`. If it answers 409, the book is already being corrected: leave it. List what you
> filed, with the returned ids, in your report.

The corrections prompt gets its own version of the rule (the owner's decision, 2026-12-22: "I want
the data fixed"): when the corrections agent finds the same underlying mistake on other books (the
same wrong person linked, the same misspelled author), it fixes those books in the same session and
lists every book it changed in its resolve note. It files a correction only for a different kind of
problem, and never on the book of a correction it holds.

The book facts prompt's sentence "If a reliable source directly contradicts a material fact in an
existing summary, report the book, the specific error and the source URL" is replaced by an
instruction to file it with `file_correction` (owner's decision, 2026-12-22), and description
errors join the rule's list of problems. The corrections agent fixes them with the description
tools it already holds.

**The corrections prompt** gains a section after its opening paragraph (wording for the owner to
adjust):

> Some corrections were filed by another agent, not a reader: their `source` is `"agent"` and
> `source_queue` names the queue that found the problem. Their notes end with the sources that
> agent used. Treat those sources as leads to check, not as proof. Agent-filed corrections are
> usually about relationships rather than single fields: the wrong person linked as an author or
> editor, a misspelled author record that should be merged into the right one, two records for one
> book, a collection catalogued as one of its volumes. Fix them with the book and author tools and
> the merge tools, dry-running every merge first, then resolve the correction with no accepted
> fields and a note saying what you changed. If the problem is already fixed, resolve it saying so.
> If the evidence does not hold up, reject it with what the sources actually show.

The single-batch rule, the report contract and the existing reader-facing rules are unchanged.

### Admin pages

The corrections index row and show page display "Agent (<queue>)" for agent-filed corrections in
place of the filer's email, and a small `agent` badge on the row. No new filter.

### The backlog sweep (added 2026-12-22, owner: "yes")

Agents have already left hundreds of findings in notes nobody acted on. A rough count on the
development copy (2026-12-14): 178 enrichment item notes and 79 correction resolution notes mention
a catalogue problem, duplicate-pair notes match far more loosely, and 36 of 555 local Codex sessions
ended by listing issues "worth reviewing separately". Once `file_correction` is deployed, a one-off
sweep turns them into corrections:

1. **Export from production (read-only).** `bin/rails books:corrections:findings_backlog` writes
   JSONL to stdout, one line per agent note that mentions a catalogue problem: source table and id,
   the book id (and author id where the row is about an author, with one of their book ids), the
   note, and its date. Sources: `enrichment_requests.note`, `corrections.resolution_notes`,
   `duplicate_candidates.resolution_note` and `needs_human_reason`, `match_decisions.needs_human_reason`.
   A broad keyword pattern (one constant, documented) keeps the volume down; the agent does the real
   triage. Rows whose book no longer exists are left out. No writes.
2. **Export from local Codex sessions.** `queue-runner findings-from-sessions [--since DATE]` writes
   JSONL of the final report of each local Codex session (`~/.codex/sessions`) that lists catalogue
   issues left for review, with the session date and the report text. Read-only.
3. **Triage.** A Copy prompt `findings_backlog` (served like the other prompts; listed in
   `Services::AgentPrompts`, not a queue in the catalog): for each line, check the current data, skip
   anything already fixed or not supported by sources, and call `file_correction` with
   `queue: "findings_backlog"` for the rest; report counts filed, skipped as fixed, skipped as
   unsupported. The owner runs it in Codex in an empty folder holding only the two export files
   (not the repository). `findings_backlog` joins the allowed `queue` values.
4. **Fix.** The corrections queue, worked by the queue runner, fixes what was filed.

## Left to the builder

- Exact validation messages, the appended-note separator format, migration timestamp.
- Where in each template the shared rule sits (before the report instructions is the natural spot).
- Whether list audits' one-list prompt also renders the rule (yes if it researches).

## Tests and docs

- Model: enum and defaults; legacy and public-form corrections stay `reader`.
- `AgentFiling`: create, append to an open unleased agent correction, refuse on a live lease, a
  reader correction on the same book does not block or receive the append, validation failures.
- Controller: status codes above, scope, domain; contract coverage for every documented response;
  the MCP catalog gains exactly `file_correction`.
- Resource: `source`, `source_queue`, `submitted_by_reader` false for agent rows.
- Prompts: every listed prompt renders the rule (Copy and single-batch); corrections prompt has the
  agent-filed section and its own fix-the-same-mistake rule; book facts no longer says "report" a
  description error; no other prompt text changes.
- Admin views: agent rows show the agent label (behaviour, by data attribute).
- E2E: none needed beyond existing corrections specs, unless the admin view change breaks one.
- Backlog: the rake task is read-only, filters by the pattern, skips missing books, emits valid JSONL
  (tested with fixtures); the sessions export parses fixture session files; the backlog prompt renders.
- Docs: `docs/features/mcp-server.md` (the corrections queue section and the tool list),
  `docs/features/agent-queue-runner.md` (one paragraph: findings are filed as corrections), the
  corrections feature doc if one exists, and `docs/manifest.yml` summaries if they change.
