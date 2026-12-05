# Penalty 10 covers anyone who is not a book person

Short design, approved in conversation with Shane on 2026-12-04.

## Why

Penalty 10 is named "Voters: not critics, authors, or experts", but its guidance says only "The general public
chose the books (reader polls, public votes, Goodreads-style voting)". The list audits followed the guidance and
took 10 off lists chosen by celebrities, public figures and magazine staff, because those people are not "the
general public". Those lists jumped to weights of 85–90, in the top tier of the ranking:

| List | Who chose | Weight before audit → after |
|---|---|---|
| 148 *The Celebrity Reading List* | actors, athletes, politicians, some authors | 30 → 90 |
| 150 *Recommended Books* (Academy of Achievement) | CEOs, athletes, scientists, ~24 of 76 writers | 0 → 90 |
| 342 *Good Housekeeping Team* | beauty intern, finance editor, one books editor | 23 → 85 |
| 228 / 288 *As if You Don't Have Enough to Read* | NYT Magazine staff, incl. photo editors | 47 → 87 / 50 → 87 |

Shane's rulings: "artists are not book experts" and "celebrities are not experts either". The Graphic Canon
(143), chosen largely by visual artists, reached 95 the same way.

## Goals

- Penalty 10's guidance charges a list chosen mostly by people who are not book people, whoever they are.
- Penalty 44's guidance covers a panel that mixes book people with non-book people, not only experts with the
  public.
- Penalty 11's guidance stops implying that "one publication's staff" are experts.

## Non-goals

- No change to the weight calculator, to any penalty's value, or to any penalty's name or public description.
  The name already says what the rule now says.
- No automatic re-audit. The six lists above were fixed by hand; others are found by a search and reviewed.

## Approaches

- **A. Broaden 10's guidance to match its name (chosen).** One YAML entry changes, plus matching wording in 44
  and 11. Every future audit applies it.
- B. A new penalty for celebrity or public-figure panels. Rejected: 10's name already covers them, and a new
  penalty needs a value on every books configuration and a public description.
- C. Fix the lists by hand and leave the guidance. Rejected: the next audit of a similar list removes 10 again.

## The rule

**Book people** are critics, authors of books, literary scholars and teachers, librarians, booksellers, and
editors and publishers of books. For a list on one subject, experts in that subject count too (philosophy
teachers choosing philosophy books).

**Not book people:** the general public, celebrities and public figures (actors, musicians, athletes,
politicians, business leaders), visual artists, and an outlet's general staff outside its books coverage.

Judge the panel as a whole:

- mostly not book people → 10;
- roughly half book people → 44 (and 44 still covers the public voting on an expert shortlist);
- mostly book people → neither.

Calls made here, not by Shane: booksellers count as book people (11 already lists them among professions, and
list 1137 is chosen by 21 bookshops); "an outlet's books coverage" means its books desk or books editors, so a
newspaper's books desk counts and its photo editors do not.

## Production

- Already done by hand on 2026-12-04 through the admin MCP, with Shane's OK: 10 on 143, 148, 150, 228, 288,
  342, and 7 on 143.
- After this deploys: `bin/rails penalties:load_guidance OVERWRITE=1` (empty `mismatched` and `missing`), then
  Refresh Rankings. Recorded as launch-todo §4 step 12.5.
- Follow-up: search the `voter_details` and `description` of audited lists for celebrity, public-figure, artist
  or general-staff panels that carry neither 10 nor 44, and bring the candidates to Shane.

## Addendum: lists no person chose (approved by Shane, 2026-12-04)

The audit of list 381 (*The Complete 500: OCLC*, a ranking of novels by how many libraries hold them) cleared
"Unknown Count" because the method is known, and the list went from 0 to 45: no voter count meant no voter
penalty. The guidance had no case for a list nobody chose. Rule: a ranking computed from counts of library
holdings, sales or loans (not a vote or a rating, which people cast) takes `voter_count_unknown: true` with
`number_of_voters` null and `voter_count_estimated` false, and still takes 3 when it ranks by something other
than quality. Penalty 14's guidance and the audit prompt's voter-count rules both say so. Rejected: 10 plus 3,
which also lands at the floor, because 10's weight card would say the voters were not experts, which is wrong
for holdings that librarians buy. List 381 got Unknown Count back by hand the same day.

## Addendum: every part of a work is one row on its whole-work record (Shane, 2026-12-04)

A reader found *The Complete 500: OCLC* (381) splitting The Lord of the Rings into its three volumes and *1,000
Books to Read Before You Die* (403) splitting The Divine Comedy into its three canticles. Shane had fixed such
lists by hand before; audits kept undoing it because the series rule said several books named as separate entries
each go on their own record, with Inferno, Purgatorio and Paradiso as the example (a call made in review on
2026-11-29, not by Shane).

Shane's rulings: a list naming every book of a work that has an established whole-work record (rank 2,000 or
better) gets one row on that record (all three Tolkien volumes → The Lord of the Rings; all three canticles →
The Divine Comedy). A later book named alone stays on itself (The Two Towers alone → The Two Towers). The first
book named alone still goes on the whole work (Swann's Way → In Search of Lost Time), as before.

Calls made here, not by Shane: the one row takes the best position the source gives any of the parts (none on an
unranked list), and the other parts' rows are removed. A source that names only some of the parts as separate
entries keeps one row per named book, the first book included, because the rulings cover only "all" and "one
later book".

Production: lists already split are repaired through the admin MCP after Shane confirms the candidates.

## Addendum: where 10 starts (Shane, 2026-12-04)

The re-audit of list 863 (a 1983 newspaper's desert-island poll) found 6 book people and 8 others among its 14
named respondents. Under "roughly half → 44" it took 44; Shane moved it to 10. Rule now: half or more of the panel
not book people → 10; from about a third up to half → 44 (the public ranking a book people's shortlist is still
44); fewer than about a third → neither. Judge by head count where the source names the panel. The lower bound of
"about a third" is a call made here, not by Shane, replacing the old "mostly book people → neither".

## Left to the builder

The exact wording of the three guidance entries, and a guidance-file test that pins the new rule's key phrases.
