# Books Navbar Account Menu Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the books desktop navbar's link list from painting over the logo by moving signed-in items into a person-icon account menu and replacing daisyUI's 50/50 navbar split at `lg`+.

**Architecture:** Server-rendered, edge-cacheable markup. The account menu ships hidden inside
`#navbar_my_books`, so the existing `user_list_state_controller` reveals it on sign-in.
`#navbar_members` moves inside it, and `membership_state_controller` reveals it as before. The
shared `authentication_controller` gets one opt-in: on books, the Login button hides when signed
in, and a menu Logout item is wired to `signOut()`.

**Tech Stack:** Rails 8 ERB layout + partial, daisyUI 5.8 (popover-API dropdown), Tailwind 4, Stimulus, Minitest integration tests, Playwright E2E.

**Spec:** `docs/superpowers/specs/2026-12-05-books-navbar-account-menu-design.md`

## Global Constraints

- daisyUI 5 / Tailwind 4 only. Check new markup against `docs/external-libraries/daisyui-llms.txt`
  (`### dropdown`, popover-API syntax). Never use the removed v4 classes listed in AGENTS.md.
- The page HTML stays identical for every visitor: no server-side `signed_in?` branches in the
  layout. Signed-in UI ships hidden and is revealed client-side.
- `#navbar_login_button` keeps its id and keeps writing `data-auth-state`
  (`signed-in`/`signed-out`); E2E waits on it.
- Music, games and movies behavior must not change. Only books markup carries the new opt-in
  attributes.
- Centre links for everyone: Books, Lists, Authors, Categories, News, Support.
- Account menu contents, in order: Profile, Lists, Reading Goals, Import from Goodreads, My
  Rankings, Reviews, Saved Searches, Recommendations; then Members (members only); a divider;
  Logout.
- Mobile drawer (`variant: :vertical`) is untouched.
- Run Rails/yarn commands from `web-app/`. Lint with `bundle exec standardrb`, not rubocop.
- Never commit to `main`. Work on `worktree-books-navbar-account-menu`, and ask before
  pushing or opening a PR.

## Review Focus

1. **Logout while the menu is open.** When the wrapper goes `hidden` after sign-out, the popover
   must not be left floating in the top layer. The Logout handler hides the popover first. Pinned in
   Task 3 (`signing out from the account menu closes it and flips every indicator`).
2. **Members inside a closed popover isn't `:visible`.** The books
   `state-requests.spec.ts` "Members link shows" test asserts `#navbar_members:visible`. On desktop
   that copy now sits inside the closed menu, so the assertion must check the reveal (no `hidden`
   class) instead. Fixed in Task 3.
3. **The search form is hidden at 1024–1279px.** The existing signed-out geometry test measures
   `.navbar-end form` at 1024, which will have no box. Re-pinned in Task 2 against the first
   visible `.navbar-end` child.
4. **Phones, signed in.** The account icon now appears at 390px too. The brand must still clear
   it, and the existing phone overlap tests (320–768) must still pass signed out. Signed in is
   pinned in Task 3 (`at 390px the brand clears the account button`).
5. **Popover positioning in Firefox/WebKit (CSS anchor positioning).** The suite runs Chromium only.
   Task 4 does a one-off check in Firefox and WebKit.

---

### Task 1: Worktree setup and baseline

**Files:** none committed.

- [ ] **Step 1: Copy the five gitignored files from the main checkout**

```bash
cd /home/shane/dev/the-greatest/.claude/worktrees/books-navbar-account-menu
MAIN=$(git worktree list --porcelain | head -1 | cut -d' ' -f2)
cp "$MAIN/.env" .env
cp "$MAIN/web-app/.env" web-app/.env
cp "$MAIN/web-app/config/master.key" web-app/config/master.key
cp "$MAIN/web-app/e2e/.env" web-app/e2e/.env
cp -a "$MAIN/web-app/node_modules" web-app/node_modules
```

- [ ] **Step 2: Baseline the suites this change touches**

Run: `cd web-app && bin/rails db:test:prepare && bin/rails test test/controllers/books/layout_test.rb test/lint/`
Expected: all pass. If anything fails before any change, stop and report it.

---

### Task 2: Navbar markup: account menu, six centre links, layout and search breakpoints

