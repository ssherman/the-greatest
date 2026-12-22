# Admin list page: Rankings section

## Why

An admin looking at a list cannot tell which ranking configurations it is on. The default primary
ranking's list table has hundreds of pages and no search, so answering "is *100 Notable Books of
2022* on the main ranking? on the 2022 ranking?" means paging through it. The trigger was approved
(not active) lists: the ranking calculator only counts `active` lists, so an approved list's
placement is easy to misread. (That list turned out to be on no ranking at all in production: its
`covered_year` was never set, so `Services::Lists::PlaceByYear` never placed it.)

## Goal

A "Rankings" card on the shared admin list show page (`Admin::Lists::ShowComponent`, so books,
music and games all get it) that answers, at a glance:

1. which global ranking configurations the list is on, and
2. whether it is actually counted there,

with a Remove button per global ranking.

## Non-goals

- No "add to ranking" from this page (adding stays on the ranking configuration page; for books,
  year placement is driven by `covered_year`).
- No change to how rankings are calculated or to `PlaceByYear`.
- No search on the ranking configuration page's list table.

## Anti-goals

- Never changing a member's own ranking from here. Member-owned rankings get no Remove button.

## Approaches considered

1. **Lazy-loaded Turbo Frame section, modelled on Penalties (chosen).** A new list-scoped index
   route loads the rows into a frame; Remove reuses `Admin::RankedListsController#destroy`, which
   redraws the list page's frame when the request came from there. Consistent with the Penalties
   card beside it, removes in place, one delete action for both pages.
2. Rows rendered inline in the component, Remove reloading the whole page. Fewer pieces, but a
   full reload of a heavy page per removal, and destroy still needs a return-to switch.
3. A separate list-scoped controller. Dropped: duplicates destroy and its domain auth.

## Design

**What it shows**

- Card title "Rankings" with a count badge of global placements.
- If the list is not `active`, one line above the rows: "Not counted: this list is <status>, not
  active." (Rankings only use active lists, `ItemRankings::Calculator`.)
- One row per **global** ranking configuration the list is on: name (linked to that ranking's admin
  page via `Admin::DomainRouting.ranking_configuration_config`), kind (Main for
  `default_primary?`, the year for year rankings, Archived when archived, otherwise plain global),
  the `ranked_lists.weight` (or "-" if not yet computed), and a Remove button (writers only, with a
  turbo confirm naming the ranking).
- Below the rows, when any exist: "Also in N member rankings" (`global: false`), no rows, no
  Remove.
- No placements at all: a plain empty state ("Not on any ranking").
- Order: Main first, then year rankings newest year first, then the rest by name.

**How it's built**

- Route: `resources :ranked_lists, only: [:index]` inside the existing `scope "list/:list_id", as:
  "list"` block → `admin_list_ranked_lists_path(list)`. The existing ranking-scoped index stays.
- `Admin::RankedListsController#index` branches on `params[:list_id]` vs
  `params[:ranking_configuration_id]` (render a separate template, e.g. `list_index`, frame id
  `list_ranked_lists`). Domain auth resolves from the list when `list_id` is present, the same way
  `Admin::ListPenaltiesController#domain_for_auth` does.
- `#destroy`: the list page's Remove form sends `return_to=list`. When present, the turbo stream
  replaces the flash and the `list_ranked_lists` frame (re-rendered for that list) instead of
  `ranked_lists_list` and the add-list modal; the HTML fallback redirects to the list's admin page.
  Without it, behaviour is unchanged.
- Destroy is unchanged otherwise: removing a placement does not trigger a ranking refresh, same as
  today on the ranking configuration page.

**Tests**

- Controller tests: list-scoped index renders for an admin (with global and member placements),
  domain auth denies a user without that domain; destroy with `return_to=list` succeeds and
  returns the list frame stream; destroy without it is unchanged.
- Playwright E2E: open a books list that is on a ranking, see the Rankings card, remove it, see
  the empty state.

## Left to the builder

- Exact markup and labels, within `PanelComponent`-style card conventions already used on the page.
- Whether the "not counted" line also appears when the list is active but the ranking is archived.
