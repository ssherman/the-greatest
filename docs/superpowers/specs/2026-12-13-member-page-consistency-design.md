# Member page consistency and a style guide

## Why

The pages behind the account menu look like they come from different sites. Goodreads import is a
narrow column stuck to the left edge with no panels; Reading Goals mixes half-width cards with a
full-width empty box; Members nests a second container and uses `bg-base-200` panels that vanish
against the books page background; Saved Searches never says what the feature is for. My Rankings
and Recommendations look right.

The cause is structural: there is no shared page shell, so every page picked its own width,
centering, header and panel classes, and new pages copy whichever neighbour they were built from.
Shane wants the pages consistent, and wants every page to sit on white panels — "pages that are just
the background color" are the thing he dislikes. A style guide, linked from AGENTS.md, keeps the
next page from drifting.

## Goals

- One page shell with two shapes, used by every page in scope.
- Every page's content sits on white panels (`bg-base-100`) against the page background.
- One header pattern: title, one-line description, primary action on the right.
- A style guide in `docs/guides/` that documents the components, linked from AGENTS.md and the UI
  Engineer agent.
- A lint test that stops views from adding their own `container mx-auto`.

## Non-goals

- The public pages (book, author, list, category pages, home). Only the account-menu pages and their
  sub-pages are in scope.
- The public profile dashboard (`books/profiles/_dashboard`): shipped recently with its own design.
  `books/my/profiles/show` and `preview` render it and are left alone, apart from the preview banner
  sitting above it.
- The other views that nest a container (roughly 20, outside the account menu). They go on the lint allowlist and are a follow-up.
- Colour or theme changes. Shane is red-green colour blind; this work changes layout and surfaces
  only, using existing theme tokens.
- Admin pages.
- Music and games. Books is the focus; those sites need a separate, larger pass. Shared views
  (`my_lists/*`, `members/show`) change on them as a side effect of fixing books, and the only bar
  there is "not broken".

## Anti-goals

- A style guide of class strings that agents must remember. The guide points at components; copying
  a neighbouring page must produce the right result.
- Changing what any page does. Controllers, routes, forms, Stimulus behaviour and test ids stay as
  they are.

## Constraints

- The layouts already wrap every page in `<main class="container mx-auto px-4 py-8">` (books, music,
  games). Pages must not add another.
- `my_lists/*` and `members/show` also render on music and games, under the `light` and `abyss`
  themes. The components are therefore global (no `Books::` namespace) and use theme tokens only.
  On books the page is `bg-base-200` (cream) and `base-100` is white, so panels contrast by colour;
  on music the page is `base-100`, so panels there read through their `border-base-300` border.
  That is acceptable — music and games polish is out of scope (see Non-goals).
- daisyUI 5.7 / Tailwind 4. Check component markup against `docs/external-libraries/daisyui-llms.txt`.
- Components are created with `bin/rails generate view_component:component <Name>`, which creates the
  test file.
- Existing `data-testid`s and the element roles/labels Playwright targets must survive the move.

## Approaches considered

- **A. Shared components (chosen).** Page wrapper with a shape, page header, white panel. Consistency
  is carried by code, so copying a neighbour gives the right result. Costs touching the outer markup
  of every page in scope.
- **B. Fix classes page by page; document the class strings.** Smallest diff, but nothing stops the
  next page drifting — which is how this happened.
- **C. Layout-level shape switch** (`content_for :page_shape`). Tidy for width only; headers and
  panels stay hand-written.

Shane picked A.

## Design

### Components (names are the builder's call; these are proposals)

**`PageComponent.new(shape: :wide | :narrow)`** — the page's outermost element. Adds no container
and no horizontal padding (the layout owns those).
- `:wide` — full layout width. For pages that are mainly a grid or table of items.
- `:narrow` — `mx-auto max-w-3xl` (768px), centered. For forms and prose-led pages.
- Vertical rhythm between direct children (`space-y-8`).
- Any other shape raises `ArgumentError`.
- Accepts extra HTML attributes so pages can keep `data-controller`, `data-testid` etc. on their
  outer element (`my_lists/show` and `edit` put Stimulus controllers there).

**`PageHeaderComponent.new(title:, description: nil)`** with an optional `actions` slot.
- `<header>` with `flex flex-wrap items-start justify-between gap-4`.
- `<h1 class="text-3xl sm:text-4xl font-bold [overflow-wrap:anywhere]">`.
- Description: `<p class="mt-2 text-base-content/70">`.
- Actions slot on the right (primary button, plus any secondary ones).
- A `title` slot (or block form) for pages whose title carries markup — e.g. `my_lists/show` and
  `saved_searches/show` have breadcrumb-ish lines above the h1. The builder may add a `before_title`
  slot for that rather than force those lines out.

**`PanelComponent.new(title: nil, padded: true)`** — the white surface.
- `card bg-base-100 border border-base-300 shadow-sm` with `card-body`.
- Optional `title` renders as an `h2.card-title`; pages that need a specific heading id for
  `aria-labelledby` pass it through.
- `padded: false` for a panel that wraps a full-bleed table (`overflow-x-auto` inside, no body
  padding), so tables sit in a panel instead of carrying their own `bg-base-100`.

