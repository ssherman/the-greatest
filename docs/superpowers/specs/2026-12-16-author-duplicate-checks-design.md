# Finding duplicate books author by author

Date: 2026-12-16. Status: approved by Shane 2026-12-16, with no limit on the queue's size.

## Intent

Shane still sees duplicates on the books site: `/author/virginia-woolf/all-books` shows *La Signora
Dalloway*, *La Señora Dalloway* and *The Annotated Mrs. Dalloway* beside *Mrs. Dalloway*. He wants as
close to zero duplicates as possible. Duplicates were the number one problem on the old site, which was
mostly duplicates, and Goodreads imports and books in other languages will keep arriving for as long as
the new site runs. So this has two jobs: find the duplicates already here, and stop new ones.

Finding is the missing half. Deciding is solved: the duplicate queue, its agent tools and its Copy prompt
already hold the rules for what is and is not a duplicate. The queue was empty on 2026-12-16 because
nothing feeds it.

## What was measured (production, read-only, 2026-12-16)

| | |
|---|---|
| Books / ranked books | 165,085 / 22,588 |
| Ranked books the `books:find_duplicates` sweep ever covered | the top 100, run twice |
| Authors with two or more books | about 23,100 (112,512 credits) |
| of those, ranked authors | 7,707 (54,220 credits) |
| Authors with more than 100 books / more than 60 | 24 / 87 |
| Pairs of author records sharing a name key, never judged | 957 |
| Authors whose name has no Latin letter | 699 |
| Pairs the AI raised earlier | 2,034 merged, 489 dismissed |

**Duplicate rate.** 45 random authors (4 to 40 books, at least one ranked) were read by hand: 464 books,
about 35 clear duplicates, in 18 of the authors. That is 7 to 8 per 100 books. It is one reader's
judgement from titles, not verified pair by pair. Nearly all are translations.

**Why the existing finder misses them.** It looks for candidates by title words, ISBN, Goodreads id and
Open Library key. A translation shares none of them with our English book, so the two are never put side
by side and the AI is never asked. Rule 3 of the `Decider` then answers "no candidates", confidence high,
not flagged, and an import creates the book. Title equality (alternate titles included) and the Goodreads
work together caught 11 of the 35.

**New ones still arrive.** At least 314 books created since 2026-11-01 share a title form or a Goodreads
work with another book and were never judged.

## Goals

1. Every author with two or more books has the whole list compared by an AI that reads all languages,
   highest-ranked author first, and suspected duplicates land in the existing queue.
2. Author records that may be the same person are found first and compared together, so a duplicate filed
   under a second copy of the author is still seen.
3. Before an import or a book request creates a book, it is compared with that author's books.
4. An author is checked again whenever their list gains something new, however it got there.
5. Success: after an agent has worked the pairs for a set of checked authors, a fresh hand-read random
   sample of those authors shows fewer than 1 duplicate per 100 books.

## Non-goals

- Changing the duplicate queue, its tools, its page or its Copy prompt. Another agent has that work in
  branch `worktree-duplicates-agent-queue`.
- Merging anything automatically. A merge cannot be undone.
- Changing what counts as a duplicate. The prompt's house rules stand. Cases they do not name, such as
  an annotated edition, are raised and the agent decides.
- Books with no author or a placeholder author ("Unknown", "Various", a place). Their list is not one
  person's work, so comparing it whole means nothing.
- Music, games and movies.
- Uniqueness constraints on titles or author names. Equal titles and equal names are normal.

## Anti-goals

- A queue so full of obvious non-duplicates (volume 3 against volume 7) that agents waste their runs.
- An import matched onto the wrong existing book because its author's list looked close enough.
- A sweep that has to be remembered and re-run by hand. That is how the last one stopped at 100 books.

## Approaches

- **A. Check each author's whole list (picked by Shane).** One AI call sees all of an author's books.
  Cost: long lists need splitting, and duplicate author records have to be handled first.
- **B. Guess each book's English title and search again.** The one-time Goodreads re-import does this
  (`EnglishTitleTask`). Rejected as the main method: AI calls per book rather than per author, and it
  misses when the guess is not exactly our title or when we only hold another translation.
