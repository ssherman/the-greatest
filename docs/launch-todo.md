# Books launch todo

**For cutover day, follow `docs/launch-checklist.md`:** the short list of what is still needed, in
order. This file keeps the background for each step.

The manual steps for moving thegreatestbooks.org onto this app, in the order to run them. Nothing here
runs on deploy. When a merge leaves a step someone has to run by hand, add it here with a pointer to
the doc that explains it. Keep this the one list: details belong in the feature docs it points to.

Every command was checked against the code, and the statuses in section 2 against production
(read-only), on 2026-12-09. Re-check a status before acting on it.

Section 4 keeps its step numbers: feature docs and code cite them. A finished step stays in its place as
one line and its details move to section 6.

## 1. Words used here

- **Legacy**: the old site (thegreatestbooks.org, repo `the-greatest-books`) and its database.
- **Switch-over**: `data_migration:sync_init`. It ran in production on 2026-10-10. From then on this
  database's books catalog is the master, and the weekly sync brings over only what is new on legacy.
- **Cutover**: legacy goes offline and the last sync runs with `FINAL=1`. Not yet scheduled.
- **Hostname switch**: thegreatestbooks.org starts pointing at this app. Books runs at
  `new.thegreatestbooks.org` until then.
- **Re-import pass**: one run of the Goodreads re-import steps over the legacy imports not yet covered
  (section 3.2). The first, full pass applied 2026-11-17 to 11-21; the second, over 9 imports made since,
  on 2026-11-27. Goodreads uploads on legacy are paused, so no further pass is expected.
- **Shane runs with `!`**: the step changes production, DNS or the home server, so an agent does not run it.

## 2. Where things stand (2026-12-09)

Checked read-only in production on 2026-12-09 at about 02:00 UTC, except rows marked "(11-26)", which keep
the 2026-11-26 evidence because nothing has touched them since. DONE means the evidence shows it ran.

| Area | Status | Evidence |
|---|---|---|
| Switch-over (`sync_init`) | DONE 2026-10-10 | Sync watermarks created 2026-10-10 04:44 UTC. |
| Weekly sync | RUNNING | The sync with the Goodreads re-import hold deployed 2026-11-26 and ran that day. Last successful sync 2026-12-05 18:56 UTC (watermarks: books 178,644, authors 81,116, book_identifiers 556,451). Section 3 is the weekly list. |
| Old site: Goodreads upload paused | DONE 2026-11-26 | `the-greatest-books` PR #16, deployed with #17. The newest legacy import is #846, from 2026-11-26 03:56 UTC; none since. |
| Legacy Goodreads imports | ALL LOADED | All 846 are loaded here (the last 11 on 2026-11-27). Two legacy calls complete are failed here and closed: #837 and #845 (section 6). |
| Goodreads re-import, first pass | DONE 2026-11-17 to 11-21 | 462,166 rows (434,759 keep, 14,758 add, 8,090 copy, 4,559 move), 188,321 matches, 1,668 mixed books, 14,949 strips, 129 guesses, 135 author fixes. Report `report-20261121T053123Z.md`; snapshot `counts.json` of 2026-11-20 04:28. |
| Goodreads re-import, second pass | DONE 2026-11-27 | The 9 imports made 2026-11-13 to 11-26 with rows: 3,888 rows applied, the last verdict applied 2026-11-27 23:41 UTC. Its sample check answered no 3 times: 2 needed book-data fixes and 1 is a reader left for cutover (section 5.1, step 8). Seven moves the first pass lost were repaired 2026-11-28. |
| Re-import author fixes | 11 PROPOSED | 11 `reimport_author` verdicts wait for review (section 4, step 5). |
| Re-import enrichment (`GOODREADS_REIMPORT_ENRICHMENT`) | NOT RUN | Unset in production (section 4, step 6). |
| Re-import gate (`GOODREADS_REIMPORT_ENABLED`) | ON | `true` in production; safe to turn off once step 5's apply has run (section 4, step 7). |
| Recommendations model | DONE | Active books model 55, from 2026-12-08. The before-go-live work (section 4, step 17) is open. |
| Identifier provenance (`identifiers:mark_legacy`) | DONE (11-26) | 0 books identifiers without a source. |
| Stored-name normalization | DONE (11-26) | The read-only report finds 0 books and 0 authors to change. |
| Verification pass | PARTIAL | 21,240 rows. Ranked pre-import books, the trusted post-import books, second chance and keep-bigger are done. A run on 2026-11-29 (run `cda894f5`) checked 180 books (159 pre-import, 21 post-import); there is no record that its report was read (section 4, step 8). |
| Duplicate queue | ONGOING | 4 pending, 4,177 merged, 957 not duplicates (counted 2026-12-09). The author duplicate checks (section 4, step 40): 784 authors were checked by hand by 2026-12-18 15:03 UTC and raised 1,479 book pairs (959 merged and 177 dismissed by an agent, 343 waiting; 16% of the resolved ones dismissed, no failed checks); `BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED=1` from the deploy that follows, which runs the remaining 23,834 authors. |
| Match decision queue cleanup | DONE 2026-12-05 | `books:authors:clear_decision_queue` applied (section 4, step 29). |
| Match decisions agent queue | FIRST RUN DONE 2026-12-16 | 50 decisions, 29 author records split (section 4, step 39). |
| Category cleanup | DONE (11-26) | 64,296 decisions applied. |
| WorldCat genre data | PARTIAL | Genre cleanup and aliases done. The backfill has not run: no category link has source `worldcat` (section 4, step 9). |
| Alternate titles cleanup | DONE 2026-10-25, repeating step running | The last review decision is from 2026-12-05; 446 alternate titles are not yet judged. Weekly in section 3, step 8. |
| Goodreads rebuild | DONE 2026-11-01 (11-26) | 39,148 of 39,152 approved fixes and 194 of 207 approved book merges applied. The fixed books enrich under `GOODREADS_DAILY_FETCH_CAP` (unset, default 3,000). |
| MCP sign-in (OAuth) | DONE | Admin sign-in works (9 OAuth connections); the sign-in check passed (Shane, 2026-12-06). |
| Origins and categories (enrichment) | PARTIAL | Judge on, research to the agent queues. The book facts, author facts, origin and categories queues are empty (0 pending). The fact check queue has 1,243 pending (section 4, step 10.7). The paced backfill has not started (no workflow run with `backfill`). |
| Local Wikidata | DONE (11-26) | Service live; the ranked-author enrichment ran 2026-11-10 to 11-12. The re-check after refresh is an after-launch step. |
| Ranking archives | DONE (11-26) | 44 archives: 43 copied from legacy, 1 automatic. |
| Cover dimensions and Discord | DONE | 0 book cover images without a width (11-26); the Discord check passed (Shane, 2026-12-06). |
| Covers (junk, promotion, sweep, agent queue) | NOT RECORDED / OFF | Section 4, steps 30 to 34. `BOOKS_COVER_SWEEP_ENABLED` is unset and no cover agent queue row exists. Whether the junk removal, promotion and Goodreads re-parse (steps 30 to 32) ran is not recorded. |
| Publisher intake | PARTIAL | Hachette and Penguin Random House enabled; both have finished weekly runs (Penguin Random House first finished 2026-11-27, again 2026-12-04). Macmillan is not enabled (section 4, step 11). |
| List audits | ONGOING | 813 audits finished, 4 released, the last on 2026-12-06. Guidance reloaded 2026-12-09 (13 and 18 overwritten; every row now matches the YAML). Voters For Full Credit is 100, exponent 1.5. Penalty 13's public description is still the old text (section 4, step 12). |
| User-added books | PARTIAL | 608 added, 22 waiting for details. The Amazon `get_items` check and the three end-to-end adds are not recorded (section 4, step 14). |
| Title notes repair | DONE 2026-11-26 | Repeats weekly for the books the sync adds (section 3, step 7). |
| Book origins | DONE 2026-12-14 | PR #629. Country cleanup, placeholder drop, Codex re-judging of 425 books, region labels applied, weights and rankings recalculated. 0 books with more than one origin. Section 3, step 14 checks it weekly. |
| Affiliate buy links | MOSTLY DONE | 75,240 links carry a legacy Bookshop.org code. `BOOKS_BOOKSHOP_CHECKS_ENABLED=1` (65,938 available, 4,286 unavailable, 44,957 not yet checked) and `BOOKS_AMAZON_REFRESH_ENABLED=1` with `BOOKS_AMAZON_FIRST_PASS_CUTOFF` 2026-11-28T21:00:00Z. The Amazon link backfill (section 4, step 26) and the book-page button check (step 28) are not recorded. |
| V1 Firebase accounts | NOT RUN | 0 users carry a `tgbv1-` uid. A cutover step. |
| Membership emails, search indexing | NOT YET (correct) | `MEMBERSHIP_EMAIL_SCOPE` and `BOOKS_PUBLIC_INDEXING` are unset; `BOOKS_DOMAIN` is `new.thegreatestbooks.org`. Hostname-switch steps. |
| `SIDEKIQ_CONCURRENCY` | 25 | Stays at 25 (Shane, 2026-11-26). |

## 3. Every week until cutover

Run these in this order. Each is safe to repeat.
Do not merge to `main` (a merge deploys) while the sync runs.

1. **`bin/rails data_migration:sync_report`.** Read-only. A `MISSING` line means the sync will fail
   on rows whose book was removed without callbacks: look at those ids first. A large delete count
   means legacy looks wrong: check it before syncing. The `user_list_items` and `reviews` lines say
   how many rows are held for the Goodreads re-import.
