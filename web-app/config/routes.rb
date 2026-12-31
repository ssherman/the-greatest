Rails.application.routes.draw do
  # rails_icons preview UI is only useful in development
  mount RailsIcons::Engine, at: "/rails_icons" if Rails.env.development?

  # The app uploads files through its own controllers and never uses Active
  # Storage's direct uploads, so its two upload endpoints answer 404. These
  # match first because this file is drawn before Active Storage's routes. The
  # disk service's GET route and the blob proxy and redirect routes stay.
  not_found = ->(_env) { [404, {"content-type" => "text/plain"}, ["Not Found"]] }
  scope ActiveStorage.routes_prefix do
    match "direct_uploads", to: not_found, via: :all
    put "disk/:encoded_token", to: not_found
  end

  # Music domain routes (scoped within domain constraint)
  constraints DomainConstraint.new(Rails.application.config.domains[:music]) do
    # All music routes are prefixed with 'music_' for route helpers to avoid
    # conflicts when other domains (games, movies) add similar resources
    scope as: "music" do
      # Lists overview. Submission moved to the shared ListSubmissionsController,
      # routed just below -- outside this `as: "music"` scope on purpose,
      # because that scope prefixes explicit `as:` names too and the shared
      # controller's helpers must match every other domain's unprefixed
      # new_<domain>_list_submission_path / <domain>_list_submission_thanks_path
      # shape.
      resources :lists, only: [:index], controller: "music/lists"

      # Search
      get "search", to: "music/searches#index"
    end

    # Deliberately NOT inside the (/rc/:ranking_configuration_id) scope further
    # down, and constrained to html, for the same reason the corrections
    # routes further down are: ListSubmissionsController never calls
    # load_ranking_configuration, so an rc-prefixed or .json URL would render
    # 200 for any value of that segment, and every distinct value is another
    # Cloudflare cache key and another full render at origin. The router
    # rejects them before a controller is involved.
    get "lists/new", to: "list_submissions#new", as: :new_music_list_submission,
      constraints: {format: /html/}
    get "lists/thanks", to: "list_submissions#thanks", as: :music_list_submission_thanks,
      constraints: {format: /html/}

    # Artist rankings (outside rc scope - always uses default primary configs for both albums and songs)
    get "artists", to: "music/artists/ranked_items#index", as: :artists
    get "artists/page/:page", to: "music/artists/ranked_items#index", as: :artists_page, constraints: {page: /\d+/}

    # Category pages (outside rc scope - always uses default primary configs for both artists and albums)
    get "categories/:id", to: "music/categories#show", as: :music_category

    # DELIBERATELY OUTSIDE the (/rc/:ranking_configuration_id) scope below -- see
    # the books block for the full reasoning. The short version: these pages are
    # edge-cached for a day, they show record fields rather than rankings, and an
    # unconstrained optional path segment in front of a cached page is an
    # unbounded supply of distinct cache keys, every one of them a MISS that
    # renders at origin. That is the flood that took the legacy page down.
    #
    # correctable_type comes from route defaults, never from a param: #new then
    # has no user input to validate at all. Same shared controller as books and
    # games.
    get "album/:slug/suggest-correction", to: "corrections#new",
      defaults: {correctable_type: "Music::Album"}, as: :music_album_correction,
      constraints: {format: /html/}

    # Same cacheable-GET shape as the form above, nested under the same
    # /suggest-correction prefix so robots.txt's existing
    # "Disallow: /*/suggest-correction" rule (unanchored, so it matches this
    # path too) covers it without a second rule.
    get "album/:slug/suggest-correction/thanks", to: "corrections#thanks",
      defaults: {correctable_type: "Music::Album"}, as: :music_album_correction_thanks,
      constraints: {format: /html/}

    # All music routes with optional ranking configuration parameter
    scope "(/rc/:ranking_configuration_id)" do
      # Album routes
      get "albums", to: "music/albums/ranked_items#index", as: :albums
      get "albums/page/:page", to: "music/albums/ranked_items#index", as: :albums_page, constraints: {page: /\d+/}
      get "albums/export", to: "music/albums/ranked_items#export", as: :albums_export, format: true, constraints: {format: /csv/}
      get "albums/lists", to: "music/albums/lists#index", as: :music_albums_lists
      get "albums/lists/page/:page", to: "music/albums/lists#index", as: :music_albums_lists_page, constraints: {page: /\d+/}
      get "albums/lists/:id", to: "music/albums/lists#show", as: :music_album_list
      get "albums/lists/:id/page/:page", to: "music/albums/lists#show", as: :music_album_list_page, constraints: {page: /\d+/}
      get "albums/categories/:id", to: "music/albums/categories#show", as: :music_album_category
      get "albums/categories/:id/page/:page", to: "music/albums/categories#show", as: :music_album_category_page, constraints: {page: /\d+/}
      # Year-filtered albums (must come before :id to avoid treating "1990s" as a slug)
      get "albums/since/:year", to: "music/albums/ranked_items#index", as: :albums_since_year,
        constraints: {year: /\d{4}/}, defaults: {year_mode: "since"}
      get "albums/since/:year/page/:page", to: "music/albums/ranked_items#index", as: :albums_since_year_page,
        constraints: {year: /\d{4}/, page: /\d+/}, defaults: {year_mode: "since"}
      get "albums/through/:year", to: "music/albums/ranked_items#index", as: :albums_through_year,
        constraints: {year: /\d{4}/}, defaults: {year_mode: "through"}
      get "albums/through/:year/page/:page", to: "music/albums/ranked_items#index", as: :albums_through_year_page,
        constraints: {year: /\d{4}/, page: /\d+/}, defaults: {year_mode: "through"}
      get "albums/:year", to: "music/albums/ranked_items#index", as: :albums_by_year,
        constraints: {year: /\d{4}(s|-\d{4})?/}
      get "albums/:year/page/:page", to: "music/albums/ranked_items#index", as: :albums_by_year_page,
        constraints: {year: /\d{4}(s|-\d{4})?/, page: /\d+/}
      get "album/:slug", to: "music/albums#show", as: :album

      # Song routes
      get "songs", to: "music/songs/ranked_items#index", as: :songs
      get "songs/page/:page", to: "music/songs/ranked_items#index", as: :songs_page, constraints: {page: /\d+/}
      get "songs/export", to: "music/songs/ranked_items#export", as: :songs_export, format: true, constraints: {format: /csv/}
      get "songs/lists", to: "music/songs/lists#index", as: :music_songs_lists
      get "songs/lists/page/:page", to: "music/songs/lists#index", as: :music_songs_lists_page, constraints: {page: /\d+/}
      get "songs/lists/:id", to: "music/songs/lists#show", as: :music_song_list
      get "songs/lists/:id/page/:page", to: "music/songs/lists#show", as: :music_song_list_page, constraints: {page: /\d+/}
      # Year-filtered songs (must come before :id to avoid treating "1990s" as a slug)
      get "songs/since/:year", to: "music/songs/ranked_items#index", as: :songs_since_year,
        constraints: {year: /\d{4}/}, defaults: {year_mode: "since"}
      get "songs/since/:year/page/:page", to: "music/songs/ranked_items#index", as: :songs_since_year_page,
        constraints: {year: /\d{4}/, page: /\d+/}, defaults: {year_mode: "since"}
      get "songs/through/:year", to: "music/songs/ranked_items#index", as: :songs_through_year,
        constraints: {year: /\d{4}/}, defaults: {year_mode: "through"}
      get "songs/through/:year/page/:page", to: "music/songs/ranked_items#index", as: :songs_through_year_page,
        constraints: {year: /\d{4}/, page: /\d+/}, defaults: {year_mode: "through"}
      get "songs/:year", to: "music/songs/ranked_items#index", as: :songs_by_year,
        constraints: {year: /\d{4}(s|-\d{4})?/}
      get "songs/:year/page/:page", to: "music/songs/ranked_items#index", as: :songs_by_year_page,
        constraints: {year: /\d{4}(s|-\d{4})?/, page: /\d+/}
      get "song/:slug", to: "music/songs#show", as: :song

      # Artist routes
      get "artists/categories/:id", to: "music/artists/categories#show", as: :music_artist_category
      get "artists/categories/:id/page/:page", to: "music/artists/categories#show", as: :music_artist_category_page, constraints: {page: /\d+/}
      get "artists/:id", to: "music/artists#show", as: :artist
    end

    # Admin interface for music domain
    namespace :admin, module: "admin/music" do
      root to: "dashboard#index"

      resources :news_topics
      resources :news_posts do
        collection do
          post :preview
        end
      end

      # MusicBrainz search endpoints (shared across admin features)
      scope :musicbrainz, controller: "musicbrainz_search", as: "musicbrainz" do
        get :artists
      end

      # Ranking configuration routes must come BEFORE the resource routes
      # to prevent friendly_id from treating "ranking_configurations" as a slug
      namespace :artists do
        resources :ranking_configurations do
          member do
            post :execute_action
          end
          collection do
            post :index_action
          end
        end
      end

      namespace :albums do
        resources :ranking_configurations do
          member do
            post :execute_action
          end
          collection do
            post :index_action
          end
        end

        resources :lists do
          resource :wizard, only: [:show], controller: "list_wizard" do
            get "step/:step", action: :show_step, as: :step
            get "step/:step/status", action: :step_status, as: :step_status
            post "step/:step/advance", action: :advance_step, as: :advance_step
            post "step/:step/back", action: :back_step, as: :back_step
            post "save_html", action: :save_html, as: :save_html
            post "reparse", action: :reparse, as: :reparse
            post "restart", action: :restart
            get "musicbrainz_release_search", to: "list_items_actions#musicbrainz_release_search", as: :musicbrainz_release_search
          end

          resources :items, controller: "list_items_actions", only: [] do
            member do
              get "modal/:modal_type", action: :modal, as: :modal
              post :verify
              post :skip
              patch :metadata
              post :re_enrich
              post :manual_link
              post :link_musicbrainz_release
              post :link_musicbrainz_artist
              post :link_musicbrainz_url
              post :queue_import
              delete :destroy
            end

            collection do
              post :bulk_verify
              post :bulk_skip
              delete :bulk_delete
            end
          end
        end
      end

      namespace :songs do
        resources :ranking_configurations do
          member do
            post :execute_action
          end
          collection do
            post :index_action
          end
        end

        resources :lists do
          resource :wizard, only: [:show], controller: "list_wizard" do
            get "step/:step", action: :show_step, as: :step
            get "step/:step/status", action: :step_status, as: :step_status
            post "step/:step/advance", action: :advance_step, as: :advance_step
            post "step/:step/back", action: :back_step, as: :back_step
            post "save_html", action: :save_html, as: :save_html
            post "reparse", action: :reparse, as: :reparse
            post "restart", action: :restart
            get "musicbrainz_recording_search", to: "list_items_actions#musicbrainz_recording_search", as: :musicbrainz_recording_search
          end

          resources :items, controller: "list_items_actions", only: [] do
            member do
              get "modal/:modal_type", action: :modal, as: :modal
              post :verify
              post :skip
              patch :metadata
              post :re_enrich
              post :manual_link
              post :link_musicbrainz_recording
              post :link_musicbrainz_artist
              post :link_musicbrainz_url
              post :queue_import
              delete :destroy
            end

            collection do
              post :bulk_verify
              post :bulk_skip
              delete :bulk_delete
            end
          end
        end
      end

      resources :artists do
        resources :album_artists, only: [:create], shallow: true
        resources :song_artists, only: [:create], shallow: true
        resources :category_items, only: [:index, :create], controller: "/admin/category_items"
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        member do
          post :execute_action
        end
        collection do
          post :import_from_musicbrainz
          post :bulk_action
          post :index_action
          get :search
        end
      end

      resources :albums do
        resources :album_artists, only: [:create], shallow: true
        resources :category_items, only: [:index, :create], controller: "/admin/category_items"
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        member do
          post :execute_action
        end
        collection do
          post :bulk_action
          get :search
        end
      end

      resources :album_artists, only: [:update, :destroy]

      resources :songs do
        resources :song_artists, only: [:create], shallow: true
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        member do
          post :execute_action
        end
        collection do
          post :bulk_action
          get :search
        end
      end

      resources :song_artists, only: [:update, :destroy]

      # Shared controller, routed per domain -- same shape as corrections. The
      # domain comes from the host, so the index scopes to this domain's parents.
      resources :ai_chats, only: [:index, :show], controller: "/admin/ai_chats"

      resources :categories do
        collection do
          get :search
        end
      end

      # Shared controller, routed per domain -- same shape as descriptions and
      # category items. The domain comes from the route, so the index can scope to
      # this domain's correctable types.
      resources :corrections, only: [:index, :show], controller: "/admin/corrections" do
        member do
          post :apply
          post :reject
          post :resolve
        end
        collection do
          post :bulk_reject
        end
      end

      # Import finder audit (docs/features/import-finder.md): shared base
      # controllers subclassed per domain, like reviews.
      resources :match_decisions, only: [:index, :show] do
        member do
          post :review
          post :recheck
        end
      end
      resources :duplicate_candidates, only: [:index] do
        member do
          post :dismiss
          post :merge
        end
      end

      resources :contact_messages, only: [:index, :show], controller: "/admin/contact_messages" do
        member do
          post :resolve
        end
      end
    end
  end
  require "sidekiq/web"
  require "sidekiq/cron/web"

  # Fails closed when either SIDEKIQ_ADMIN_* variable is blank; see SidekiqWebAuth.
  Sidekiq::Web.use(Rack::Auth::Basic) do |username, password|
    SidekiqWebAuth.authenticate(username, password)
  end
  mount Sidekiq::Web => "/sidekiq-admin"

  post "auth/sign_in"
  post "auth/sign_out"
  post "auth/check_provider"

  # Stripe webhooks. Deliberately outside every domain constraint: Stripe posts to
  # one URL and the host is whatever the endpoint was registered with.
  post "webhooks/stripe", to: "webhooks/stripe#create"

  # User-list endpoints — global (non-domain-constrained), JSON-only.
  # The state endpoint is scoped to Current.domain via the controller.
  get "user_list_state", to: "user_list_state#show", as: :user_list_state

  # Per-item review state — global (non-domain-constrained), JSON-only, never cached.
  get "review_state", to: "review_state#show", as: :review_state

  # Uncached, no database query. Serves every edge-cached public form: a cached
  # page's <meta name="csrf-token"> belongs to whoever populated the cache.
  #
  # /correction_token is kept because corrections form pages are edge-cached for
  # 24 hours and already-cached copies still point at it. Removing it would make
  # those pages fall back to null_session, which works, but silently loses
  # attribution for signed-in submitters until the cache turns over.
  get "form_token", to: "form_token#show", as: :form_token
  get "correction_token", to: "form_token#show", as: :correction_token
  resources :corrections, only: [:create]

  # Uncached, no database query. Exists so the edge-cached footer form can get a
  # token that belongs to the caller's session, and the signed-in visitor's own
  # email, without either being baked into cacheable HTML.
  get "contact_state", to: "contact_state#show", as: :contact_state
  resources :contact_messages, only: [:create]

  # One global POST for all three domains: it is never cached, and the domain
  # comes from the host through Current.domain regardless. One route means the
  # honeypot, both rate limits and the registry check are wired in one place.
  post "list_submissions", to: "list_submissions#create", as: :list_submissions

  # Review writes — global (non-domain-constrained), Turbo Stream, never cached.
  post "reviews", to: "reviews#create", as: :reviews
  patch "reviews/:id", to: "reviews#update", as: :review
  delete "reviews/:id", to: "reviews#destroy"
  post "user_lists", to: "user_lists#create", as: :user_lists
  post "user_lists/:user_list_id/items",
    to: "user_list_items#create",
    as: :user_list_items
  delete "user_lists/:user_list_id/items/:id",
    to: "user_list_items#destroy",
    as: :user_list_item
  patch "user_list_items/:id/completion",
    to: "user_list_items#update_completion",
    as: :user_list_item_completion

  # Type-scoped typeahead for the "add item from list page" search box (02e).
  # Signed-in, never cached; scoped by listable_type (e.g. Music::Album).
  get "listable_search", to: "listable_searches#index", as: :listable_search

  # My Lists read surface (Phase A) — global, never cached, per-domain layout
  # resolved from Current.domain in the controller. index is owner-only; show
  # serves HTML + CSV to the owner or any viewer when the list is public (404s
  # otherwise via UserList.visible_to).
  get "my/lists", to: "my_lists#index", as: :my_lists
  post "my/lists", to: "my_lists#create"
  get "my/lists/:id", to: "my_lists#show", as: :my_list
  get "my/lists/:id/page/:page", to: "my_lists#show", as: :my_list_page, constraints: {page: /\d+/}
  get "my/lists/:id/edit", to: "my_lists#edit", as: :edit_my_list
  get "my/lists/:id/edit/page/:page", to: "my_lists#edit", as: :edit_my_list_page, constraints: {page: /\d+/}
  patch "my/lists/:id", to: "my_lists#update"
  delete "my/lists/:id", to: "my_lists#destroy"
  # Row writes on the Edit page; all answer Turbo Streams that morph the rows.
  patch "my/lists/:id/items/:item_id/position", to: "my_list_items#move", as: :move_my_list_item
  delete "my/lists/:id/items/:item_id", to: "my_list_items#destroy", as: :my_list_item
  post "my/lists/:id/items/restore", to: "my_list_items#restore", as: :restore_my_list_item

  # My Reviews (personal ratings library) -- global, never cached, per-domain
  # layout resolved from Current.domain in the controller. 404s on a domain with
  # no reviewable types (Reviews::Registry) rather than rendering an empty page.
  get "my/reviews", to: "my_reviews#index", as: :my_reviews
  get "my/reviews/page/:page", to: "my_reviews#index", as: :my_reviews_page, constraints: {page: /\d+/}

  # Membership -- global (non-domain-constrained) like /my/lists and /searches:
  # one membership covers every site, so there is one set of URLs served on
  # every host, with the layout resolved from Current.domain in the controller.
  get "membership", to: "membership#show", as: :membership
  get "membership/thanks", to: "membership#thanks", as: :membership_thanks
  post "membership/checkout", to: "membership#checkout", as: :membership_checkout
  post "membership/donate", to: "membership#donate", as: :membership_donate
  post "membership/portal", to: "membership#portal", as: :membership_portal

  # The members' area -- the first thing behind the paywall.
  get "members", to: "members#show", as: :members

  # News -- like /membership and /my/lists, one controller and one set of
  # views serve every site, with the layout resolved from Current.domain in
  # the controller. Unlike those, the routes ARE domain-constrained: the
  # feature is only built for books, music and games, and without this
  # constraint the global routes also matched on the movies host, serving an
  # edge-cached, indexable page for a site that is otherwise just a
  # placeholder root. DomainConstraint#initialize splits on "," and each
  # config.domains value may itself be a comma-separated list, so joining the
  # three with "," composes correctly.
  #
  # The topic route is declared BEFORE the slug route, and "topic" is a
  # friendly_id reserved word, so no post can ever claim /news/topic.
  #
  # Order matters: /page/1 must precede the generic /page/:page.
  #
  # Every route declares the formats it serves. Only the bare index has an rss
  # representation; the paginated and topic-filtered paths share #index, so
  # without their own constraint /news/page/2.rss and /news/topic/x.rss would
  # each serve the WHOLE feed from a scoped URL -- an edge-cached page whose
  # contents contradict its path. Measured before constraining: an
  # unrepresentable format was a 406, and becomes a 404 once the route stops
  # matching. No news slug contains a dot (checked against all 31 live rows),
  # so no real URL loses its trailing segment to the format parser.
  constraints DomainConstraint.new(
    [:books, :music, :games].map { |domain| Rails.application.config.domains[domain] }.join(",")
  ) do
    get "news", to: "news_posts#index", as: :news, defaults: {format: :html},
      constraints: {format: /html|rss/}
    get "news/page/1", to: redirect("/news", status: 301)
    get "news/page/:page", to: "news_posts#index", as: :news_page,
      constraints: {page: /[1-9]\d*/, format: /html/}
    get "news/topic/:topic_slug/page/1", to: redirect("/news/topic/%{topic_slug}", status: 301)
    get "news/topic/:topic_slug", to: "news_posts#index", as: :news_topic, constraints: {format: /html/}
    get "news/topic/:topic_slug/page/:page", to: "news_posts#index", as: :news_topic_page,
      constraints: {page: /[1-9]\d*/, format: /html/}
    get "news/:slug", to: "news_posts#show", as: :news_post, constraints: {format: /html/}
  end

  # robots.txt for every host, movies included (each served the old static
  # file). Deliberately unconstrained and above the per-domain catch-alls so no
  # domain block can shadow it. The rules are in app/views/robots/show.text.erb.
  get "robots.txt", to: "robots#show", format: false, defaults: {format: :text}

  # Per-host sitemaps. The index is /sitemap.xml; each source is split into
  # /sitemaps/<source>-<page>.xml files. format: false keeps ".xml" part of the
  # literal path (the format is defaulted), and the source constraint admits
  # underscores so /sitemaps/album_lists-2.xml splits at the last hyphen.
  constraints DomainConstraint.new(
    [:books, :music, :games].map { |domain| Rails.application.config.domains[domain] }.join(",")
  ) do
    get "sitemap.xml", to: "sitemaps#index", as: :sitemap, format: false, defaults: {format: :xml}
    get "sitemaps/:source-:page.xml", to: "sitemaps#show", as: :sitemap_file, format: false,
      defaults: {format: :xml}, constraints: {source: /[a-z_]+/, page: /[1-9]\d*/}
  end

  # Privacy and deletion policies. One company, one policy, so like /news these
  # are one controller and one set of views for every site, with the layout
  # resolved from Current.domain -- and domain-constrained the same way, since
  # the fourth host is a placeholder and should not serve an edge-cached,
  # indexable page.
  #
  # The paths are the legacy site's, unchanged: it has served /privacy_policy
  # and /deletion_policy for years, Facebook's app settings point a data
  # deletion URL at the latter, and both are the kind of link that is recorded
  # once somewhere and never revisited.
  #
  # html only. These have no json or rss representation, and without the
  # constraint /privacy_policy.rss is a 406 from an edge-cached path rather than
  # a clean 404 -- the same reasoning as the news routes above.
  constraints DomainConstraint.new(
    [:books, :music, :games].map { |domain| Rails.application.config.domains[domain] }.join(",")
  ) do
    get "privacy_policy", to: "pages#privacy", as: :privacy_policy, constraints: {format: /html/}
    get "deletion_policy", to: "pages#deletion", as: :deletion_policy, constraints: {format: /html/}
  end

  # The API contract, on every real host, unauthenticated and edge-cacheable:
  # the one /api/ path that SHOULD cache. Served outside Api::V1::BaseController
  # (which authenticates) -- see Api::V1::OpenapiController.
  constraints DomainConstraint.new(
    [:books, :music, :games].map { |domain| Rails.application.config.domains[domain] }.join(",")
  ) do
    get "api/v1/openapi", to: "api/v1/openapi#show", as: :api_v1_openapi,
      defaults: {format: :json}, constraints: {format: :json}
  end

  # The public API's two pages. /developers is documentation: identical for
  # every visitor, edge-cached like the policy pages, and it lists only the
  # endpoints THIS host serves (Api::OpenapiDocument.for_host). /developers/tokens
  # is where a member mints and revokes tokens: members only, never cached, and
  # its writes answer in Turbo Streams (Developers::TokensController). Global
  # routes with a per-domain layout, domain-constrained like /news for the same
  # reason. No header nav item (spec D14): the links in are the footer and the
  # /members card.
  constraints DomainConstraint.new(
    [:books, :music, :games].map { |domain| Rails.application.config.domains[domain] }.join(",")
  ) do
    get "developers", to: "developers#show", as: :developers, constraints: {format: /html/}
    namespace :developers do
      resources :tokens, only: [:index, :create, :destroy]
      resources :connections, only: [:destroy]
    end
  end

  # Legacy books URL. ~15 years of inbound links point at /support.
  get "support", to: redirect("/membership", status: 301)

  # Compatibility alias: the books site (and earlier Greatest sites) link to a
  # user list at /user_lists/:id. Point it at the same show action — owner or
  # any viewer when the list is public, per UserList.visible_to — so those URLs
  # keep working once books migrates onto this app. (The POST create and nested
  # item routes below are distinct verbs/paths and don't conflict.)
  # The legacy site's index/new have no equivalent here, so they land on the
  # dashboard; edit lands on the Edit list page. `new` must be
  # declared before `:id` or the wildcard swallows it.
  get "user_lists", to: redirect("/my/lists", status: 301)
  get "user_lists/new", to: redirect("/my/lists", status: 301)
  get "user_lists/:id/edit", to: redirect("/my/lists/%{id}/edit", status: 301), constraints: {id: /\d+/}
  get "user_lists/:id", to: "my_lists#show", as: :user_list
  get "user_lists/:id/page/:page", to: "my_lists#show", as: :user_list_page, constraints: {page: /\d+/}

  # Legacy review URLs from the books site. GET "reviews" does not collide with
  # the POST "reviews" create route above -- different verbs.
  get "reviews", to: redirect("/my/reviews", status: 301)
  get "reviews/account_required", to: redirect("/my/reviews", status: 301)

  # Saved searches -- global, never cached, per-domain layout resolved from
  # Current.domain in the controller. index is owner-only; show serves the
  # owner or any viewer when the search is public (404s otherwise via
  # SavedSearch.visible_to). The write actions are increment 6: a route
  # pointing at an action that does not exist yet is a 500, not a 404, and
  # `searches/new` falls through to a clean 404 while :id stays \d+-constrained.
  get "searches", to: "saved_searches#index", as: :saved_searches
  get "searches/page/1", to: redirect("/searches", status: 301)
  get "searches/page/:page", to: "saved_searches#index", as: :saved_searches_page,
    constraints: {page: /\d+/}

  # Write surface (increment 6). `new` is declared before `:id` deliberately:
  # Rails tries routes in declaration order, and the day `:id` is loosened to
  # admit a slug, a `searches/:id` above this would swallow GET /searches/new.
  get "searches/new", to: "saved_searches#new", as: :new_saved_search
  # The saved-search form's taxonomy pickers (JSON only). Declared alongside
  # `searches/new`, above `searches/:id`: declaration order is what keeps a
  # future-loosened :id constraint from swallowing these paths, same as new.
  get "searches/categories", to: "saved_searches/categories#index", as: :saved_search_categories
  get "searches/languages", to: "saved_searches/languages#index", as: :saved_search_languages
  get "searches/countries", to: "saved_searches/countries#index", as: :saved_search_countries
  post "searches", to: "saved_searches#create"
  get "searches/:id/edit", to: "saved_searches#edit", as: :edit_saved_search,
    constraints: {id: /\d+/}
  patch "searches/:id", to: "saved_searches#update", constraints: {id: /\d+/}
  put "searches/:id", to: "saved_searches#update", constraints: {id: /\d+/}
  delete "searches/:id", to: "saved_searches#destroy", constraints: {id: /\d+/}

  # CSV export (spec §9). Same visibility as show but sign-in only (via
  # CsvExportable), and not an execution. `format: true` makes the extension
  # mandatory and the constraint pins it to .csv, so /export alone 404s.
  # Declared above `searches/:id`, like the other sub-paths.
  get "searches/:id/export", to: "saved_searches#export", as: :export_saved_search,
    format: true, constraints: {id: /\d+/, format: /csv/}

  # show serves the owner or any viewer when the search is public, including
  # anonymous, and 404s everything else via SavedSearch.visible_to.
  get "searches/:id", to: "saved_searches#show", as: :saved_search,
    constraints: {id: /\d+/}
  get "searches/:id/page/1", to: redirect("/searches/%{id}", status: 301),
    constraints: {id: /\d+/}
  get "searches/:id/page/:page", to: "saved_searches#show", as: :saved_search_page,
    constraints: {id: /\d+/, page: /\d+/}

  # Recommendations (spec 2026-10-07 §2): one controller for every host; the
  # domain comes from Current.domain and a host with no registry entry 404s.
  # `search` and `settings` are declared before `wizard/:step` on purpose.
  get "recommendations", to: "recommendations#show", as: :recommendations
  get "recommendations/search", to: "recommendations#search", as: :recommendations_search
  get "recommendations/settings", to: "recommendations#settings", as: :recommendations_settings
  post "recommendations/settings", to: "recommendations#update_settings"
  post "recommendations/reset", to: "recommendations#reset", as: :recommendations_reset
  get "recommendations/wizard/:step", to: "recommendations#wizard", as: :recommendations_wizard, constraints: {step: /[1-4]/}

  # Legacy `scope "(/v/:view_type)" { resources :searches }`. These 301 rather
  # than rendering: increment 5 dropped the view switcher, so grid, table and
  # the bare path all resolve to the same card grid and a redirect costs the
  # reader nothing while saving two duplicate URLs and two code paths. The page
  # number carries through -- an approximation either way, since legacy's grid
  # and table paged at 120 and this pages at 50.
  get "v/:view_type/searches", to: redirect("/searches", status: 301),
    constraints: {view_type: /grid|table/}
  get "v/:view_type/searches/:id", to: redirect("/searches/%{id}", status: 301),
    constraints: {view_type: /grid|table/, id: /\d+/}
  get "v/:view_type/searches/:id/page/:page",
    to: redirect("/searches/%{id}/page/%{page}", status: 301),
    constraints: {view_type: /grid|table/, id: /\d+/, page: /\d+/}

  # My Rankings -- user-owned ranking configurations. Global routes like
  # /searches: the controller resolves the domain from Current.domain through
  # RankingConfigurations::Registry and 404s on a domain with no entry. Every
  # route here is owner-only and never cached; the public view of a
  # configuration is its /rc/:id page on the domain's own routes.
  get "my/rankings", to: "my/ranking_configurations#index", as: :my_ranking_configurations
  get "my/rankings/new", to: "my/ranking_configurations#new", as: :new_my_ranking_configuration
  post "my/rankings", to: "my/ranking_configurations#create"
  get "my/rankings/:id", to: "my/ranking_configurations#show", as: :my_ranking_configuration,
    constraints: {id: /\d+/}
  get "my/rankings/:id/edit", to: "my/ranking_configurations#edit", as: :edit_my_ranking_configuration,
    constraints: {id: /\d+/}
  patch "my/rankings/:id", to: "my/ranking_configurations#update", constraints: {id: /\d+/}
  put "my/rankings/:id", to: "my/ranking_configurations#update", constraints: {id: /\d+/}
  patch "my/rankings/:id/details", to: "my/ranking_configurations#update_details",
    as: :details_my_ranking_configuration, constraints: {id: /\d+/}
  delete "my/rankings/:id", to: "my/ranking_configurations#destroy", constraints: {id: /\d+/}
  post "my/rankings/:id/refresh", to: "my/ranking_configurations#refresh",
    as: :refresh_my_ranking_configuration, constraints: {id: /\d+/}
  get "my/rankings/:id/state", to: "my/ranking_configurations#state",
    as: :state_my_ranking_configuration, constraints: {id: /\d+/}

  get "my/rankings/:ranking_configuration_id/lists", to: "my/ranking_configurations/lists#index",
    as: :my_ranking_configuration_lists, constraints: {ranking_configuration_id: /\d+/}
  get "my/rankings/:ranking_configuration_id/lists/search", to: "my/ranking_configurations/lists#search",
    as: :search_my_ranking_configuration_lists, constraints: {ranking_configuration_id: /\d+/}
  post "my/rankings/:ranking_configuration_id/lists", to: "my/ranking_configurations/lists#create",
    constraints: {ranking_configuration_id: /\d+/}
  post "my/rankings/:ranking_configuration_id/lists/add_missing", to: "my/ranking_configurations/lists#add_missing",
    as: :add_missing_my_ranking_configuration_lists, constraints: {ranking_configuration_id: /\d+/}
  delete "my/rankings/:ranking_configuration_id/lists/:list_id", to: "my/ranking_configurations/lists#destroy",
    as: :my_ranking_configuration_list, constraints: {ranking_configuration_id: /\d+/, list_id: /\d+/}

  # Domain-specific roots using Default controllers
  constraints DomainConstraint.new(Rails.application.config.domains[:music]) do
    get "rankings", to: "music/default#rankings", as: :music_rankings
    root to: "music/default#index", as: :music_root
  end

  constraints DomainConstraint.new(Rails.application.config.domains[:movies]) do
    root to: "movies/default#index", as: :movies_root
  end

  constraints DomainConstraint.new(Rails.application.config.domains[:books]) do
    # Public API, books resources. JSON only: `defaults` means no extension is
    # needed, `constraints` means /api/v1/books.xml matches nothing (a routing
    # 404, not a 406). Domain comes from the host, like everything else.
    # Spec: docs/superpowers/specs/2026-09-12-public-api-framework-design.md
    namespace :api, defaults: {format: :json}, constraints: {format: :json} do
      # The MCP endpoint (spec: docs/superpowers/specs/2026-11-02-mcp-server-design.md).
      # It sits under /api/ for the edge's existing treatment of API paths; the edge
      # rules live in the private the-greatest-cloudflare repo. GET and DELETE
      # answer 405: no streams, no sessions.
      post "mcp", to: "mcp#create", as: :mcp
      match "mcp", to: "mcp#method_not_allowed", via: [:get, :delete]

      # The admin tools are a separate endpoint so their descriptions never
      # reach a member's client: /api/mcp lists only the public document (D3).
      post "mcp/admin", to: "mcp_admin#create", as: :mcp_admin
      match "mcp/admin", to: "mcp_admin#method_not_allowed", via: [:get, :delete]

      namespace :v1 do
        scope module: :books do
          resources :books, only: [:index, :show], param: :slug
          get "books/:slug/lists", to: "book_lists#index", as: :book_lists
          get "books/:slug/similar", to: "similar_books#index", as: :similar_books
          resources :authors, only: [:index, :show], param: :slug
          get "authors/:slug/books", to: "author_books#index", as: :author_books
          get "ranking_configurations/:ranking_configuration_id/authors/:slug/books", to: "author_books#index",
            as: :ranking_configuration_author_books, constraints: {ranking_configuration_id: /\d+/}
          get "categories", to: "categories#index"
          get "categories/:slug", to: "categories#show", as: :category
          get "categories/:slug/books", to: "category_books#index", as: :category_books
          resources :ranking_configurations, only: [:index, :show], constraints: {id: /\d+/}
          get "ranking_configurations/:ranking_configuration_id/books", to: "books#index",
            as: :ranking_configuration_books, constraints: {ranking_configuration_id: /\d+/}
          get "ranking_configurations/:ranking_configuration_id/books/:slug", to: "books#show",
            as: :ranking_configuration_book, constraints: {ranking_configuration_id: /\d+/}
          get "ranking_configurations/:ranking_configuration_id/books/:slug/lists", to: "book_lists#index",
            as: :ranking_configuration_book_lists, constraints: {ranking_configuration_id: /\d+/}
          get "ranking_configurations/:ranking_configuration_id/categories/:slug/books", to: "category_books#index",
            as: :ranking_configuration_category_books, constraints: {ranking_configuration_id: /\d+/}
          resources :lists, only: [:index, :show], constraints: {id: /\d+/}
          get "ranking_configurations/:ranking_configuration_id/lists", to: "lists#index",
            as: :ranking_configuration_lists, constraints: {ranking_configuration_id: /\d+/}
          get "ranking_configurations/:ranking_configuration_id/lists/:id", to: "lists#show",
            as: :ranking_configuration_list, constraints: {ranking_configuration_id: /\d+/, id: /\d+/}
          get "lists/:list_id/items", to: "list_items#index", as: :list_items, constraints: {list_id: /\d+/}
          get "search/books", to: "book_searches#index", as: :search_books
          get "discover/books", to: "discover_books#index", as: :discover_books
          get "search/authors", to: "author_searches#index", as: :search_authors
          get "search/categories", to: "category_searches#index", as: :search_categories
          get "countries", to: "countries#index"
          get "languages", to: "languages#index"
          get "penalties", to: "penalties#index"

          # The token holder's own lists (library scopes), not a catalogue.
          scope "my", module: :my, as: :my do
            get "lists", to: "lists#index", as: :lists
            post "lists", to: "lists#create"
            patch "lists/:list", to: "lists#update"
            delete "lists/:list", to: "lists#destroy"
            get "lists/:list/books", to: "list_books#index", as: :list_books
            post "lists/:list/books", to: "list_books#create"
            patch "lists/:list/books/:slug", to: "list_books#update", as: :list_book
            delete "lists/:list/books", to: "list_books#destroy"
            get "books/:slug/lists", to: "book_lists#index", as: :book_lists

            # The token holder's own rankings (books:rankings:write for changes).
            get "ranking_configurations", to: "ranking_configurations#index", as: :ranking_configurations
            post "ranking_configurations", to: "ranking_configurations#create"
            get "ranking_configurations/:id", to: "ranking_configurations#show", as: :ranking_configuration, constraints: {id: /\d+/}
            patch "ranking_configurations/:id", to: "ranking_configurations#update", constraints: {id: /\d+/}
            delete "ranking_configurations/:id", to: "ranking_configurations#destroy", constraints: {id: /\d+/}
            post "ranking_configurations/:id/lists", to: "ranking_configuration_lists#create", constraints: {id: /\d+/}
            delete "ranking_configurations/:id/lists", to: "ranking_configuration_lists#destroy", constraints: {id: /\d+/}
            get "ranking_configurations/:id/available_lists", to: "ranking_configuration_lists#available", constraints: {id: /\d+/}
            post "ranking_configurations/:id/refresh", to: "ranking_configuration_lists#refresh", constraints: {id: /\d+/}
          end
        end

        # The mobile app's own endpoints, for app credentials only (their
        # contract, config/api/v1/app_openapi.yaml, needs none). Not under
        # `scope module: :books`: they are about the caller, not the catalogue.
        namespace :app do
          get "openapi", to: "openapi#show"
          post "guest", to: "guests#create"
          post "session", to: "sessions#create"
          delete "session", to: "sessions#destroy"
          post "sign_in_hint", to: "sign_in_hints#create"
          get "me", to: "me#show"
        end

        # Admin API: needs a books:admin:* scope. Its contract is
        # config/api/v1/admin_openapi.yaml, served only from
        # /api/v1/admin/openapi.json, never from the public document.
        namespace :admin do
          get "openapi", to: "openapi#show"
          # Outside `scope module: :books`: the corrections queue is not a books controller, and its
          # scopes follow the request's domain.
          post "corrections", to: "corrections#create"
          post "corrections/claims", to: "corrections#claim"
          get "corrections/:id", to: "corrections#show", constraints: {id: /\d+/}
          post "corrections/:id/resolve", to: "corrections#resolve", constraints: {id: /\d+/}
          post "corrections/:id/reject", to: "corrections#reject", constraints: {id: /\d+/}
          post "corrections/:id/skip", to: "corrections#skip", constraints: {id: /\d+/}
          scope module: :books do
            get "news_posts", to: "news_posts#index"
            get "news_posts/:id", to: "news_posts#show", constraints: {id: /\d+/}
            post "news_posts", to: "news_posts#create"
            patch "news_posts/:id", to: "news_posts#update", constraints: {id: /\d+/}
            post "news_posts/:id/publish", to: "news_posts#publish", constraints: {id: /\d+/}
            post "news_posts/:id/unpublish", to: "news_posts#unpublish", constraints: {id: /\d+/}
            get "news_topics", to: "news_posts#topics"
            get "books", to: "books#index"
            get "authors", to: "authors#index"
            get "books/:id", to: "books#show", constraints: {id: /\d+/}
            get "authors/:id", to: "authors#show", constraints: {id: /\d+/}
            post "authors", to: "authors#create"
            patch "books/:id", to: "books#update", constraints: {id: /\d+/}
            patch "authors/:id", to: "authors#update", constraints: {id: /\d+/}
            delete "authors/:id", to: "authors#destroy", constraints: {id: /\d+/}
            get "duplicate_candidates", to: "duplicate_candidates#index"
            post "duplicate_candidates/claims", to: "duplicate_candidates#claim"
            get "duplicate_candidates/:id", to: "duplicate_candidates#show", constraints: {id: /\d+/}
            post "duplicate_candidates/:id/skip", to: "duplicate_candidates#skip", constraints: {id: /\d+/}
            post "duplicate_candidates/:id/merge", to: "duplicate_candidates#merge", constraints: {id: /\d+/}
            post "duplicate_candidates/:id/dismiss", to: "duplicate_candidates#dismiss", constraints: {id: /\d+/}
            get "match_decisions", to: "match_decisions#index"
            post "match_decisions/claims", to: "match_decisions#claim"
            get "match_decisions/:id", to: "match_decisions#show", constraints: {id: /\d+/}
            post "match_decisions/:id/skip", to: "match_decisions#skip", constraints: {id: /\d+/}
            post "match_decisions/:id/review", to: "match_decisions#review", constraints: {id: /\d+/}
            post "match_decisions/:id/reject_link", to: "match_decisions#reject_link", constraints: {id: /\d+/}
            post "match_decisions/:id/restore_link", to: "match_decisions#restore_link", constraints: {id: /\d+/}
            get "repair_verdicts", to: "repair_verdicts#index"
            post "repair_verdicts/bulk_approve", to: "repair_verdicts#bulk_approve"
            get "repair_verdicts/:id", to: "repair_verdicts#show", constraints: {id: /\d+/}
            post "repair_verdicts/:id/approve", to: "repair_verdicts#approve", constraints: {id: /\d+/}
            post "repair_verdicts/:id/reject", to: "repair_verdicts#reject", constraints: {id: /\d+/}
            post "repair_verdicts/:id/correct", to: "repair_verdicts#correct", constraints: {id: /\d+/}
            get "agent_queues", to: "agent_queues#index"
            get "enrichment_queues", to: "enrichment_queues#index"
            get "enrichment_queues/:type", to: "enrichment_queues#show", constraints: {type: /[a-z_]+/}
            post "enrichment_queues/:type/claims", to: "enrichment_queues#claim", constraints: {type: /[a-z_]+/}
            post "enrichment_items/:id/submit", to: "enrichment_items#submit", constraints: {id: /\d+/}
            post "enrichment_items/:id/skip", to: "enrichment_items#skip", constraints: {id: /\d+/}
            get "book_submissions", to: "book_submissions#index"
            post "book_submissions", to: "book_submissions#create"
            post "book_submissions/claims", to: "book_submissions#claim"
            get "book_submissions/:id", to: "book_submissions#show", constraints: {id: /\d+/}
            post "book_submissions/:id/details", to: "book_submissions#details", constraints: {id: /\d+/}
            post "book_submissions/:id/skip", to: "book_submissions#skip", constraints: {id: /\d+/}
            post "book_submissions/:id/approve", to: "book_submissions#approve", constraints: {id: /\d+/}
            post "book_submissions/:id/merge", to: "book_submissions#merge", constraints: {id: /\d+/}
            post "book_submissions/:id/reject", to: "book_submissions#reject", constraints: {id: /\d+/}
            get "books/:id/identifiers", to: "identifiers#book_index", constraints: {id: /\d+/}
            get "authors/:id/identifiers", to: "identifiers#author_index", constraints: {id: /\d+/}
            get "identifiers", to: "identifiers#lookup"
            get "books/:id/descriptions", to: "descriptions#book_index", constraints: {id: /\d+/}
            get "authors/:id/descriptions", to: "descriptions#author_index", constraints: {id: /\d+/}
            post "books/:id/descriptions", to: "descriptions#book_create", constraints: {id: /\d+/}
            post "authors/:id/descriptions", to: "descriptions#author_create", constraints: {id: /\d+/}
            patch "descriptions/:id", to: "descriptions#update", constraints: {id: /\d+/}
            post "descriptions/:id/prefer", to: "descriptions#prefer", constraints: {id: /\d+/}
            delete "descriptions/:id", to: "descriptions#destroy", constraints: {id: /\d+/}
            post "books/:id/identifiers", to: "identifiers#book_create", constraints: {id: /\d+/}
            post "books/:id/cover", to: "book_covers#create", constraints: {id: /\d+/}
            post "books/:id/origin", to: "book_origins#create", constraints: {id: /\d+/}
            post "authors/:id/identifiers", to: "identifiers#author_create", constraints: {id: /\d+/}
            delete "books/:id/identifiers/:identifier_id", to: "identifiers#book_destroy", constraints: {id: /\d+/, identifier_id: /\d+/}
            delete "authors/:id/identifiers/:identifier_id", to: "identifiers#author_destroy", constraints: {id: /\d+/, identifier_id: /\d+/}
            get "books/:id/identifier_rejections", to: "identifier_rejections#index", constraints: {id: /\d+/}
            delete "books/:id/identifier_rejections/:rejection_id", to: "identifier_rejections#destroy", constraints: {id: /\d+/, rejection_id: /\d+/}
            get "categories", to: "categories#index"
            get "categories/:id", to: "categories#show", constraints: {id: /\d+/}
            post "categories", to: "categories#create"
            patch "categories/:id", to: "categories#update", constraints: {id: /\d+/}
            post "categories/:id/merge", to: "categories#merge", constraints: {id: /\d+/}
            delete "categories/:id", to: "categories#destroy", constraints: {id: /\d+/}
            get "lists", to: "lists#index"
            post "lists", to: "lists#create"
            get "lists/:id", to: "lists#show", constraints: {id: /\d+/}
            patch "lists/:id", to: "lists#update", constraints: {id: /\d+/}
            get "lists/:id/items", to: "list_items#index", constraints: {id: /\d+/}
            post "lists/:id/items", to: "list_items#create", constraints: {id: /\d+/}
            patch "list_items/:id", to: "list_items#update", constraints: {id: /\d+/}
            delete "list_items/:id", to: "list_items#destroy", constraints: {id: /\d+/}
            post "lists/:id/penalties", to: "list_penalties#create", constraints: {id: /\d+/}
            delete "lists/:id/penalties/:penalty_id", to: "list_penalties#destroy", constraints: {id: /\d+/, penalty_id: /\d+/}
            post "fetch_page", to: "fetch_pages#create"
            get "open_library/record", to: "open_library_lookups#record"
            get "open_library/editions", to: "open_library_lookups#editions"
            get "open_library/author_works", to: "open_library_lookups#author_works"
            get "open_library/identifier", to: "open_library_lookups#identifier"
            post "list_audits", to: "list_audits#start"
            post "list_audits/:id/finish", to: "list_audits#finish", constraints: {id: /\d+/}
            post "list_audits/:id/release", to: "list_audits#release", constraints: {id: /\d+/}
            post "list_intakes/claims", to: "list_intakes#claim"
            post "list_intakes/:id/reject", to: "list_intakes#reject", constraints: {id: /\d+/}
            post "list_intakes/:id/skip", to: "list_intakes#skip", constraints: {id: /\d+/}
            post "list_intakes/:id/renew", to: "list_intakes#renew", constraints: {id: /\d+/}
            get "penalties", to: "penalties#index"
            get "series", to: "series#index"
            get "series/:id", to: "series#show", constraints: {id: /\d+/}
            post "series", to: "series#create"
            patch "series/:id", to: "series#update", constraints: {id: /\d+/}
            delete "series/:id", to: "series#destroy", constraints: {id: /\d+/}
            post "series/:id/merge", to: "series#merge", constraints: {id: /\d+/}
            post "series/:id/books", to: "series_books#create", constraints: {id: /\d+/}
            patch "series/:id/books/:book_id", to: "series_books#update", constraints: {id: /\d+/, book_id: /\d+/}
            delete "series/:id/books/:book_id", to: "series_books#destroy", constraints: {id: /\d+/, book_id: /\d+/}
            post "books/merge_undos", to: "merge_undos#create"
            post "books/:id/merge", to: "book_merges#create", constraints: {id: /\d+/}
            post "authors/:id/merge", to: "author_merges#create", constraints: {id: /\d+/}
            post "books/:id/categories", to: "book_categories#create", constraints: {id: /\d+/}
            delete "books/:id/categories/:category_id", to: "book_categories#destroy", constraints: {id: /\d+/, category_id: /\d+/}
            post "authors/:id/categories", to: "author_categories#create", constraints: {id: /\d+/}
            delete "authors/:id/categories/:category_id", to: "author_categories#destroy", constraints: {id: /\d+/, category_id: /\d+/}
            post "books/:id/authors", to: "book_authors#create", constraints: {id: /\d+/}
            patch "books/:id/authors/:author_id", to: "book_authors#update", constraints: {id: /\d+/, author_id: /\d+/}
            delete "books/:id/authors/:author_id", to: "book_authors#destroy", constraints: {id: /\d+/, author_id: /\d+/}
          end
        end
      end
    end

    # OAuth discovery for the MCP endpoint (spec D3, D8). The protected-resource
    # document is served at the root and at the RFC 9728 path-suffixed location
    # for each registered resource, drawn from the registry.
    get ".well-known/oauth-authorization-server", to: "oauth/metadata#authorization_server",
      format: false
    get ".well-known/oauth-protected-resource", to: "oauth/metadata#protected_resource",
      defaults: {resource_key: "mcp"}, format: false
    ::Oauth::Resources::ALL.each_value do |resource|
      get resource.metadata_path.delete_prefix("/"), to: "oauth/metadata#protected_resource",
        defaults: {resource_key: resource.key}, format: false
    end

    # Dynamic Client Registration (RFC 7591, spec D6).
    post "api/oauth/register", to: "oauth/registrations#create", defaults: {format: :json}, format: false

    # The token endpoint and revocation (spec D11). Public clients: a bare
    # client_id, PKCE for the proof.
    post "api/oauth/token", to: "oauth/tokens#create", defaults: {format: :json}, format: false
    post "api/oauth/revoke", to: "oauth/tokens#revoke", defaults: {format: :json}, format: false

    # The authorize page (spec D4). One URL: GET shows the screen, POST is
    # Approve, DELETE is Deny. HTML only, and on the books host because only
    # books has an MCP endpoint.
    get "oauth/authorize", to: "oauth/authorizations#new", as: :oauth_authorize, format: false
    post "oauth/authorize", to: "oauth/authorizations#create", format: false
    delete "oauth/authorize", to: "oauth/authorizations#destroy", format: false

    get "my/profile", to: "books/my/profiles#show", as: :books_my_profile
    get "my/profile/settings", to: "books/my/profiles#settings", as: :books_my_profile_settings
    patch "my/profile/settings", to: "books/my/profiles#update_settings"
    get "my/profile/preview", to: "books/my/profiles#preview", as: :books_my_profile_preview
    get "my/password", to: "books/my/passwords#show", as: :books_my_password
    get "profiles/:id", to: "books/profiles#show", as: :books_profile, constraints: {id: /\d+/}, format: false
    get "my/reading-goals", to: "books/my/reading_goals#index", as: :books_my_reading_goals
    get "my/reading-goals/new", to: "books/my/reading_goals#new", as: :new_books_my_reading_goal
    post "my/reading-goals", to: "books/my/reading_goals#create"
    get "my/reading-goals/:id/edit", to: "books/my/reading_goals#edit", as: :edit_books_my_reading_goal,
      constraints: {id: /\d+/}
    patch "my/reading-goals/:id", to: "books/my/reading_goals#update", as: :books_my_reading_goal,
      constraints: {id: /\d+/}
    delete "my/reading-goals/:id", to: "books/my/reading_goals#destroy", constraints: {id: /\d+/}

    get "my/goodreads-import", to: "books/my/goodreads_imports#index", as: :books_my_goodreads_imports
    post "my/goodreads-import", to: "books/my/goodreads_imports#create"
    get "my/goodreads-import/:id", to: "books/my/goodreads_imports#show", as: :books_my_goodreads_import,
      constraints: {id: /\d+/}
    get "my/goodreads-import/:id/page/:page", to: "books/my/goodreads_imports#show", as: :books_my_goodreads_import_page,
      constraints: {id: /\d+/, page: /\d+/}
    patch "my/goodreads-import/:id", to: "books/my/goodreads_imports#update", constraints: {id: /\d+/}
    get "my/goodreads-import/:id/progress", to: "books/my/goodreads_imports#progress",
      as: :progress_books_my_goodreads_import, constraints: {id: /\d+/}

    get "my/lists/:list_id/book-submissions", to: "books/my/book_submissions#index",
      as: :books_my_list_book_submissions, constraints: {list_id: /\d+/}
    post "my/lists/:list_id/book-submissions", to: "books/my/book_submissions#create",
      constraints: {list_id: /\d+/}
    post "my/book-submissions/:id/cancel", to: "books/my/book_submissions#cancel",
      as: :cancel_books_my_book_submission, constraints: {id: /\d+/}
    post "my/book-submissions/:id/dismiss", to: "books/my/book_submissions#dismiss",
      as: :dismiss_books_my_book_submission, constraints: {id: /\d+/}

    get "reading_goal_state/:id", to: "books/reading_goal_state#show", as: :books_reading_goal_state,
      constraints: {id: /\d+/}
    get "reading_goals", to: redirect("/my/reading-goals", status: 301)
    get "reading_goals/new", to: redirect("/my/reading-goals/new", status: 301)
    get "reading_goals/:id/edit", to: redirect("/my/reading-goals/%{id}/edit", status: 301), constraints: {id: /\d+/}
    get "reading_goals/:id/page/1", to: redirect("/reading_goals/%{id}", status: 301), constraints: {id: /\d+/}
    get "reading_goals/:id/page/:page", to: "books/reading_goals#show", as: :books_reading_goal_page,
      constraints: {id: /\d+/, page: /[1-9]\d*/}
    get "reading_goals/:id", to: "books/reading_goals#show", as: :books_reading_goal, constraints: {id: /\d+/}

    # Admin interface for books domain
    namespace :admin, module: "admin/books", as: "admin_books" do
      root to: "dashboard#index"

      resources :books do
        resources :editions, shallow: true do
          member do
            post :set_default
          end
          resources :images, only: [:index, :create], controller: "/admin/images"
          resources :credits, only: [:create]
        end
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        resources :book_authors, only: [:create]
        resources :book_relationships, only: [:create]
        resources :credits, only: [:create]
        resources :category_items, only: [:index, :create], controller: "/admin/category_items"
        resources :workflow_runs, only: [:index]
        resources :identifiers, only: [:index]
        resources :alternate_titles, only: [:index]
        member do
          post :execute_action
        end
        collection do
          get :search
        end
      end

      resources :workflows, only: [:index, :show]
      resources :book_authors, only: [:update, :destroy]
      resources :buy_links, only: [:update]
      resources :book_relationships, only: [:update, :destroy]
      resources :credits, only: [:update, :destroy]
      resources :author_relationships, only: [:update, :destroy]
      resources :authors do
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        resources :author_relationships, only: [:create]
        resources :category_items, only: [:index, :create], controller: "/admin/category_items"
        resources :workflow_runs, only: [:index]
        resources :books, only: [:index], controller: "author_books"
        member do
          post :execute_action
        end
        collection do
          get :search
        end
      end

      resources :series do
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        resources :series_books, only: [:create]
      end
      resources :series_books, only: [:update, :destroy] do
        member do
          post :make_representative
        end
      end

      resources :categories do
        collection do
          get :search
        end
        member do
          post :merge
        end
        resources :books, only: [:index], controller: "category_books"
      end

      resources :lists do
        member do
          post :return_to_queue
        end
        # The list wizard core (books list wizard spec §1).
        resource :wizard, only: [:show], controller: "list_wizard" do
          get "step/:step", action: :show_step, as: :step
          get "step/:step/status", action: :step_status, as: :step_status
          post "step/:step/advance", action: :advance_step, as: :advance_step
          post "step/:step/back", action: :back_step, as: :back_step
          post "save_content", action: :save_content, as: :save_content
          post "reparse", action: :reparse, as: :reparse
          post "rematch", action: :rematch, as: :rematch
          post "restart", action: :restart
          post "rows/:row_id/link", action: :link_row, as: :link_row
          post "rows/:row_id/create", action: :create_row, as: :create_row
          post "rows/:row_id/create_from_text", action: :create_row_from_text, as: :create_row_from_text
          post "rows/:row_id/edit", action: :edit_row, as: :edit_row
          post "rows/:row_id/remove", action: :remove_row, as: :remove_row
        end
      end

      resources :reviews, only: [:index, :show, :destroy]

      # Shared controller, routed per domain -- same shape as corrections. The
      # domain comes from the host, so the index scopes to this domain's parents.
      resources :ai_chats, only: [:index, :show], controller: "/admin/ai_chats"

      # Shared controller, routed per domain -- same shape as descriptions and
      # category items. The domain comes from the route, so the index can scope to
      # this domain's correctable types.
      resources :corrections, only: [:index, :show], controller: "/admin/corrections" do
        member do
          post :apply
          post :reject
          post :resolve
        end
        collection do
          post :bulk_reject
        end
      end

      # Import finder audit (docs/features/import-finder.md): shared base
      # controllers subclassed per domain, like reviews.
      resources :match_decisions, only: [:index, :show] do
        member do
          post :review
          post :recheck
          post :reject
          post :restore
          post :return_to_queue
        end
      end
      resources :duplicate_candidates, only: [:index] do
        member do
          post :dismiss
          post :merge
          post :return_to_queue
        end
      end
      # The Goodreads replay's findings (Goodreads import spec §12.7).
      resources :goodreads_imports, only: [:index, :show] do
        member do
          post :approve
          post :reject
          post :rerun
          post :promote_record
          post :delete_record
        end
        collection do
          post :bulk_approve
        end
      end
      resources :alternate_titles, only: [] do
        collection do
          get :review
        end
        member do
          post :keep
          post :remove
          post :restore
        end
      end
      resources :repair_verdicts, only: [:index, :show] do
        member do
          post :approve
          post :reject
          post :correct
        end
        collection do
          post :bulk_approve
        end
      end
      # The enrichment queues AI agents work through the admin API (type = the kind's slug).
      resources :enrichment_queues, only: [:index, :show], param: :type do
        member { post :fill }
      end
      # What the fact check agent wrote or held, and Revert for a written field.
      resources :fact_check_changes, only: [:index] do
        member { post :revert }
      end

      # List audits: the queue page and the admin's escape hatch for a stuck lease.
      resources :list_audits, only: [:index] do
        member { post :release }
      end

      # Books users asked for that the catalogue lacks: the review queue, and the admin's own
      # decisions (the agents use the admin API).
      resources :book_submissions, only: [:index], constraints: {id: /\d+/} do
        member do
          post :approve
          post :merge
          post :reject
          post :supply_details
          post :retry
        end
      end
      post "enrichment_requests/:id/requeue", to: "enrichment_queues#requeue", as: :requeue_enrichment_request, constraints: {id: /\d+/}
      post "enrichment_requests/:id/retry_apply", to: "enrichment_queues#retry_apply", as: :retry_apply_enrichment_request, constraints: {id: /\d+/}

      resources :contact_messages, only: [:index, :show], controller: "/admin/contact_messages" do
        member do
          post :resolve
        end
      end

      resources :news_topics
      resources :news_posts do
        collection do
          post :preview
        end
      end

      resources :ranking_configurations do
        member { post :execute_action }
        collection { post :index_action }
      end

      # No new/create: archives are made by the monthly job and the admin
      # "archive now" action on the ranking configuration, never by a form.
      resources :ranking_archives, only: [:index, :show, :edit, :update, :destroy]

      # Publisher intake (docs/superpowers/specs/2026-11-17-publisher-intake-collect-design.md §9):
      # read-only. Rows are written by the intake jobs, never by a form.
      get "publisher_intake", to: "publisher_intake#index", as: :publisher_intake
      resources :publisher_titles, only: [:index, :show]
    end

    scope "(/rc/:ranking_configuration_id)" do
      get "book/:slug", to: "books/books#show", as: :book
      # Inside the rc scope deliberately: BooksController#similar calls
      # load_ranking_configuration, so an unrecognised id raises RecordNotFound
      # instead of returning a cacheable 200 under an unbounded set of URLs.
      # constraints closes the (.:format) axis the same way the corrections routes do.
      get "book/:slug/similar", to: "books/books#similar", as: :book_similar,
        constraints: {format: /html/}
    end

    # NOT inside the (/rc/:ranking_configuration_id) scope above, and that is the
    # single most load-bearing decision in the corrections routing.
    #
    # These two pages are edge-cached for 24 hours, which is the whole reason this
    # feature exists: the legacy correction page was uncached and a flood of GETs
    # took the production site down. But CorrectionsController never calls
    # load_ranking_configuration -- it has no use for one, it renders record
    # fields, not rankings -- so an rc-prefixed URL would render 200 for ANY value
    # of the segment. Every distinct value is a distinct Cloudflare cache key,
    # every one a MISS, every one a full render at origin: the legacy flood
    # reproduced with one extra path segment, and a Cache Rule that normalises
    # query strings cannot see a path segment at all.
    #
    # Leaving the scope off means /rc/<anything>/book/:slug/suggest-correction
    # matches no route and is rejected by the router before a controller, a view
    # or a database connection is involved. Constraining the segment to /\d+/
    # would NOT be equivalent -- there are unbounded distinct integers.
    #
    # constraints: {format: /html/} closes the same axis on (.:format): .json,
    # .foo and so on are each another cache key. Same precedent as the news
    # routes above.
    #
    # correctable_type comes from route defaults, never from a param: #new then has
    # no user input to validate at all. Music and games each add one analogous line
    # pointing at this same shared controller.
    get "book/:slug/suggest-correction", to: "corrections#new",
      defaults: {correctable_type: "Books::Book"}, as: :books_book_correction,
      constraints: {format: /html/}

    # Same cacheable-GET shape as the form above, nested under the same
    # /suggest-correction prefix so robots.txt's existing
    # "Disallow: /*/suggest-correction" rule (unanchored, so it matches this
    # path too) covers it without a second rule.
    get "book/:slug/suggest-correction/thanks", to: "corrections#thanks",
      defaults: {correctable_type: "Books::Book"}, as: :books_book_correction_thanks,
      constraints: {format: /html/}

    scope "(/rc/:ranking_configuration_id)" do
      get "author/:slug", to: "books/authors#show", as: :author
      get "author/:slug/all-books", to: "books/authors#all_books", as: :author_all_books
      get "author/:slug/all-books/page/:page", to: "books/authors#all_books",
        constraints: {page: /\d+/}
    end

    # Legacy 301s. /books/:id is the legacy CANONICAL book url (~156k indexed);
    # /items/:id is its older alias. Legacy rc ids are meaningless here, so the
    # rc segment is matched and discarded.
    scope "(/rc/:ranking_configuration_id)" do
      get "books/:id", to: "books/legacy_books#show", constraints: {id: /\d+/}
      get "books/:id/ranking_details", to: "books/legacy_books#show", constraints: {id: /\d+/}
    end
    get "items/:id", to: "books/legacy_books#show", constraints: {id: /\d+/}

    get "lists/sorted-by/created_at(/page/:page)", to: redirect("/lists?sort=newest", status: 301)
    get "lists/sorted-by/:sort(/page/:page)", to: redirect("/lists", status: 301)
    get "lists/search_results", to: redirect("/lists", status: 301)
    get "lists/condensed", to: redirect("/lists", status: 301)
    get "lists/help", to: redirect("/lists", status: 301)
    get "lists/pending_lists", to: redirect("/lists", status: 301)
    get "lists/specialized_edit", to: redirect("/lists", status: 301)
    get "v/:view_type/lists", to: redirect("/lists", status: 301)
    get "v/:view_type/lists/page/:page", to: redirect("/lists", status: 301), constraints: {page: /\d+/}
    get "v/:view_type/lists/:id", to: redirect("/lists/%{id}", status: 301), constraints: {id: /\d+/}
    get "v/:view_type/lists/:id/page/:page", to: redirect("/lists/%{id}", status: 301),
      constraints: {id: /\d+/, page: /\d+/}

    get "lists/page/1", to: redirect("/lists", status: 301)
    get "lists/:id/page/1", to: redirect("/lists/%{id}", status: 301), constraints: {id: /\d+/}

    # Legacy blog URLs. /news is the legacy index path already and carries over
    # unchanged, so it is deliberately absent here.
    get "blog_posts", to: redirect("/news", status: 301)
    get "blog_posts/:slug", to: redirect("/news/%{slug}", status: 301)

    get "authors/page/1", to: redirect("/authors", status: 301)
    get "authors", to: "books/authors/ranked_items#index", as: :books_authors
    get "authors/page/:page", to: "books/authors/ranked_items#index",
      as: :books_authors_page, constraints: {page: /\d+/}

    get "authors/view/:view(/page/:page)", to: redirect("/authors", status: 301)
    get "authors/:id/all_books", to: "books/legacy_authors#all_books", constraints: {id: /\d+/}
    get "authors/:id", to: "books/legacy_authors#show", constraints: {id: /\d+/}

    # Site search. Declared above the legacy collection catch-alls further down
    # so a future collection slug cannot swallow it.
    get "search", to: "books/searches#index", as: :books_search

    get "rankings", to: "books/default#rankings", as: :books_rankings

    # Frozen rankings. Html only, for the same reason as the list submission
    # routes below: the router rejects .json before a controller is involved.
    get "rankings/archive", to: "books/ranking_archives#index", as: :books_ranking_archives,
      constraints: {format: /html/}
    get "rankings/archive/:slug/export", to: "books/ranking_archives#export", as: :books_ranking_archive_export,
      format: true, constraints: {format: /csv/}
    get "rankings/archive/:slug", to: "books/ranking_archives#show", as: :books_ranking_archive,
      constraints: {format: /html/}
    get "rankings/archive/:slug/page/:page", to: "books/ranking_archives#show", as: :books_ranking_archive_page,
      constraints: {page: /\d+/, format: /html/}

    # One year's books, ranked from that year's lists. Html only, like the archives.
    get "rankings/years", to: "books/year_rankings#index", as: :books_year_rankings,
      constraints: {format: /html/}
    get "rankings/years/:year", to: "books/year_rankings#show", as: :books_year_ranking,
      constraints: {year: /\d{4}/, format: /html/}
    get "rankings/years/:year/page/:page", to: "books/year_rankings#show", as: :books_year_ranking_page,
      constraints: {year: /\d{4}/, page: /\d+/, format: /html/}
    # The lists a year ranking is built from.
    get "rankings/years/:year/lists", to: "books/year_rankings#lists", as: :books_year_ranking_lists,
      constraints: {year: /\d{4}/, format: /html/}
    get "rankings/years/:year/lists/page/:page", to: "books/year_rankings#lists", as: :books_year_ranking_lists_page,
      constraints: {year: /\d{4}/, page: /\d+/, format: /html/}

    # Deliberately NOT inside the (/rc/:ranking_configuration_id) scope, and
    # constrained to html, for the same reason the corrections routes are:
    # ListSubmissionsController never calls load_ranking_configuration, so an
    # rc-prefixed or .json URL would render 200 for any value of that segment,
    # and every distinct value is another Cloudflare cache key and another full
    # render at origin. The router rejects them before a controller is involved.
    get "lists/new", to: "list_submissions#new", as: :new_books_list_submission,
      constraints: {format: /html/}
    get "lists/thanks", to: "list_submissions#thanks", as: :books_list_submission_thanks,
      constraints: {format: /html/}

    get "lists", to: "books/lists#index", as: :books_lists
    # A stable link to the generated "Our Users' Favorite Books" list, whose id
    # is assigned in each database (11485 in production) rather than known when
    # the nav is written. The nav linked the legacy site's id, 463, which is
    # never migrated, so the menu item 404'd.
    get "lists/users-favorites", to: "books/lists#users_favorites", as: :books_users_favorites_list
    # The year-end lists index moved to /rankings/years (each year's lists are at
    # /rankings/years/:year/lists). Declared before lists/:id; the redirect drops
    # any query string.
    get "lists/year-end(/page/:page)", to: redirect("/rankings/years", status: 301)
    # The legacy site's three hand-maintained favorites lists. The generated
    # list supersedes all three (Services::BooksMigration::ListMigrator), so
    # their old URLs move permanently to it. Declared before lists/:id. Legacy
    # ids: 268 (Favorite), 463 (Top 100), 464 (Honorable Mention). None exists
    # in the new catalog -- ids are preserved and these were never imported.
    get "lists/:id", to: "books/lists#legacy_users_favorites", constraints: {id: /268|463|464/}
    get "lists/page/:page", to: "books/lists#index", as: :books_lists_page, constraints: {page: /\d+/}
    get "lists/:id", to: "books/lists#show", as: :books_list, constraints: {id: /\d+/}
    get "lists/:id/page/:page", to: "books/lists#show", as: :books_list_page,
      constraints: {id: /\d+/, page: /\d+/}

    get "rc/:ranking_configuration_id/lists/page/1", to: redirect("/lists", status: 301)
    get "rc/:ranking_configuration_id/lists/:id/page/1", to: redirect("/lists/%{id}", status: 301),
      constraints: {id: /\d+/}

    get "rc/:ranking_configuration_id/lists", to: "books/lists#index", as: :books_rc_lists
    get "rc/:ranking_configuration_id/lists/page/:page", to: "books/lists#index",
      as: :books_rc_lists_page, constraints: {page: /\d+/}
    get "rc/:ranking_configuration_id/lists/:id", to: "books/lists#show", as: :books_rc_list,
      constraints: {id: /\d+/}
    get "rc/:ranking_configuration_id/lists/:id/page/:page", to: "books/lists#show",
      as: :books_rc_list_page, constraints: {id: /\d+/, page: /\d+/}

    # Ranked index. Root is canonical; pagination is path-based.
    # Order matters: /page/1 must precede the generic /page/:page.
    root to: "books/ranked_items#index", as: :books_root
    get "ads.txt", to: "books/ads_txt#show", as: :books_ads_txt, format: false
    # The layout links /icons/books/; these answer the clients that ask the root
    # anyway (browsers, iOS, crawlers), about 2.5 a second at launch. Rails'
    # redirect sends no cache header, and Rack::ETag then stamps it no-cache, so
    # Cloudflare passed every one to origin. The explicit header lets the edge
    # answer them; the targets are stable, undigested paths.
    edge_cached_redirect = ->(target) {
      redirect_app = redirect(target, status: 301)
      ->(env) {
        status, headers, body = redirect_app.call(env)
        headers["cache-control"] = "public, max-age=86400"
        [status, headers, body]
      }
    }
    get "favicon.ico", to: edge_cached_redirect.call("/icons/books/favicon.ico"), format: false
    get "apple-touch-icon.png", to: edge_cached_redirect.call("/icons/books/apple-touch-icon.png"), format: false
    get "apple-touch-icon-precomposed.png", to: edge_cached_redirect.call("/icons/books/apple-touch-icon.png"),
      format: false
    # CSV export (spec §9). Its own action, never a format of the cached
    # index. `format: true` makes the extension mandatory (a bare constraint
    # only restricts the optional segment, so /export alone would still route)
    # and the constraint pins it to .csv, so /export and /export.json both 404.
    get "export", to: "books/ranked_items#export", as: :books_export,
      format: true, constraints: {format: /csv/}
    get "rc/:ranking_configuration_id/export", to: "books/ranked_items#export", as: :books_rc_export,
      format: true, constraints: {format: /csv/}
    get "page/1", to: redirect("/", status: 301)
    get "page/:page", to: "books/ranked_items#index", as: :books_page, constraints: {page: /\d+/}
    get "the-greatest-books", to: redirect("/", status: 301)
    get "rc/:ranking_configuration_id", to: "books/ranked_items#index", as: :books_rc
    get "rc/:ranking_configuration_id/page/:page", to: "books/ranked_items#index",
      as: :books_rc_page, constraints: {page: /\d+/}

    # #show is the modal's Apply endpoint: it 303s to the canonical filter path
    # so the URL grammar lives only in Books::FilterPath. #categories and
    # #countries each render one drill-down pane. None of these are ever
    # linked publicly.
    get "filters", to: "books/filters#show", as: :books_filters
    get "filters/categories", to: "books/filters#categories", as: :books_filters_categories
    get "filters/countries", to: "books/filters#countries", as: :books_filters_countries
    get "filters/count", to: "books/filters#count", as: :books_filters_count

    # The Global Canon. Settings live in the PATH, never a query string, so each
    # variant is its own Cloudflare edge-cache entry.
    #
    # The segment constraints are LOAD-BEARING for the same reason collection_re
    # is: an unconstrained segment mints an unbounded space of soft-duplicates of
    # a page that ranks. Anchors (\A, \z) raise ArgumentError in a segment
    # constraint -- Rails anchors them itself.
    #
    # canon_pct admits any integer 0..100 even though the menu offers only
    # multiples of five, so a hand-typed or bookmarked value still resolves.
    #
    # `settings` is declared FIRST: the day a shorter canon shape is added, a
    # route above this one could otherwise swallow it.
    canon_total = /(?:50|100|150|200|250)/
    canon_pct = /(?:100|[1-9]?\d)/
    canon_country = /(?:10|[1-9])/
    # Up to MAX_EXCLUDED_GENRES slugs. The cap lives here as well as in
    # GlobalCanonParams so an over-long list never reaches the app at all.
    canon_genres = /[a-z0-9-]+(?:,[a-z0-9-]+){0,5}/

    get "global-canon/settings", to: "books/global_canon#settings", as: :books_global_canon_settings
    get "global-canon/genres", to: "books/global_canon#genres", as: :books_global_canon_genres
    get "global-canon", to: "books/global_canon#show", as: :books_global_canon
    get "global-canon/total_books/:total_books",
      to: "books/global_canon#show", constraints: {total_books: canon_total}
    get "global-canon/total_books/:total_books/nonfiction/:nonfiction_percentage",
      to: "books/global_canon#show",
      constraints: {total_books: canon_total, nonfiction_percentage: canon_pct}
    get "global-canon/total_books/:total_books/nonfiction/:nonfiction_percentage/max_per_country/:max_books_per_country",
      to: "books/global_canon#show",
      constraints: {total_books: canon_total, nonfiction_percentage: canon_pct, max_books_per_country: canon_country}
    get "global-canon/total_books/:total_books/nonfiction/:nonfiction_percentage/max_per_country/:max_books_per_country/excluding/:excluded_genres",
      to: "books/global_canon#show",
      constraints: {
        total_books: canon_total, nonfiction_percentage: canon_pct,
        max_books_per_country: canon_country, excluded_genres: canon_genres
      }

    # The category index lives at /categories[/settings|/subjects]. The old
    # /genres/filtered-by/:filter grammar (and its query-string form) is a single
    # route-level 301 to the final /categories URL -- one hop, never two, so a
    # crawler following an old link does not pass through an intermediate
    # redirect (spec 2026-10-17-books-categories-page-design, section 5).
    # Books::BrowsePath builds every parameterised path, mirroring
    # Books::FilterPath, so only the bare forms are named.
    #
    # The sort, filter and page constraints are LOAD-BEARING, not cosmetic:
    # BrowseQuery.normalized_* falls back to the default for any input, so an
    # unconstrained segment would turn /categories/sorted-by/<anything> into an
    # unbounded space of indexable soft-duplicates. Anchors (\A, \z, ^, $) raise
    # ArgumentError in a segment constraint -- Rails anchors them itself.
    browse_sort = /(?:book_count|name)/
    browse_filter = /(?:genre|location|subject)/

    get "genres(/filtered-by/:filter)(/sorted-by/:sort)(/page/:page)",
      constraints: {filter: browse_filter, sort: browse_sort, page: /\d+/},
      to: redirect { |path_params, req|
        Books::BrowsePath.from_legacy_genres(path_params: path_params, query_params: req.query_parameters)
      }

    # MUST stay after the /genres redirect: it matches any single segment, so the
    # redirect has to be declared first to win. /genres/page resolves the real
    # location category named "Page"; /genres/page/2 is the redirect.
    get "genres/:id", to: "books/legacy_categories#show"

    get "categories", to: "books/browse#categories", as: :books_categories
    # Declared before the optional-segment routes below, which would not match
    # it anyway (sort and page are constrained) but should never get the chance.
    get "categories/search", to: "books/browse#search", as: :books_categories_search
    get "categories(/sorted-by/:sort)(/page/:page)", to: "books/browse#categories",
      constraints: {sort: browse_sort, page: /\d+/}
    get "categories/settings(/sorted-by/:sort)(/page/:page)", to: "books/browse#categories",
      defaults: {filter: "location"}, constraints: {sort: browse_sort, page: /\d+/}
    get "categories/subjects(/sorted-by/:sort)(/page/:page)", to: "books/browse#categories",
      defaults: {filter: "subject"}, constraints: {sort: browse_sort, page: /\d+/}
    get "categories/audiences(/sorted-by/:sort)(/page/:page)", to: "books/browse#categories",
      defaults: {filter: "audience"}, constraints: {sort: browse_sort, page: /\d+/}

    get "countries", to: "books/browse#countries", as: :books_countries
    get "countries/page/:page", to: "books/browse#countries", as: :books_countries_page,
      constraints: {page: /\d+/}
    get "countries/sorted-by/:sort", to: "books/browse#countries",
      constraints: {sort: browse_sort}
    get "countries/sorted-by/:sort/page/:page", to: "books/browse#countries",
      constraints: {sort: browse_sort, page: /\d+/}

    # Legacy filter grammar, ported verbatim so no filter URL needs a redirect.
    # 4 bases x 5 date forms x page x rc prefix = 80 routes, all unnamed --
    # Books::FilterPath builds these paths, so no url helper is needed, and the
    # rc prefix is spelled out rather than wrapped in a scope (a constraints:
    # inside scope "(/rc/...)" binds the positional arg to the rc segment).
    filter_bases = [
      "the-greatest-books",
      "the-greatest-books/written-by/:country_id/authors",
      "the-greatest/:category_id/books",
      "the-greatest/:category_id/books/written-by/:country_id/authors"
    ]
    filter_dates = [
      "",
      "/of/:year",
      "/since/:published_start",
      "/to/:published_end",
      "/from/:published_start/to/:published_end"
    ]

    ["", "rc/:ranking_configuration_id/"].each do |rc_prefix|
      filter_bases.each do |base|
        filter_dates.each do |date|
          get "#{rc_prefix}#{base}#{date}", to: "books/ranked_items#index"
          get "#{rc_prefix}#{base}#{date}/page/:page", to: "books/ranked_items#index",
            constraints: {page: /\d+/}
        end
      end
    end

    # Curated collections (the legacy Lists nav menu). One constrained
    # :collection segment rather than six copies of the grammar. The regex union
    # is LOAD-BEARING: an unconstrained :collection would match any single
    # segment and mint an unbounded space of indexable soft-duplicates.
    # Read straight from the registry -- no duplicated literal, so drift is
    # impossible. Autoloading from routes.rb is already proven safe in this app:
    # DomainConstraint lives in app/lib and is referenced at the top of this file.
    collection_re = Regexp.union(Collections::Registry.slugs(:books))
    collection_bases = ["the-greatest-books", "the-greatest/:category_id/books"]

    ["", "rc/:ranking_configuration_id/"].each do |rc_prefix|
      get "#{rc_prefix}:collection", to: "books/ranked_items#index",
        constraints: {collection: collection_re}
      get "#{rc_prefix}:collection/page/:page", to: "books/ranked_items#index",
        constraints: {collection: collection_re, page: /\d+/}

      collection_bases.each do |base|
        filter_dates.each do |date|
          # The bare the-greatest-books form is the canonical slug's duplicate.
          next if base == "the-greatest-books" && date == ""

          get "#{rc_prefix}:collection/#{base}#{date}", to: "books/ranked_items#index",
            constraints: {collection: collection_re}
          get "#{rc_prefix}:collection/#{base}#{date}/page/:page", to: "books/ranked_items#index",
            constraints: {collection: collection_re, page: /\d+/}
        end
      end
    end

    # Legacy duplicates of the canonical bare slug.
    get ":collection/the-greatest-books", to: redirect("/%{collection}", status: 301),
      constraints: {collection: collection_re}
    # Legacy never declared this paginated form -- only `the-greatest/books/page/:page`
    # below and the dated variants carried a page. It is kept lossless anyway: a
    # redirect that silently drops :page is worse than one that preserves it, and
    # the target routes either way.
    get ":collection/the-greatest-books/page/:page", to: redirect("/%{collection}/page/%{page}", status: 301),
      constraints: {collection: collection_re, page: /\d+/}
    get ":collection/the-greatest/books", to: redirect("/%{collection}", status: 301),
      constraints: {collection: collection_re}
    get ":collection/the-greatest/books/page/:page", to: redirect("/%{collection}/page/%{page}", status: 301),
      constraints: {collection: collection_re, page: /\d+/}

    # The legacy site's view-mode prefix. Its `scope "(/v/:view_type)"` wrapped
    # root, paging, filters, collections, rc, rankings and lists, and its
    # BookListViewComponent emitted only grid and table. The prefix is dropped
    # and the rest kept (Books::LegacyViewPath). MUST stay below the
    # v/:view_type/lists routes above, which go to their own targets; the
    # v/:view_type/searches routes are global and declared earlier still.
    # format: false keeps an extension (.turbo_stream) in the path rather than
    # splitting it off and losing it.
    get "v/:view_type", to: redirect("/", status: 301), constraints: {view_type: /grid|table/}
    get "v/:view_type/*rest", format: false, constraints: {view_type: /grid|table/},
      to: redirect(status: 301) { |_params, req|
        Books::LegacyViewPath.target(path: req.path, query_string: req.query_string)
      }
  end

  constraints DomainConstraint.new(Rails.application.config.domains[:games]) do
    # Admin interface for games domain
    namespace :admin, module: "admin/games", as: "admin_games" do
      root to: "dashboard#index"

      resources :news_topics
      resources :news_posts do
        collection do
          post :preview
        end
      end

      resources :games do
        resources :game_companies, only: [:create], shallow: true
        resources :game_platforms, only: [:create], shallow: true
        resources :category_items, only: [:index, :create], controller: "/admin/category_items"
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        member do
          post :execute_action
        end
        collection do
          post :import_from_igdb
          get :igdb_search
          get :search
        end
      end

      resources :game_companies, only: [:update, :destroy]
      resources :game_platforms, only: [:destroy]

      resources :companies do
        resources :images, only: [:index, :create], controller: "/admin/images"
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        collection do
          get :search
        end
      end

      resources :platforms do
        collection do
          get :search
        end
      end

      resources :series do
        resources :descriptions, only: [:index, :create], controller: "/admin/descriptions"
        collection do
          get :search
        end
      end

      resources :categories do
        collection do
          get :search
        end
      end

      resources :lists do
        resource :wizard, only: [:show], controller: "list_wizard" do
          get "step/:step", action: :show_step, as: :step
          get "step/:step/status", action: :step_status, as: :step_status
          post "step/:step/advance", action: :advance_step, as: :advance_step
          post "step/:step/back", action: :back_step, as: :back_step
          post "save_html", action: :save_html, as: :save_html
          post "reparse", action: :reparse, as: :reparse
          post "restart", action: :restart
          get "igdb_game_search", to: "list_items_actions#igdb_game_search", as: :igdb_game_search
        end

        resources :items, controller: "list_items_actions", only: [] do
          member do
            get "modal/:modal_type", action: :modal, as: :modal
            post :verify
            post :skip
            patch :metadata
            post :re_enrich
            post :manual_link
            post :link_igdb_game
            post :queue_import
            delete :destroy
          end

          collection do
            post :bulk_verify
            post :bulk_skip
            delete :bulk_delete
          end
        end
      end

      resources :ranking_configurations do
        member do
          post :execute_action
        end
        collection do
          post :index_action
        end
      end

      # Shared controller, routed per domain -- same shape as corrections. The
      # domain comes from the host, so the index scopes to this domain's parents.
      resources :ai_chats, only: [:index, :show], controller: "/admin/ai_chats"

      # Shared controller, routed per domain -- same shape as descriptions and
      # category items. The domain comes from the route, so the index can scope to
      # this domain's correctable types.
      resources :corrections, only: [:index, :show], controller: "/admin/corrections" do
        member do
          post :apply
          post :reject
          post :resolve
        end
        collection do
          post :bulk_reject
        end
      end

      # Import finder audit (docs/features/import-finder.md): shared base
      # controllers subclassed per domain, like reviews.
      resources :match_decisions, only: [:index, :show] do
        member do
          post :review
          post :recheck
        end
      end
      resources :duplicate_candidates, only: [:index] do
        member do
          post :dismiss
          post :merge
        end
      end

      resources :contact_messages, only: [:index, :show], controller: "/admin/contact_messages" do
        member do
          post :resolve
        end
      end
    end

    scope as: "games" do
      get "search", to: "games/searches#index"
    end

    get "rankings", to: "games/default#rankings", as: :games_rankings

    # DELIBERATELY OUTSIDE the (/rc/:ranking_configuration_id) scope below -- see
    # the books block for the full reasoning. The short version: these pages are
    # edge-cached for a day, they show record fields rather than rankings, and an
    # unconstrained optional path segment in front of a cached page is an
    # unbounded supply of distinct cache keys, every one of them a MISS that
    # renders at origin. That is the flood that took the legacy page down.
    #
    # correctable_type comes from route defaults, never from a param: #new then
    # has no user input to validate at all. Same shared controller as books and
    # music.
    get "game/:slug/suggest-correction", to: "corrections#new",
      defaults: {correctable_type: "Games::Game"}, as: :games_game_correction,
      constraints: {format: /html/}

    # Same cacheable-GET shape as the form above, nested under the same
    # /suggest-correction prefix so robots.txt's existing
    # "Disallow: /*/suggest-correction" rule (unanchored, so it matches this
    # path too) covers it without a second rule.
    get "game/:slug/suggest-correction/thanks", to: "corrections#thanks",
      defaults: {correctable_type: "Games::Game"}, as: :games_game_correction_thanks,
      constraints: {format: /html/}

    # Deliberately NOT inside the (/rc/:ranking_configuration_id) scope below,
    # and constrained to html, for the same reason the corrections routes above
    # are: ListSubmissionsController never calls load_ranking_configuration, so
    # an rc-prefixed or .json URL would render 200 for any value of that
    # segment, and every distinct value is another Cloudflare cache key and
    # another full render at origin. The router rejects them before a
    # controller is involved.
    get "lists/new", to: "list_submissions#new", as: :new_games_list_submission,
      constraints: {format: /html/}
    get "lists/thanks", to: "list_submissions#thanks", as: :games_list_submission_thanks,
      constraints: {format: /html/}

    # All games routes with optional ranking configuration parameter
    scope "(/rc/:ranking_configuration_id)" do
      get "lists/page/1", to: redirect("/lists", status: 301)
      get "lists/:id/page/1", to: redirect("/lists/%{id}", status: 301), constraints: {id: /\d+/}
      get "lists", to: "games/lists#index", as: :games_lists
      get "lists/page/:page", to: "games/lists#index", as: :games_lists_page, constraints: {page: /\d+/}
      get "lists/:id", to: "games/lists#show", as: :games_list, constraints: {id: /\d+/}
      get "lists/:id/page/:page", to: "games/lists#show", as: :games_list_page,
        constraints: {id: /\d+/, page: /\d+/}
      get "video-games", to: "games/ranked_items#index", as: :video_games
      get "video-games/page/:page", to: "games/ranked_items#index", as: :video_games_page, constraints: {page: /\d+/}
      get "video-games/export", to: "games/ranked_items#export", as: :video_games_export, format: true, constraints: {format: /csv/}
      # Year-filtered games (must come before generic patterns)
      get "video-games/since/:year", to: "games/ranked_items#index", as: :video_games_since_year,
        constraints: {year: /\d{4}/}, defaults: {year_mode: "since"}
      get "video-games/since/:year/page/:page", to: "games/ranked_items#index", as: :video_games_since_year_page,
        constraints: {year: /\d{4}/, page: /\d+/}, defaults: {year_mode: "since"}
      get "video-games/through/:year", to: "games/ranked_items#index", as: :video_games_through_year,
        constraints: {year: /\d{4}/}, defaults: {year_mode: "through"}
      get "video-games/through/:year/page/:page", to: "games/ranked_items#index", as: :video_games_through_year_page,
        constraints: {year: /\d{4}/, page: /\d+/}, defaults: {year_mode: "through"}
      get "video-games/:year", to: "games/ranked_items#index", as: :video_games_by_year,
        constraints: {year: /\d{4}(s|-\d{4})?/}
      get "video-games/:year/page/:page", to: "games/ranked_items#index", as: :video_games_by_year_page,
        constraints: {year: /\d{4}(s|-\d{4})?/, page: /\d+/}
      get "game/:slug", to: "games/games#show", as: :game

      get "categories/:id", to: "games/categories#show", as: :games_category
      get "categories/:id/page/:page", to: "games/categories#show", as: :games_category_page, constraints: {page: /\d+/}
    end

    root to: "games/ranked_items#index", as: :games_root
    get "page/:page", to: "games/ranked_items#index", as: :games_root_page, constraints: {page: /\d+/}
  end

  # Admin routes (global - no domain constraint)
  namespace :admin do
    scope "ranking_configuration/:ranking_configuration_id", as: "ranking_configuration" do
      resources :penalty_applications, only: [:index, :create]
      resources :ranked_lists, only: [:index, :create]
      resources :ranked_items, only: [:index]
    end

    resources :penalty_applications, only: [:update, :destroy]
    resources :ranked_lists, only: [:show, :destroy]

    scope "list/:list_id", as: "list" do
      resources :list_penalties, only: [:index, :create]
      get "ranked_lists", to: "ranked_lists#for_list", as: :ranked_lists
      resources :list_items, only: [:index, :create] do
        collection do
          delete :destroy_all
          delete :clear_positions
        end
      end
    end

    resources :list_penalties, only: [:destroy]
    resources :list_items, only: [:edit, :update, :destroy]
    resources :category_items, only: [:destroy]
    resources :images, only: [:update, :destroy], controller: "images" do
      member do
        post :set_primary
      end
    end
    resources :descriptions, only: [:update, :destroy], controller: "descriptions" do
      member do
        post :set_preferred
      end
    end
    resources :penalties
    resources :users, except: [:new, :create] do
      resources :domain_roles, only: [:index, :create, :update, :destroy]
    end

    # Billing. Global by design -- one membership covers books, music and games,
    # so these belong outside every DomainConstraint, exactly like users.
    resources :memberships, only: [:index, :show, :new, :create, :edit, :update] do
      member do
        post :revoke
        post :attach
      end
    end
    resources :donations, only: [:index]
    # `reprocess`, not `retry`: `retry` is a Ruby keyword and `def retry` is a
    # syntax error.
    resources :stripe_events, only: [:index, :show] do
      member do
        post :reprocess
      end
    end
    resources :billing_plans, only: [:index, :edit, :update]

    # Cloudflare cache management
    resource :cloudflare, only: [], controller: "cloudflare" do
      post :purge_cache
    end
  end

  # Health check
  get "up" => "rails/health#show", :as => :rails_health_check

  # Custom direct route for serving images via CDN
  # Uses Current.domain to serve images from the correct domain-specific CDN
  direct :rails_public_blob do |blob|
    domain = Current.domain || :music
    settings = Rails.application.config.domain_settings[domain]
    cdn = settings&.dig(:images_cdn)

    host = if Rails.env.production?
      cdn&.fetch(:production)
    else
      cdn&.fetch(:default)
    end

    host ||= "https://images-dev.thegreatestmusic.org"
    File.join(host, blob.key)
  end
end
