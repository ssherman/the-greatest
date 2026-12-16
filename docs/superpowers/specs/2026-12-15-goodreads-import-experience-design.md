# Goodreads import: the reader's experience

Status: approved by Shane 2026-12-15. The joke-file rule was tightened while planning (see "A joke file").

Items marked **(call)** were decided by Claude while writing this and have not been discussed with Shane.

## Why

Shane's girlfriend tested the import before the books launch and was confused. She uploaded a file, saw a blue box and
five zeros, and nothing changed until the page was reloaded by hand. The finished page was a 484-row table with a
"Wrong book?" link on every row. Importing from Goodreads is one of the most used features, so this has to be right
before launch.

Shane's goals, in his words:

- "someone should be able to upload their goodreads import with 100% confidence it will succeed"
- "It's fine if it takes a long time", as long as that is clear up front, with a progress bar and books shown as they go
- a summary with the lists created, how many ratings and reviews, how many books, and the books themselves in the normal grid
- "we want to avoid adding junk to the db", and not to "screw up" the most complicated code in the system

## What is wrong today (checked 2026-12-15)

1. **The page never updates after an upload.** It relies on a `Refresh` response header. Browsers obey that only on a full
   page load. Turbo loads the page with `fetch` after the form submit, so the header does nothing.
2. **Nothing is saved until the slowest book is settled.** `RunImport` calls `WriteLibrary` once, after every edition is
   resolved and every Goodreads page is in. In the test, 452 matched books waited for 32 lookups.
3. **Books can be lost quietly.** A failed AI match leaves the row `failed` and the import says "Complete".
4. **Books are created unconfirmed when Goodreads cannot be asked**: blocked, the day's cap spent, or an unreadable page.
   The fix on branch `worktree-goodreads-approve-confirmed-only` stops those being published automatically. This design
   stops them being created.

### Sizes and speed

- 782 imports with rows: the median is 267 books, 111 are over 1,000, 9 are over 5,000, the largest is 32,373.
- Already matched editions (about 191,000 of them) resolve almost instantly. New ones took about 11 seconds each in the
  test (46 editions), one at a time. 1,000 new editions is about 3 hours.
- Goodreads lookups start at least 15 seconds apart, at most 2,900 a day for everyone (1,400 until 2026-12-15), and only for books we do not have.
- 2,419 of 511,593 old rows could not be read at all (blank, or columns scrambled). 2,120 of those are in four files.

## Non-goals

- Changing how a book is matched: the finder, its AI step, `Agreement`, `CreateBook`'s locking.
- The legacy replay, rebuild and re-import. They share some services, and their behaviour must not change.
- Making imports faster.
- Catalogue titles in the wrong language ("Reino De Cinzas" for "Kingdom of Ash"). Real, and separate.
- Music and games.

## Anti-goals

- A made-up book reaching the catalogue. A friend once uploaded an AI-generated export with invented titles and
  authors and valid ISBNs, and cleaning up after it was painful.
- Asking the reader to check, confirm or correct anything.
- A library that ends up different because it was saved in pieces.

## Approaches

| | What | Trade-off |
|---|---|---|
| **1. Save in small batches** (recommended; Shane asked for this write-up on that basis) | Settled books go to the lists every few seconds; the page polls | Real progress, and a restart loses little. The saving step has to give the same result in pieces. |
| 2. Save twice | Once for what matches, once at the end | Smaller change. A new reader can watch an empty page for hours. |
| 3. Batches, pushed live | As 1, over a live connection | Instant instead of a few seconds late. The site has no such system today. |

## The pages

Clickable mockup, built with the real stylesheet:
`.superpowers/brainstorm/1456585-1797379666/content/goodreads-import-flow-v2.html` in the main checkout (not in git).
Shane: "that looks nice". All three use `PageComponent`, `PageHeaderComponent` and `PanelComponent`.

### 1. Upload (`/my/goodreads-import`, narrow)

```
Import from Goodreads
Bring your books, shelves, ratings and reviews with you.

[ 1. Download your Goodreads library                                  ]
[   Open the Goodreads export page, click Export Library, and save    ]
[   the file when the link appears.   (Open the Goodreads export page)]

[ 2. Upload the file here      [Choose file]                          ]
[   This can take a while, from a few minutes to a few days for a     ]
[   very big library. You don't have to wait: close the page          ]
[   whenever you like and we'll keep going.                           ]
[   [x] Email me at you@example.com when it's done                    ]
[   (Import my books)                                                 ]
```

- The export button opens `https://www.goodreads.com/review/import` in a new tab. Check that address by hand.
- While an import runs, panel 2 is replaced by its progress and a link to it.
- Earlier imports are listed below: date, number of books, and "Importing", "Finished" or "Stopped". No other counts.
- A refused file keeps today's plain messages, next to the file field.

