# Fact check: the agent decides

Date: 2026-12-14. Amends `docs/superpowers/specs/2026-12-01-fact-check-queue-design.md`.

## Why

The fact check queue exists so an agent researches a book's year, original language, title and subtitle and
fixes them. The first design wrote only high-confidence corrections and title fixes that kept every word.
Everything else was recorded as held "for a person to review", with no button: the admin was expected to
research it and edit the book by hand. That was one of the original spec's unconfirmed calls, and it is wrong
for how Shane works. The agents working this queue (Codex, Claude at max effort, through the admin MCP) research
better than he would, and reviewing their output is "a full time job". In production on 2026-12-14, 1,635
books had been checked and 109 field corrections were stuck: 88 held at medium confidence (about 30 of them
capitalisation only, such as `MEANING OF CRICKET` → `Meaning of Cricket`) and 21 high-confidence title fixes
refused as `different_title` (such as `GIRL OF INK & STARSGRAVE1` → `The Girl of Ink & Stars`). The refused 21
were not even shown on the Held tab.

## Goals

- An agent's `corrected` verdict at high or medium confidence is the decision, and it is written. A `low`
  answer is the agent saying it is guessing, and is not written (Shane: "I am fine with rejecting low").
- Nothing the queue produces waits for a person.
- The 109 stuck corrections are written from the answers already on the ledger, with no research redone.

## Non-goals and anti-goals

- No second-opinion or review queue, and no approve/dismiss buttons. Shane rejected both: a review layer
  hands the work back to him, and the queues are already numerous.
- No re-checking of the 1,635 books already checked (no `VERSION` bump: a bump re-opens closed rows).
- Languages we do not list (Scottish Gaelic, Kaaps: 2 lines, reason `no_match`) stay unwritten. Adding a
  language is a separate decision.
- Anti-goal: a design where an agent's answer can end in a state a person has to resolve.

## Approaches considered

- **A second-opinion queue type** (`books.fact_check_review`): a fresh agent re-researched held lines and a
  confirming high answer was written. Rejected by Shane as too much machinery for the problem.
- **Reopening the fact-check row in a review mode**: fewer parts, but tangled with "checked once", Re-queue
  clearing the answer, and a ledger mixing first and second answers. Not pursued.
- **A paid model worker reviewing held lines**: hands-off, but the type deliberately has no paid worker and
  each review costs money. Not pursued.
- **Chosen: trust the agent's verdict.** Loosen `Services::Books::FactCheck::RecordAnswer` so `corrected`
  at high or medium is written, keep Revert on the Changes page as the safety net, and replay the stuck answers once.

## Design

### 1. What an answer writes (`RecordAnswer#decide`)

Order of checks, first match wins:

1. `recognized: false` → `unrecognized` (unchanged).
2. Protected field (a person set or cleared it) → `human_set` (unchanged).
3. Verdict not one of confirmed/corrected/unsure → `invalid`; `confirmed` or `unsure` → not written
   (unchanged).
4. Invalid value → `invalid`; language not in our table → `no_match` (unchanged).
5. Same as stored → `unchanged` (unchanged).
6. Subtitle the title already contains → `in_title` (unchanged).
7. Confidence `low` (or missing) → not written, reason `low_confidence`.
8. Stored value blank → written, reason `filled` (high or medium, as today).
9. Stored value present and at least one http(s) URL in that field's `sources` → written, reason
   `corrected`, **at high or medium** (previously high only).
10. Stored value present, no URL source → not written, reason `no_source`.

The reason `held` is no longer produced: nothing is held for anyone.

Removed: the `different_title` check. A title correction that changes words is written like any other.
Confidence is recorded on the ledger entry as before; the only line it draws is low against the rest. Kept as today: the title goes
through the model's normalisation before comparing (`stored_form_of_title`), slugs are not changed, and the old
title is not added to `alternate_titles` (the ledger keeps it). `Titles::Compare.same?` stays wherever else it
is used; only this call goes.

