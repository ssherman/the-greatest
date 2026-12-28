# Time limits a list states without dates

**Date:** 2026-12-27
**Size:** small change (guidance and prompt wording, tests, three list corrections)

## Why

A list of "9 Modern Novels Everyone Should Read" (11813, Vogue Ukraine) could never have picked an
older book, but it pays nothing for that. Penalty 17 (`num_years_covered`) exists for this limit. The
audit left the field blank because the source gives no cutoff, so the list is weighted as if it chose
from all of literature.

## Goal

When a source limits the whole list to modern, contemporary or recent books and gives no dates, the
auditor records an inferred span, the same one every time, and says in the note that it was inferred.

**Not goals:** the penalty's curve or its maximum, the voter rules, music and games, a new field or
flag for "inferred", a re-audit of every list.

**Must not happen:** a list that mixes classics with contemporary books gets a span. Of the 57 active
lists with a blank span that use these words in the name or description (dev copy, 2026-12-21), most
only describe a range ("from Greek tragedy to contemporary theatre").

## The rule

1. Dates or a period the source gives always win ("since 1978", "the last fifty years", "the 21st
   century so far"). This is today's rule, unchanged.
2. Otherwise, when the source limits the **whole list** to:
   - modern or contemporary books, modern classics, or contemporary or living authors: **50** years;
   - recent or new books: **25** years.
3. If the oldest book the source picked is older than that, use the span back to it instead: the
   list's `year_published` minus that book's first publication year, plus 1. An older pick proves the
   limit reached further back. A younger one proves nothing, so the span never goes below 50 or 25.
4. It is not a limit when the words describe a mix ("classic and modern", "from early tales to
   contemporary fiction"), belong to a name (the Modern Library), describe the voters ("fifty
   contemporary writers"), or name a movement (modernist novels).
5. A span already recorded stays unless the source contradicts it.
6. The note quotes the source's words and says the span was inferred. For a source in another
   language, judge the original words, not our translated title.
7. A list with a `covered_year` still leaves the field blank.

"Modern" and "contemporary" share one number because the choice between them is often the
translator's: 11813's title says "Modern", and its Ukrainian source word can be read either way.

## Approaches

- **A. A number per word** (modern 100, contemporary 50, recent 25; Codex's proposal). Simple, but
  the weight of a translated list depends on the word the translator chose (23 or 18 for 11813).
- **B. One number for modern and contemporary, extended by an older pick.** *Picked by Shane,
  2026-12-27.* Needs one small calculation, and only when a pick is older than the default.
- **C. The age of the oldest pick alone.** Follows the evidence, but punishes short lists for having
  few books: Kirkus's twelve would fall from 25 to about 4.

Built as wording only. The auditor already reads the source and sets this field. Code cannot tell a
limit from a description of a mix, so there is nothing for it to compute.

## What changes

- `web-app/config/penalties/guidance.yml`, penalty 17: the rule above, in the file's style. This is
  the single full statement of it.
- `web-app/config/mcp/books/prompts/_list_research_rules.md.erb`, shared by the audit, new-list and
  unapproved-list prompts:
  - the burden-of-proof rule gets another exception: a blank `num_years_covered` may be filled by
    inference under penalty 17's guidance. Without it the prompt forbids what the guidance asks for,
    because a blank field may be filled only when a source states the value;
  - "leave `num_years_covered` null for an all-time list" also points to penalty 17 for a list
    limited to modern, contemporary or recent books.
- Tests: `test/config/penalty_guidance_file_test.rb` for the guidance, and
  `test/lib/services/agent_prompts_test.rb` for the exception in all three prompts.
- Docs: the burden-of-proof and "Guidance changes" parts of `docs/features/list-audits.md`, and a
  production step in `docs/launch-todo.md`.

## After the deploy

1. In production: `bin/rails penalties:load_guidance OVERWRITE=1`. It replaces the guidance of every
   penalty whose text differs from the file, so check that `overwritten` lists only 17.
2. Correct the three lists above weight 5 that the search found, each through a short audit that
   checks the source's wording first. Expected values:

   | List | Span | Weight |
   |---|---:|---:|
   | 11813 Vogue Ukraine, 9 Modern Novels | 50 | 29 to 18 |
   | 11817 Kirkus, 12 Modern Classics | 50 | 25 to 15 |
   | 552 Orange Prize, 50 Essential Reads by Contemporary Authors | 50 | 20 to 10 |

3. Refresh the main ranking so the weights move.

The other matches found weigh 5 or less, where a new penalty changes little. They pick up the rule at
their next audit. The search read names and descriptions only, so a list whose limit appears only on
its source page is also left to its next audit.

## Left to the builder

The exact wording, as long as every point of the rule is there and the prompt points to penalty 17
instead of repeating it.