### 2. Importing (`/my/goodreads-import/:id`, wide)

```
Importing your Goodreads library
[ 156 of 484 books                                                32% ]
[ ███████████░░░░░░░░░░░░░░░░░░░░░░░                                  ]
[ This can take a while. You can close this page and we'll keep       ]
[ going. Books go onto your lists as we find them.                    ]
[ [x] Email me at you@example.com when it's done                      ]

Just added
[cover] [cover] [cover] [cover] [cover] [cover]   (the 12 newest)
```

- The total is known from the upload, so the bar has its scale from the first second.
- The bar counts rows with a final answer, so it always reaches 100%.
- When only Goodreads lookups are left, the text says so: "444 books are on your lists. 40 are still being checked with
  Goodreads, which can take a day or more when it's busy."
- The bar is the site's navy on cream. No blue box.
- The page asks for news every 5 seconds while the tab is visible. It stops if the reader is signed out or the import
  is gone, and keeps trying after any other error. `ranking_configuration_status_controller.js` is the pattern.
- The email box sits outside the part that refreshes and saves when clicked.
- Screen readers hear the progress at most about once a minute, not at every refresh. **(call)**
- When the import finishes, the page becomes the summary by itself.

### 3. Finished (same address)

```
Your Goodreads library is here
Imported December 15, 2026
[ 482 books     348 ratings     12 reviews     5 lists ]

Your lists
[Books I've Read, 439 books] [friend recommendations, 26 books · New list] ...

> 2 books we couldn't add                (closed; only when there are any)

Your books
[the normal book grid, 100 a page]
```

- Books are counted once, however many editions the file lists. A total of zero is left out.
- Uploading again: "479 of these were already on your lists" under the totals.
- Each list links to the list. "New list" marks one this import created.
- The grid is `Books::CardComponent` in the file's own order (most recently added first), including books that were
  already on the reader's lists. Paging uses the site's normal paging.
- "Couldn't add" lists title and author with one plain reason: "Goodreads has no matching page for this book", "We
  couldn't check this book with Goodreads" or "This row in the file was blank or damaged".
- **What the totals count:** the file's books that are in the reader's library because of this import or were there
  already, with the ratings and reviews the file gives them and the lists its shelves put them on. A second upload of the same file
  therefore shows the same totals, not zeros, plus the "already on your lists" line. This can be worked out from the
  import's own rows, so it also works for older imports. **(call)**
- A list shows how many of the file's books it holds: "439 books", with "26 new" when only some were added.
- Deleting a book or list later does not change the totals, and a deleted list is no longer shown.
- Imports finished before this change show the same page.
- A rejected import keeps its message that an admin removed the books.
- An import that stopped says: "This import stopped before it finished. We've been told and will look into it. Anything
  already added is on your lists."

Removed: the five counters, the row table, "Wrong book?", the status words, the clock time (it was in UTC).

### The email

- The box is ticked by default, and hidden when the account has no email (about 20,000 of 71,000).
- One email per import, when it finishes or finally stops. It gives the totals and a link to the summary.
- Books branding, `branded_mail`, HTML and text versions.
- Imports made by `FinishLegacyImports` never send it: nobody asked for those. The stored default is therefore off, and
  only the upload form turns it on.
- The admin email stays as it is.

## How an import runs

### Saving in batches

- As editions settle, their rows are saved to the reader's library: at most 25 editions or 10 seconds behind. **(call)**
- Editions settled later by a Goodreads lookup are saved the same way, without waiting for the others.
- Saving still holds the reader's row lock, and still does nothing for a rejected import.
- **The rule that protects the existing work: the finished library must be identical to what one single save would have
  written.** These are the cases where pieces could differ:
  - *One book, several rows, in different batches.* All of the import's settled rows for that book are considered,
    including ones already saved. So a "currently reading" row saved after a "read" row does not put the book back on
    the reading list, and the latest read date wins.
  - *The review.* Today the rated row wins, then the latest read. If a better row arrives later, the import replaces a
    review **it wrote itself**, and only if the reader has not edited it. A review the reader wrote is never touched.
  - *Order within a list.* Books arrive in matching order, not shelf order. When the import finishes, the items it added
    are put in shelf order among themselves, after what was already there. A list the reader rearranged meanwhile is
    left alone.
  - *Applied or skipped.* A row is "already on your lists" only if this import wrote nothing for its book in any batch.
- An item the reader removes while the import runs is not added back.
- Reject (`Revert`) must undo a half-finished import as completely as a finished one, and an admin can reject an import
  **at any point**, running or waiting. Today only a finished or stuck one can be rejected, which would leave a joke file
  untouchable for days. It has to be safe against a batch being saved at that moment and against lookups still in the
  line. **(call)**

### Never create a book Goodreads has not confirmed

For member imports, the outcome of a lookup becomes:

