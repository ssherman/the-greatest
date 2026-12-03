# Single-voter location-penalty waiver (books)

Status: approved by Shane 2026-12-03. Size: small change.

## Why

The list audits attach penalty 8 ("Voters: are mostly from a single country/location") to lists
chosen by one person. Shane's view: it adds nothing there, because a one-voter list already pays
very heavily.

Production, 2026-12-03 (349 of 1,092 books lists audited):

- On the books primary, one voter costs 85 through the voter-count curve (13). Penalty 8 costs 5
  (20 on the 2024 and 2025 year rankings).
- The audits added 8 to 38 of the 68 one-voter lists they audited and left it off the other 29.
  With the 13 that came from the old site, 52 one-voter lists carry it.
- None of this has reached the weights yet, because no refresh has run since those audits. The
  next Refresh Rankings would take 29 of those lists from weight 5 to 0, which removes them from
  the ranking, and 9 from 15 to 10. Most of the "Writer's Library" series is in that group.
- The auditor is following the rule as written: 8's guidance says "Most single-outlet lists take
  this" and never excludes a single voter.

One person always comes from one country, so 8 says nothing the voter-count penalty has not
already charged for at its maximum. Penalties come off 100, not off what is left, so 5 points on a
list already at 95 removes it entirely.

## Goals

- On books lists with one voter, penalty 8 costs nothing on every configuration.
- The books list page says it was not charged and why.
- Penalty 8 keeps meaning what it says. Audits keep attaching it when it is true.

## Non-goals

- Panels of two or more. Two people can come from different countries, so 8 tells us something
  about them. The rule is about exactly one voter.
- Other voter-makeup penalties on one-voter lists (9 "diversity is very low", 11 "limited to one
  demographic group", 12 "Unknown Names"). 11 sits on 3 one-voter lists in production, 9 on none.
  Out of scope unless Shane asks.
- Music and games. They are live, and their weights must not move as a side effect.
- Detaching 8 from the 52 lists. The waiver makes that unnecessary.

## Approaches considered

1. **Waiver in the calculator (picked by Shane).** The same pattern as the crowd waiver
   (`docs/superpowers/specs/2026-12-01-crowd-voter-penalty-waiver-design.md`). It fixes every list
   at once, needs no data edits, and holds even when an audit attaches 8 to a one-voter list again.
   Cost: the calculator has to recognise penalty 8 by its id. That is the first time a hand-attached
   (static) penalty is singled out. Penalties have no other stable key, and names get renamed (5
   and 11 were). The id is safe because `penalties:load_guidance` already reports any penalty whose
   id and name stop matching.
2. **Guidance plus cleanup.** Add "not when one person chose the books" to 8's guidance and detach
   it from the 52 lists. No code, but it depends on every future audit following the rule, and on
   someone adding or removing 8 whenever a count changes to or from 1. Shane turned down
   guidance-only for the crowd waiver for the same reason.

## Design

### Calculator (`Rankings::WeightCalculatorV1`)

- A books-only rule, gated on the list's class the way the crowd waiver and the books temporal
  curve are (`list.class.name.start_with?("Books::")`).
- In `calculate_static_penalties_with_details`: when the penalty is 8 and `list.number_of_voters`
  is 1 or less (the same `<= 1` test the voter-count curve uses for its maximum), the penalty adds
  nothing to the total. It goes under `details["waived_penalties"]`, never under `"penalties"`.
  That keeps the "N things lower it" line, the admin ranked-list page, the methodology example and
  `Services::Lists::PenaltiesInEffect` correct without change, as they were for the crowd waiver.
- The entry carries what the crowd entries carry, adjusted for a static penalty: penalty id and
  name, class, `list_penalty_id`, `penalty_application_id`, `would_have_cost`, the reason
  (`"single_voter"`), and the voter count.
- Recorded as waived only when 8 would have cost something on that configuration (its value is
  above 0), as with the crowd waiver.
- `penalty_summary["total_static_penalties"]` leaves out the waived value.
- `number_of_voters` nil, or above 1: unchanged.
- Applies on every books configuration (primary, year rankings, members' own), since it follows
  the list, as long as that configuration charges the voter-count penalty (amended in the final
  review, 2026-12-03). The waiver rests on 13 already charging its maximum, and a member can switch
  13 off. On such a configuration the card would have said 13 charged something it did not, so 8
  is charged there. Every books configuration in production charges 13 (85, or 15 on one member's
  test configuration), so this changes no weight today.
- The crowd waiver and this one cannot both apply to one list (1 voter versus more than 1,000).

### List page card (`Lists::WeightBreakdownComponent`)

- The "Not charged" block already exists. Its sentence (`waived_reason`) is built only for the
  crowd case today. It has to follow each entry's `reason`. For the single-voter case, something
  like: "One person chose this list, which already costs the most the voter-count penalty can
  charge. One person always comes from one country, so we don't charge for that again."
- Old details whose waived entries carry no `reason` are crowd entries and keep the crowd
  sentence.
- Distinguish with text and placement, not colour (Shane is red-green colour blind). The block
  already does.

### Penalty text

- **Public description of 8 stays as it is.** It is a global penalty whose one description shows on
  every site, and music and games charge it (5 on albums, 10 on songs and games).
- **Guidance for 8** in `config/penalties/guidance.yml` gains a sentence: on books it costs nothing
  when `number_of_voters` is 1, and the auditor still attaches it when it is true. Keeping it
  attached means that, if a later audit corrects a count from 1 to a panel, 8 is already in place
  and starts charging.

### Docs and launch todo

- `docs/features/rankings.md` and `docs/features/list-audits.md`: a sentence each beside the crowd
  waiver's.
- `docs/launch-todo.md`: a step after §4 12.2, with the production steps below.

## Production steps (after merge and deploy)

1. `bin/rails penalties:load_guidance OVERWRITE=1`; `mismatched` and `missing` must be empty.
2. Refresh Rankings on the books configurations. List 29 (*The Novel 100*) should stay at 5 rather
   than drop to 0. List 479 (*100 Greatest Books of All Time*) should stay at 15. Both cards should
   show penalty 8 under "Not charged". Nothing to re-audit.

## Testing

- Calculator: 8 waived at one voter; charged at two; charged when `number_of_voters` is nil;
  the waived entry appears under `"waived_penalties"` and not `"penalties"`; no entry when 8 has
  no value on the configuration; other static penalties on a one-voter list still charged; a music
  or games one-voter list with 8 still charged.
- Component: the single-voter sentence when the reason is `single_voter`; the crowd sentence for
  crowd entries and for old entries with no reason. Assert behaviour, not copy.
- `PenaltiesInEffect` leaves out the waived 8.
- Playwright: a books list page check that a one-voter list carrying 8 shows the block. The E2E
  prepare step already finds or recalculates a crowd-waiver list (`crowd_waiver_list_id`). This
  needs the same for a one-voter list.

## Left to the builder

- The constant's name, and whether the waiver check is one method that serves both waivers or one
  per waiver.
- Do not extend the older non-details path (`calculate_static_penalties` and friends) that nothing
  calls.
- Whether the E2E prepare step generalises `crowd_waiver_list_id` or adds a sibling.

## Calls made in the design (for Shane to check)

- Exactly one voter. Small panels keep paying 8.
- Penalty 8 only, not 9, 11 or 12.
- The guidance keeps telling the auditor to attach 8 when it is true, as with 12 and 18.
- The card sentence wording above.
