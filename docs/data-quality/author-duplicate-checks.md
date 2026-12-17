# Author duplicate checks: how well the AI finds duplicates

**Measured 2026-12-17** with `bin/rails books:author_duplicates:evaluate` (real AI calls, the `fast`
model; 19 seconds per author at the median, 26 on average). The check itself is described in `docs/features/import-finder.md`,
"Author duplicate checks".

## The cases

`author-duplicate-cases-2026-12-16.jsonl.gz`, exported read-only from production. One line per author,
with every book we hold by them.

- **Sample:** 45 random authors with 4 to 40 books and at least one ranked book, 464 books. One person read
  the lists and marked 35 duplicate pairs from the titles, without checking each one.
- **Dismissed:** 60 authors, 1,329 books, with 85 pairs an agent had looked at and dismissed as different
  books.

Each author's whole list goes to the AI, as in a real check. The evaluation gives title hints only, because
the case file holds no ISBNs or Goodreads ids. A real check has those too. Ranked books are in id order here
and in rank order in a real check.

## Results

| | Target | Round 1 | Round 2 |
|---|---|---|---|
| Marked pairs found | at least 30 of 35 | 31 | 31 |
| Dismissed pairs raised again | fewer than 9 of 85 | 23 | 21 |
| Other pairs raised in the sample | none set | 10 | 6 |
| Failed calls | 0 | 0 | 0 |

Round 2 tightened the rules on collections, title stories and first volumes, and told the AI not to guess an
original title it cannot name. **The second target was missed.** A third round was not run, for the reasons
below.

## The dismissed pairs

Dismissed pairs never come back in the queue, so these 21 cost nothing themselves. They show what new pairs
of the same kind will look like.

Most cannot be told apart by what our records say. Eight are *Naoki Urasawa's Monster*: both records say
"Volume 1", but one is the original edition and the other a Spanish edition with more chapters in each volume.
The agent found that out from the ISBNs. *Hawkeye, Volume 1*, *Cultural Economics* and *Hannah Höch* are
similar: the same title and author on two records, and a different book behind one of them. An instruction
strict enough to leave these out would also leave out real duplicates with equal titles. Deciding them is
the agent's job.

A few are the AI's mistakes: a series matched with its first volume (*The Hardy Boys* and *The Tower
Treasure*), and collections of stories in two languages whose contents differ.

These 60 authors were picked because they have dismissed pairs, so 21 of 85 is not the share of wrong pairs
to expect. In the random sample the AI raised 37 pairs and 36 look right: the 31 marked ones and five of the
other six.

## The marks were not perfect either

- Marked *Destrua Me* as *Shatter Me*. It is the Portuguese *Destroy Me*, which the AI found.
- Marked a Japanese volume holding two works (*The Life of a Stupid Man* and another) as a duplicate of the
  first. The AI left it alone, which is right.
- Missed *My Rock; My Refuge*, another title of *The Songs of Jesus*, along with *Liberta Me* (*Unravel Me*)
  and two pairs of Sophocles collections.

One clear error remains in the sample: the AI matched the Russian *Хозяйка лабиринта* (Kate Atkinson's
*Transcription*) with *Emotionally Weird*. In round 1 it had picked *Human Croquet*.

## What to watch

`bin/rails books:author_duplicates:status` shows the share of AI-raised pairs that agents dismissed. Comic and
manga authors will push it up, because their volumes are sold in editions that split the story differently.