| Lookup | Today | New |
|---|---|---|
| Page agrees | Created, confirmed | Same |
| No such page, or another book | Set aside | Same; shown under "couldn't add" |
| Blocked, or the day's cap is spent | **Created from the file** | Waits, and is asked again when lookups reopen |
| No answer (503, timeout) after 3 tries | **Created from the file** | Waits, asked again the next day |
| Page came back but cannot be read | **Created from the file** | Waits, asked again the next day |

- A block or a spent cap is never counted against the book: it waits as long as it takes.
- No answer or an unreadable page on 3 different days sets the book aside, and the admin email says how many. **(call)**
- **Set aside without an answer from Goodreads is for this import only.** Editions are shared by every reader's imports,
  and a parked edition is never looked up again. So only Goodreads' own answer (no such page, or another book) parks the
  edition, as today. Lookups that never worked, matching that kept failing, and a stopped joke file mark only this
  import's rows. Another import waiting on the same edition is not affected, and the next upload tries again. **(call)**
- Books created unconfirmed before this change keep being rechecked as they are now.
- The replay and re-import call `CreateBook` directly, and keep doing so.

### A joke file cannot hold up everyone else

- An import has at most 50 lookups in the shared line at a time. The next ones are asked for as those settle, so several
  imports take turns. **(call on the number)**
- Once an import has 25 answered lookups, it stops looking books up when at least 80% of them found no matching page
  **and** there are more of those than books matched in our catalogue. The second half protects a real library whose
  only leftovers are a few dead Goodreads pages. It is checked after every answer, so putting some real books first
  does not get a joke file through. It is not applied until the import has tried to match 200 of its books, or all of
  them if it has fewer: dead pages at the front of a real file would otherwise stop it before its matches are counted. The
  books that matched are still saved, and the rest are set aside for this import. It then finishes as usual: the reader
  gets the normal summary and email. The admin email says lookups were stopped. For such an import Rerun is allowed
  after it finished: it puts the rows set aside this way back to waiting, looks them up without this rule, and runs the
  confirmed-only approval again at the end. The reader gets no second email.
  In the test file all 32 lookups were confirmed, so a real library is nowhere near this. **(call on the numbers)**

### Nothing fails quietly

- An edition whose matching failed (an AI call that errored, a service down) is tried again by itself, 3 more times over
  about a day. Only then is it set aside, under "couldn't add" as a book we couldn't check, and the admin
  email counts it. **(call)**
- An import that stops on an unexpected error is started again by itself up to 3 times, with a growing wait, before it
  counts as failed. Until then the reader just sees it in progress. **(call)**
- Deploys and crashes keep the recovery that PR #620 added.

### Long imports share the workers

A run can now last days, and today it holds a background worker the whole time. A run works for about 5 minutes, then
puts itself back in the queue, using the same hand-back a deploy already uses. Short imports then do not wait behind a
32,000-book one. **(call)**

### Things that must change with it

- "Stuck" on the admin page means started over 2 hours ago. That would flag healthy imports, so it becomes "no
  progress for 2 hours, and not waiting for Goodreads". Reject no longer depends on it; Rerun of an unfinished import
  still does.
- The recovery sweep requests pages for editions waiting longer than a day's line. It must tell "waiting, not asked yet"
  from "asked, and the answer was lost".
- An upload is refused while another import runs. That stays, even for days, and the page shows that import.
- Approval stays at the end of the import and covers confirmed books only.

## Testing

- **Same library in pieces:** one fixture file with duplicate editions, read and reading rows for one book, rated and
  unrated reviews, custom shelves and shelf positions, saved in batches of 1, of 3, and all at once. Lists, order,
  dates and reviews must be identical, and must match what the code before this change wrote.
- **The joke file:** invented books with valid ISBNs, run with lookups working, blocked, over the cap, and unreadable.
  No book or author is created in any of them.
- Uploading the same file twice still changes nothing.
- Reject in the middle of an import, and after it.
- Two imports at once take turns in the lookup line.
- Playwright: upload, watch the bar move without reloading, land on the summary; the email box; paging on the grid; a phone-sized screen.
- The existing import, replay and re-import tests pass without being weakened.
- Before launch: a full run of the real 484-book file locally, then one from a Goodreads account we have never imported.

## Order of work

1. The approval fix (done, on its own branch). It merges first.
2. Waiting instead of creating unconfirmed books, the shared line, and automatic retries.
3. Saving in batches.
4. The three pages and the email.

Each is its own pull request, branched from `main` after the one before it has merged.
Update `docs/features/goodreads-import.md`, its entry in `docs/manifest.yml`, and `docs/launch-todo.md`.

## Left to the builder

Column and class names, how waiting and retry times are stored, polling by JSON or Turbo Frame, where the "new list" mark is kept, and
the wording of the email, in the site's plain style.
