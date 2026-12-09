# Launch Todo Audit Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring `docs/launch-todo.md` in line with production as checked 2026-12-05 to 12-09, and take the Goodreads load and re-import pass out of the weekly loop.

**Architecture:** One file edited in place. Section 4 step numbers never change; a finished step becomes a stub pointing at section 6.

**Tech Stack:** Markdown.

**Spec:** `docs/superpowers/specs/2026-12-08-launch-todo-audit-design.md` (its Findings section holds every number used below).

## Global Constraints

- Section 4 keeps steps 1-34 at the same numbers; section 3 keeps step numbers too (other docs cite "section 3, step 7").
- A finished step's stub reads `N. **<title>.** Done <date>; see section 6.`
- Only numbers from the spec's Findings, or "not recorded"; no status without evidence.
- The doc's own voice: plain sentences, no em dashes, no bold-everything.

## Review Focus

- A reader following section 3 top to bottom never reaches a Goodreads step that cannot find work.
- Every "section 4, step N" reference elsewhere in the file still lands on the step it meant (grep after editing).
- A stub keeps enough in section 6 to run the step again (the command, where its output lands).
- Section 2 has no row still claiming a 2026-11-26 state that changed.
- The stragglers are findable by import id (#837, #845) in both section 5.1 step 4 and section 6.

---

### Task 1: Top, section 2 and section 3

**Files:**
- Modify: `docs/launch-todo.md` (banner lines 10-21, section 2 table, section 3 steps 5-7, section 3.1, section 3.2 intro)

- [ ] **Step 1:** Delete the "Do not run `data_migration:sync`" banner. Change the checked-on line to 2026-12-09.
- [ ] **Step 2:** Rewrite section 2's header date and every row from the spec's Findings. Add rows: "Legacy Goodreads imports" (all 846 loaded; #837 and #845 closed, see section 6), "Match decision queue cleanup" (done 12-05), "Covers" (steps 30-34; sweep off). Discord and MCP rows: done (Shane, 2026-12-06).
- [ ] **Step 3:** Section 3 intro: drop "once the first fixed sync has run". Step 5: keep `apply` + `repair_ratings`. Step 6: replace with "Goodreads: nothing weekly while old-site uploads are paused (all 846 legacy imports loaded on 2026-11-27). If the old site's newest import id ever passes 846, run `goodreads_replay:load` and a re-import pass (3.2)." Step 7: delete the "first run waits for the deploy" sentence.
- [ ] **Step 4:** Section 3.2: title becomes "if a new legacy import appears"; delete the step 0 sentence about the 2026-11-26 pass.
- [ ] **Step 5: Verify** `grep -n "goodreads_replay:load" docs/launch-todo.md` shows no weekly instruction outside 3.2, step 6's conditional, 5.3 and section 6.
- [ ] **Step 6: Commit** `git commit -am "Launch todo: status as of 2026-12-09; Goodreads leaves the weekly loop"`

### Task 2: Section 4, 5.1 and 6

**Files:**
- Modify: `docs/launch-todo.md` (section 4 steps 1-8, 12, 15, 16, 25-29; section 5.1 step 4; section 6)

- [ ] **Step 1:** Stub steps 1-4, 15, 16, 25-29 per the constraint. Step 5 (11 author proposals) and 6 (enrichment) stay open; step 7 becomes "Safe now" with the reason (uploads paused, all imports loaded).
- [ ] **Step 2:** Step 8: add "A run on 2026-11-29 (run `cda894f5`) touched 180 books; no record that `verify_report` was read. Run the report; rerun only if it shows books still to do."
- [ ] **Step 3:** Step 12: replace sub-steps 1-7 with one guidance line (`bin/rails penalties:load_guidance OVERWRITE=1`, expect `overwritten: [13, 18]` on 2026-12-09, empty `mismatched` and `missing`, no refresh needed) plus the open items: penalty 13's public text (exact text from 12.7), list 32 re-audit, penalty 50's 12 re-audits (not recorded).
- [ ] **Step 4:** Section 5.1 step 4: add that legacy #837 (hand-made CSV, no Goodreads ids) and #845 (StoryGraph) are not finished here: legacy calls them complete, and the readers' lists already match legacy.
- [ ] **Step 5:** Section 6: add entries for each stubbed step (command to rerun, where output lands), the second re-import pass (2026-11-27), and the stragglers.
- [ ] **Step 6: Verify** `grep -n "section 4, step\|step [0-9]\+ above" docs/launch-todo.md` and check each target; `grep -c "^[0-9]\+\. " ` section 4 still counts 1-34.
- [ ] **Step 7: Commit** `git commit -am "Launch todo: finished section 4 steps move to section 6; stragglers recorded"`