- **C. Match on data we already have.** Same author and a shared title form, or the same Goodreads work.
  Free, but it found under a third of the sample. Kept as evidence inside A, and on its own only where A
  cannot look (see "Goodreads work").

Also decided by Shane: every pair goes through the existing queue and prompt; author by author, highest
ranked first; duplicate authors are a known risk to handle. He approved the four-part outline of this
design on 2026-12-16.

## Design

### 1. Who is compared together

When an author's turn comes, the check gathers the **group**: that author plus every other author record
that may be the same person. A record joins when it shares a name key (`books_authors.name_keys`, which
covers names and alternate names). This is a reason to look, not a claim.

A name in another alphabet shares no key with the Latin one (Сара Вайнман and Sarah Weinman). For an
author whose name has no Latin letter, the AI is first asked for the name's usual Latin spelling; the
answer is stored on the author's check row and used as one more key. It is never written to the author.

Placeholder and place authors (`Services::Books::Authors::AuthorKind`) are never checked and never join a
group.

Author pairs already marked `not_duplicate` do not join each other's group. The old Goodreads replay also
judged same-name authors, as `merge_authors` repair verdicts. All 4,418 on production are approved, so there
is no "no" there to respect. `reimport_author` verdicts are about a book's credit, not about two author
records, and play no part here.

### 2. The check

Two questions, each its own AI call on the `fast` role. Most authors need only the second.

**Are these author records the same person?** Asked only when the group has more than one record, with
each record's name, alternate names, life dates, identifiers and books. `GroupSameAuthorsTask` already
asks exactly this and is reused. Pairs it groups at high or medium confidence are raised in the queue as
author pairs. Records it does not group, or groups at low confidence, are dropped: their books are not
compared with this author's. Each is still checked in its own right when its turn comes.

**Which of these books are the same work?** The input is every book of the remaining records: a number,
title, subtitle, kept alternate titles, first published year, whether it is a collection, and whether it
is ranked. It also gets hints, marked as hints: which books share a title form, which share an ISBN, and
which share a Goodreads work. ISBNs in this catalogue are sometimes on the wrong book, so a shared ISBN
alone is never enough.

The task's rules are the queue prompt's, in short form: a translation, retitling or respelling is the same
work; a collection or omnibus is not the same as a work inside it; a volume, part or issue is never the
whole or another volume; an adaptation, study guide or abridgement is different. It is told to translate
titles and to use what it knows of the author's works. It returns groups of book numbers, each with a
confidence and a one-sentence reason.

**Long lists.** Every two books of a group must appear together in at least one call. Up to about 100
books go in one call. Longer lists are split so that each part is compared against the full list.

**Failures.** A failed or unusable AI answer raises nothing and leaves the author due.

### 3. Raising pairs

Groups at high or medium confidence are raised through `Services::DuplicateCandidates::Flag` with a new
source, `author_check`, and evidence holding the reason, the confidence and the hints that applied. Low
confidence raises nothing and is kept on the check row.

A group of three or more is raised as pairs against one anchor: ranked first, then most lists, then
oldest. If a pair with the anchor was already dismissed, the book is paired with another member instead, so
a copy is never hidden by an old dismissal of a different pair. Dismissed and merged pairs are never
reopened, which `Flag` already guarantees.

Pairs naming a book the Goodreads re-import is emptying are handled by the queue already (hidden). Such
books are left out of the list here.

**Goodreads work.** `books_goodreads_pages.best_book_id` is the edition Goodreads treats as the main one
of a work, so editions of one work share it whatever the language. Two books whose Goodreads ids lead to
the same `best_book_id` are the same Goodreads work (a book whose own id *is* that `best_book_id`
counts). Besides being a hint, it finds pairs whose books share no author at all, which no author check
can see. Those, 31 on 2026-12-16, are raised directly with the same source, and again as new pages
arrive. They use book-level Goodreads ids from any identifier source. Restricting to trusted sources cuts
the 31 to 14 and loses real translations (*Snow* and *Neve*), and the set is small enough for the agent to
judge. Pairs `DerivativeWork` calls different (a graphic novel, a summary) are left out.

