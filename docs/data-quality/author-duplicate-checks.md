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

## Before a book is created

**Measured 2026-12-18** with `bin/rails books:author_duplicates:evaluate_incoming` (165 real AI calls on the
`fast` model). The step is described in `docs/features/import-finder.md`, "The four stages".

Before an import creates a book, the finder asks whether the incoming book is one of the books we hold by its
author. Only a "high" answer matches. A wrong one puts a reader's book on the wrong record, so wrong answers
count for more here than missed ones.

Two kinds of probe, from the 45 sample authors:

- **Known:** each of the 35 marked duplicates is taken out of its author's list and sent as the incoming book,
  with its title, subtitle and year. The right answer is the book it duplicates.
- **New:** the three lowest-id books of each author that are in no marked pair (130 in all), sent the same way.
  The right answer is "none".

| | Target | Round 1 | Round 2 |
|---|---|---|---|
| Known: matched to the right book | at least 24 of 35 | 32 | 32 |
| Known: matched to a wrong book | at most 1 | 0 | 0 |
| New: matched at all | at most 2, each read | 5 | 2 |
| New: matched wrongly, after reading | none set | 2 | 0 |
| Failed calls | 0 | 0 | 0 |

The tool prints 31 right and 1 wrong for the known probes. The "wrong" one is *Destrua Me* matched to *Destroy
Me*, which is right: the hand mark was the mistake (see above). The three not matched are the Japanese volume
holding two works, *Seven Dada Manifestos and Lampisteries* (a combined volume) and the Russian *Хозяйка
лабиринта*, where the AI guessed the wrong novel and said "low".

**Round 1's two wrong matches.** A German collection, *Zur Seite, Kerl! Ein Obacht! Lumpenpack Sammelband*
(the second Hark! A Vagrant collection), was matched to the first. Quevedo's *Visions* (1627) was matched to
*Satirical Letter of Censure* (1601), because that record carries a wrong subtitle, "The Visions of Hell".

**What changed for round 2.**

- A year rule in the finder: when both first publication years are known and more than 2 apart, the answer
  never matches. The book is created, and the author check raises the pair for an agent. None of the 22 marked
  pairs with both years is more than 2 apart.
- Two lines in the prompt: a later collection or companion named after a book is not that book, and a subtitle
  alone is never a reason to match.

**Round 2's matches on "new" books** are both real duplicates the hand read missed: *Unravel Me* and *Liberta
Me*, *Destroy Me* and *Destrua Me*. One right answer was lost: *Her Side of the Story* and *Confissão* dropped
from high to medium, so that book would be created and the pair raised by the author check.

**Limits.** No wrong match in 130 tries does not mean none will happen: a true rate near 2% would still fit.
The probes carry the stored year of the duplicate record. A real import carries the Goodreads export's year,
which for about one edition in ten is the edition's own year, not the work's. Those are held back by the year
rule and created. To see what the step matched in production, see `docs/launch-todo.md`, section 4, step 42.

### What happened in production

The step went live on 2026-12-19 and was switched off on 2026-12-22. It is off by default now and stays off.

**It matched 55 incoming books.** Going by what the admin agent and a hand read did with each: 19 right, 32 wrong,
4 judgment calls.

- 12 came from readers' Goodreads imports, and 11 of those were right (translations, such as *Die Elenden* for
  *Les Misérables*).
- 43 came from book requests an admin agent made while adding 2026 lists, and nearly all the wrong ones are
  there. They are new releases, requested with no year. The AI did not know the title and called it a retitled
  edition of an older book by the same author: *Not a Word* (Linwood Barclay) for *No Time for Goodbye*, *A
  Perfect Hand* (Ayelet Waldman) for *Love and Treasure*.

**No wrong book reached a list.** The agent saw each wrong match and asked again until the right book was
created. One reader's Goodreads edition (*How to Read Nature* on *The Walker's Guide to Outdoor Clues and Signs*)
was wrong and was repaired on 2026-12-22.

**Why the scores above did not predict it.** Every test case was an older book already in the catalogue, with
its year. A book the AI has never heard of, with no year, is a different question, and none of the 165 cases
asked it.

**The model was the main cause.** The same 165 real cases (the 55 matches and 110 new releases the agent
added) were run through three models with the prompt as it shipped and with a stricter one. Wrong matches out
of 142 that should not match; all six kept the 19 right ones:

| Model | Prompt as shipped | Stricter prompt |
|---|---|---|
| fast (the one that ran) | 15 | 10 |
| standard | 5 | 1 |
| premium | 3 | 1 |

The stricter prompt was written after reading the 55 cases, so its column flatters it. The model swap alone
(15 to 5 with the prompt unchanged) is the result that is not tuned to them.

**Why it stays off.** With the step off, a translation is created as its own book, the author check raises the
pair within minutes, and an agent verifies and merges it, with an undo. The step saved about 10 such merges a
day. A wrong automatic match is checked by nobody and has no undo. Anyone turning it back on should start from
the standard model, match translations only, and score it on new releases first.

The 165 real cases are saved in `import-check-real-cases-2026-12-22.jsonl.gz`, one per line: the incoming
title, year and authors, the author's books as the AI saw them, and `label` (`right`, `wrong`, `ambiguous` for
the 55 matches; `new` for the 110 new releases, where the right answer is "none").