**Files:**
- Create: `web-app/app/views/books/shared/_account_menu.html.erb`
- Modify: `web-app/app/views/books/shared/_nav_links.html.erb` (the `:horizontal` branch of My Books, lines ~55–69, and the Members `<li>`)
- Modify: `web-app/app/views/layouts/books/application.html.erb:71-127` (navbar)
- Test: `web-app/test/controllers/books/layout_test.rb`
- Test: `web-app/e2e/tests/books/nav-drawer.spec.ts` ("Books header fits without overlapping", 1024/1280 block)

**Interfaces:**
- Produces (Task 3 relies on these exact selectors):
  - `nav.navbar .navbar-end #navbar_my_books`: a `<div class="hidden">` wrapper around the menu.
  - `#books-account-menu-button`: `<button class="btn btn-ghost btn-circle" popovertarget="books-account-menu" aria-label="Account menu" style="anchor-name:--books-account-menu">` with an inline person-outline SVG (`aria-hidden="true"`).
  - `#books-account-menu`: `<ul popover id="books-account-menu" class="dropdown dropdown-end menu bg-base-100 rounded-box w-56 p-2 shadow" style="position-anchor:--books-account-menu">`.
  - Inside it: the eight links (plain `link_to`, same paths as the current horizontal My Books
    group), then `<li id="navbar_members" class="hidden">` linking `/members`, then an empty
    `<li aria-hidden="true"></li>` divider, then `<li><button type="button" data-auth-sign-out>Logout</button></li>`.
  - `#navbar_login_button` gains `data-signed-in-display="hidden"`.

- [ ] **Step 1: Write the failing layout tests**

In `layout_test.rb`, replace `"the My Books menu links to recommendations in both nav variants"` with:

```ruby
test "the account menu holds My Books, Members and Logout; the centre holds neither" do
  get "/"

  assert_response :success
  assert_select ".navbar-end #navbar_my_books #books-account-menu a[href='/recommendations']", count: 1
  assert_select "#books-nav-drawer-panel #navbar_my_books a[href='/recommendations']", count: 1
  assert_select "#books-account-menu #navbar_members a[href='/members']", count: 1
  assert_select "#books-account-menu [data-auth-sign-out]", count: 1
  assert_select ".navbar-center #navbar_my_books", count: 0
  assert_select ".navbar-center #navbar_members", count: 0
end

test "the account button opens the menu popover and the login button opts in to hiding" do
  get "/"

  assert_select "#books-account-menu-button[popovertarget=?]", "books-account-menu"
  assert_select "#books-account-menu[popover]"
  assert_select "#navbar_login_button[data-signed-in-display=?]", "hidden"
end
```

- [ ] **Step 2: Run them to verify they fail**

Run: `cd web-app && bin/rails test test/controllers/books/layout_test.rb`
Expected: the two new tests FAIL (no `#books-account-menu`). The other tests pass.

- [ ] **Step 3: Implement the markup**

- `_nav_links.html.erb`: in the `:horizontal` branch, render nothing for My Books. Render the
  Members `<li>` only for `:vertical`. Update the comment above it.
- `_account_menu.html.erb`: the structure from Interfaces. Add a short header comment saying why it
  sits in `#navbar_my_books` (the existing reveal hook) and why it's a popover (Escape and
  outside-click with no JS).
- Layout navbar classes, from `lg` up:
  - `.navbar-start`: `lg:w-auto lg:shrink-0`
  - `.navbar-center`: `lg:flex-1 lg:justify-center`, with no `overflow` (it would clip the Lists
    dropdown)
  - `.navbar-end`: `lg:w-auto lg:shrink-0`
  - Keep the existing `max-lg:` classes.
  - Replace the comment at lines 72–74 with one explaining the measured overlap (441/542/628px
    centre widths).
- Search:
  - Mobile icon link: `md:max-lg:hidden xl:hidden` (shown below md and between lg and xl).
  - Input wrapper: `hidden md:max-lg:block xl:block`.
  - Input width: `w-64` (drop `lg:w-44 xl:w-64`).
- Render the partial after the search, before `#navbar_login_button`. Add
  `data-signed-in-display="hidden"` to the login button.

- [ ] **Step 4: Run the layout tests and lint**

