# List audits: one rule for series

## Why

List audits keep wrecking curated rows when a source names a series. Production, 2026-11-27 (5 of 83
audits changed rows):

- List 173: *Philosopher's Stone* relinked to "Harry Potter Series Box Set" (unranked, 0 lists) and the
  other 6 Harry Potter rows deleted; *Rabbit, Run* relinked to "Rabbit Angstrom" (unranked) and the other
  3 Rabbit rows deleted; *Never Mind* relinked to "The Patrick Melrose Novels" and 4 rows deleted.
- List 481: *Philosopher's Stone* to the same box set; *Howl and Other Poems* to "Aullido" (Spanish edition).
- List 578: *The True Story of Ah Q* to Lu Xun's *Complete Fiction*; *Tales of Hulan River* to a two-novel volume.

Cause: the prompt (`config/mcp/books/prompts/list_audit.md.erb`) has no series rule, and "change a row only
where the source contradicts it" reads "the Harry Potter series" vs *Philosopher's Stone* as a contradiction,
so the agent picks whichever record's title matches the source's wording best.

Shane wants one consistent, uncomplicated rule. He also does not want a series filling the main ranking
(six Harry Potter books within 100 places), and lists naming "Dante's Inferno" nearly always mean
*The Divine Comedy*.

## The rule

A whole-work record is **established** when it has a rank of 2,000 or better on the main ranking (the
`rank` that `search_admin_books` returns). Box sets, omnibuses and one-list collections are not.

1. A source naming a whole series → the established whole-work record if one exists, otherwise book 1.
2. A source naming book 1 alone → the same row as rule 1 (*Inferno* → *The Divine Comedy*,
   *The Fellowship of the Ring* → *The Lord of the Rings*, *The Golden Compass* → *His Dark Materials*).
3. A source naming a later book → that book (*Paradiso*, *Prisoner of Azkaban*).
4. Never put a row on a box set, omnibus, collection, translation or other edition of a book the catalogue
   already holds under its usual title.
5. A source entry that names a series is one row. Extra rows for its other books are removed (list 173 ends
   with one Harry Potter row and one Rabbit row).

Rule 2 applies only when book 1 is named without its later books. When a source names several books of
a series as separate entries (Inferno, Purgatorio, Paradiso), each goes on its own record, book 1 included
(my call in review, 2026-11-29: otherwise the list gets the whole work plus two of its parts).

Applies to every series, with no exceptions (Shane, 2026-11-29). The whole-work record is the combined
book we created (*In Search of Lost Time* #225), never book 1's own record.

**Search for the whole work, not just the source's wording.** Searching the source's words does not surface
the whole-work record. In production (2026-11-29), "Swann's Way" returns the unranked *Swann's Way* #97760
first and leaves #225 out of the top 5. "Remembrance of Things Past" returns volume records and #171505 (an
unranked duplicate "In Search of Lost Time") but not #225, even though it is one of #225's alternate titles.
So before linking a source entry that names a series, book 1 or an alternate title, the agent also searches
the whole work's usual English title. It then takes the established record. That record is #225 for
"In Search of Lost Time", "Swann's Way", "Remembrance of Things Past" and "À la recherche du temps perdu" alike.
If it sees two records for the same whole work, it uses the established one and notes the other as a likely
duplicate. It does not merge them during an audit.

## Approaches

- **A. Prompt rule only (chosen).** Add the rule to the prompt's "Rows" section. One file plus its test.
- B. A plus a server guard refusing a relink from a ranked book to an unranked one. Rejected for now: it
  also blocks real fixes (list 227's *Road Home* relink, a just-requested book), so it needs an override.
- C. A plus marking ~540 box-set titles `collection`. Deferred to the series rethink; the title match is
  fuzzy ("U.S.A. Trilogy" is a real ranked book).

## Scope

- In: the prompt's "Rows" section, the prompt test, the "List rows" bullet in `docs/features/list-audits.md`.
- Out: the series table (useless data, per Shane), the list wizard and import matching, ranking display of
  series, cleaning up box-set records.
- After it ships, as a separate step with Shane's OK: repair lists 173, 481 and 578 through the admin MCP
  under the new rule.

## Calls I made

- "Established" is rank 2,000 or better, not a list count: agents see rank in search but no list count.
  Divine Comedy (25), LOTR (18), Narnia (251), HDM (387), Cairo Trilogy (1,041) pass; Patrick Melrose
  Novels (7,554) and every box set fail.
- The rule is written as prompt text in the existing burden-of-proof style, so the agent quotes the source
  entry and names which rule it applied in the note.
