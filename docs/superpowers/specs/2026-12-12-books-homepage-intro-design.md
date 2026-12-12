# Books homepage intro redesign

Short design (small change). Agreed with Shane in conversation on 2026-12-12.

## Why

The intro on the books homepage should show new and returning visitors that this is an established
site run by people, not AI-generated filler. It has been online since 2009. The current box says
"weighs each list by its quality, credibility, and scope" and links to "Build your own ranking";
the old site's text ("a comprehensive and trusted collection... a specialized algorithm... a
definitive guide") asserted trust without giving a reason for it. The new text gives the reasons the
rankings page already gives: real published lists, weighted by trust, consensus over any single
list.

## Goals

- Say the site has been ranking books since 2009 (the date belongs to the site, not the books).
- Say how many lists feed the ranking, and link to the methodology page (`/rankings`).
- Link to the launch news post, "The new Greatest Books is here".
- Make the intro wider than today's ~770px column.

## Non-goals and anti-goals

- No "Build your own ranking" link. Remove it.
- The news link must not follow newer posts. Shane wants it pinned to the launch post "for a while"
  and will remove or change it by hand. No automatic expiry.
- Don't say "almost 20 years" or a year count that goes stale; "since 2009" carries it.
- No AI-writing tells in the copy (checked against `.claude/skills/avoid-ai-writing`).
- The meta description, the filtered/paged/collection pages, and the games/music homepages are
  untouched.

## Approaches

1. **Small component (picked, my call).** `Books::HomeIntroComponent` renders the banner, the
   "since 2009" line and the paragraph. It gets the live list count itself. The homepage view renders
   it where `@show_hero` renders the box today. Testable on its own; the view stays short.
2. **Inline in the view, count from the controller.** Slightly less code, but adds a query to a busy
   controller and can only be tested through the full page.
3. **Everything hard-coded, including the count.** Ruled out for the count: "621" goes stale the
   next time lists change, and the rankings page shows a live number. The news link IS hard-coded,
   per Shane.

## The design

Layout (option B, sub-option 2 from the mockups):

```
        [NEW] The Greatest Books has been rebuilt. See what changed      <- pill banner, links to post
                         The Greatest Books                               <- existing h1, unchanged
                      RANKING BOOKS SINCE 2009                            <- small uppercase line
   We don't pick the greatest books ourselves. We combine 621 published lists from critics,
   authors and readers, and give more weight to the lists we trust more. Books that many good
   lists agree on rise to the top. How the ranking works
   [filter bar ...]
```

- **No card.** The paragraph sits directly on the page background, centered, `max-w-5xl`
  (~1,020px) instead of today's `max-w-3xl` inside a bordered card.
- **Banner**, above the h1: a small rounded pill. "NEW" badge, then "The Greatest Books has been
  rebuilt." and a "See what changed" link to `news_post_path("the-new-greatest-books-is-here")`,
  hard-coded. That post is published in production (id 32, 2026-12-10). Shown only when the intro
  shows (`@show_hero`). Use a relative path so it works on both `new.` and the apex hostname.
- **"Ranking books since 2009"** line directly under the h1: small, uppercase, muted.
- **Paragraph**, exact copy (count interpolated, `number_with_delimiter`):

  > We don't pick the greatest books ourselves. We combine {count} published lists from critics,
  > authors and readers, and give more weight to the lists we trust more. Books that many good
  > lists agree on rise to the top. [How the ranking works](/rankings)

- **The count** is the number of active lists in the default primary ranking, computed the same way
  as "Lists we count" on `/rankings`
  (`Services::RankingConfiguration::ExplainerData#active_lists_count`), so the two pages always
  agree. 621 in production today. The old site said 759; Shane was told the live number is lower
  and didn't ask for the ~757 audited-lists total instead.
- **Caching:** the homepage is edge-cached for 6 hours, so a count change shows up within 6 hours.
  Fine.

## Tests

- Component test: renders the count, the hard-coded news link, the `/rankings` link, and the
  "since 2009" line; no link to `my_ranking_configurations_path`.
- `e2e/tests/books/homepage.spec.ts`: replace the two `build-your-own-ranking` assertions with the
  news link and the rankings link on the homepage, and their absence on a filtered or paged page.

## Left to the builder

- Whether the count query lives in the component or in a tiny shared method that `ExplainerData`
  also uses (prefer sharing, so the two pages can't drift apart).
- Exact daisyUI classes for the pill and the badge; check `docs/external-libraries/daisyui-llms.txt`.
  Shane is red-green color blind: the "NEW" badge must not rely on color alone (it has the word).
- Mobile wrapping of the banner.
