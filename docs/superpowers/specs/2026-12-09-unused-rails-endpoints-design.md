# Remove two unused Rails endpoints (direct uploads, Action Cable)

Small change. Approved 2026-12-09.

## Intent

The app uploads files only through its own controllers (admin images, news post images, the
Goodreads import form) and broadcasts nothing over a cable. Rails still routes its framework
direct-upload endpoint, the disk service's upload endpoint, and the Action Cable mount at
`/cable`. Endpoints nothing calls are surface with no benefit, so switch them off, and update
`websocket-driver`.

## Goals

- `POST <routes_prefix>/direct_uploads` and `PUT <routes_prefix>/disk/:encoded_token` answer 404
  in every environment.
- Action Cable is not loaded and nothing is mounted at `/cable`.
- `websocket-driver` is on 0.9.2 or later.

## Non-goals

- The Active Storage routes the app does use keep working: the blob and representation proxy
  routes (`resolve_model_to_route = :rails_storage_proxy`, reached through `url_for(image)` and
  `variant(...)`), and the disk service's `GET` route, which serves stored files in test and in a
  development checkout on the disk service.
- No change to storage configuration or the upload controllers.

## Findings that shape the design

- No caller: no `direct_upload` in any form, no `@rails/activestorage` package, no Action Text
  editor (`has_rich_text` / `rich_text_area`).
- `Rails.application.routes_reloader.paths` lists the app's `config/routes.rb` before
  activestorage's, so a route in our file matches first.
- turbo-rails has a `turbo.no_action_cable` initializer that keeps `app/channels` out of eager
  loading when `ActionCable` is undefined. No view calls `turbo_stream_from`, there is no
  `app/channels`, and `test/lint/turbo_cable_test.rb` already guards the JS side.
- The `rails` gem depends on `actioncable`, so `websocket-driver` stays in the lockfile after the
  require is removed; it needs the bump regardless.

## Approaches

1. **Routes in `config/routes.rb` that answer 404 (picked).** Two lines at the top of the file,
   built from `ActiveStorage.routes_prefix`. Simplest, and it sits where someone reading the
   routes will look.
2. A Rack middleware answering 404 for the two paths. Same effect, but tucked away in the
   middleware stack, and route order already lets option 1 work.
3. Override `ActiveStorage::DirectUploadsController`, or set `draw_routes = false` and redraw the
   proxy routes by hand. Both mean maintaining framework internals across Rails upgrades.

## Design

- `config/routes.rb`, top, outside any host constraint: under `ActiveStorage.routes_prefix`,
  `direct_uploads` (all verbs) and `PUT disk/:encoded_token` route to a 404 responder.
- `config/application.rb`: drop `require "action_cable/engine"`. Delete `config/cable.yml` and
  the commented `config.action_cable` line in `config/environments/development.rb`.
- `bundle update websocket-driver --conservative`.
- Tests in `test/integration/unused_framework_endpoints_test.rb`:
  - direct uploads are not routed: a visitor on the music host, a visitor on the books host, and
    a signed-in reader each get 404 and no `ActiveStorage::Blob` is created;
  - the disk upload endpoint is not routed;
  - Action Cable is not mounted: no internal route matches `cable`;
  - control: an admin image upload through `admin/images#create` still succeeds, and the proxied
    blob URL for it still serves.

## Verification

`bin/rails test`, `bundle exec standardrb`, `CI=1 bin/rails zeitwerk:check` (eager loading
without Action Cable), and locally the E2E specs that upload files: `books/admin/news.spec.ts`
and `books/account/goodreads-import.spec.ts`.