**What goes on white on a wide page (designer's call, settled here):** item cards are themselves
the white surface, so a grid of cards is not wrapped in another panel. Everything else a person reads
or uses goes on white too: a toolbar, tab strip, search or filter form sits in one panel above the
items (`my_reviews/index`, `my_lists/show`, `saved_searches/show`); a bare list of rows
(`my_reviews/index`) goes in a panel. Only the page header and pagination sit on the page
background. The recommendation reason text under each card is left where it is.

**Existing item cards (designer's call):** shared card components (`Books::CardComponent`,
`ListCardComponent`, `GoalCardComponent`) are not restyled, because they also appear on public
pages and the other sites. Cards written inline in an in-scope view (the saved-search cards on
`saved_searches/index`) are brought into line with the panel classes.

**`bg-base-200` cards become panels everywhere in scope (Shane's decision).** On books these are
the page colour, so they don't read as panels. This includes pages Shane otherwise likes:
`recommendations/books/_side_panel`, `_member_pitch`, `_pitch`, `_step_1`–`_step_4`,
`my/ranking_configurations/books/_pitch`, and `developers/tokens/_secret`. The recommendations
book grid itself is unchanged. Wizard headings, lists and forms that currently sit on the page
background go on white too.

Empty states are a `PanelComponent` with muted text. On wide pages whose items are a grid, the empty
panel renders inside the same grid, so it takes one card's width instead of the whole row (this is
the Reading Goals mismatch).

### Page assignments

| File | Shape | Notes |
|---|---|---|
| `books/my/goodreads_imports/index` | narrow | Instructions, upload form and the imports table each go in a panel. |
| `books/my/goodreads_imports/show` | wide | Stats and the rows table in panels. |
| `books/my/reading_goals/index` | narrow | Goal cards stack one per row; empty states the same width. (Changed from wide after review: a few large cards in a wide 2-column grid look left-aligned.) |
| `books/my/reading_goals/new`, `edit` | narrow | `_form` already uses the panel classes; switch to the component. |
| `books/reading_goals/show` | wide | Public goal page reached from "View". |
| `books/my/profiles/settings` | narrow | |
| `books/my/profiles/preview` | — | Only the banner; dashboard untouched. Drop nothing else. |
| `members/show` | narrow | Drop the nested container; `bg-base-200` cards become panels. Music/games too. |
| `developers/tokens/index` | narrow | Drop the nested container; panels. |
| `my_lists/index`, `show` | wide | Drop the nested container. Music/games too. |
| `my_lists/edit` | narrow | Drop the nested container. |
| `my_reviews/index` | wide | Drop the nested container. |
| `my/ranking_configurations/index` | narrow | Ranking cards stack one per row (at most 5 per member). Changed from wide for the same reason. |
| `my/ranking_configurations/show`, `edit`, `new`, `choose_kind` | narrow | Normalise `max-w-2xl` to the narrow shape. |
| `my/ranking_configurations/lists/index` | wide | Currently `max-w-4xl`; it is a list picker. |
| `saved_searches/index`, `show` | wide | Index gains a description (below). |
| `saved_searches/new`, `edit`, `intro` | narrow | Builder checks the criteria form isn't cramped at 768px; if it is, use wide and say so. |
| `recommendations/show` | wide | Drop the nested container; keep the side panel layout. Signed-out state renders `books/_pitch`, which loses its own container. |
| `recommendations/settings` | narrow | Drop the nested container. |
| `recommendations/wizard` | wide | Drop the nested container (currently `max-w-5xl`); keep its centered header. |

Partials (`_form`, `_pitch`, `_notice`, steps) change only where they render their own outer
surface or heading that the components now provide.

### Copy

Every index page gets a one-line description. Saved Searches gets one drawn from the logged-out
intro: roughly "Build a search the quick filters can't express, and keep it to run again." Lists and
Reviews get a line each. Wording is the builder's call; keep it plain and short.

### Lint test

`test/lint/nested_container_test.rb`, modelled on `test/lint/daisyui_v4_classes_test.rb`: scans
`app/views/**` and `app/components/**`, excluding `app/views/layouts/**` and admin, and fails on
`container mx-auto` (either class order). Its allowlist is built from what the code still contains
after this work (roughly 20 files; `recommendations/books/_pitch` is migrated, not allowlisted); the failure message says to use `PageComponent`, not to add an entry.

### Style guide

`docs/guides/style-guide.md`, with a `docs/manifest.yml` entry (`domains: [shared]`). Covers:
- the two shapes and the rule for choosing one (grid of many small items or wide table → wide; form, prose, or a handful of large cards → narrow);
- the three components with a short example each;
- white panels always — no page content directly on the page background;
- empty states, tables inside panels, header actions (primary on the right);
- never add `container mx-auto` (the layout owns it), with a pointer to the lint test;
- a pointer to the daisyUI pin for anything not covered.

AGENTS.md's Frontend section gets one line pointing at it. `.claude/agents/ui-engineer.md` gets the
same pointer in its references, and its stale admin-layout example is not this work's concern.

## Testing

- Component tests for each component (generator creates them): shapes, slots, the `ArgumentError`,
  attribute passthrough.
- The lint test.
- Existing controller tests and Playwright specs for these pages must stay green; they assert
  behaviour and test ids, so a red one means a test id or role was lost in the move.
- No new pages, so no new E2E specs are required.
- Visual check of each page in scope on books before calling it done. Every shared (global-route)
  view in scope also renders on music and games: `my_lists`, `members`, `developers/tokens`,
  `my_reviews`, `saved_searches`, `my/ranking_configurations`. Load each once on music and games to
  confirm nothing is broken; no polish there.

## Left to the builder

Component names and file layout, the slot API details, description copy, and the order pages are
migrated in.
