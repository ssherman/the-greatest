# Penalty 50: books published in one country/language market

Short design (small change). Books only.

## Why

Some lists only admit books **published in one country or language market**, with books from anywhere
eligible once they reached it. Examples: list 794, Aladin, "books published in Korean between 2000 and
2024", translations qualified; list 431, the New York Times, "an English-language edition published in
the United States". This is a real limit on the pool, because great books that were never translated
or published there could not be chosen. It is a much smaller limit than a list of one country's own
literature, so it deserves a small penalty of its own.

Today the audit guidance rules it out. Penalty 15 says "a requirement about where a book was published
or sold ... is not a limit by place", and penalty 6 has a matching exclusion. Both were added on
2026-11-22 (`ad13b8389`) after an early audit charged 431 the location flag plus 6. The 794 audit
(2026-11-30) followed that rule and *removed* `location_specific`, so the list now carries no charge
for the limit.

## Goals

- The audit agent attaches penalty 50 when the source states a publication or edition requirement.
- Penalties 15 and 6 point to 50 for this case instead of saying nothing applies.
- Lists that were already audited and have this requirement get re-audited.

## Non-goals and anti-goals

- **Not** `location_specific`. That flag costs 20 and exempts the list from the western-canon
  penalty (23). A "published in Korean" or "published in the US" list can still be 90% western and
  must keep facing 23. Reusing the flag was rejected for this reason.
- **Not** for an implied market, such as a newspaper's "best books of 2023" that tacitly covers that
  country's releases. These lists already take the one-year time penalty, and the agent has no source
  sentence to quote (the "match, not a fit" rule).
- **Not** for lists limited to books originally written in one language (6), or to books from or about
  a place (15).
- No code change to the weight calculator. Penalty 50 is an ordinary static penalty.

## Approaches considered

1. **New static penalty, about 5 on the main ranking (chosen).** The cost is proportionate, and the
   western-canon check still applies.
2. **Widen `location_specific` in the prompt.** No new penalty needed, but it charges 20 and drops the
   western-canon check. Rejected.
3. **Leave it.** Keeps the 11-22 decision, but leaves a real limit uncharged. Rejected.

## What Shane did / does in production (admin)

- Created penalty 50 on 2026-11-30: `Books::Penalty`, static, name "List: only covers books
  published in 1 specific country/language market", category `list_subject_scope`.
- **Still to do:** set its value to 5 on the books main ranking configuration (it is null today, so
  it costs nothing), and fill the public description. Suggested: "Only books published in one country
  or language market could be chosen. Translations counted, but great books that never reached that
  market were not eligible."

## Code changes

- `web-app/config/penalties/guidance.yml`: add id 50 with the exact production name. Its guidance:
  - Applies when the source states that a book had to be published, or have an edition, in one
    country or one language market, and books from elsewhere qualified (translations allowed).
    Examples: Aladin's Korean poll, the NYT's "English-language edition published in the United States".
  - Not for books from or about a place (15), books originally written in one language (6), or an
    unstated market.
  - Stacks with 8 (8 is about who voted, 50 is about which books qualified) and leaves 23 in force.
- Penalty **15** and penalty **6** guidance: replace the "is not a limit" sentences with "that is
  penalty 50".
- `web-app/config/mcp/books/prompts/list_audit.md.erb`: on the geography line, add that a
  publication/edition requirement is penalty 50, not the flag. Update the matching assertion in
  `test/lib/services/agent_prompts_test.rb`.
- `web-app/test/config/penalty_guidance_file_test.rb`: assert 50 is present.
- `docs/features/list-audits.md`: under "Guidance changes", record 50 and the edits to 6 and 15, with
  the reason (lists 431 and 794).
- `docs/launch-todo.md` (if the list-audit section has a step list): after deploy, run
  `bin/rails penalties:load_guidance OVERWRITE=1` in production. `load_guidance` refuses a name that
  differs, so the YAML name must match production exactly.

## Re-auditing lists already audited

Read the notes on every finished audit (87 verified plus the unverifiable ones) through the admin MCP,
and flag each list whose source or note states a publication/edition requirement. 431 and 794 are known
cases. Shane re-runs Codex's single-list audit on the flagged ids after the deploy and guidance load, so
the agent applies the new rule and leaves a note. Then refresh the books ranking configuration.

Scan of 2026-11-30 (93 lists: 87 verified, 6 unverifiable). Lists whose source states the requirement:

- **No geographic flag, uncharged today:** 794 (Aladin, published in Korean), 431 (NYT, US English
  edition), 951 and 957 (LA Times, published in the US), 356 (The Atlantic, first published in the US),
  1150 (Guardian, published in English, translations eligible; audit 54 detached 6), 187 (BBC, published
  in English), 111 (The Millions, English edition available), 533 (HarperSanFrancisco, first published
  in English).
- **Already `location_specific` for subject or origin, plus an English-availability rule:** 577 (Time
  Out Beijing), 578 (The China Project; audit 78 detached 6), 253 (Calvert Journal). These are two
  separate limits, so 50 can stack with the flag. The agent decides.

Left out: 862 (Atlantic Canada; "published in the region" is one of three alternative criteria, and the
list is already charged 15 + 46), 588 (Booker translated fiction; English translation is the limit
penalty 43 already charges), and the lists limited to books originally written in one language (26,
377, 173, 355, 178, 450), which stay with 6.

## Left to the builder

The exact wording of the guidance and prompt lines, in the house style of the neighbouring entries.