### 2. The prompt (`config/mcp/books/prompts/enrichment/fact_check.md.erb`)

- `corrected` at high or medium means "change it": it is applied as given. `low` is not written. When the
  sources do not settle a field, answer `unsure`; that is the way to leave a value alone.
- Titles: drop "the words and their accents may not" change and "a title correction that changes words is
  recorded and not written". Keep: fix how the title is written and which title it is when the stored one is
  wrong (typos, catalogue noise, a missing leading article); keep the title in the language we hold it in;
  publisher's form; English title case; never cut a title at a colon; clear a subtitle the title repeats.
- "What is written" paragraph rewritten to match section 1 (a value we hold needs a URL source to be replaced).
- Delete "a held correction waits for a person".
- The confidence guidance stays. The prompt says high and medium are written and low is not; it no longer
  says anything is held for a person.

### 3. The Changes page

Remove the Held filter: `Changes::FILTERS` becomes written only (the controller's `filter` param, the view's
filter tabs, and their tests go). The page lists written lines with Revert, as today. Old ledger lines with
reason `held` or `different_title` that the replay below does not write simply stop appearing.

### 4. Replaying the stuck corrections (one-off task)

A rake task, `books:fact_check:replay_held`, dry run by default and writing with `APPLY=1`. It finds
`books.fact_check` ledger rows with a field entry whose reason is `held` or `different_title` and, for each such
entry:

- Skips it if the book is gone, the field is now protected, or the column no longer holds the entry's `old`
  value (`old_id` for the language): a later edit is not ours to overwrite. Reported as skipped with the reason.
- Otherwise runs the entry's stored `verdict`, `value`, `confidence` and `sources` through the **same decision
  code as section 1** (extract it so `RecordAnswer` and the task share it; no second copy of the rules). If the
  decision writes, it writes the column directly (not through `AdminUpdate`, as `RecordAnswer` does) inside a
  transaction with the book locked, and updates that entry in place: `applied: true`, the new reason, `value`
  set to what the model stored (and `value_id` for the language), plus `replayed_at`. The entry then shows under
  Written and Revert works on it unchanged.
- Prints one line per entry (book id, field, old → new, written/skipped and why) and totals.

Run order in production: dry run, read the output, then `APPLY=1`. Re-running is safe: a written entry no
longer has reason `held`/`different_title`.

### 5. Docs

Update the `books.fact_check` section of `docs/features/enrichment-queue.md` (what an answer writes, the
Changes page, the replay task) and its `docs/manifest.yml` entry if the summary mentions held lines. Leave the
2026-12-01 spec as the record of the original call, with a one-line pointer to this document.

## Constraints

- Person-set protection stays absolute (`Protection.for`).
- Fact-check writes are never recorded as a person's edit; Revert is.
- The replay must respect "changed since": it never overwrites a value edited after the check.
- Fact check runs on the older `Services::EnrichmentQueue` engine, not the newer `Services::WorkQueue` core
  (corrections, unapproved lists). Shane plans to move enrichment types onto WorkQueue later. Nothing here
  touches claiming, leases or queue rows: the rules live in `RecordAnswer` (and the shared decision code), so
  that move carries them over unchanged.

## Calls made (Claude's, not confirmed by Shane)

- A replaced value still needs one URL source; reason `no_source` otherwise. Every one of the 109 stuck lines
  has a source, so this changes nothing for them.
- `held` split into `low_confidence` and `no_source` for new rows; old rows keep their stored reasons.
- The replay updates the existing ledger entry rather than writing a new ledger row, so Revert and the Changes
  page need no change.

## Left to the builder

- The exact shape of the shared decision code.
- Test coverage: RecordAnswer (medium written, low not written, word-changing title written, no-source not written), the
  replay task (written, changed-since skip, protected skip, idempotent re-run), Changes page without Held, and
  updating the E2E spec `web-app/e2e/tests/books/admin/fact-check-changes.spec.ts`, which currently clicks
  the Held filter.
