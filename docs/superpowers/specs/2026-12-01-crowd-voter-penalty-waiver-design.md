# Crowd voter-penalty waiver (books)

Status: approved by Shane 2026-12-01. Size: small change.

## Why

A reader pointed out that two flat 5-point penalties hit huge public polls for no good
reason. The list audits now set both flags on them routinely. The BBC's *The Big Read* (list 276,
production, audited 2026-12-01) is the example:

| Penalty | Points |
|---|---|
| 10 Voters: not critics, authors, or experts | 60 |
| 8 Voters: mostly from a single country | 5 |
| 23 Mostly "Western Canon" | 10 |
| 12 Voters: Unknown Names (`voter_names_unknown`) | 5 |
| 18 Voters: Estimated Count (`voter_count_estimated`) | 5 |
| Total | 85, so weight 15 |

Without 12 and 18 the weight would be 25. Penalties come off a base of 100, not off what is left,
so on a list already at 75 these two cut its influence by 40%. Public polls all start with 60 from
penalty 10, so the two flags hit hardest exactly on the big polls.

What the two penalties are for (Shane, 2026-12-01):

- **18** handles lists that say "our editors voted": more than one person, but 2 or 25? The count
  sits near the median (24 on the main ranking), where an error changes the voter-count penalty
  (13). Exact counts and named voters are the strongest trust signal, more so now that AI will
  generate many book lists.
- **12** is about trusting who voted: "named voters can be held to their choices". That matters
  for a panel whose authority rests on who they are.

For a crowd of hundreds of thousands, neither adds anything. No error in an estimate of 750,000
(or the 140,000 people who nominated) can get it near 24, and a roster of 750,000 members of the
British public would not change how far we trust the poll. Shane accepts that this is a small
inconsistency with the audit rules: the flags stay true, they just cost nothing at that size.

## Goals

- On books lists with more than 1,000 voters, penalties 12 and 18 cost nothing on every
  configuration.
- The books list page says which penalties were not charged and why.
- The flags keep meaning what they say. Audits keep setting them as they do now.

## Non-goals

- Music and games. They are live, and their weights must not move as a side effect.
- Any bonus for size. The reader did not ask for a 750,000 poll to outweigh a 5,000 one, only for
  neither to be penalised. The voter-count curve (13) stays flat above the median.
- Penalty 14 (`voter_count_unknown`). With no count there is nothing to compare to the threshold.
- Changing what the audit sets. No re-audits are needed.

## Approaches considered

1. **Crowd cutoff in the calculator (picked).** Above a fixed count, 12 and 18 cost nothing. The
   flags stay true, the rule applies to every list at once, and no list needs re-auditing. Side
   effect: a few large voting bodies that are not public polls are waived too (in the dev copy of
   2026-11-26: Hugo voters at 2,000, Magnesia Litera at 1,900, a 3,000-voter mystery poll). A
   roster of 2,000 Hugo voters tells us as little as one of BBC voters, so this is acceptable.
2. **The same cutoff, only for public polls** (penalty 10, perhaps 44, attached). Keeps unnamed
   large expert bodies paying, but ties two dynamic penalties to the presence of a hand-attached
   static one, which nothing else in the calculator does, and makes "does a mixed list count?" a
   new judgement call.
3. **Guidance only.** Tell the auditor to leave both flags false on big public polls. No code, but
   the flags stop being true (the Big Read's count really is estimated, its voters really are
   unnamed), and it depends on every future audit applying the rule.

**Threshold: more than 1,000 voters.** In the dev data the line falls in a natural gap: almost
every expert panel has fewer than about 600 voters, and almost everything above 1,000 is a public
vote or a large membership vote. At exactly 1,000 both penalties still apply.

## Design

### Calculator (`Rankings::WeightCalculatorV1`)

- A books-only rule, gated on the list's class the way the books temporal curve already is
  (`list.class.name.start_with?("Books::")`). The threshold is a constant beside
  `BOOKS_FULL_COVERAGE_YEARS`.
- When `list.number_of_voters` is more than 1,000, `voter_names_unknown` and
  `voter_count_estimated` add nothing to the total, even when the flag is true.
