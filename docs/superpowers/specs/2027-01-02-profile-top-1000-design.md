# Profile: bring back the top 1,000 (canon progress card)

Date: 2027-01-02 · Size: small change · Site: books
Extends `docs/superpowers/specs/2026-12-12-profile-canon-progress-design.md`, and reverses its
"Top 1,000" non-goal.

## Intent

The old site showed how much of the top 1,000 a reader had read. The December card left it out as
"a little silly". Since then several readers have written in asking for it back. One said each book
read from the top 1,000 was satisfying and gave them more to choose from than the top 500; another
tracks progress against 100, 250, 500 and 1,000.

## Goal

A fourth row, Top 1,000, under Top 500 on the "Greatest books read" card on the reader profile.

```
Top 500    ████████░░░░░░░░░░░░  203 of 500    More than 94% of readers
Top 1,000  ██████░░░░░░░░░░░░░░  310 of 1,000  More than 95% of readers
```

## Non-goals

- The site rank on the pages of a reader's own lists. Also asked for; a separate change.
- The old "Show Reading Stats" button on filtered ranking pages.
- New settings, tables or migrations.

## Approaches

1. **Add a fourth tier to the existing card. Chosen by Shane.** Readers asked for it there, and
   the count, percentile, badge and sharing all work for any tier size.
2. **Restore the old statistics box on My Lists.** Puts the same numbers in two places.

## Decided

- The row behaves like the others: live count, bar, percentile, and the "Read them all" badge. It
  is missing when the ranking holds fewer than 1,000 ranked books.
- Counts, not percentages: every book read moves the count, while one book is only 0.1% of 1,000.
- Numbers of 1,000 and over are written with a comma, in the heading, the count and the bar's
  accessible label.
- Public profiles already sharing the card show the new row too, under the same
  `show_canon_progress` switch. The switch's help text names the new tier.
- "Nothing read yet" now means none of the top 1,000. A reader whose only ranked books sit between
  501 and 1,000 stops seeing the owner's prompt, and their shared card appears to visitors.

## Cost

Measured on the dev database (a production restore), uncached: the hourly comparison query took
623 to 803 ms with four tiers and 616 to 715 ms with three. It is still one pass over the Read
lists. The cache key includes the tier sizes, so a deploy starts a fresh histogram by itself.

## Left to the builder

Test details. Update `docs/features/reader-profile.md`; the `docs/manifest.yml` summary names no
tiers and stays as it is.
