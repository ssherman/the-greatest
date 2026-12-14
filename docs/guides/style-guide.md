# Page layout style guide

How a page is laid out on the books site: its width, its header, and the white panels its content
sits on. Three ViewComponents do the work, so a new page gets the layout by using them. Copying a
neighbouring page that uses them gets it right as well.

This covers the account pages (everything in the books account menu) and is the pattern for any new
books page. Music and games have not been moved onto it yet. Many of their pages still add their own
container, and `test/lint/page_container_test.rb` lists them.

For daisyUI markup this guide doesn't cover, `docs/external-libraries/daisyui-llms.txt` is the
reference. It is pinned at the installed version (5.7.x).

## The rules

1. **The layout owns the container.** Every layout wraps the page in
   `<main class="container mx-auto px-4 py-8">`. A view never adds its own `container`, page-level
   `px-*` or `py-*`. `test/lint/page_container_test.rb` fails on a new `container` class.
2. **Every page starts with `PageComponent`**, in one of two shapes:
   - `:wide`: the full layout width. Use it for a grid of many small items, such as book covers,
     or a wide table (My Lists, Saved Searches, My Reviews, Recommendations).
   - `:narrow`: one centered column, `max-w-3xl` (768px). Use it for forms, pages led by text, and
     pages holding a handful of large cards, stacked one per row (Goodreads import, Members, API
     tokens, Reading Goals, My Rankings, every new/edit page). Long lines of prose are hard to
     read, and a form stretched across a wide screen is hard to scan. A few large cards in a wide
     grid fill the left half of the screen and leave the right half empty, so the page looks
     left-aligned.
3. **One header, from `PageHeaderComponent`**: the page's only `<h1>`, a one-line description of
   what the page is for, and the main action on the right.
4. **Content sits on white.** On books the page background is cream (`base-200`) and panels are
   white (`base-100`). Anything a person reads or uses goes on a panel. The only things left on the
   background are the page header, section headings above a panel or grid, and pagination.
5. **Never use `bg-base-200` for a surface.** On books it is the page colour, so the panel
   disappears.

## The components

### `PageComponent`

```erb
<%= render PageComponent.new(shape: :narrow) do %>
  ...
<% end %>
```

It renders one `<div>` with vertical spacing (`space-y-8`) between its children. Any other shape
raises `ArgumentError`. Extra options go onto that `<div>`. That lets a page keep a Stimulus
controller on its outermost element:

```erb
<%= render PageComponent.new(shape: :wide, data: {controller: "user-list-completion"}) do %>
```

### `PageHeaderComponent`

```erb
<%= render PageHeaderComponent.new(title: "Reading Goals",
      description: "Track completed books across any date range.") do |header| %>
  <% header.with_actions do %>
    <%= link_to "New Reading Goal", new_books_my_reading_goal_path, class: "btn btn-primary" %>
  <% end %>
<% end %>
```

- `title:` is the `<h1>`. Long titles wrap (`[overflow-wrap:anywhere]`) instead of overflowing on a
  phone. To give part of the title an id, pass markup:
  `title: tag.span(@list.name, id: "list-name-heading")`.
- `description:` is one line saying what the page is for. Every index page has one.
- Slots: `before_title` holds a back link, `after_title` holds bylines, badges or a share link, and
  `actions` holds buttons, aligned right.

### `PanelComponent`

```erb
<%= render PanelComponent.new(title: "Upload", title_id: "upload") do %>
  ...
<% end %>
```

- It renders a `<section>` with `card bg-base-100 border border-base-300 shadow-sm` and a `card-body`
  inside. `title:` renders an `h2.card-title`. `title_id:` gives that heading an id for
  `aria-labelledby`.
- `tag: :div` / `tag: :article` changes the element. Extra options (`id:`, `data:`, `class:`) go
  onto it. That is how a Turbo Stream target id or a `data-testid` stays on the element that gets
  replaced.
- `padded: false` drops the card body and wraps the content in `overflow-x-auto`, for a table that
  runs edge to edge. It can't take a title.

When the element already exists and wrapping it in a component would mean restructuring, use the
constants instead:

- `PanelComponent::PANEL_CLASSES`: the panel classes, for an element that is already a card with
  its own `card-body`. Examples are the details form on `my_lists/edit` and the sections of the
  ranking form.
- `PanelComponent::SURFACE_CLASSES`: the same white surface without daisyUI's `card`. Use it for a
  block that brings its own padding and layout. `card` is a flex column, and a flex column stretches
  a button sitting directly inside it to full width. The recommendation wizard's step columns use it.

## Common layouts

**Empty states** are a panel with muted text, the same width as the cards it stands in for. On a
multi-column grid, put the empty panel inside the grid so it is one card wide instead of
stretching across the whole row:

```erb
<div class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4">
  <% if lists.any? %>
    <% lists.each do |list| %> ... <% end %>
  <% else %>
    <%= render PanelComponent.new do %>
      <p class="text-base-content/70">You have no lists yet.</p>
    <% end %>
  <% end %>
</div>
```

**Item cards are already white.** A grid of book, list or goal cards is not wrapped in a panel. The
cards are the surface. The shared card components (`Books::CardComponent`,
`UserLists::Dashboard::ListCardComponent`, `Books::ReadingGoals::GoalCardComponent`) also appear on
public pages and other sites, so leave their styling alone.

**Toolbars and filters** (sort buttons, view switchers, a search box, tabs) go in one panel above
the items, as on `my_lists/show` and `my_reviews/index`.

**Tables** go in `PanelComponent.new(padded: false)` and lose any `bg-base-100` of their own.

**Section headings** (`h2` above a group) sit on the background, followed by the panel or grid they
introduce.

**Alerts** (`alert alert-*`) stay alerts. Don't put them in a panel.
