# List audit prompt: lists tallied from ballots, and poets' catch-all books

Date: 2026-12-01. Size: small change (prompt wording plus prompt tests).

## Why

Shane pastes two caveats into the list audit prompt by hand on most runs. Without them the auditor
does damage:

- **Ballot lists.** A Spanish "top 100" source printed its top 100 and also every author's own
  picks, which together ran well past 100 books. Shane tallied those ballots himself into a better
  list. The auditor compared it with the printed top 100, "corrected" the rows, and Shane had to get
  it to revert. Fewer than five lists are like this, but it recurs.
- **Poets.** Lists often name "the poems of X" or a single poem, not a book. The catalogue holds one
  catch-all record per famous poet that stands for all of their poetry. Its titles vary: in dev,
  "Selected Poems" (70), "Collected Poems" (37), "The Poems of X" (13), "Poems of X" (10), "Poems by
  X" (3), "Complete Poems" (11).

The current prompt makes both worse. Its Rows rules say to flag `items_need_revision` for a
different order and to set each position to what the source states. Its series rule says "Never
link a row to a box set, omnibus, collection…", which reads as telling the auditor to unlink rows
from a poet's catch-all record.

## Goals

- Both caveats live in `web-app/config/mcp/books/prompts/list_audit.md.erb`, so the copied prompt
  carries them without hand edits.
- On a ballot list, the auditor still finds wrong books and wrong links. Shane values this.
- Poetry rows land on the right record without the auditor requesting books for single poems.

## Non-goals and anti-goals

- No schema change, no admin checkbox, no server enforcement.
- The auditor never re-tallies Shane's count, reorders a ballot list, or adds books from ballots.
- A ballot list must not become a way to excuse a list that is really wrong. The exemption applies
  only when the source publishes the individual ballots.

## Approaches

1. **The auditor works out that a list was tallied from ballots, then records it (chosen).** A list
   counts as a ballot list when our `voter_details` or `description` says it was tallied, or when the
   source publishes individual ballots and our rows don't match its headline list. The auditor then
   writes the method into `voter_details`, so later audits see it at once. Only the template changes.
2. **A list checkbox ("aggregated from ballots")** that the prompt and the server both act on. It is
   the most reliable, but needs a column, form field and migration for fewer than five lists.
   Rejected as too heavy.

Shane chose 1.

## The rules (the wording the builder may polish)

New bullets in the **Rows** section, after the series rules:

**Lists tallied from ballots.** Some sources publish each voter's own picks (every critic's top 10,
every author's choices), with or without a combined list. For a few of these we counted the ballots
ourselves. Our rows and their order are then our tally, not the source's headline list, and can hold
more books, different books or a different order. Treat a list as tallied from ballots when
`voter_details` or the `description` says so, or when the source publishes the individual ballots
and our rows do not match its headline list. For such a list:

- Check each row against the ballots, not the headline list. A row whose book appears on at least
  one ballot belongs on the list: do not delete it because the headline list leaves it out.
- Fix a row that points at the wrong record (the series and poetry rules still apply). Delete a row
  only when its book is on no ballot, and say in the note which ballots you checked.
- Never add a book from the ballots, and never change positions or order. Our tally may use a cutoff
  the source does not show (only books with two or more votes, say). If you think a book is missing
  or a count is off, say so in the note and change nothing.
- `number_of_voters` is the number of ballots.
- If `voter_details` does not already say so, add: "The Greatest Books tallied this ranking from the
  individual ballots the source publishes, so its order is our count, not the source's." Quote the
  ballot page in the note.
- Differences from the headline list are not a reason to set `items_need_revision`. Set it only for
  rows you could not fix. `rows_match_source: true` means every row is on a ballot and on the right
  record.

**Poets.** A list often names a poet's poetry as a whole ("the poems of Emily Dickinson", "Dickinson:
poems"), or a single poem ("The Raven"), rather than a book. For most famous poets the catalogue
holds one catch-all record that stands for all of their poetry. Its title varies ("Poems of X", "The
Poems of X", "Poems by X", "Collected Poems", "Complete Poems", "Selected Poems"), so find it by
searching for the poet's name, not for the title.

- A single poem or a named collection that the catalogue holds as its own book ("The Waste Land",
  "Howl", "Leaves of Grass", "Ariel") goes on that book.
- Otherwise the poet's poems as a whole, a single poem, or a collected, complete or selected edition
  goes on the poet's catch-all record.
- Never `request_book` a single poem, or a collected or selected edition, for a poet who has a
  catch-all record. If the poet has none, leave the row, keep `items_need_revision` true and say in
  the note that the poet needs a catch-all record.
- The catch-all record is not a box set, omnibus or collection under the series rules. Never move a
  row off it on those grounds.

Edits to existing sentences so they don't contradict the new ones:

- "Record what the source states" (the sentence about books that don't match the source, including a
  different order): add "except for a list tallied from ballots (see Rows)".
- Rows, "Positions are never renumbered … set each row's position to what the source states": add
  the same exception.
- Series rule "Never link a row to a box set, omnibus, collection…": add "or a poet's catch-all
  record (see Poets)" to its exceptions.

## Left to the builder

- Final wording and placement inside the Rows section, kept in the prompt's existing voice.
- Confirm that `search_admin_books` matches on author names, so "search for the poet's name" works.
  If it doesn't, name whichever admin tool lists an author's books.
- Add assertions in `web-app/test/lib/services/agent_prompts_test.rb` that the rendered prompt
  includes both new rules, in both forms (one list, and the queue).