Run: `cd web-app && bin/rails test test/controllers/books/layout_test.rb test/lint/ && bundle exec standardrb`
Expected: all PASS, including `daisyui_v4_classes_test.rb` and `erb_templates_compile_test.rb`.

- [ ] **Step 5: Update the signed-out geometry E2E and run it**

In `nav-drawer.spec.ts`, in the `[1024, 1280]` loop, replace the
`left(page.locator('nav.navbar .navbar-end form'))` operand with
`left(page.locator('nav.navbar .navbar-end > :visible').first())`. Add `1136` and `1224` to the
widths.

Run (after the port check in AGENTS.md; build first with `yarn build:all`, start with `bin/rails server`):
`cd web-app && npx playwright test --config=e2e/playwright.config.ts e2e/tests/books/nav-drawer.spec.ts`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add web-app/app/views/books/shared/_account_menu.html.erb web-app/app/views/books/shared/_nav_links.html.erb web-app/app/views/layouts/books/application.html.erb web-app/test/controllers/books/layout_test.rb web-app/e2e/tests/books/nav-drawer.spec.ts
git commit -m "Books navbar: account menu and a centre that cannot overlap the logo

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: Auth wiring (hide Login, menu Logout) and signed-in/member E2E

**Files:**
- Modify: `web-app/app/javascript/controllers/authentication_controller.js` (`updateNavbarButton`, ~line 265)
- Create: `web-app/e2e/tests/books/account/account-menu.spec.ts` (books-account project, signed-in non-member)
- Create: `web-app/e2e/tests/books/member/account-menu.spec.ts` (books-member project)
- Modify: `web-app/e2e/tests/books/account/my-lists.spec.ts:5-23` (desktop My Books test)
- Modify: `web-app/e2e/tests/books/auth/sign-in-state.spec.ts:29` (sign-out click)
- Modify: `web-app/e2e/tests/books/auth/state-requests.spec.ts:81` (Members assertion)

**Interfaces:**
- Consumes: the Task 2 selectors (`#books-account-menu-button`, `#books-account-menu`, `[data-auth-sign-out]`, `#navbar_login_button[data-signed-in-display="hidden"]`).
- Produces: `updateNavbarButton(signedIn)` behavior:
  - When `navbarButton.dataset.signedInDisplay === 'hidden'`:
    - Toggle the button's `hidden` class on `signedIn`.
    - Always set `onclick = () => this.openModal()`, `textContent = 'Login'` and
      `className = 'btn btn-primary'`, and remove `hidden` when signed out.
    - Always write `dataset.authState`.
  - Otherwise: exactly today's behavior.
  - In both cases, assign every `[data-auth-sign-out]` element's `onclick`, using the property and
    not `addEventListener`, so repeated renders and multiple controller instances don't stack
    handlers. The handler calls `event.currentTarget.closest('[popover]')?.hidePopover()` and then
    `this.signOut(event)`.

- [ ] **Step 1: Write the failing signed-in E2E (`account/account-menu.spec.ts`)**

Tests, all at the default Desktop Chrome viewport unless stated:
- `the account menu lists My Books links in order and hides Members for a non-member`:
  - `expectSignedIn(page)`, then `#navbar_login_button` is hidden.
  - Click `#books-account-menu-button`, then `#books-account-menu` is visible.
  - Its links have text `['Profile','Lists','Reading Goals','Import from Goodreads','My Rankings','Reviews','Saved Searches','Recommendations']`.
  - `#books-account-menu #navbar_members` has class `/hidden/`.
- `Escape closes the account menu`: open it, `page.keyboard.press('Escape')`, then
  `#books-account-menu` is hidden.
- `at 390px the brand clears the account button`:
  - Viewport 390×844, after `data-auth-state` = `signed-in`.
  - The right edge of `nav.navbar .navbar-start a[href="/"]` ≤ the left edge of the first visible
    `.navbar-end` child.
  - The right edge of `#books-account-menu-button` ≤ 390.

The sign-out test can't live here: signing out a stored-state account would invalidate the shared
session for later specs. It goes in `auth/sign-in-state.spec.ts` (Step 3).

- [ ] **Step 2: Write the failing member E2E (`member/account-menu.spec.ts`)**

- `Members appears in the account menu for a member`:
  - Open the menu.
  - `#books-account-menu #navbar_members` is visible and links `/members`.
