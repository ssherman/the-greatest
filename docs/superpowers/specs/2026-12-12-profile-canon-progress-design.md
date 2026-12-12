# Profile: top-ranked books read (canon progress card)

Date: 2026-12-12 · Size: small change · Site: books

## Intent

The old books site showed "Reading Statistics" on the user lists page: the share of the top 100,
250, 500 and 1,000 books (main ranking) on the reader's Read list. Readers use it as a goal
tracker ("I've read 91% of the top 100"). Bring it back, improved, as a card on the reader profile
(`/my/profile`, and the public `/profiles/:id` when the reader shares it), adding a comparison
with other readers and a badge for finishing a tier.

## Goals

- Progress toward three tiers of the main ranking: top 100, top 250, top 500.
- For each tier, how the reader compares with other readers (a percentile).
- A badge on any tier the reader has fully read.
- Cheap enough to sit on a page that is never cached for its owner.

## Non-goals

- The old "Show Reading Stats" button on filtered ranking pages (category, country, date, gender).
  Dropped on purpose: it would add a request to every grid view for signed-in readers.
- Top 1,000 ("starts to get a little silly").
- A "next up" suggestion of an unread book. Just the stats.
- An awards system. One badge, computed live; a general, permanent awards system (reading goals
  and so on) is a possible later project.
- Members' own custom rankings, and any leaderboard of individual readers.

## Approaches

1. **Live query per page load.** Count every comparison reader's books in each tier on every
   view. No tables or jobs; always exact. Measured on the dev database (a production restore):
   30 to 70 ms warm, 267 ms cold for the top-500 count over all readers, and it grows with the
   reader base on a page that already spends about 700 ms on recommendations.
2. **Live query, distribution cached. Chosen.** The same query runs at most once an hour per tier
   and stores only a histogram (books read in the tier → number of readers). The page takes the
   reader's own live count and reads the percentile off the histogram. Own counts and the badge
   are always current; only the percentile can be up to an hour old. No migration for it; same
   pattern as the Taste card's hourly cache.
3. **Precomputed per-reader table** refreshed by a Sidekiq job and after each ranking
   recalculation. The most machinery; its only extra payoff is a per-reader leaderboard nobody has
   asked for.

Shane chose 2.

## Decided

- Tiers: top 100, 250, 500 of the books default primary ranking
  (`RankingConfiguration.default_primary` for books), counted against the reader's Read list.
- Each tier shows a count ("91 of 100") and a progress bar, plus the percentile line.
- Badge when the reader has read every book in a tier. Computed from the live count, nothing
  stored: when a new book enters the top 100, the badge goes until the reader has read it.
- Percentile comes from a cached histogram, recomputed at most hourly.

## Builder's calls (made in this doc; Shane can override)

- **Comparison group:** readers with at least 10 books on their Read list (21,817 on the dev
  database). Counting all 71,000 Read lists, most of them empty, would flatter everyone.
- **Percentile wording and maths:** "More of the top 100 than N% of readers", where N is the share of
  the comparison group with strictly fewer books read in that tier, rounded down and capped at 99.
  Hidden when the reader has read none of the tier, and hidden (not an error) when the histogram
  cannot be built. On a completed tier the badge replaces the percentile line.
- **Cache key:** includes the ranking configuration id and the tier, so a new primary ranking
  starts a fresh histogram; expiry one hour. One query can fill all three tiers.
- **Placement:** a small card in the flowing two-column area, after Reading goal and before Taste.
  Working title "Greatest books read".
- **Empty state (owner):** a reader with none of the top 500 read sees the card with zeroed bars
  and a link to the main ranking, consistent with the other primary cards' prompts.
- **Public page:** a new switch, `show_canon_progress` (default off), added to
  `Books::Profile::SECTIONS` with a migration and a toggle on the settings page. It is not folded
  into the existing `stats` switch, because that would start showing new information on profiles
  whose owners never agreed to it. Like the other sections: never computed when off, hidden when
  on but empty, and turning it off counts as a "hiding" save that purges the edge copy.
- **Code shape:** a `Services::Books::Profiles::CanonProgress` service (Result pattern) feeding a
  new field on `Build::Data`; a `Books::Profiles::CanonProgressCardComponent` (generated) for the card.

Sketch of the card:

```
Greatest books read
Top 100   ████████████████████  100 of 100   🏅 Read them all
Top 250   ██████████████░░░░░░  171 of 250   More than 96% of readers
Top 500   ████████░░░░░░░░░░░░  203 of 500   More than 94% of readers
```

## Left to the builder

Visual treatment of the bars and badge (daisyUI 5 `progress`, a badge or icon), exact copy, and
the SQL shape of the histogram query. Tests: service and component unit tests, controller
coverage for the public switch, and an extension of `e2e/tests/books/account/profile.spec.ts`.
Update `docs/features/reader-profile.md` (and its `docs/manifest.yml` summary if it changes).