### 4. When an author is due

A new table holds one row per checked author: what was seen, when, the outcome counts, the Latin spelling,
and the AI chat. Deleting or merging an author removes its row.

An author is due when:

- they have no row, and their group (section 1) holds two or more books. Counting the group matters: two
  records of one person with a single book each is how the old site left many duplicates; or
- their books now hold something the row has not seen: a new book, or a new title, subtitle or alternate
  title on a known one; or
- a new author record now shares a key with theirs.

Losing a book, for example to a merge, does not make an author due. A merge that brings the survivor new
alternate titles does; one extra check is accepted.

Due is worked out by comparing stored state with the tables, not from model callbacks. The legacy sync,
the mergers and the importers write with bulk statements that skip callbacks, and a missed path is how
duplicates come back.

When one check covers a group, every record the AI confirmed as the same person is marked seen.

Provisional books (a member import not yet approved) are left out until they are promoted, which then
makes the author due. No pair ever names a provisional book, so an agent cannot merge a book that an
import's revert may still delete.

### 5. Running it

A scheduled job tops up a Sidekiq queue with due authors, off unless an environment variable turns it on,
the way the cover sweep and the Bookshop check do. Order: author rank, then authors with a ranked book,
then most books.

There is no limit on how many pairs may wait in the queue. Shane wants it filled, to learn how many
duplicates there are, and has agent capacity to spare. The sweep runs through every due author without
waiting for agents to catch up.

A rake task checks a given number of authors, or one named author, on demand. A read-only status task
prints authors checked and due, pairs raised and still waiting, merged and dismissed for this source, and the dismissal
rate. The status is how Shane sees whether it is working; no new admin page.

`books:find_duplicates`, its job and `Services::Books::FindDuplicates` are removed. They compare by title
search, cover ranked books only, and left a to-do line claiming the job was done.

### 6. Before a book is created

This is the second pull request. It lives in the books finder, so member Goodreads imports, book requests,
the list wizard and the publisher intake all get it.

It runs last, whenever the finder is about to answer "not in the catalogue", whether a rule or its own AI
said so. The query's authors must include one we hold (by name key, placeholders excluded). One more AI call
compares the incoming book with that author's books, with the rules of section 2 and the same limit on list
length. Books the finder's own AI has just turned down are left out of the list, so the two answers cannot
contradict each other, and no call is made when nothing is left to compare. The list holds catalog books of
catalog authors only.

| The AI says | What happens | What the match decision records |
|---|---|---|
| Same work as X, high | Matched to X | matched, decided by AI, high |
| Same work as X, medium | The book is created, and the pair (new book, X) goes into the duplicate queue | The finder's earlier answer, unchanged, with X and the reason kept as evidence |
| None, or low | Created, as today | The finder's earlier answer, unchanged |
| The call failed | Nothing is created on a guess | unmatched, decided by fallback, low |

"Unchanged" matters. The list wizard creates a book by itself only when a rule decided and nothing needs
review, so recording "none" as an AI decision would send rows it creates today to a person. And a medium
answer must not also flag the match decision, or two agent queues would work the same question.

A failure has to be recorded as a fallback because every caller already stops on one: Goodreads imports and
book requests retry, and the list wizard marks the row unsure.

A high match is not a merge. It is the same kind of automatic answer the finder already gives, and a wrong
one is handled the way wrong matches are today.

The answer still passes the finder's `incompatible?` rule, so an adaptation is never matched to its source.
`exclude` keeps its meaning. Member imports count AI calls; this one counts too.

**How the pair is raised** (changed 2026-12-17, when planning this pull request). No new code raises it. A
book that an import creates makes its author due for the author check of sections 2 to 5: at once for a public
book, at promotion for a provisional one. That check compares the whole list again and raises the pair. The
import's own answer is kept on the match decision as evidence. This is the timing the table asks for, without a
hook in each of the four paths that create books.

**Where it runs** (changed 2026-12-17). Only on finder calls without `verify`. The one-time Goodreads callers
and the admin Re-check all pass `verify: true`, so they keep their recorded behaviour without being told to, and no AI
call is added to a web request.

