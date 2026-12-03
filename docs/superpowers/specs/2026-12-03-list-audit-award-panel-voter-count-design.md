# List audits: a combined award list counts one year's panel

## Why

Many books lists gather every year's winners of an award (the Booker Prize, each Pulitzer category, the
National Book Award) or every year of a yearly list (the New York Times' Editors' Choice). Each winner was
chosen by that year's panel, so the list's `number_of_voters` is one panel's size. Audits on 2026-12-03 set
it instead to the number of different people who had ever judged the award:

| List | Set by audit | One year's panel |
|---|---|---|
| 19 Booker Prize | 267 | 5 |
| 31 Pulitzer Prize for History | 168 | 14 |
| 1063 International Booker Prize | 55 | 5 |
| 545 PEN/E.O. Wilson Literary Science Writing Award | 46 | 3 |
| 24 National Book Award, Fiction | 2,000 | 5 |

The inflated counts cost real weight: a count above the configuration's median voter count pays no voter
penalty, so 55 judges cost nothing where 5 would. List 24 also crossed the 1,000-voter crowd waiver
(`docs/superpowers/specs/2026-12-01-crowd-voter-penalty-waiver-design.md`), which dropped its
Estimated Count penalty.

**The prompt causes it.** The voter-count rules in `config/mcp/books/prompts/list_audit.md.erb`, and the
guidance for penalties 13 and 18 in `config/penalties/guidance.yml`, say that when a source names every
voter, the number of names is a confirmed count, and that a recorded count below the number of voters named
is raised to it. An award archive names every judge of every year, so the auditor added them all up. Audit
288 on list 24 quoted "Raise a recorded count only when it is below the number of voters the source names"
to replace a confirmed 5 with 2,000. Audit 236 on list 1063 quoted guidance 13 to replace 5 with 55,
although its own note said "Five is the confirmed number for each individual award".

## The rule

Decided with Shane, 2026-12-03:

- **One year's panel.** For a list that gathers several editions of a recurring award or yearly list, where
  each edition's books were chosen by that edition's own panel, `number_of_voters` is the average size of
  one edition's panel, rounded to the nearest whole number. It is never the number of different people
  across editions.
- **The named-voters rules apply to one edition.** "The source names every voter" means one edition's
  panel, and the floor ("never below the number of voters the source names", "raise a recorded count that
  is below the number named") is one panel too, never the people named across all editions.
- **Confirmed, not estimated.** When the source states or names each edition's panel, or states the panel
  size, the average is confirmed and `voter_count_estimated` is false. Panels that vary a little from year
  to year do not make it an estimate, and Shane does not want a list penalised for that. Penalty 18 is for
  an award or list that never says how many people chose (an editors' desk, "the staff"); then the
  auditor estimates one edition's panel the usual way and sets it true. In Shane's words: "we would use that
  penalty when an award does not give a number ever of how many voters."
- **The panel is whoever chooses the winner** (my call, see "Pulitzer lists"). When a jury only shortlists
  and a separate body picks the winner, count that body's voting members, not the jury.
- **Ballot lists and single polls are unchanged.** When every voter helped choose the whole list (one poll,
  or ballots we tallied together), the full count stays.
- **`voter_details` keeps every roster.** Every year's names stay in "Who voted" (the existing never-drop
  rule), and the text says the count is one panel's size and how the average was worked out.

## Approaches

- **A. Prompt and guidance wording (chosen).** Add the rule to the voter-count bullets of the audit prompt
  and to the guidance for penalties 13 and 18, then run `penalties:load_guidance OVERWRITE=1` in production
  after deploy. Two text files plus their tests, the feature doc and a launch-todo step.
- **B. A server-side check on `number_of_voters` for yearly-award lists. Rejected.** A real yearly count can
  be large (the Hugo Award has about 2,000 voters a year, the Strega Prize 643), so nothing on the server
  can tell a lifetime total from a genuine annual vote.

## Lists already fixed

Fixed by hand on 2026-12-03 through the admin MCP `update_admin_list`, outside an audit, so they do not
appear in the lists' audit history (Shane chose this over re-auditing them). Every roster in "Who voted" was
kept, and each now says the count is one panel's size and how the average was worked out.

| List | `number_of_voters` | `voter_count_estimated` |
|---|---|---|
| 1063 International Booker Prize | 55 → 5 (every panel had five) | false |
| 545 PEN/E.O. Wilson | 46 → 3 (51 positions over 16 years, 3.2) | false |
| 24 National Book Award, Fiction | 2,000 → 5 (142 positions over 29 named panels, 4.9) | true → false |
| 19 Booker Prize | 5 (Codex's fix, 282 over 58 years, 4.86) | true → false |
| 31 Pulitzer Prize for History | 14 (Codex's fix, 1,547 over 107 years, 14.46) | true → false |
| 8 Pulitzer Prize for Fiction | 24 → 15 (1,448 over 99 years, 14.63) | true → false |
| 16 Pulitzer Prize for General Nonfiction | 24 → 15 (1,005 over 65 years, 15.46) | true → false |

## Pulitzer lists

A Pulitzer jury recommends three finalists and the Pulitzer Prize Board chooses the winner. Lists 8 and
16 held 24, from an old note: five jurors plus "a nominal 19-member Board", which their own "Who voted"
called "an approximate upper bound across cycles" that "includes seats that can be non-voting". It was
wrong whichever way it is counted: the dean of Columbia's journalism school and the prize administrator do
not vote (2026: 15 of 17 listed members voted), juries have often had three members, and earlier Boards
were smaller.

**My call: count the Board, not the jury.** The Board makes the choice; the jury only shortlists. Codex's
fix to list 31 already counted this way, so the Pulitzer lists now agree. I counted the voting members of
every Board from 1917 through 2026 from `pulitzer.org/board/<year>`, leaving out the journalism dean and the
administrator or Board secretary (1917 is the four documented decision-makers). The counts reproduce list
31's audited decade totals exactly (1,547 over 107 History years), which checks the method. Fiction's
no-award years after 1947 come from its category page (219); 1920, 1941 and 1946 for the Novel prize could
not be checked because the Novel page (261) returned a Cloudflare challenge, but counting them either way
still rounds to 15.

**Still inconsistent: list 32, Pulitzer Prize for Biography** (20, "five jurors plus 15 eligible board
voters" for the latest year only). It is not a lifetime count and was left alone, but under the Board-only
call it would be about 14 or 15.

## Left to the builder

- The exact wording and where it sits in the prompt's voter-count bullets, and in the guidance for 13 and
  18. Keep the rule short, give one example of each case (an award archive naming each year's panel; an
  editors' list that never gives a number), and keep the existing confirmed/estimated wording intact for
  single-edition lists.
- Tests in `test/lib/services/agent_prompts_test.rb` that the prompt carries the rule, and whatever
  guidance test exists for the YAML.
- `docs/features/list-audits.md`: a guidance-changes entry for 13 and 18 like the existing ones.
- `docs/launch-todo.md` §4 step 12: a new sub-step to run `bin/rails penalties:load_guidance OVERWRITE=1`
  after deploy (empty `mismatched` and `missing`), then Refresh Rankings so the fixed lists' weights move.
  Nothing to re-audit for the lists above.
