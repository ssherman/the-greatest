# Books navbar: account menu and overlap fix

Date: 2026-12-05 · Size: small change · Status: approved by Shane 2026-12-05

## Why

On the books site the desktop link list draws on top of the logo at common laptop widths. Shane
reported it with a screenshot at about 1160 CSS px (150% Windows scaling) while signed in as a
member.

## Cause (measured)

daisyUI's `.navbar-start` and `.navbar-end` are each `width: 50%`, and `.navbar-center` is
`flex-shrink: 0`. When the centre is wider than the gap the two halves leave, it slides under the
logo. The centre's width depends on sign-in state, because signing in reveals "My Books" and
membership reveals "Members":

| State | Link list | Overlaps between |
|---|---|---|
| Signed out | 441px | none (3px spare at 1024) |
| Signed in | 542px | 1024–1135px |
| Member | 628px | 1024–1223px |

Measured in headless Chromium against the compiled `books.css` with Lora loaded. The measuring
script was a throwaway in the session scratchpad.

## Goals

- The desktop bar (≥1024px) never paints the links over the logo or the search box, in any
  sign-in state.
- The centre links are the same six for everyone: Books, Lists, Authors, Categories, News, Support.
- Signed-in items live in one account menu at the right of the bar.
- daisyUI 5 / Tailwind 4 markup only (checked against `docs/external-libraries/daisyui-llms.txt`).

## Non-goals

- Music and games navbars. They use the same 50/50 navbar and may have the same bug. Check them
  after this ships, as a separate change.
- The Login → signed-in flash on page load. It was cancelled on 2026-08-25. This change neither
  fixes it nor makes it worse.
- The mobile drawer's contents. It keeps its My Books and Members sections as they are.

## Approaches considered

1. **Reuse the existing reveal hooks (chosen).** The account menu ships hidden in the cached layout,
   wrapped in `#navbar_my_books`, so `user_list_state_controller` reveals it with no change.
   `#navbar_members` moves inside it, and `membership_state_controller` reveals it as before. The
   only JS change is a small opt-in in the shared `authentication_controller`. This is the least
   new code, and there stays one way of revealing signed-in UI.
2. A new account-menu Stimulus controller that owns all visibility. Rejected because it repeats
   reveal logic that already exists twice, and three controllers could disagree.
3. Drive visibility from CSS off a JS-stamped signed-in attribute. Rejected because it adds a
   third mechanism for the same job.

Shane chose the account menu over keeping every link in the bar. He left the build approach to
Claude, which picked 1.

## Design

**Bar layout (≥1024px).** Drop daisyUI's 50/50 split at `lg` and up. Start and end take their
content width and don't shrink. The centre takes the remaining space and centres the links within
it. The links can then no longer sit under the logo. If the bar is ever too narrow, the whole bar
overflows instead of overlapping. Don't clip the centre with `overflow`, because that would cut
off the Lists dropdown. The phone layout below `lg`, where the start flexes and the brand
truncates, is unchanged.

**Search.** Below `md`: the icon link (as today). `md` to `lg`: the input (as today). `lg` to `xl`:
the icon link. `xl` and up: the input. With six links this leaves about 150px spare at 1024px.

**Account menu** (in `.navbar-end`, after search, at every width):
- The trigger is a `btn btn-ghost btn-circle` with a person outline icon and
  `aria-label="Account menu"`.
- It is a daisyUI 5 popover dropdown: `popovertarget` plus `anchor-name` on the button, and
  `class="dropdown dropdown-end menu …" popover` with `position-anchor` on the list. The popover
  API gives Escape and outside-click dismissal with no JS, which the `<details>` variant does not.
- The whole thing is wrapped in `<div id="navbar_my_books" class="hidden">`.
- Contents, in order: the eight My Books links (same order as today), `#navbar_members`
  (hidden), a divider, then Logout.

**Centre links.** The `:horizontal` variant of `books/shared/_nav_links` drops its My Books group
and its Members item. The `:vertical` (drawer) variant is untouched.

**Login button / Logout.** `#navbar_login_button` stays: it reads "Login" and opens the modal, and
it keeps the id and `data-auth-state` that E2E relies on. Add an opt-in attribute on books only
(e.g. `data-signed-in-display="hidden"`). When it is present, `updateNavbarButton` toggles the
button's `hidden` class and still writes `data-auth-state`, instead of rewriting its label, class
and onclick. `updateNavbarButton` also wires every `[data-auth-sign-out]` element's click to
`this.signOut()`, because the menu's Logout sits outside the controller's element. Music, games
and movies don't carry the attribute and behave exactly as before.

## Tests to change or add

- `test/controllers/books/layout_test.rb`: the My Books assertions move from `.navbar-center` to
  the account menu. Assert the centre has no My Books or Members.
- `e2e/tests/books/account/my-lists.spec.ts`: the desktop My Books test opens the account menu.
- `e2e/tests/books/auth/sign-in-state.spec.ts`: sign-out opens the account menu and clicks Logout.
- `e2e/support/sign-in-state.ts` should keep working, because `#navbar_my_books:visible` is now
  the menu wrapper. Verify.
- New E2E guard: at 1024, 1136 and 1224px, signed in as a member, the bounding boxes of the brand,
  the centre list and the end group must not intersect. This is what keeps the bug from coming
  back.
- New E2E: the account menu opens, Escape closes it, and Members appears only for a member.

## Left to the builder

- The exact Tailwind classes for the layout and the search breakpoints.
- The opt-in attribute's name.
- The person icon's SVG.
- Verifying that the popover dropdown positions correctly in Firefox and WebKit (CSS anchor
  positioning). If it doesn't, fall back to the `<details>` dropdown and note why.