- `the brand, links and right-hand group clear each other at ${w}px`, for `w` of `[1024, 1136, 1224]`:
  - Wait for `#books-account-menu-button` to be visible.
  - Brand right ≤ left of `.navbar-center > ul > li` first.
  - Last centre `li` right ≤ left of the first visible `.navbar-end` child.

These are the widths where the bug reproduced.

- [ ] **Step 3: Update the three existing specs**

- `my-lists.spec.ts` desktop test:
  - Click `#books-account-menu-button`.
  - Assert the same eight link texts on `#books-account-menu a[href]`, excluding `/members`. Members
    is hidden for this user, so assert on visible links:
    `#books-account-menu li:not(.hidden) > a`.
  - Rename the test to `the account menu is revealed when signed in and orders personal links`.
- `sign-in-state.spec.ts:29`:
  - Replace the click with: click `#books-account-menu-button`, then click
    `#books-account-menu [data-auth-sign-out]`.
  - After `expectSignedOut(page)`, add `await expect(page.locator('#books-account-menu')).toBeHidden();`
    and `await expect(page.locator('#navbar_login_button')).toBeVisible();`.
  - Rename the test to `signing out from the account menu closes it and flips every indicator`.
- `state-requests.spec.ts:81`: replace the `:visible` assertion with
  `await expect(page.locator('nav.navbar #navbar_members')).not.toHaveClass(/\bhidden\b/);`.

- [ ] **Step 4: Run the new and changed specs to verify they fail**

Run: `cd web-app && yarn build && npx playwright test --config=e2e/playwright.config.ts e2e/tests/books/account/account-menu.spec.ts e2e/tests/books/member/account-menu.spec.ts e2e/tests/books/auth/sign-in-state.spec.ts`
Expected: FAIL on the hidden-login-button assertion and on sign-out (Logout isn't wired). The
layout-only assertions may already pass.

- [ ] **Step 5: Implement the `updateNavbarButton` change** as described in Interfaces. Extend the
method's comment to explain the opt-in and why it uses `onclick` assignment.

- [ ] **Step 6: Build and run the books and music auth suites**

Run: `cd web-app && yarn build && npx playwright test --config=e2e/playwright.config.ts --project=books --project=books-account --project=books-member --project=chromium e2e/tests/books e2e/tests/music/auth`
Expected: PASS, including `music/auth/logout.spec.ts`. That spec proves the non-opt-in path is
unchanged.

- [ ] **Step 7: Commit**

```bash
git add web-app/app/javascript/controllers/authentication_controller.js web-app/e2e/tests/books
git commit -m "Books: Logout lives in the account menu; Login hides when signed in

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Cross-browser popover check and full verification

**Files:** none committed, unless the fallback is needed.

- [ ] **Step 1: One-off Firefox and WebKit check**

Write a throwaway Playwright script in the session scratchpad, not the repo. It loads
`https://dev-new.thegreatestbooks.org/` signed in with storage state `web-app/e2e/.auth/books-normal-user.json` (written by the books-user-setup project), at
1280×800, under `firefox` and `webkit` (`npx playwright install firefox webkit` first). It then:
- Clicks `#books-account-menu-button`.
- Asserts the menu's top edge is ≥ the button's bottom edge − 2.
- Asserts the menu's right edge is within 8px of the button's right edge.
- Prints both boxes.

Expected: both browsers pass.

If either fails, convert `_account_menu.html.erb` to the `<details class="dropdown dropdown-end">`
form:
- `<summary>` carries the button classes and `aria-label`.
- The `<ul>` gets `dropdown-content`.
- Change the Task 2 and 3 tests that use `popovertarget`, `[popover]` and Escape to match.
- Record the reason in the partial's comment.

- [ ] **Step 2: Full verification**

Run: `cd web-app && bin/rails test && bundle exec standardrb && bin/rails test:system`
Expected: all green, with no new warning lines.

Run: `cd web-app && yarn test:e2e`, after the port-3000 ownership check.
Expected: all green.

- [ ] **Step 3: Visual check against the bug report**

Take Playwright screenshots of `/` signed in as the member account at 1160×200 and 1024×200, and
signed out at 1024×200, into the scratchpad. Read them and confirm that no text overlaps.

- [ ] **Step 4: Report.** List the commits and say that the branch is unpushed. Ask Shane before
pushing or opening a PR.