- A waived penalty is recorded in `calculated_weight_details` under its own key (for example
  `"waived_penalties"`), never in `"penalties"`. Each entry carries what the reader and an admin
  need: the penalty id and name, its dynamic type, the value it would have cost, the reason, and
  the voter count and threshold. Keeping it out of `"penalties"` means everything that reads that
  key stays correct without change: the card's "N things lower it" line, the admin ranked-list
  page, the methodology page's worked example, and `Services::Lists::PenaltiesInEffect` (the
  public API's `penalties` on `get_list`, which must list only penalties that lowered the weight).
- A penalty is recorded as waived only when it would have cost something on that configuration
  (its application value is above 0). A flag that costs nothing anyway is not "not charged".
- `number_of_voters` nil, or 1,000 or fewer: unchanged.
- Applies on every books configuration (primary, the year rankings, members' own configurations),
  since it follows the list, not the configuration.

### List page card (`Lists::WeightBreakdownComponent`, books and games)

Inside "See how this was worked out", after the final weight, a "Not charged" block, shown only
when something was waived. Approved look, for the Big Read:

```
Base weight                                    100%
Voters: not critics, authors, or experts       −60%
List: only covers mostly "Western Canon"       −10%
Voters: are mostly from a single country        −5%
Total penalty                                  −75%
Final weight                                    25%

Not charged
Voters: Unknown Names                            0%
Voters: Estimated Count                          0%
More than 1,000 people voted, so we don't charge for
not knowing their names or their exact number. Those
checks are there for small panels, where a few voters
either way matters.
```

- The arithmetic above the block still adds up to the weight shown.
- The sentence follows what was waived: names only, count only, or both.
- The disclosure today renders only when there are penalties. It must also render when the only
  entries are waived ones.
- Distinguish the block with text and placement, not colour (Shane is red-green colour blind).
- Old `calculated_weight_details` without the new key show no block.

### Penalty text

- **Public descriptions of 12 and 18 stay as they are** (amended while planning, 2026-12-01). The
  approved design added "Not charged when more than 1,000 people voted." to them, but both are
  `Global::Penalty` rows whose one description is shown on every site's methodology page, and
  music and games price both penalties (music songs 10 and 5, games 15 and 20 in dev) and keep
  charging them. The sentence would be false there. The list page card is where the waiver is
  explained, which is what was asked for.
- **Guidance** for 12 and 18 in `config/penalties/guidance.yml` gains a sentence saying that on
  books the penalty costs nothing above 1,000 voters, and that the flag is still set when true.
  Only the books list audit reads guidance. In production:
  `bin/rails penalties:load_guidance OVERWRITE=1`.

## Production steps (after merge and deploy)

1. `bin/rails penalties:load_guidance OVERWRITE=1`; check `mismatched` and `missing` are empty.
2. Refresh Rankings on the books primary configuration. The Big Read should go from 15 to 25.

## Testing

- Calculator: waived above 1,000 (both flags, each alone); charged at exactly 1,000 and below;
  charged when `number_of_voters` is nil; a waived entry appears under the new key and not under
  `"penalties"`; no waiver recorded when the penalty has no value on the configuration; a music or
  games list above 1,000 is still charged.
- Component: the block renders only when there are waivers; the disclosure renders when waivers
  are the only entries; old details without the key render as before. Assert behaviour, not copy.
- `PenaltiesInEffect` excludes waived penalties.
- Playwright: a check on the books list page that a list with a waiver shows the block. Dev data
  only shows a waiver after the affected lists' weights are recalculated, which the builder has to
  arrange (recalculating weights is not destructive, but it is the shared dev database).

## Left to the builder

- The exact key and entry shape in `calculated_weight_details`, and the constant's name.
- `WeightCalculatorV1` also holds an older non-details path (`calculate_total_penalty_percentage`,
  `calculate_unknown_data_penalties` and friends) that nothing calls. Do not extend it; removing
  it is out of scope.
- Whether the admin ranked-list page (`admin/ranked_lists/show`) lists waived penalties too. It
  would help an admin who wonders why a flag costs nothing; it is optional.
- Docs: `docs/features/list-audits.md` (penalty guidance section) and the rankings feature doc get
  a sentence on the waiver.