A high answer for a book whose first publication year is more than 2 years from the incoming year is shown as a candidate and never matched.

The environment variable `BOOKS_IMPORT_AUTHOR_LIST_CHECK` turns the step off with `0` or `false`; unset means on.

## Testing the check before it runs for real

The prompt is tried against known answers first. They are saved in
`docs/data-quality/author-duplicate-cases-2026-12-16.jsonl.gz`, exported read-only from production, so this
needs no dev database refresh. One line per author: their books (id, title, subtitle, alternate titles, year,
kind, ranked) and the pairs among them that the queue dismissed.

- **Should group** (`set: sample`): the 45 hand-read authors, 464 books, holding the 35 pairs at the end of
  this document. Aim for at least 30. Read every extra pair it groups; some will be real ones missed by hand.
- **Should not group** (`set: dismissed`): 60 authors, 1,329 books, with 85 dismissed pairs. Aim for fewer
  than 9 grouped. Read the misses, because some dismissals only mean "not shown to be the same".

Both are scored on whole author lists, the way the check runs, never on a pair alone. Record the results in
the pull request. The evaluation makes real AI calls, so it is a script run by hand, not a test.

## Rollout

1. `worktree-duplicates-agent-queue` merges and deploys first. It changes the `duplicate_candidates` table
   and gives agents the claim tools. Build on top of it.
2. Merge the author check. Run the first 100 authors, plus Virginia Woolf if she is not among them (she is
   ranked 3rd).
3. Read the pairs those authors raised. If more than a quarter look wrong, fix the check before going on.
   This is a read of the queue, not a wait for an agent run.
4. Turn the schedule on and let it run through every author. The status task gives Shane the total.
5. Shane runs the duplicates Copy prompt whenever he likes, during the sweep or after it.
6. Merge the import check.
7. Once ranked authors are done, take a fresh random sample the way this document did and compare it with
   7 to 8 per 100.

`docs/launch-todo.md` lists the old duplicate sweep as finished. Correct that line and add these steps.

## Constraints

- A merged pull request deploys, on a database music and games are live on. Migrations only add.
- Every AI call is one Sidekiq job's work; nothing runs in a web request.
- The duplicate and match decision tables are shared with other agents' work in progress.
- Reading an author's list must not query per book. The largest authors hold over 200 books.

## Tests and docs

- The group: shared keys, the Latin spelling, placeholders, dismissed author pairs.
- The check: grouping, long lists, failures, hints, mixed books and provisional books left out.
- Raising: anchor choice, a dismissed anchor pair, low confidence, repeat runs adding nothing.
- Due: each of the three reasons, and a bulk write that skips callbacks.
- The import step: each row of the table above, for a member import, a book request and the list wizard; the
  pair raised at creation and at promotion; and the callers that switch it off.
- No Playwright: no page changes.
- Docs: `import-finder.md` (the sweep section is replaced, the finder's new step), its manifest entry, and
  `launch-todo.md`.

## Left to the builder

Class, table, column and setting names; how "seen" is stored; how long lists are split; exact prompt
wording; how many checks run at once; the schedule's interval; where in the finder the new step sits.

Calls made while writing, which Shane can overrule: medium confidence going to the
queue, removing the old sweep, no new admin page, the testing targets, one extra AI call for each book an
import is about to create, and holding a provisional book's pair until it is promoted.

## The 35 pairs

Duplicate id, then the book it duplicates:

96832-50465, 127510-16685, 97640-28702, 128133-2643, 115012-2561, 75370-12929, 113194-77186,
169308-10216, 127347-36295, 121995-25908, 141547-2001, 113624-40995, 177849-2649, 27158-25242,
25243-61804, 177838-61804, 127447-97793, 127270-25930, 127429-1571, 127577-44025, 73901-4446,
96843-5797, 127268-78948, 127608-78822, 122117-99, 127568-1930, 127614-3342, 169177-46425,
169338-51257, 169130-71249, 177351-46855, 177475-133320, 125935-9441, 115555-9441, 169586-25990