2. **`bin/rails data_migration:sync`.** About 10 minutes. It brings over new books and authors (with
   their identifiers, covers and search indexing), users, user lists and list items, reading goals,
   saved searches, recommendation settings, reviews and corrections, then rebuilds the favorites
   lists. It leaves alone every reader/book pair the Goodreads re-import changed, and it copies no new
   legacy identifier onto a book we already have (`docs/features/books-legacy-sync.md`, "The Goodreads
   re-import hold" and "Identifiers"). Its output lists each step's result; the `user_list_items` step
   shows `held_legacy` and `held_here`, the `reviews` step `held`. A step that would delete more than
   5% of a table (and over 500 rows) refuses; if the deletions are real, re-run with
   `SYNC_ALLOW_DELETES=1`. A failed run moves no watermark, so running it again is safe.
   Avoid book merges (admin, MCP agents, replay apply, submissions) while the sync runs.
3. **`bin/rails data_migration:sync_report` again.** Every insert, update, delete and dropped count
   is 0, every "would insert" is 0, and there is no `MISSING` line. The held counts are still printed,
   and the totals (legacy and here columns, redirects recorded, users deleted on legacy, merge
   collisions, the "legacy edits to existing books" line) stay non-zero. All of that is expected.
4. **`bin/rails books:authors:merge_unknown`.** A dry run. If it lists authors, run it again with
   `APPLY=1`: the sync brings legacy authors over directly, so a new "Anonymous" or "Unknown Author"
   skips the import finder. It prints "Nothing to merge." when there is nothing (2026-12-05: nothing).
5. **`bin/rails books:goodreads_replay:apply`, then `bin/rails books:goodreads_replay:repair_ratings`.**
   The sync overwrites legacy-origin reviews with legacy's truncated integer rating (3 for a 3.75);
   `repair_ratings` puts the quarter-star rating back. `apply` re-runs the replay's approved verdicts,
   each a no-op when already done. Read the tallies they print. Keep running both until several weeks
   in a row show they changed nothing.
6. **Goodreads imports: nothing to do while uploads are paused on legacy.** All 846 legacy imports were
   loaded by 2026-11-27 and the pause stops new ones. To check, `bin/rails runner 'p LegacyBooks::GoodreadsImport.maximum(:id)'`
   prints legacy's newest import id (846 on 2026-12-09). If it is ever above 846, run
   `bin/rails books:goodreads_replay:load` (it reuses imports already loaded; it needs the `LEGACY_R2_*`
   variables, which production has), then a re-import pass (3.2) if it loaded a complete import, then
   continue with step 7.
7. **`bin/rails books:titles:repair_notes`.** `DRY_RUN=1` first to see the list. The sync never
   rewrites the title of a book we already have, but the books it adds arrive with legacy's titles,
   series notes included. Idempotent: a second run reports 0.
   Then clear duplicated subtitles, which the sync also brings (it copies legacy `sub_title` into
   `subtitle`): `bin/rails books:titles:clear_duplicate_subtitles` is a dry run that prints up to 50
   id, title and subtitle lines and the count (about 2,570 in development on 2026-12-01). Read the
   sample, then run it with `APPLY=1`, which queues `Books::ClearDuplicateSubtitlesJob`; watch the
   worker log for its "cleared N books" line. A second run clears nothing. Titles never change, and a
   subtitle a person set or cleared is skipped.
8. **Alternate titles.** `bin/rails "books:alternate_titles:review[all]"` (one AI call per book with
   undecided titles, on the `low` queue; wait for it), then `bin/rails books:alternate_titles:undo_findings`
   (a dry run: read the counts and samples), then `bin/rails "books:alternate_titles:undo_findings[apply]"`.
   Each handles only rows it has not handled before. Details: `docs/features/books-alternate-titles.md`.
9. **Verification of new books, once section 4 step 8 has run.**
   `bin/rails "books:verify[all,post_import]"`. It verifies the ranked books not yet verified, the
   ones the sync added included. Never while a re-import pass is matching (both need Open Library's
   one `/resolve` slot).
10. **WorldCat, once section 4 step 9 has run.** `bin/rails "worldcat:backfill[verified]"`, after
    step 9 above. It is additive and idempotent: it links only books that have no WorldCat links yet,
    and reads verified ISBN-13s only, so it reaches new books once they are verified.
11. **Origins and categories, once section 4 step 10's backfill has finished (optional).**
    `bin/rails "books:categorize:backfill[all,all,weekly]"`, then again with `APPLY=1`. It plans only
    the books the sync added and the books a deferral or failure left undone. Before that backfill
    has run, `all` would plan the whole catalog: do not run it early.
12. **Rankings.** On the admin page of the books primary ranking configuration, use **Refresh
    Rankings**. It reweighs the lists, ranks the books and requests the author rankings when it lands
    (the 04:00 UTC author cron is the safety net).
13. **Legacy Bookshop.org links.**
    `bin/rails "books:buy_links:import_legacy_bookshop[apply]"` (queues a job; the counts are in the
    worker log). It picks up the books the sync added. Idempotent: it only ever adds `legacy_code` to a
    row that already has a code, a pin, a hide or a stock check, and fills `code` only on a row that has
    never been checked and has none. Keep running it until legacy goes offline.
14. **Origin checks.** Run before step 12. All three are read-only and should find nothing:
    `bin/rails books:countries:cleanup` (expect `0 actions, 49 skipped`), `bin/rails books:countries:labels`
    (expect `Label changes (0)` and both "missing" lines `(0)`), and
    `bin/rails books:origin:codex_prompt OUT=/dev/null` (expect `0 books in the prompt`). If the cleanup
    shows actions, run it with `APPLY=1`, then `books:origin:drop_placeholders` (and `APPLY=1`). If books
    remain in the prompt, drop `OUT=/dev/null` to get the prompt and run it through Codex with the admin MCP
    server. Details: `docs/features/books-origin.md`.

The recommendations export (02:30 UTC), training (04:00 UTC) and model load (hourly) pick up the
synced data by themselves.

### 3.1 Not weekly

- `firebase:backfill_v1_uids` runs once, after the V1 Firebase import (section 5.1 step 5). The sync
  keeps the uids it writes, so it does not need re-running after each sync. The import has not run
  (0 `tgbv1-` uids on 2026-12-09). Before it, the backfill would point about 30,000 accounts at
  Firebase identities that do not exist.
- `books:verify[all,recheck]` re-verified books that got new legacy identifiers. The sync no longer
  adds legacy identifiers to books we already have, so after the one-off run in section 4 step 8 it has
  nothing new to find.

### 3.2 A re-import pass (only if a new legacy import appears)

Not expected while legacy uploads are paused (section 3, step 6). Kept as the procedure if one does.

Each step queues a Sidekiq job and only takes work not done yet; wait for each to finish before the
next. The `books:goodreads_reimport:*` tasks abort unless `GOODREADS_REIMPORT_ENABLED=true` (the
report, snapshot and sample work without it). Finish a pass, through the report, between two syncs: a sync in the middle deletes what
readers removed on legacy, and the loss check counts that as a drop. Details and where each output
lands: `docs/features/goodreads-reimport.md`. Do not run `books:verify` while a pass runs.

0. **Record legacy's book on the new rows.** `bin/rails books:goodreads_reimport:link_legacy_books`.
   It records, on each new row, the book legacy put it on, read from legacy's own identifiers (the sync
   no longer copies the old importer's Goodreads ids onto our books). The survey and `decide` both read
   it: without it every row is decided "add", and legacy's entry stays on the reader's shelf beside the
   right one. The Sidekiq log line "link_legacy_books batch" gives linked and unlinked counts; a few
   unlinked rows are normal (legacy never put them on a list). The first pass got this from the old
   replay's `resolve` (2026-10-14).
1. **Refresh the survey.** `bin/rails "books:goodreads_rebuild:survey[all,redo]"`. The new legacy
   books are classified; the mixed books are read from it.
2. **Archive the mixed books.** `bin/rails books:goodreads_reimport:archive_mixed`. It deletes nothing.
3. **Match.** `bin/rails "books:goodreads_reimport:match[all]"`. Run `[all]` again for any editions it
   left. Each match spends AI calls.
4. **Review.** `bin/rails books:goodreads_reimport:report`, then in Admin, Repair verdicts, filtered
   to `reimport_match`: approve the right proposals and **correct** the wrong ones ("Correct this
   match": the right book's id, or create a new book). Do not reject a wrong pick: a rejected match is
   never matched again and its readers stay where they are.
5. **Apply the matches.** `bin/rails books:goodreads_reimport:apply`. It writes the approved matches
   and creates the new books.
6. **Decide.** `bin/rails "books:goodreads_reimport:decide[all]"`, and once it has finished, `decide[all]`
   again: the second run decides the guesses for mixed books, which wait until their rows are decided.
7. **Snapshot.** `bin/rails "books:goodreads_reimport:snapshot[new_pass]"`. It writes
   `counts-<UTC time>.json` beside the first pass's `counts.json` and never touches an existing file.
   Take it right before the apply that moves rows.
8. **Apply.** `bin/rails books:goodreads_reimport:apply`. Re-running is safe.
9. **Authors.** `bin/rails "books:goodreads_reimport:check_authors[all]"`. Every author verdict is a
   proposal: review them in Admin, Repair verdicts, filtered to `reimport_author` (its Copy prompt hands
   the review to an admin agent). Then `bin/rails books:goodreads_reimport:apply` again. Do not merge
   authors by hand between the first `check_authors` and that apply.
10. **Report.** `bin/rails books:goodreads_reimport:report`. It compares against the newest snapshot.
    The acceptance lines at the bottom should each print 0; read the conflicts and the verdicts closed
    with nothing to do.
11. **Sample.** `bin/rails books:goodreads_reimport:sample`. The result is in the Sidekiq log
    ("Goodreads re-import sample check"), not in a file; note it somewhere, because the next deploy
    resets the log. **Any "no" stops the run** until its cause is fixed.

Then continue with section 3, step 7.

## 4. Before cutover, once

In order. Each step says whether it is safe now or what it waits for.

**Shared bottlenecks.** Steps that share one of these must not run at the same time:

- **Open Library's one `/resolve` slot**: `books:verify`, a re-import pass's `match`, member Goodreads
  imports and `goodreads_replay:finish_legacy`, and the list wizard. A caller that cannot get the slot
  within its budget decides without Open Library, so its results get worse, not just slower.
- **The Wikimedia pace** (one request a second): `books:authors:enrich`,
  `books:authors:clear_decision_queue` and `books:categorize:backfill`. Two at once halves each.
- **Goodreads fetches** (`GOODREADS_DAILY_FETCH_CAP`, default 3,000 a day): the enrichment of the
  rebuild's fixed books (300 in flight on 2026-11-26), the re-import's new books once their enrichment is
  on, readers' Goodreads links (100 a day reserved), and the cover sweep (its own 1,000 a day,
  `BOOKS_COVER_SWEEP_GOODREADS_DAILY`, counted inside this cap).
- **Sidekiq threads** (`SIDEKIQ_CONCURRENCY` 25): a re-import `match[all]` fills them waiting on the AI.
- **AI spend**: re-import match, decide, author check and sample; `alternate_titles:review`; the
  categorize backfill; `enrichment_queue:work` (paid research, about 15 cents a row).

1. **Pause Goodreads uploads on the old site.** Done 2026-11-26; see section 6.
2. **Deploy the sync fix.** Done 2026-11-26; see section 6.
3. **The first sync after the fix.** Done 2026-11-26, with the second re-import pass on 2026-11-27; see
   section 6.
4. **Re-import: the sample check.** Done 2026-11-27; see section 6.
5. **Re-import: the 11 proposed author fixes.** Safe now. Admin, Repair verdicts, filtered to
   `reimport_author` and proposed. Approve or reject each, then run `bin/rails books:goodreads_reimport:apply`
   while `GOODREADS_REIMPORT_ENABLED` is on (so before step 7). Still 11 proposed on 2026-12-09.
6. **Re-import: enrichment on.** Safe now. Set `GOODREADS_REIMPORT_ENRICHMENT=true` in
   `secrets/.env.production` (SOPS) and merge, which deploys and restarts the worker. The books the
   re-import created then join the rebuild's enrichment queue, after the rebuild's fixes, under the same
   Goodreads fetch cap.
7. **Re-import: gate off.** Safe once step 5's apply has run: legacy uploads are paused and every legacy
   import is loaded and covered, so no further pass is expected. Remove `GOODREADS_REIMPORT_ENABLED` (or
   set it to `false`) in the SOPS file and merge. While it is off, `archive_mixed`, `match`, `decide`,
   `apply` and `check_authors` abort. If a new legacy import ever appears (section 3, step 6), turn it back
   on for that pass.
8. **Verification: the post-import books and the recheck.** Safe now (no re-import pass is running; both
   need the `/resolve` slot). A run on 2026-11-29 (run `cda894f5`) checked 180 books, 159 pre-import and 21
   post-import; there is no record that its report was read. First `bin/rails books:verify_report`. If it
   shows ranked books still unverified, or verified books with legacy identifiers newer than their check,
   run `bin/rails "books:verify[all,post_import,recheck]"`: it verifies the ranked books not yet verified,
   post-import ones included, and redoes the verified books in its scope that got legacy identifiers after
   their check. Only one verification run works at a time; a deploy puts a running pass back on the queue.
   Then `bin/rails books:verify_report` again. Add `unranked` only if you want the rest of the catalog.
   Details: `docs/features/book-verification.md`.
9. **WorldCat: the backfill.** Safe now, best after step 8 (it reads verified ISBN-13s, so more books
   qualify after it). If the development rehearsal has not been done (no record of it), do it first:
   `bin/snapshot-dev-db.sh --label pre-worldcat` from the repo root, then with the local WorldCat API
   running (`docker compose --profile worldcat up -d worldcat` in `data-sources/`),
   `bin/rails "worldcat:backfill[2000]"`; read the "WorldCat backfill" log line and spot-check ten books
   (no book should get both Fiction and Nonfiction); `bin/snapshot-dev-db.sh --restore` if the links look
   wrong. Before the production run, time one full batch on the VM (Shane runs with `!`): from
   the dev machine, after `bin/rails "worldcat:export_isbns[/home/shane/wc-data/our_isbns.txt]"`,
   `test "$(wc -l < /home/shane/wc-data/our_isbns.txt)" -ge 500 || { echo "export has fewer than 500 ISBNs"; exit 1; }; head -500 /home/shane/wc-data/our_isbns.txt | jq -R . | jq -sc '{isbn13s: .}' | ssh debian@<vm-address> "curl -s -o /dev/null -w '%{time_total}\n' -X POST -H 'Content-Type: application/json' --data-binary @- http://127.0.0.1:8082/lookup"`
   twice (cold, then warm). The VM's address: `ssh pve-mini qm guest cmd 130 network-get-interfaces`.
   Both times should be well under the service's 25 s deadline (`WC_API_DEADLINE_S`); a `504` or a
   time near it means lower the backfill's batch size (100) or raise the deadline first. Then, in
   production (Shane runs with `!`), `bin/rails "worldcat:backfill[verified]"`. Read the worker log's
   "WorldCat backfill" line. The map sends some terms to "Police Procedural", which is not an active
   genre in production (2026-11-26), so the backfill links nothing for them: create the genre (the
   genre plan lists it) or change the map first if you want those links. If the genre map changed
   during review, re-run `bin/rails worldcat:report` in development and commit
   `docs/data-quality/worldcat-genre-mapping.md`. From then on it is weekly (section 3, step 10). Details: `docs/features/worldcat-data-service.md`.
10. **Origins and categories.** The agent queues are safe now; the paced backfill waits.
    Details: `docs/features/enrichment-queue.md` and `docs/features/books_enrichment.md`.
    1. **Work the agent queues**, in this order, each until it is empty (a claim returns no items and
       `remaining` is 0): book facts, author facts, origin, categories. For each, Fill on
       `/admin/enrichment_queues` (or `bin/rails "enrichment_queue:fill[books.book_facts,ranked]"`, and
       the same with `books.author_facts`, `books.origin`, `books.categories`), reload until Pending
       stops moving, then Copy prompt on its row and give it to an agent on the admin MCP server. Check
       Done and Failed afterwards and Re-queue a failed row once its cause is fixed. Work the queues
       before the backfill: once the backfill has planned a run for a book, a fill skips it until the
       run finishes. All four were at 0 pending on 2026-12-09; fill again when syncs and merges have
       changed the ranked books.
    2. **Optional, spends money: the paid worker** for rows you would rather pay for than give to an
       agent. `bin/rails "enrichment_queue:work[books.origin,100]"` (any of the four paid kinds, not `books.fact_check`; the limit is
       required). It reaches only pending rows and rows whose claim expired; to send it a row an agent
       skipped, press Re-queue on that row first.
    3. **Read what the agents did**: `bin/rails "books:origin:report[agent]"`,
       `bin/rails "books:categories:report[agent]"`, then `bin/rails "books:categories:add_aliases[agent]"`
       (a dry run) and again with `APPLY=1` (add `NAMES=a,b` for only the names you checked).
    4. **Re-run the stage 2 rehearsal in development** (`docs/features/books_enrichment.md`), now that
       it covers the categories judgment. The dev Sidekiq process needs `BOOKS_CATEGORIES_JUDGE_ENABLED=1`.
       There is no record that this re-run happened.
    5. **The paced backfill. Shane runs with `!`.** Waits for 4, and for nothing else on the Wikimedia
       pace (`books:authors:enrich`, `books:authors:clear_decision_queue`) to be running. `bin/rails "books:categorize:backfill[all,all,<label>]"`
       prints the count and hours; run it again with `APPLY=1`. One book every 8 seconds, ranked books
       first: about 15 days for the whole catalog. With `AI_RESEARCH_VIA=queue` it never researches;
       a book whose judgment wanted research gets a pending row in the origin or categories queue,
       unless it already has a row there.
    6. **After it finishes**: work the origin and categories queues again (no fill needed for the rows the
       backfill queued). Rows an agent skipped, or whose answer applied nothing, are closed: press
       Re-queue on each one to reach it (one at a time). Then `bin/rails "books:origin:report[<label>]"` and
       `bin/rails "books:categories:report[<label>]"`; `bin/rails "books:categories:add_aliases[<label>]"`
       (dry run, then `APPLY=1`); `bin/rails "books:origin:accept_disagreements[<label>]"` with `IDS=` and
       `APPLY=1`. If a run removed links it should not have, `bin/rails "books:categories:restore_removals[<label>]"`
       prints the count and `APPLY=1` restores them. Then rankings (section 3, step 12): origins change
       the western-canon penalty.
    7. **Work the fact check queue** once the hourly fill has run (minute 15 of each hour; or Fill
       `books.fact_check` on `/admin/enrichment_queues`). Copy prompt on its row and give it to an agent on
       the admin MCP server, until a claim returns no items. It overwrites stored years, languages, titles
       and subtitles, so read the Changes page afterwards and Revert anything wrong. Books whose book-facts
       research is still queued stay out of this queue until the book facts queue (sub-step 1) is worked.
       After working it, use Refresh Rankings on the books primary ranking configuration, since corrected
       years move year penalties and dynamic year lists.
11. **Publisher intake: add Macmillan. Shane runs with `!`.** Safe now. Hachette and Penguin Random House
    run weekly (Penguin Random House's first run finished 2026-11-27). Watch runs on
    `/admin/publisher_intake` or with `bin/rails books:publisher_intake:status`. A sitemap file over the
    fetcher's file size cap shows on the run as `unavailable`; the size reason is only in the log, and the
    remedy is raising the fetcher's `FETCHER_MAX_FILE_BYTES`. To add Macmillan:
    `PUBLISHER_INTAKE_SOURCES=hachette_us,penguin_random_house_us,macmillan_us` in the SOPS file, merge,
    and watch its first (baseline) run's duration: its product sitemap files were never measured, and
    discovery writes one row per URL. After that run finishes, release its baseline titles with
    `bin/rails "books:publisher_intake:release_baseline[macmillan_us,<limit>]"` in slices the daily cap
    allows, repeating until none you want remain. After a parser fix, `books:publisher_intake:reparse[<source>]`
    re-reads only listings below the source's `parser_version`, so the fix must raise that version.
    To stop a source, remove it from `PUBLISHER_INTAKE_SOURCES` and deploy. Nothing here touches the
    catalog. Details: `docs/features/publisher-intake.md`.
12. **List audits.** Safe now; ongoing. Open `/admin/list_audits` on the books host, Copy prompt, and
    give it to an agent on the admin MCP endpoint with a `books:admin:write` token. **Release** frees a
    list whose lease got stuck. After each batch, Refresh Rankings (section 3, step 12): audits change
    list fields and penalties, never the weight directly. Details: `docs/features/list-audits.md`.
    1. **After any change to `config/penalties/guidance.yml` deploys**, before the next audit batch:
       `bin/rails penalties:load_guidance OVERWRITE=1`. It prints the ids it `overwritten`, and
       `mismatched` and `missing` must be empty (it exits 1 otherwise). Guidance only steers audits, so no
       refresh is needed for it. Last run 2026-12-09 (13 and 18 overwritten); every row matched the YAML
       afterwards. The waivers, award-panel counting and penalty 10 rules it carried are done; see
       section 6.
    2. **Penalty 13's public description.** In the admin, edit it by hand to "Applied automatically when
       few people voted. The fewer the voters, the larger the reduction. A poll of five is far easier to
       skew than a poll of five hundred." On 2026-12-09 it still opened "Applied automatically when fewer
       people voted than on a typical list", which describes the old median rule. Do not use
       `penalties:backfill`: it rewrites every listed penalty's description and would undo anything edited
       in the admin since it last ran. The voter-count setting itself is on (Voters For Full Credit 100,
       exponent 1.5).
    3. **Two re-audits.** With the Copy audit prompt button on each list's admin page, then Refresh
       Rankings. List 794: its last audit (2026-11-30) predates penalty 50; the other eleven penalty 50
       lists were re-audited on 2026-12-01. List 32 (Pulitzer Biography): its last audit (2026-12-02)
       predates the award-panel rule, so it still counts five jurors plus the latest Board (20); counting
       the Board only should bring it to about 14 or 15.
    4. **Undated time limits (penalty 17), once the change deploys.** First step 12.1: it should print
       `overwritten: [17]`. Any other id there had been edited in the admin; compare its text with the
       file before going on. Then a short audit of each list below through the admin MCP: confirm the
       source limits the whole list, find when its oldest pick was first published, set
       `num_years_covered`, and quote the source's words in the note. Then Refresh Rankings and check
       the weights. Design: `docs/superpowers/specs/2026-12-27-undated-time-limits-design.md`.

       | List | Expected span | Expected weight |
       |---|---:|---:|
       | 11813 Vogue Ukraine, 9 Modern Novels | 50 | 29 to 18 |
       | 11817 Kirkus, 12 Modern Classics | 50 | 25 to 15 |
       | 552 Orange Prize, Contemporary Authors | 50 | 20 to 10 |
13. **Duplicates.** Ongoing; waits for the duplicates queue change to deploy, since the claim loop and the tab exist only after it. Open `/admin/duplicate_candidates` on the books host, click **Copy prompt**
    and paste it into an agent: it claims pairs and merges or dismisses each one itself. Pairs it could not settle
    wait under the **Needs a person** tab, with its reason; **Return to queue** hands one back. A merge is
    recorded as a redirect, so the sync never brings the merged book back. Step 40 fills this queue.
14. **User-added books checks.** Safe now. Details: `docs/features/user-added-books.md`.
    1. **Amazon's `get_items` response. Shane runs with `!`.** In a shell inside the worker container
       (not a console; `ASIN=x docker compose exec ...` does not pass the variable in):
       `ASIN=0143039431 bin/rails runner 'a = Services::Amazon::Client.new; r = a.send(:client).get_items(marketplace: Services::Amazon::Client::MARKETPLACE, partner_tag: a.send(:partner_tag), item_ids: [ENV.fetch("ASIN")], resources: Services::Books::AmazonProductService::AMAZON_RESOURCES); b = r.parse; puts r.status.code, b.keys.inspect; puts b.values.flat_map { |p| p.is_a?(Hash) ? Array(p["items"]) : [] }.map { |i| i.dig("itemInfo", "title", "displayValue") }'`,
       then again with `ASIN=B0ZZZZZZZZ`. It prints only the status, the top-level keys and the titles.
       The known ASIN must answer with the key `itemsResult` and the right title; the unknown one must
       come back empty, not as an error (an error reads as "Amazon is down" and the request retries for
       an hour). If the key differs, fix `Client#get_items` before relying on Amazon links.
    2. **Add three books end to end. Shane runs with `!`.** Signed in on the books site, on one of your
       own lists, search for a book that is not there and use "Can't find it? Add a book": one by ISBN,
       one by Goodreads link, one by Amazon `/dp/` link. Each should appear on the list within a few
       minutes and under "Needs review" in `/admin/book_submissions`. Reject all three afterwards, which
       also removes the list items.
    3. **The review agent.** Copy prompt on `/admin/book_submissions` and give it to an agent on the
       admin MCP endpoint (a `books:admin:merge` token exists). The defaults of `GOODREADS_PRIORITY_RESERVED` (100),
       `BOOK_SUBMISSION_LOOKUP_RUNS` (100) and `BOOK_SUBMISSION_LOOKUPS_ENABLED` (on; `0` stops the early
       lookups without a deploy) need no setting.
15. **MCP sign-in acceptance.** Done 2026-12-06; see section 6.
16. **Cover thumbnails in Discord.** Done 2026-12-06; see section 6.
17. **Recommendations, before books goes live** (code work, safe now). Cap the shelf the collaborative
    signal scores (an 18,534-book shelf takes 1.1 s in the neighbour SQL) and profile the 140-215 ms
    it adds on the 20-99 and 100+ segments. The collaborative list still ignores the quality prior.
    Details: `docs/features/recommendations.md`, "Known gaps".
18. **Goodreads fetch cap (optional).** The default went from 1,500 to 3,000 on 2026-12-15, after the fetcher log
    showed no blocks. To go higher, after a clean week: read `bin/rails books:goodreads_rebuild:fixes_report`'s
    enrichment section. If nothing failed and the gate never blocked, raise `GOODREADS_DAILY_FETCH_CAP`
    (SOPS, merge). Above 5,760 a day, lower `GOODREADS_FETCH_INTERVAL` too.
19. **Amazon enrichment of ranked books (decide).** `bin/rails books:amazon_enrich_ranked`. Waits for
    steps 8 and 9: it writes book-level identifiers (source amazon) and raises `identifier_collision`
    duplicate pairs, and its collision guard needs verified values to compare against. No record that
    it has run.
20. **Book AI enrichment (decide).** `bin/rails "books:enrich_missing[<limit>]"`. Nothing queues it.
21. **Adaptations with the original's title (decide).** About 75 books the re-import created (approved)
    share the exact title and author of the original: audio dramas, abridgments, adaptations. Nothing on
    the page tells them apart yet. No design.
22. **Author enrichment beyond the ranked authors (decide).** `bin/rails "books:authors:enrich[all]"`.
    Most of the 76,931 authors have no ranked book. One author every 2 seconds on the Wikimedia pace, so not at
    the same time as step 10's backfill. Check it with `bin/rails "books:authors:enrich_report[<the time it printed>]"`.
23. **First-pass duplicate entries (decide; no tool yet).** 21 legacy imports loaded on 2026-11-13 reached the first
    re-import pass without legacy's book on their rows (section 3.2, step 0, did not exist yet), so all 6,358 of their
    rows were applied as adds. 6,123 changed nothing (legacy had already put the reader on the right book). 234 left
    legacy's wrong book on the reader's list beside the right one, nearly all for one reader (user 70967, mostly manhwa
    volumes). Measured read-only 2026-11-27. Removing them needs a small reviewed change (each removal recorded on a
    verdict, so the sync's hold keeps it); until then they are harmless extra entries.
24. **Amazon identifiers skipped for "Last, First" authors. Shane runs with `!`.** Safe now
    (`books:amazon_book_identifiers_repair` is deployed; no record that it ran). Until 2026-11-27 the Amazon enrichment compared the
    author as Amazon writes it ("Johnson, Daisy") with ours ("Daisy Johnson"), so for most books it kept the
    edition but never put the product's ASIN and ISBNs on the book. The repair re-checks the stored Amazon
    data under the same rules as a live enrichment and asks Amazon nothing. First
    `bin/rails "books:amazon_book_identifiers_repair[dry_run]"`, which writes and flags nothing, then
    `bin/rails "books:amazon_book_identifiers_repair[apply]"`. Both queue a chain of jobs on `low`; the totals
    are in the worker log ("Amazon book identifiers repair ... finished"). On the development database
    (2026-11-27): 72,833 editions checked, 46,933 would add 71,829 identifiers to their books, and 38 raise a
    duplicate pair for step 13 instead. A rerun writes nothing new. Running it again after step 19 covers the
    editions step 19 adds.

25. **Buy links: import the legacy Bookshop.org links.** Done; see section 6. Repeats weekly (section 3,
    step 13).
26. **Buy links: backfill the Amazon links. Shane runs with `!`.** Not recorded. 60,641 Amazon links
    existed on 2026-12-09, but the Amazon refresh (step 28) makes them too, so that does not show the
    backfill ran. Safe to re-run: `bin/rails books:buy_links:backfill` queues a job on `low` that
    re-enqueues itself 500 books at a time over every book with editions; local data only, no Amazon calls.
    Do not run it while a `books:buy_links:import_legacy_bookshop[apply]` job is running (section 3, step 13):
    wait for that job's "Legacy Bookshop.org import applied" line in the worker log, because the two at once
    can hit a duplicate row.
27. **Buy links: turn on the Bookshop.org stock checks.** Done; see section 6.
28. **Buy links: check the pages.** The Amazon refresh is on (see section 6). Before the hostname switch,
    open a ranked book page and confirm the box shows both the Bookshop.org and Amazon buttons, that the
    Amazon href carries the partner tag (a non-empty `tag=` value:
    `https://www.amazon.com/dp/<ASIN>?tag=<tag>`; an empty or missing tag earns nothing), and that a book
    card shows the "Buy:" line. Not recorded on 2026-12-09.
29. **Clear the match decision queue.** Done 2026-12-05; see section 6.
30. **Covers: remove the junk images. Shane runs with `!`.** Safe now.
    It judges book AND edition images (never music or games). `bin/rails "books:covers:remove_junk[dry_run]"`
    destroys nothing and prints counts by parent type, by size per parent type and by month. Expect, on
    production-sized data: book images about 312 at 60x40 and about 14 at 110x1; edition images about
    1,504 at 60x40 and about 25 at 110x1; plus a few wide shapes such as 490x203 and 500x243 (11 each).
    The 60x40 and 110x1 ones are placeholders. Look at the other bad-shape sizes before applying: they may
    be real landscape covers. Remove the placeholders first with
    `bin/rails "books:covers:remove_junk[dry_run,too_small]"`, then `"books:covers:remove_junk[apply,too_small]"`
    (queues a job on `low`), and decide the wide shapes separately with `[dry_run,bad_shape]` and
    `[apply,bad_shape]`. Images with no recorded size are counted and left alone. Safe to re-run. Run it
    before step 31, so those books have no cover when the promotion looks.
31. **Covers: promote unused edition covers. Shane runs with `!`.** Waits for step 30's job (every run you queued) to finish (the worker logs a
    `Books cover junk removal: destroyed=...` line when it does). `bin/rails
    "books:covers:promote_edition_covers[dry_run]"` prints how many books have no usable cover and an
    edition image; expect about 192 of them ranked. Then `[apply]` queues a self-continuing job on `low`
    (500 books at a time, hardcover first) that copies the best edition image onto each book. Safe to
    re-run: a book that already has a good cover is skipped.
32. **Covers: read the cover from stored Goodreads pages. Shane runs with `!`.** Safe now; run it
    before the cover sweep is turned on. `bin/rails books:covers:reparse_goodreads_pages`
    queues a self-continuing job on `low` (500 pages at a time) that re-reads each stored found page's HTML
    under parser version 3 and fills `cover_url`. It fetches nothing. Safe to re-run: a page already at
    version 3 is skipped.
33. **Covers: turn on the sweep. Shane sets the variable and restarts.** Waits for step 32 to finish
    (check the `low` queue is empty). Set `BOOKS_COVER_SWEEP_ENABLED=1`. A scheduler job then tops the
    `book_covers` queue up every minute with titled, reviewed books that have no usable cover, ranked ones
    first, and takes each one's cover from its own edition images or its Goodreads page. It fetches at most
    1,000 Goodreads pages a UTC day (`BOOKS_COVER_SWEEP_GOODREADS_DAILY`); the ranked tier needs at most
    about 400. Books waiting for a fetch slot (three at a time) or for the next day's budget are parked, not
    polled, and no new books are handed out while 50 are parked. Watch the `books.cover` rows with `provider = 'sweep'` (Admin, the book's enrichments):
    `applied` is a new cover, `nothing_to_apply` carries the reason. To try books again after a fix,
    `bin/rails "books:covers:resweep[1 2 3]"` (or `[all]`) deletes their sweep rows; nothing else changes.
    `bin/rails books:covers:sweep_status` (read-only) prints whether the sweep is on, today's Goodreads budget
    used and remaining, fetching slots, the parked count and the 5 oldest, books in flight and the
    `book_covers` queue size. A Goodreads block (or the day's cap) pauses the sweep by design: the scheduler
    pops nothing until the gate reopens, so a stall that shows a block there is not a fault.
    Turn it off by unsetting the variable and restarting: jobs already queued clear their marks and stop.
34. **Covers: work the agent queue. Shane runs with `!`, then pastes the prompt into an agent.** Waits for
    step 33 to finish the ranked tier (the sweep rows stop arriving). `bin/rails
    "enrichment_queue:fill[books.cover,ranked]"` queues the ranked books the sweep tried and left with no
    usable cover (or only a small one), no-cover books first, then by rank, with a Goodreads title-only lead
    ahead of its rank. Open `/admin/enrichment_queues`, press Copy prompt on "Book cover" and paste it into an
    agent. It answers with an image URL and the page it found it on, or names another catalogue book as the
    duplicate (those land as pending pairs with source "Agent" on the duplicates page), or skips with what it
    searched. Cover rows from the agent have `provider = 'agent'`. Safe to re-run the fill. Later, the same
    command with `all` queues the unranked books.
35. **Google Analytics: turn on Enhanced measurement. Shane, in the GA UI. DONE 2026-12-10.** Admin →
    Data streams → "The Greatest Books" (`G-NNXC2XRY9X`) → Enhanced measurement on. In its gear menu,
    under Page views → Show advanced settings, "Page changes based on browser history events" stays
    ticked. Scrolls, outbound clicks, site search and file downloads stay on. Form interactions stays
    off (noisy, and it fires on the sign-in forms). This matters because the new site navigates with
    Turbo: with it off, GA counts only the first page of each visit. It is safe for the legacy site,
    which does full reloads. If the setting is ever reset, redo this step.
36. **AdSense: dashboard and Privacy & messaging. Shane, in AdSense (site `thegreatestbooks.org`).**
    Everything here changes the legacy site at once, which is intended. Details in
    `docs/features/books-ads.md`.
    - Auto ads on: anchor (bottom only, dynamic) and vignette (frequency 3 minutes, additional triggers
      off) on; in-page and side rails off; ad intents on.
    - Create the grid Display unit, put its id in `BOOKS_ADS_GRID_SLOT` (`sops secrets/.env.production`),
      merge.
    - Privacy & messaging: publish the European and US state messages and turn on both consent-mode
      settings.
37. **`location_specific` list audit.** Safe now; give it to a Codex agent. Lists that only cover one
    country or language should carry the `location_specific` flag (`update_admin_list` sets it): they
    then skip the western penalty and pay penalty #15 ("only covers 1 specific location") instead. The
    flag is about what a list covers, not who voted: a Bulgarian readers' poll of world literature stays
    unflagged. Candidates from a dev scan on 2026-12-14: #429 Strega Prize, #1118 Prix Goncourt, #789
    100 Notable Books in Ukrainian, #450 The 50 best French language books, #480 The 30 Books of the
    Heisei Era, #487 and #488 (Dutch-language lists), #882 (Filipino), #586 Nordic Council Literature
    Prize; judgment calls #473 Bram Stoker Award and #348 Britain's Favourite Ten Children's Books. Since
    the origin labels went in, Italian, French and Ukrainian lists sit at 94-100% western, so until they
    are flagged they pay the full western penalty. Afterwards, Refresh Rankings on the books primary
    ranking configuration.
38. **Member Goodreads imports wait for Goodreads (deploy note).** Nothing to run by hand. The deploy runs two
    migrations (the waiting state, on `books_goodreads_imports`, `books_goodreads_editions` and `books_goodreads_import_rows`, and `run_number` on `books_goodreads_imports`; `db/migrate/20261216055318` and
    `20261216120000`), and the recovery sweep (every 10 minutes) does the rest. A member import never creates a book
    Goodreads has not confirmed any more, and stops asking Goodreads once it is clear the file is not real (25
    answers, 80% misses and more misses than matches, 200 books tried or every book of a smaller file). Jobs pushed while the old and new workers overlap during the deploy may be
    dropped by an old worker; the sweep queues them again. Afterwards, in Admin, Goodreads Imports: an `unchecked` row is
    not an error. Rerun is offered only for a failed, stuck or stopped import, and a stopped one is
    rerun with every book looked up; a completed import with some `unchecked` rows has none: its reader uploads again. Books created unverified by earlier imports stay
    provisional: `bin/rails "books:goodreads:verify_unverified[limit]"` checks them and spends Goodreads fetches.
    Details: `docs/features/goodreads-import.md`, "Goodreads verification".
    The import also saves books to the lists in batches while it runs, not once at the end (`Member import`). Nothing to
    run by hand: an import running during the deploy carries on. Its earlier state lacks the new columns' data
    (`shelf_lists`, `list_orders`, `ordered_item_id`), and the final save and ordering handle that.
    **If the release that made imports wait for Goodreads is rolled back:** the previous `RunImportJob` takes one argument and its sweep ignores
    `queued` imports, so every import that was `queued` at the time (a new upload, or one handed back between runs) needs
    `Books::Goodreads::RunImportJob.perform_async(id)` once, from a console. Rows left `unchecked` read as "Already on your
    lists" in the previous release.
    **If the release that saves in batches is rolled back:** leave the new columns (`shelf_lists`, `list_orders`,
    `ordered_item_id`) in place. Imports that were half saved finish under the old code, and their lists may stay in the
    order the books were matched.
    **The member's new pages and email:** one migration (three columns), nothing to run. Before launch, open
    `https://www.goodreads.com/review/import` signed in to Goodreads and check that the export button is still there.

39. **Match decisions: work the agent queue.** First run done 2026-12-16; see section 6. Click **Copy prompt**
    on `/admin/match_decisions` and paste it into an agent for each further run. Read the notes on the first few
    splits before letting a long run go: there is no undo, and each note lists the books moved and the author ids
    they moved between. The clean-up command (`books:authors:clear_decision_queue`) does not need to be run for
    this: the 16 failed VIAF lookups were queued by the 2026-12-05 clean-up (step 29) and wait their turn in the
    VIAF line until about 2027-03-22, and the agent queue leaves those decisions out meanwhile.
    Details: `docs/features/work-queue.md`, "Match decisions: the third queue".

40. **Author duplicate checks. Shane runs with `!`, then sets a variable.** Safe now, after the deploy. An AI reads
    each author's whole book list and raises the books that look like one work as pairs on the duplicates queue
    (step 13). It also raises author records that look like one person. It merges nothing. Details:
    `docs/features/import-finder.md`, "Author duplicate checks".
    1. `bin/rails "books:author_duplicates:check[100]"` checks the 100 best authors that are due (about 20 to 30
       seconds of AI time each, four at once). Check Virginia Woolf by slug (`check[virginia-woolf]`) only if she was not among the 100.
    2. Read the pairs raised, in Admin, Duplicates. If more than a quarter look wrong, stop and fix the prompt
       before going on.
    3. Set `BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED=1` and restart. The scheduler then queues the due authors, best
       ranked first, every five minutes, and runs through every author, which should take one to two days. There is no limit on how many pairs wait in
       the queue.
    4. `bin/rails books:author_duplicates:status` prints authors checked, authors due, and the pairs raised by state.
       Run it for the total. A line `checks failing in the last hour: N (paused: 20 or more)` means the checks stopped
       themselves because so many failed: look at the newest failed AI chats, usually the key, the quota or the model.
       They start again by themselves once fewer fail.
    5. To turn it off, unset `BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED` and restart. Checks already queued (up to about 400) still run.
    6. Step 13's Copy prompt, whenever wanted: during the sweep or after.

41. **Web server for launch. Shane runs it, before cutover day.** The books traffic (a steady 15 to 22 requests a
    second reach the old site's server) moves onto this app's web server, which has never carried real load.
    Why and the numbers: `docs/superpowers/specs/2026-12-18-launch-capacity-design.md`.
    1. **Resize the web server to `g6-dedicated-8`** (8 dedicated CPUs, 16 GB) at a quiet hour, not on launch day.
       Music and games are down for a few minutes while Linode moves the disk; the IP is kept. Use the Linode
       control panel (Resize). The launch-capacity PR already sets `deployment/terraform/variables.tf` to
       `g6-dedicated-8`, so after it merges Terraform agrees with the server. Do not resize with Terraform: its
       local state predates the November cloud-init change, so a plan would show more than the type, and a
       `-/+` (replace) on the instance would rebuild the server with a new IP. If Terraform is used anyway, read
       the plan and stop unless it shows only `~ type` updated in place.
    2. **Then, and only then, merge the launch-capacity PR** (`WEB_CONCURRENCY` 1 to 5, the worker fenced to 2 CPUs
       and 6 GB in `docker-compose.prod.yml`). Merging before the resize would put five Puma processes and the
       worker on the 8 GB box and run it out of memory.
    3. **Check after the deploy.** `docker stats --no-stream` shows the worker's memory limit as 6 GiB, and Puma's
       boot lines in `docker logs the-greatest-web` include `Workers: 5` (the image has no `ps`). Web database
       connections are about 25 to 30 (5 processes of 5 threads, plus a few), well inside Postgres's 200.
    4. **Run one-off `bin/rails` tasks in the web container from now on** (`docker exec -it the-greatest-web
       bin/rails ...`), not the worker. A process started with `docker exec` in the worker shares its 2-CPU and
       6 GB fence with Sidekiq, so a big task such as the `FINAL=1` sync would be slow, and if the fence fills up
       the kernel kills the largest process: the task, or Sidekiq and every job it is running. The web
       container has no fence and several GB to spare.
42. **Year rankings and year lists. Shane runs with `!`, right after the year-list-routing PR deploys.**
    Why and how: `docs/features/year-rankings.md`. Run each in the web container, in order:
    1. `bin/rails dynamic_lists:create_years`: sets `year` on rankings 5, 6 and 7 (2024, 2023, 2025), then
       creates the missing years from 1970 to this year, each copied from 2025. Expect 54 created; a second
       run creates 0. The daily job runs the same year backfill first, so it is safe if it fires before you.
    2. `bin/rails lists:backfill_covered_year`: sets `covered_year` on the lists already on a year ranking and
       clears their wrongly set `yearly_award` (no weight changes: year rankings ignore it). Read the SKIP and
       FAILED lines: an award-like name, a list on two year rankings, or one also on another ranking needs a
       person. On dev it set 133 and skipped 0.
    3. `bin/rails "lists:year_candidates[tmp/year-list-candidates.csv]"`, then copy the file out of the
       container. It lists single-year lists still on the main ranking or on none (198 on dev, many false
       positives such as "Pre-2000"). Setting `covered_year` on one (admin form or `update_admin_list`) moves it.
    4. Regenerate the years: `bin/rails "dynamic_lists:regenerate[Books::RankingConfiguration]"` runs every
       year in order (empty years generate nothing) and then queues one refresh of the main ranking. For a
       single year, use that ranking's **Generate Dynamic Lists** action instead.

42. **Imports may match a translation (deploy note). OFF for good since 2026-12-22**: 32 of its 55 production
    matches were wrong, so the step is off by default and stays off (`deployment/ENV.md`,
    `BOOKS_IMPORT_AUTHOR_LIST_CHECK`). The rest of this note describes the step as it ran. Before a
    book is created, the finder asks an AI whether the incoming book is one of the books we hold by its author, so an
    import can now match a book to an existing translation. A wrong match is recorded as a high match, so it is not in
    Match Decisions under "Needs review". To see them, run `bin/rails "books:author_duplicates:import_matches[7]"`
    (the number is days; the default is 7). It prints each match with the incoming book and the book it landed on. It shows
    the newest 200 and says so when there are more, with the command that shows them all.
    `bin/rails books:author_duplicates:status` ends with the count: `imports matched to a book we hold: N in the last 7
    days, M in all`. The step runs only when `BOOKS_IMPORT_AUTHOR_LIST_CHECK` is `1` or `true`; unset means off. A failed AI call creates nothing: a member's Goodreads import retries the book after
    10 minutes, 2 hours and 22 hours, then sets it aside as "could not be matched". After a long AI outage, the books
    of a finished import that were set aside that way come back only by uploading the file again. Details:
    `docs/features/import-finder.md`, "The four stages".

43. **Fixed typical list length. Shane runs it, after the deploy.** Why: "Typical list length" in
    `docs/features/rankings.md`. The deploy changes no scores; these steps do.
    1. In the admin, set **Typical List Length** to 35 on the main books ranking and save.
    2. In a production console in the web container, set it on every year ranking:
       `Books::RankingConfiguration.year_rankings.each { |c| c.update!(typical_list_length: 35) }.size`.
       Expect 57 (58 once 2027 exists).
    3. `bin/rails "dynamic_lists:regenerate[Books::RankingConfiguration]"`. It recalculates every year in
       order, then queues one refresh of the main ranking.
    4. Check the top three: *Ulysses*, *The Great Gatsby*, *In Search of Lost Time*, unless lists added since
       2026-12-27 moved them. In 2022, *Trust* passes *The Candy House*. To undo, clear the
       number on the main ranking in the admin, run step 2 with `nil` in place of `35`, and repeat step 3.
       Use the console for the years: some store a minimum list weight of -50, which the admin form refuses.

## 5. Cutover, hostname switch, after launch

### 5.1 Cutover day

Run the `bin/rails` tasks below in the web container (`docker exec -it the-greatest-web bin/rails ...`), not the
worker: the worker is fenced to 2 CPUs and 6 GB (section 4, step 41).

1. Take legacy offline.
2. `FINAL=1 bin/rails data_migration:sync_report`, then `FINAL=1 bin/rails data_migration:sync`, then
   `FINAL=1 bin/rails data_migration:sync_report`. `FINAL=1` drops the 24-hour delay, so the last day's
   books come over too.
3. Section 3, steps 4-13, while the legacy database can still be read: step 6 is the last chance to load a
   legacy Goodreads import, and step 13 (the legacy Bookshop.org import) runs for the last time.
4. **Finish the failed and stuck legacy Goodreads imports.** Only now: they write into legacy users'
   lists, which a sync would rewrite. `DRY_RUN=1 bin/rails books:goodreads_replay:finish_legacy` lists
   what it would do. Then `bin/rails "books:goodreads_replay:finish_legacy[1]"`, one import at a time:
   wait until it is no longer in progress before the next, because running imports are skipped, not
   counted, and four at once overloaded Open Library on 2026-10-06. Each also uses Goodreads fetches.
   Approve or reject each under Books, Goodreads Imports. Details: `docs/features/goodreads-import.md`,
   "Finishing legacy imports". Legacy imports #837 and #845 are not in its scope (legacy calls them
   complete) and need nothing: see section 6.
5. **V1 Firebase accounts, once.** Follow "Running it" in `docs/features/v1-user-migration.md`: export,
   import, `firebase:backfill_v1_uids`, then shred the file. Import before backfill. The sync keeps the
   `auth_uid` it writes, so the order against the final sync does not matter. All four domains share one Firebase
   project, so imported accounts can sign in to music and games at once.
6. **The empty import-made books (decide).** About 1,700 books the old importer made had no reader
   items and no reviews on 2026-11-26. Measure again, then decide whether to delete them. No design yet.
7. **If web and worker move to separate servers**, add the worker server's IPv4 to
   `OPENSEARCH_ALLOWED_IPS` (`sops secrets/.env.opensearch`), merge, and run the "Deploy OpenSearch"
   workflow before the worker uses search (`docs/features/opensearch-server.md`, "Add or remove an app
   server").
8. **One reader on the wrong Grabiński book.** After step 3 (no sync runs after it). The 2026-11-27
   sample check answered no for `reimport:row:1493:400`: Goodreads edition 19368780, *The Dark Domain*,
   was matched on 2026-11-17 to #83959 *Niesamowite Opowieści*, a different collection, before #250214
   *The Dark Domain* existed. An applied match cannot be corrected, and a hand move before the last sync
   is undone by it (the sync holds only the moves a verdict recorded). In a console:
   - point the `Books::GoodreadsEdition` with `goodreads_book_id` 19368780 at book 250214, and move its
     `books_work_goodreads_id` 19368780 identifier from #83959 to #250214;
   - move user 69160's entries for this row from #83959 to #250214. The user has three items on #83959
     (one on `read`, two on custom lists) and may also have read the Polish collection: check their other
     rows on #83959 before moving all three.
9. **Archive the old site's ranking.** After step 3, while the legacy database can still be read. The old
   site's primary ("May 2026", legacy id 68 on 2026-12-12) is the ranking readers know, and it is still
   recalculated on legacy, so it is copied only once legacy is offline. This app's "May 2026" is a
   different row, edited for the new site since May. The archive migration copies only archived legacy
   configurations, so:
   1. On the **legacy** database, check the primary and mark it archived:
      `SELECT id, name, "primary", archived FROM ranking_configurations WHERE global AND "primary";`, then
      `UPDATE ranking_configurations SET archived = true WHERE id = 68;` (the id the check printed). Legacy is
      offline, so it losing its primary harms nothing.
   2. `bin/rails data_migration:ranking_archives`. Expect `count: 1` and `unknown: 0`: the 43 earlier
      archives are skipped. If it aborts with unknown ids, the sync is behind legacy: do not force it.
   3. In Books admin, Ranking Archives, rename the new "May 2026" archive (for example "The old site's
      final ranking") and give it a one-line description saying it is the ranking as it stood when the new
      site launched. The archive's date is legacy's `published_at`, 2026-05-16, and cannot be edited.
   4. Hide every monthly archive made before launch ("November 2026", "December 2026", and any later one).
      They are snapshots of this app's work-in-progress ranking, which readers never saw. Hide, do not
      delete: the daily job recreates a deleted current-month archive.
10. **Origin checks, once more.** After step 3 (the `FINAL=1` sync). Same three commands as section 3,
    step 14; each should find nothing. After this no sync runs, so nothing can bring a retired country
    back.

11. **Lower Sidekiq's threads. Shane runs it.** After every step above, which lean on Sidekiq, and before the
    hostname switch: `SIDEKIQ_CONCURRENCY` 25 to 10 in `secrets/.env.production`, merge, deploy. The file is SOPS
    binary, so spell out `--input-type binary --output-type binary` when decrypting and encrypting, and check that
    the decrypted file differs by that one line. The fixed one- and four-thread capsules do not change. Fewer
    threads means fewer bulk-job queries at once on the Postgres server that music, games and books share.

### 5.2 Hostname switch (thegreatestbooks.org points here)

- **Rename the books primary ranking configuration before DNS moves.** It is still called "May 2026"
  (id 8 in development), a name inherited from legacy, but it is the new site's ranking. The old site's
  ranking is the archive from section 5.1, step 9.

- **Before DNS moves: `ads.txt` answers on the new site.** Google reads `ads.txt` from the root domain,
  so it must be live the moment thegreatestbooks.org points here. Before switching DNS, check
  `https://new.thegreatestbooks.org/ads.txt` returns
  `google.com, pub-2193700692946691, DIRECT, f08c47fec0942fa0`. It does not depend on
  `BOOKS_ADS_ENABLED`. If it does not answer, fix that before the switch.
- **Issue the TLS certificate on the server before merging the hostname change.** Merging deploys. If
  nginx names a certificate that does not exist, it crash-loops, and one nginx container fronts every
  site. The deploy job still shows green. The hostname change names one new certificate,
  `thegreatestbooks.org` with `www.thegreatestbooks.org`; the server's copy of
  `deployment/scripts/generate-certs.sh` does not know it until that change deploys, so issue it by
  hand first (`docs/launch-checklist.md`, section B).
- **`BOOKS_DOMAIN` is the apex alone.** `config.hosts` and the MCP transport's allowed hosts come
  from it, and it is the OAuth issuer, the base of every metadata URL and the sitemap host. nginx
  sends `www.` and `new.` to the same path on the apex, so Rails never sees either. A comma-separated
  list still works (the first entry is the canonical host, and cache purges cover every host), but
  nothing needs one.
- **Stripe, in this order** (`docs/guides/stripe-account-setup.md`, sections 7 and 11):
  1. Re-check the legacy guard just before launch.
  2. Delete legacy's webhook endpoint by hand in the Stripe Dashboard. Never run
     `rake stripe:delete_webhooks` once the hostname points here: it would delete this app's endpoint.
  3. Retire legacy's `/support`.
  4. `bin/rails billing:backfill_email_stamps`.
  5. Set `MEMBERSHIP_EMAIL_SCOPE=all`.

  Reversing 4 and 5, or skipping 4, sends every legacy member a welcome email at the next 05:00 UTC sweep.
  After the deploy, check Admin, Webhook Events for `ignored` rows.
- **Search indexing: `BOOKS_PUBLIC_INDEXING=true` ships in the hostname change itself**, before DNS
  moves, so the apex never serves a `noindex` page to a crawler. Nobody reaches the app between that
  deploy and the DNS change: `new.` redirects to the apex, which is still the old site. After the DNS
  change, purge the books cache and check a ranked book page reads `index, follow`.
- **Sitemap**, once indexing is on: `https://thegreatestbooks.org/sitemap.xml` returns 200 and
  `/robots.txt` ends with its `Sitemap:` line; purge both from the edge cache or wait 24 hours. Then
  submit `/sitemap.xml` in Google Search Console (`docs/features/sitemaps.md`).
- **Google Analytics: check Realtime.** Once thegreatestbooks.org serves this app, open GA → Reports →
  Realtime, click through several books pages, and confirm each page change shows exactly one
  `page_view`. Only the first page counted means §4 step 35 is undone. Two per page means someone
  added page-view code on top of Enhanced measurement (see `layouts/books/_google_analytics.html.erb`).
- **Ads: check them on the apex.** `BOOKS_ADS_ENABLED=1` has been set in production since 2026-12-11 (PR #604),
  for testing on `new.thegreatestbooks.org` before launch, so nothing needs turning on. If it was turned off
  after testing, set it to `1` again (`sops secrets/.env.production`) and merge. Either way, purge the books
  cache once the apex serves this app. Check `https://thegreatestbooks.org/ads.txt` returns the `google.com` line. Open a ranked
  page signed out and check the anchor shows. Open it as a member and check no request goes to
  `googlesyndication.com`. In a real browser, verify the spec's open questions:
  - the vignette fires on the forced real-load click (wait 3+ minutes, then click) and lands on the right
    URL;
  - the anchor returns on each real load;
  - click a link before 3 minutes have passed and note whether the vignette's own click interception
    still causes a real load (harmless, but it changes the effective cadence: record what you see);
  - open a ranked page, click a book, press Back, and confirm only one anchor ad shows (no duplicate
    anchor restored from Turbo's cache).

  Turn off with the same variable, a deploy and a cache purge (`docs/features/books-ads.md`).
- **MCP connectors.** Tell members who connected before the switch to remove the connector and add
  `https://thegreatestbooks.org/api/mcp`: claude.ai drops `Authorization` across redirects, so a
  connector on the old hostname cannot get in.
- **Publish the launch news post.** News post 32, "The new Greatest Books is here"
  (`/admin/news_posts/the-new-greatest-books-is-here/edit`). On 2026-12-20 it already carried a
  `published_at` of 2026-12-10, so it is live on the books host, not a draft. Its claims, sources and how to re-measure
  each figure are in the private marketing repo's launch fact sheet. Run this only after
  thegreatestbooks.org serves this app, in this order:
  1. After the final sync (§5.1 step 2) and the next 05:00 UTC sweep (or `billing:reconcile_all`),
     run `bin/rails billing:verify_migration`: no active unattached memberships for old-site
     subscribers. The post says members carry over.
  2. Confirm §5.1 step 5 (V1 Firebase accounts) has run. The post says readers sign in with their
     email as before.
  3. Re-run each figure's source in the fact sheet. Totals that can fall (books checked, users'
     favorites voters) must still clear the floor the post states; fix the post with
     `update_news_post` if not.
  4. Every item the fact sheet marks "at launch" is live; cut any that is not from the post.
  5. Add anything shipped since the fact sheet's last "Rechecked" date that readers would see.
  6. Open every link in the post on thegreatestbooks.org.
  7. Upload the share image at the admin edit page, then publish.
  8. Then add the front-page callout that links to the post.

### 5.3 After launch

- **First week on the bigger web server** (section 4, step 41). Daily: `docker stats --no-stream` (web CPU and
  memory, the worker's memory against its 6 GB limit; reaching it restarts the worker and loses its in-flight
  jobs, so raise it rather than let it bite), `uptime` load against 8 CPUs, and the books apex's origin response
  times in Cloudflare analytics. **Size down** after two quiet weeks with CPU well below half: `g6-dedicated-4`
  and `WEB_CONCURRENCY` 3 in the same change. Do it as a Terraform rebuild on `linode/ubuntu26.04` rather than a
  resize (the web server is the last one on 24.04): one planned change on a quiet week. A rebuild brings a new
  IP, so certificates, DNS and the Postgres and OpenSearch allowlists move with it
  (`deployment/SERVER-UPGRADE-GUIDE.md`).
- **Never run the Firebase bulk import again.** An import replaces the whole account, so it would reset
  changed passwords and verified emails. The export and `firebase:backfill_v1_uids` stay safe.
- **Remove the `LEGACY_R2_*` credentials** from production secrets once the final sync and the last
  replay load are done: both read legacy's R2 (the sync for new books' covers).
- **Remove the old site's server from the search allowlist** when it shuts down: take its IP out of
  `OPENSEARCH_ALLOWED_IPS` and run the "Deploy OpenSearch" workflow. Removing an IP does not cut
  connections it already has open (see the runbook).
- **Optional: the Wikidata re-check.** Set `config.x.wikidata.recheck_after_refresh = true`
  (`config/initializers/wikidata.rb`) and deploy. The 06:00 UTC cron then re-checks books and authors
  created in the last 90 days that found no QID, after each new dump. `bin/rails wikidata:recheck` is a
  dry run; `APPLY=1` queues the work. It skips any book whose evidence lists a failed source.
- **Ads review.** After about two weeks, compare AdSense against the spec's baseline table and tune
  `BOOKS_ADS_REAL_LOAD_AFTER_SECONDS`. Retire the legacy `in-content-ad-1` and `multiplex-sidebar` units.
- **The Open Library key and duplicate-key backfill** (list wizard). Not specced yet.

## 6. Done

Finished one-off steps, with what someone needs to run them again. Newest areas last.

- **Full migration and switch-over** (the old sections 1 and 2). The weekly `data_migration:all`, the
  cover images (`data_migration:book_images`), the search reindex and `sync_init` (watermarks created
  2026-10-10 04:44 UTC, with `BOOK_IDENTIFIERS_FROM`). `data_migration:all`, `data_migration:book_images`
  and every other task the sync replaced now refuse with "use data_migration:sync"; the sync brings new
  books' covers itself. Details: `docs/features/books-legacy-sync.md`.
- **Firebase authorized domains.** Every host the app serves is authorized (Shane, 2026-09-05). All
  domains share one Firebase project.
- **Recommendations model** (old section 3, steps 1-4). R2 bucket and secrets, the `recommender-train`
  healthcheck, the home-server timer, the first model. Active on 2026-12-09: model 55. A
  second export on the same day reuses the day's file name, so a run by hand only helps before 04:00
  UTC. Details: `docs/features/recommendations.md`, "Collaborative signal".
- **Stored-name normalization** (`books:normalize_names:report`, then `books:normalize_names:apply`). The
  report finds 0 to change on 2026-11-26.
- **Identifier provenance** (`identifiers:mark_legacy`). 0 books identifiers without a source; a second
  run prints 0.
- **Verification pass.** `books:verify[all]` over the ranked pre-import books,
  `books:verify[all,post_import,trusted]`, the unsure second chance (2026-10-26: unsure 4,011 to 2,482),
  and keep-the-bigger-work (2026-10-27, 278 books). 21,241 rows by 2026-10-29 (21,240 on 2026-12-09, after a 2026-11-29 run; section 4, step 8). To undo a route
  or one book (`books:verify_revert_route`, `books:verify_revert`): `docs/features/book-verification.md`.
- **The old duplicate sweep.** It covered only the top 100 books and is replaced by the author duplicate checks
  (section 4, step 40). The queue's counts are in the status table (section 2); it keeps filling from other
  sources (section 4, step 13).
- **Goodreads replay** (the old section 5, step 5). Loaded, resolved and applied in October. The
  rebuild and the re-import replaced it: its 2,691 relink and 2,091 strip proposals were retired
  unapplied, and its proposal steps (`fix_slugs`, `resolve`, `duplicates`, `junk`) are not run again.
  `apply` and `repair_ratings` stay weekly (section 3, step 5); `load` runs only if a new legacy import appears (section 3, step 6). Details: `docs/features/goodreads-import.md`.
- **Category cleanup** (runbook in `docs/features/books-categories.md`). 64,296 decisions applied. The
  sync's `category_cleanup` step keeps new legacy categories in line; re-run `propose` now and then for
  what that step leaves undecided.
- **Open Library `/resolve` under load** (#358). One `/resolve` at a time; the rest get an instant 503
  busy (section 4, "Shared bottlenecks").
- **WorldCat service and genre cleanup** (old section 9, steps 1-7, 9, 10 and 12-14). Artifact built; Cloudflare,
  healthchecks and secrets (2026-10-14); VM 130 with the artifact; `WORLDCAT_SERVICE_URL` in production
  (0 of 5,984 match decisions in the week to 2026-11-26 list `worldcat` as failed); the old site stops
  creating genres (`the-greatest-books` PR #10, 2026-10-18); genre map reviewed; `categories:genres:apply`
  (3 audiences; Noir and Hardboiled under Crime Fiction); `worldcat:apply_aliases` (would add 0 now; it
  reports "Police Procedural" as a mapped genre that does not exist). What remains: section 4, step 9.
- **Alternate titles cleanup** (old section 10, steps 1-5). Backfill, `review[ranked]`, `review[all]`,
  `undo_findings[apply]` (2,033 findings undone, 2026-10-24 and 25). `redo_finding[<id>]` reverses one
  finding; `undone_findings[<book id>]` lists a book's. Repeating steps: section 3, step 8. Details:
  `docs/features/books-alternate-titles.md`.
- **Goodreads rebuild** (old section 11, steps 1-5). Cohorts, retired replay proposals, survey and its
  pass-2 evidence, `decide_fixes`, `retire_lump_verdicts`, review, `retire_unneeded_fixes`, apply. 39,148
  of 39,152 approved fixes and 194 of 207 approved book merges applied, the last on 2026-11-01. The
  10-minute job enriches the fixed books by itself. Before any later `decide_fixes`, run
  `books:goodreads_rebuild:survey[all,redo]`. What remains: section 4, step 18. Details:
  `docs/features/goodreads-rebuild.md`.
- **Goodreads re-import, first pass** (old section 12, steps 1-11). Gate on, survey, archive, match (with
  the one-off `recheck_creates`), review, apply, decide twice, snapshot (`counts.json`, 2026-11-20 04:28
  UTC), apply, author check, apply, report (`report-20261121T053123Z.md`). Numbers in section 2. What
  remains: section 4, steps 5-7.
- **Two duplicates the re-import created, merged 2026-11-26** through the admin MCP: *Cosmicomics* 251937
  into 250177, *Why We Eat (Too Much)* 253586 into 253135 (redirects recorded 01:53 UTC).
- **MCP sign-in** (old section 13, steps 1, 2 and 4). The edge rule for `/.well-known/oauth-*` is live,
  `BOOKS_DOMAIN` admits `new.thegreatestbooks.org`, and admin sign-in works: 9 OAuth connections since
  2026-11-09, 5 of them to `/api/mcp/admin`. Admin approvals need renewing every 30 days. Shane
  confirmed sign-in works on 2026-12-06 (section 4, step 15). What remains: section 5.2. Details: `docs/features/mcp-server.md`, "Signing in with OAuth".
- **Origins and categories setup** (old section 14, steps 1-4). Author Wikidata enrichment; the genre and
  audience definitions (`books:categories:write_definitions`, a dry run would write 0);
  `BOOKS_CATEGORIES_JUDGE_ENABLED=1`; `AI_RESEARCH_VIA=queue` (set it to `api` to spend through the API
  again). What remains: section 4, step 10.
- **Local Wikidata** (old section 15, steps 1-4 and 6-11; the optional healthchecks of step 5 are not recorded). VM 150, tunnel, PR #473 and PR #474, and the
  ranked-author enrichment `books:authors:enrich[13333]` (2026-11-10 to 11-12, 13,574 completed runs; check
  one with `books:authors:enrich_report[<the time it printed>]`). 0 of 5,984 match decisions in the week
  to 2026-11-26 list `wikidata` as failed. What remains: section 4, step 10.4, and section 5.3. Details:
  `docs/features/wikidata-data-service.md`.
- **Ranking archives** (old section 16). `data_migration:ranking_archives` copied 43 legacy archives; the
  monthly job made one more. Re-running it at cutover only creates archives that do not exist. If it
  aborts with unknown ids, either the sync is behind legacy or a book was removed without callbacks: do
  not force it. Details: `docs/features/ranking-archives.md`.
- **Cover dimensions** (old section 17, step 1). `images:analyze_missing_dimensions` (production only; in
  development every download fails). 0 book covers lack a width. The Discord check passed (Shane, 2026-12-06).
- **Publisher intake, Hachette** (old section 18, steps 1-4). The fetcher's `/fetch_file`, Hachette
  enabled, its first run (2026-11-24: 5.5 hours, 2,669 listings, 1,397 titles) and the reparse (every
  read listing at parser version 3). What remains: section 4, step 11.
- **List audit setup** (old section 19, steps 1-3 and 6-9). `penalties:consolidate` (penalty 21 gone, 44
  and 46 renamed), the renames of penalties 5 and 11, every guidance reload (every row matched
  `config/penalties/guidance.yml` after the 2026-12-09 reload), `penalties:detach_dynamic` (none attached). After a later guidance
  edit: `bin/rails penalties:load_guidance OVERWRITE=1`; it exits 1 when a penalty's name differs from
  the file. What remains: section 4, step 12.
- **User-added books** (old section 20, steps 1 and 4). Both new queues (`goodreads_fetch_priority`,
  `serial_priority`) are served; admin tokens with `books:admin:merge` exist. What remains: section 4,
  step 14.
- **Title notes repair** (old section 21). `books:titles:repair_notes`, 2026-11-26. It repeats weekly
  for the books the sync adds (section 3, step 7). About 2,000 titles keep brackets that need judgment
  (publisher series, junk): an agent with the admin MCP, not a rule.
- **Stale `FIREBASE_PROJECT_ID`.** Not set in the production worker's environment on 2026-11-26.
- **Goodreads upload pause and the sync's re-import hold** (section 4, steps 1-3), 2026-11-26. The old
  site's upload refuses with a "new site launching soon" message (`the-greatest-books` PR #16, deployed
  with #17, which removed the dead database-host deploy step); imports already running finished. The sync
  leaves alone every reader/book pair the re-import changed (#552, spec
  `docs/superpowers/specs/2026-11-26-books-sync-keeps-reimport-design.md`). The first sync with it ran
  the same day: 580 books, 218 authors, list items +10,488/-558 with 14,242 legacy / 28,277 here held,
  reviews +2,316/-47 with 6,637 held. `sync_report` prints "held for the Goodreads re-import" on its
  `user_list_items` and `reviews` lines when the hold is deployed. Weekly since: section 3.
- **Goodreads re-import, second pass** (section 3.2 and section 4, step 4), 2026-11-27. `goodreads_replay:load`
  brought the 11 legacy imports made 2026-11-13 to 11-26 (#836 to #846); the 9 with rows went through
  `link_legacy_books` (#553, added for this pass), survey, archive, match, review, apply, decide twice,
  snapshot, apply, author check, report and sample: 3,888 rows applied. The sample check answered no 3
  times: 2 needed book-data fixes, and 1 reader is fixed at cutover (section 5.1, step 8). On 2026-11-28,
  7 moves the first pass had lost (another of the reader's rows moved onto the from-book first) were
  repaired by a one-off script, recorded on each move verdict as `repair_2026_11_28`; `decide` was fixed
  so a later pass does not repeat it (#559).
- **Legacy Goodreads imports #837 and #845: closed, nothing to bring over** (checked 2026-12-05). Legacy
  marked both complete; `goodreads_replay:load` marked both failed at the header check, with 0 rows, so
  the re-import never saw them and `finish_legacy` never will (it takes only imports legacy left
  unfinished). #837 (user 70133) is an 85-row hand-made CSV with no Goodreads `Book Id` column; legacy
  added 1 item from it, and the reader's 277 list items are the same on both sides. #845 (user 71222) is
  a StoryGraph export of 1,887 books; legacy imported 1 of them, which is here too. We do not import
  StoryGraph files (`docs/todo.md`); the reader can upload a Goodreads export after launch. The `waiting`
  column on `sync_report`'s `user_list_items` line is unrelated: list items on books still inside the
  sync's 24-hour delay.
- **MCP sign-in acceptance and the Discord cover check** (section 4, steps 15 and 16). Both confirmed by
  Shane on 2026-12-06. To repeat the sign-in check: following only `/developers`, connect claude.ai,
  Claude Code and Codex to `https://<books host>/api/mcp`, ask each one question, Revoke each on
  `/developers/tokens` and confirm each asks to sign in again. For Discord: paste a ranked book link and a
  ranked game link not shared before; both should show a small cover (check `og:image` with
  `curl -s <url> | grep og:image` first; pages are edge-cached up to a day).
- **Affiliate buy links** (section 4, steps 25 and 27, and step 28's switch). The legacy Bookshop.org import
  (`books:buy_links:import_legacy_bookshop[dry_run]`, then `[apply]`, which queues
  `Books::LegacyBookshopImportJob`; counts in the worker log, "Legacy Bookshop.org import applied"):
  75,240 links carry a legacy code. `BOOKS_BOOKSHOP_CHECKS_ENABLED=1` (one book at a time through the page fetcher, every
  book again after 90 days; unset stops it). `BOOKS_AMAZON_REFRESH_ENABLED=1` with
  `BOOKS_AMAZON_FIRST_PASS_CUTOFF=2026-11-28T21:00:00Z`, the deploy time: every book enriched before it
  became due, ranked books first, at about 10 a minute (a malformed cutoff is logged and ignored). All
  safe to re-run. What remains: section 4, step 26 (not recorded), step 28's page check, and the weekly import (section 3, step 13).
  Details: `docs/features/affiliate-buy-links.md`.
- **Match decision queue cleanup** (section 4, step 29), 2026-12-05. `bin/rails books:authors:clear_decision_queue`
  is a dry run; `APPLY=1` unflags old no-match and superseded Wikidata/VIAF decisions and re-runs the
  authors whose latest decision is a still-pending AI fallback (Wikidata re-runs on the Wikimedia pace).
  Safe to repeat. `bin/rails workflows:stuck` does not list author runs waiting on an OpenAI rate limit;
  watch the count of waiting author steps instead.
- **Match decisions agent queue, first run** (section 4, step 39), 2026-12-16. 50 decisions: 39 links
  confirmed, 10 rejected, 1 handed to a person. 29 author records split and 36 book credits moved, all 36
  checked against production. The 16 failed VIAF lookups need no new clean-up run: the 2026-12-05 clean-up
  queued them and they wait in the VIAF line until about 2027-03-22. Further runs: Copy prompt on
  `/admin/match_decisions`. Details: `docs/features/work-queue.md`.
- **List audit rule changes** (section 4, step 12, old sub-steps 1-7). Penalty 50 (value 5 and its public
  description on the books primary configuration; 11 of its 12 lists re-audited 2026-12-01), the crowd
  voter-penalty waiver (12 and 18 free above 1,000 voters), the single-voter location waiver (8 free at
  one voter), award lists counting one year's panel (13 and 18), penalty 10 for anyone who is not a book
  person (half or more of the panel; 44 from a third to half; 14 for a list no person chose), and the
  voter-count full-credit setting (Voters For Full Credit 100, exponent 1.5). The guidance reload of
  2026-12-09 brought every rule into production. Designs: `docs/superpowers/specs/2026-12-01-crowd-voter-penalty-waiver-design.md`,
  `2026-12-03-single-voter-location-penalty-waiver-design.md`, `2026-12-03-list-audit-award-panel-voter-count-design.md`,
  `2026-12-04-penalty-10-book-people-design.md`, `2026-12-05-voter-count-full-credit-setting-design.md`.
  What remains: section 4, step 12.2 and 12.3.
- **Book origins** (PR #629, run 2026-12-14). Every book has one origin: a country, Unknown or Multiple.
  `books:countries:cleanup` merged and deleted 49 country rows (English into British, Northern Irish into
  Irish, the junk rows) and rewrote the saved searches that named them; `books:origin:drop_placeholders`
  removed Unknown/Multiple from 213 books that also had a real country; Codex re-judged 425 books through
  `set_book_origin` (log: `book-origin-cleanup-2026-12-14.csv` in Shane's checkout);
  `books:countries:labels` tagged all of Europe western. Weights and rankings were recalculated after.
  `/non-western` keeps a book only if its origin is a real, non-western country. What remains: section 3,
  step 14 (weekly), section 4, step 37, and section 5.1, step 10. Details: `docs/features/books-origin.md`.
