require "test_helper"

module Api
  module V1
    # Every (method, path, status) the contract documents must be reachable
    # and must conform. EXERCISES is the map from documented response to the
    # request that produces it; the test fails if the document gains a response
    # this map does not exercise, or the map names one the document lacks. This
    # is the coverage gate -- openapi_first's built-in one is disabled because
    # it exits 2 on every scoped test run.
    class ContractCoverageTest < ActionDispatch::IntegrationTest
      EXERCISES = {
        ["GET", "/api/v1/openapi.json", "200"] => -> { get "/api/v1/openapi.json" },
        ["GET", "/api/v1/openapi.json", "429"] => -> { with_exhausted_ip_window { get "/api/v1/openapi.json" } },
        ["GET", "/api/v1/books", "200"] => -> { get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books", "400"] => -> { get "/api/v1/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books", "404"] => -> { get "/api/v1/books?country_id=atlantis", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books", "401"] => -> { get "/api/v1/books" },
        ["GET", "/api/v1/books", "403"] => -> { get "/api/v1/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/books", "429"] => -> { with_exhausted_limit { get "/api/v1/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/books/{slug}", "200"] => -> { get "/api/v1/books/#{books_books(:war_and_peace).slug}", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}", "401"] => -> { get "/api/v1/books/war-and-peace" },
        ["GET", "/api/v1/books/{slug}", "403"] => -> { get "/api/v1/books/war-and-peace", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/books/{slug}", "404"] => -> { get "/api/v1/books/no-such-book", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}", "429"] => -> { with_exhausted_limit { get "/api/v1/books/war-and-peace", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/books/{slug}/lists", "200"] => -> { get "/api/v1/books/#{books_books(:war_and_peace).slug}/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}/lists", "400"] => -> { get "/api/v1/books/war-and-peace/lists?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}/lists", "401"] => -> { get "/api/v1/books/war-and-peace/lists" },
        ["GET", "/api/v1/books/{slug}/lists", "403"] => -> { get "/api/v1/books/war-and-peace/lists", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/books/{slug}/lists", "404"] => -> { get "/api/v1/books/no-such-book/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}/lists", "429"] => -> { with_exhausted_limit { get "/api/v1/books/war-and-peace/lists", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/books/{slug}/similar", "200"] => lambda {
          ::Search::Books::Search::BookSimilar.stubs(:call).returns([{id: books_books(:war_and_peace).id.to_s, score: 1.0, source: {}}])
          get "/api/v1/books/#{books_books(:crime_and_punishment).slug}/similar", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/books/{slug}/similar", "400"] => -> { get "/api/v1/books/war-and-peace/similar?limit=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}/similar", "401"] => -> { get "/api/v1/books/war-and-peace/similar" },
        ["GET", "/api/v1/books/{slug}/similar", "403"] => -> { get "/api/v1/books/war-and-peace/similar", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/books/{slug}/similar", "404"] => -> { get "/api/v1/books/no-such-book/similar", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/books/{slug}/similar", "429"] => -> { with_exhausted_limit { get "/api/v1/books/war-and-peace/similar", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/books/{slug}/similar", "503"] => lambda {
          ::Search::Books::Search::BookSimilar.stubs(:call).raises(Faraday::ConnectionFailed, "down")
          get "/api/v1/books/war-and-peace/similar", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/authors", "200"] => -> { get "/api/v1/authors", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors", "400"] => -> { get "/api/v1/authors?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors", "401"] => -> { get "/api/v1/authors" },
        ["GET", "/api/v1/authors", "403"] => -> { get "/api/v1/authors", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/authors", "429"] => -> { with_exhausted_limit { get "/api/v1/authors", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/authors/{slug}", "200"] => -> { get "/api/v1/authors/#{books_authors(:tolstoy).slug}", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors/{slug}", "401"] => -> { get "/api/v1/authors/leo-tolstoy" },
        ["GET", "/api/v1/authors/{slug}", "403"] => -> { get "/api/v1/authors/leo-tolstoy", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/authors/{slug}", "404"] => -> { get "/api/v1/authors/no-such-author", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors/{slug}", "429"] => -> { with_exhausted_limit { get "/api/v1/authors/leo-tolstoy", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations", "200"] => -> { get "/api/v1/ranking_configurations", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations", "400"] => -> { get "/api/v1/ranking_configurations?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations", "401"] => -> { get "/api/v1/ranking_configurations" },
        ["GET", "/api/v1/ranking_configurations", "403"] => -> { get "/api/v1/ranking_configurations", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/ranking_configurations", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}" },
        ["GET", "/api/v1/ranking_configurations/{id}", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}", "404"] => -> { get "/api/v1/ranking_configurations/999999999", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/books", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books", "400"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books" },
        ["GET", "/api/v1/ranking_configurations/{id}/books", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/ranking_configurations/{id}/books", "404"] => -> { get "/api/v1/ranking_configurations/999999999/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/lists", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists", "400"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists" },
        ["GET", "/api/v1/ranking_configurations/{id}/lists", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists", "404"] => -> { get "/api/v1/ranking_configurations/999999999/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/#{books_books(:war_and_peace).slug}", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace" },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}", "404"] => -> { get "/api/v1/ranking_configurations/999999999/books/war-and-peace", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}/lists", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/#{books_books(:war_and_peace).slug}/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}/lists", "400"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace/lists?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}/lists", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace/lists" },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}/lists", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace/lists", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}/lists", "404"] => -> { get "/api/v1/ranking_configurations/999999999/books/war-and-peace/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/books/{slug}/lists", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/books/war-and-peace/lists", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/lists/{list_id}", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists/#{@list.id}", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists/{list_id}", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists/#{@list.id}" },
        ["GET", "/api/v1/ranking_configurations/{id}/lists/{list_id}", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists/#{@list.id}", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists/{list_id}", "404"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists/999999999", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/lists/{list_id}", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/lists/#{@list.id}", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/lists", "200"] => -> { get "/api/v1/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists", "400"] => -> { get "/api/v1/lists?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists", "401"] => -> { get "/api/v1/lists" },
        ["GET", "/api/v1/lists", "403"] => -> { get "/api/v1/lists", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/lists", "429"] => -> { with_exhausted_limit { get "/api/v1/lists", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/lists/{id}", "200"] => -> { get "/api/v1/lists/#{@list.id}", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists/{id}", "401"] => -> { get "/api/v1/lists/#{@list.id}" },
        ["GET", "/api/v1/lists/{id}", "403"] => -> { get "/api/v1/lists/#{@list.id}", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/lists/{id}", "404"] => -> { get "/api/v1/lists/999999999", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists/{id}", "429"] => -> { with_exhausted_limit { get "/api/v1/lists/#{@list.id}", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/lists/{id}/items", "200"] => -> { get "/api/v1/lists/#{@list.id}/items", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists/{id}/items", "400"] => -> { get "/api/v1/lists/#{@list.id}/items?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists/{id}/items", "401"] => -> { get "/api/v1/lists/#{@list.id}/items" },
        ["GET", "/api/v1/lists/{id}/items", "403"] => -> { get "/api/v1/lists/#{@list.id}/items", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/lists/{id}/items", "404"] => -> { get "/api/v1/lists/999999999/items", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/lists/{id}/items", "429"] => -> { with_exhausted_limit { get "/api/v1/lists/#{@list.id}/items", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/categories", "200"] => -> { get "/api/v1/categories", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories", "400"] => -> { get "/api/v1/categories?type=settings", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories", "401"] => -> { get "/api/v1/categories" },
        ["GET", "/api/v1/categories", "403"] => -> { get "/api/v1/categories", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/categories", "429"] => -> { with_exhausted_limit { get "/api/v1/categories", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/categories/{slug}", "200"] => -> { get "/api/v1/categories/novels", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories/{slug}", "401"] => -> { get "/api/v1/categories/novels" },
        ["GET", "/api/v1/categories/{slug}", "403"] => -> { get "/api/v1/categories/novels", headers: bearer(ApiTokenSecrets::NON_MEMBER) },
        ["GET", "/api/v1/categories/{slug}", "404"] => -> { get "/api/v1/categories/no-such-category", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories/{slug}", "429"] => -> { with_exhausted_limit { get "/api/v1/categories/novels", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/categories/{slug}/books", "200"] => -> { get "/api/v1/categories/novels/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories/{slug}/books", "400"] => -> { get "/api/v1/categories/novels/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories/{slug}/books", "401"] => -> { get "/api/v1/categories/novels/books" },
        ["GET", "/api/v1/categories/{slug}/books", "403"] => -> { get "/api/v1/categories/novels/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/categories/{slug}/books", "404"] => -> { get "/api/v1/categories/no-such-category/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/categories/{slug}/books", "429"] => -> { with_exhausted_limit { get "/api/v1/categories/novels/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/categories/{slug}/books", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/categories/novels/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/categories/{slug}/books", "400"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/categories/novels/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/categories/{slug}/books", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/categories/novels/books" },
        ["GET", "/api/v1/ranking_configurations/{id}/categories/{slug}/books", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/categories/novels/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/ranking_configurations/{id}/categories/{slug}/books", "404"] => -> { get "/api/v1/ranking_configurations/999999999/categories/novels/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/categories/{slug}/books", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/categories/novels/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/authors/{slug}/books", "200"] => -> { get "/api/v1/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors/{slug}/books", "400"] => -> { get "/api/v1/authors/stephen-king/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors/{slug}/books", "401"] => -> { get "/api/v1/authors/stephen-king/books" },
        ["GET", "/api/v1/authors/{slug}/books", "403"] => -> { get "/api/v1/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/authors/{slug}/books", "404"] => -> { get "/api/v1/authors/no-such-author/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/authors/{slug}/books", "429"] => -> { with_exhausted_limit { get "/api/v1/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/ranking_configurations/{id}/authors/{slug}/books", "200"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/authors/{slug}/books", "400"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/authors/stephen-king/books?page=0", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/authors/{slug}/books", "401"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/authors/stephen-king/books" },
        ["GET", "/api/v1/ranking_configurations/{id}/authors/{slug}/books", "403"] => -> { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/ranking_configurations/{id}/authors/{slug}/books", "404"] => -> { get "/api/v1/ranking_configurations/999999999/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/ranking_configurations/{id}/authors/{slug}/books", "429"] => -> { with_exhausted_limit { get "/api/v1/ranking_configurations/#{ranking_configurations(:books_global).id}/authors/stephen-king/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/search/books", "200"] => lambda {
          ::Search::Books::Search::BookGeneral.stubs(:call).returns([{id: books_books(:war_and_peace).id.to_s, score: 1.0, source: {}}])
          get "/api/v1/search/books?q=war", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/search/books", "400"] => -> { get "/api/v1/search/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/search/books", "401"] => -> { get "/api/v1/search/books?q=war" },
        ["GET", "/api/v1/search/books", "403"] => -> { get "/api/v1/search/books?q=war", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/search/books", "429"] => -> { with_exhausted_limit { get "/api/v1/search/books?q=war", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/search/books", "503"] => lambda {
          ::Search::Books::Search::BookGeneral.stubs(:call).raises(Faraday::ConnectionFailed, "down")
          get "/api/v1/search/books?q=war", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/search/authors", "200"] => lambda {
          ::Search::Books::Search::AuthorGeneral.stubs(:call).returns([{id: books_authors(:tolstoy).id.to_s, score: 1.0, source: {}}])
          get "/api/v1/search/authors?q=tolstoy", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/search/authors", "400"] => -> { get "/api/v1/search/authors", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/search/authors", "401"] => -> { get "/api/v1/search/authors?q=tolstoy" },
        ["GET", "/api/v1/search/authors", "403"] => -> { get "/api/v1/search/authors?q=tolstoy", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/search/authors", "429"] => -> { with_exhausted_limit { get "/api/v1/search/authors?q=tolstoy", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/search/authors", "503"] => lambda {
          ::Search::Books::Search::AuthorGeneral.stubs(:call).raises(Faraday::ConnectionFailed, "down")
          get "/api/v1/search/authors?q=tolstoy", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/search/categories", "200"] => -> { get "/api/v1/search/categories?q=novel", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/search/categories", "400"] => -> { get "/api/v1/search/categories", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/search/categories", "401"] => -> { get "/api/v1/search/categories?q=novel" },
        ["GET", "/api/v1/search/categories", "403"] => -> { get "/api/v1/search/categories?q=novel", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/search/categories", "429"] => -> { with_exhausted_limit { get "/api/v1/search/categories?q=novel", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/countries", "200"] => -> { get "/api/v1/countries", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/countries", "400"] => -> { get "/api/v1/countries?sort=popularity", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/countries", "401"] => -> { get "/api/v1/countries" },
        ["GET", "/api/v1/countries", "403"] => -> { get "/api/v1/countries", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/countries", "429"] => -> { with_exhausted_limit { get "/api/v1/countries", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/languages", "200"] => -> { get "/api/v1/languages", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/languages", "400"] => -> { get "/api/v1/languages?sort=popularity", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/languages", "401"] => -> { get "/api/v1/languages" },
        ["GET", "/api/v1/languages", "403"] => -> { get "/api/v1/languages", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/languages", "429"] => -> { with_exhausted_limit { get "/api/v1/languages", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/penalties", "200"] => -> { get "/api/v1/penalties", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/penalties", "401"] => -> { get "/api/v1/penalties" },
        ["GET", "/api/v1/penalties", "403"] => -> { get "/api/v1/penalties", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/penalties", "429"] => -> { with_exhausted_limit { get "/api/v1/penalties", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/discover/books", "200"] => lambda {
          ::Search::Books::Search::BookAdvanced.stubs(:call).returns({ids: [books_books(:war_and_peace).id], total: 1, total_relation: "eq"})
          get "/api/v1/discover/books?language=english&order=random&seed=3", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/discover/books", "400"] => -> { get "/api/v1/discover/books?rank_min=10&rank_max=5", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/discover/books", "401"] => -> { get "/api/v1/discover/books" },
        ["GET", "/api/v1/discover/books", "403"] => -> { get "/api/v1/discover/books", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/discover/books", "404"] => -> { get "/api/v1/discover/books?language=klingon", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/discover/books", "429"] => -> { with_exhausted_limit { get "/api/v1/discover/books", headers: bearer(ApiTokenSecrets::MEMBER) } },
        ["GET", "/api/v1/discover/books", "503"] => lambda {
          ::Search::Books::Search::BookAdvanced.stubs(:call).raises(Faraday::ConnectionFailed, "down")
          get "/api/v1/discover/books", headers: bearer(ApiTokenSecrets::MEMBER)
        },
        ["GET", "/api/v1/my/lists", "200"] => -> { get "/api/v1/my/lists", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/lists", "400"] => -> { get "/api/v1/my/lists?page=0", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/lists", "401"] => -> { get "/api/v1/my/lists" },
        ["GET", "/api/v1/my/lists", "403"] => -> { get "/api/v1/my/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/my/lists", "429"] => -> { with_exhausted_limit { get "/api/v1/my/lists", headers: bearer(ApiTokenSecrets::LIBRARY_READ) } },
        ["POST", "/api/v1/my/lists", "201"] => -> { post "/api/v1/my/lists", params: {name: "Summer"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists", "400"] => -> { post "/api/v1/my/lists", params: {}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists", "401"] => -> { post "/api/v1/my/lists", params: {name: "Summer"}, as: :json },
        ["POST", "/api/v1/my/lists", "403"] => -> { post "/api/v1/my/lists", params: {name: "Summer"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["POST", "/api/v1/my/lists", "404"] => -> { post "/api/v1/my/lists", params: {name: "Summer", books: ["no-such-book"]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists", "422"] => -> { post "/api/v1/my/lists", params: {name: "Summer", list_type: "read"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists", "429"] => lambda {
          ::Services::Api::LibraryBudget.reserve(users(:regular_user), 1_000)
          post "/api/v1/my/lists", params: {name: "Summer", books: [books_books(:war_and_peace).slug]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY)
        },
        ["PATCH", "/api/v1/my/lists/{list}", "200"] => -> { patch "/api/v1/my/lists/favorites", params: {public: true}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}", "400"] => -> { patch "/api/v1/my/lists/favorites", params: {}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}", "401"] => -> { patch "/api/v1/my/lists/favorites", params: {public: true}, as: :json },
        ["PATCH", "/api/v1/my/lists/{list}", "403"] => -> { patch "/api/v1/my/lists/favorites", params: {public: true}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["PATCH", "/api/v1/my/lists/{list}", "404"] => -> { patch "/api/v1/my/lists/bogus", params: {public: true}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}", "422"] => -> { patch "/api/v1/my/lists/favorites", params: {name: "Renamed"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}", "429"] => -> { with_exhausted_limit { patch "/api/v1/my/lists/favorites", params: {public: true}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) } },
        ["DELETE", "/api/v1/my/lists/{list}", "200"] => lambda {
          list = ::Books::UserList.create!(user: users(:regular_user), name: "Doomed", list_type: :custom)
          delete "/api/v1/my/lists/#{list.id}", headers: bearer(ApiTokenSecrets::LIBRARY)
        },
        ["DELETE", "/api/v1/my/lists/{list}", "401"] => -> { delete "/api/v1/my/lists/favorites" },
        ["DELETE", "/api/v1/my/lists/{list}", "403"] => -> { delete "/api/v1/my/lists/favorites", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["DELETE", "/api/v1/my/lists/{list}", "404"] => -> { delete "/api/v1/my/lists/bogus", headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["DELETE", "/api/v1/my/lists/{list}", "422"] => -> { delete "/api/v1/my/lists/favorites", headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["DELETE", "/api/v1/my/lists/{list}", "429"] => -> { with_exhausted_limit { delete "/api/v1/my/lists/favorites", headers: bearer(ApiTokenSecrets::LIBRARY) } },
        ["GET", "/api/v1/my/lists/{list}/books", "200"] => -> { get "/api/v1/my/lists/read/books", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/lists/{list}/books", "400"] => -> { get "/api/v1/my/lists/read/books?sort=rank", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/lists/{list}/books", "401"] => -> { get "/api/v1/my/lists/read/books" },
        ["GET", "/api/v1/my/lists/{list}/books", "403"] => -> { get "/api/v1/my/lists/read/books", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/my/lists/{list}/books", "404"] => -> { get "/api/v1/my/lists/bogus/books", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/lists/{list}/books", "429"] => -> { with_exhausted_limit { get "/api/v1/my/lists/read/books", headers: bearer(ApiTokenSecrets::LIBRARY_READ) } },
        ["GET", "/api/v1/my/books/{slug}/lists", "200"] => -> { get "/api/v1/my/books/#{books_books(:war_and_peace).slug}/lists", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/books/{slug}/lists", "400"] => -> { get "/api/v1/my/books/#{books_books(:war_and_peace).slug}/lists?page=0", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/books/{slug}/lists", "401"] => -> { get "/api/v1/my/books/#{books_books(:war_and_peace).slug}/lists" },
        ["GET", "/api/v1/my/books/{slug}/lists", "403"] => -> { get "/api/v1/my/books/#{books_books(:war_and_peace).slug}/lists", headers: bearer(ApiTokenSecrets::MEMBER) },
        ["GET", "/api/v1/my/books/{slug}/lists", "404"] => -> { get "/api/v1/my/books/no-such-book/lists", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["GET", "/api/v1/my/books/{slug}/lists", "429"] => -> { with_exhausted_limit { get "/api/v1/my/books/#{books_books(:war_and_peace).slug}/lists", headers: bearer(ApiTokenSecrets::LIBRARY_READ) } },
        ["GET", "/api/v1/my/ranking_configurations", "200"] => -> { get "/api/v1/my/ranking_configurations", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations", "400"] => -> { get "/api/v1/my/ranking_configurations?page=0", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations", "401"] => -> { get "/api/v1/my/ranking_configurations" },
        ["GET", "/api/v1/my/ranking_configurations", "403"] => -> { get "/api/v1/my/ranking_configurations", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/my/ranking_configurations", "429"] => -> { with_exhausted_limit { get "/api/v1/my/ranking_configurations", headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["POST", "/api/v1/my/ranking_configurations", "201"] => lambda {
          ::RankingConfigurations::RefreshJob.stubs(:perform_async)
          post "/api/v1/my/ranking_configurations", params: {name: "Coverage ranking"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS)
        },
        ["POST", "/api/v1/my/ranking_configurations", "400"] => -> { post "/api/v1/my/ranking_configurations", params: {}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations", "401"] => -> { post "/api/v1/my/ranking_configurations", params: {name: "Coverage ranking"}, as: :json },
        ["POST", "/api/v1/my/ranking_configurations", "403"] => -> { post "/api/v1/my/ranking_configurations", params: {name: "Coverage ranking"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["POST", "/api/v1/my/ranking_configurations", "404"] => -> { post "/api/v1/my/ranking_configurations", params: {name: "Coverage ranking", exclude_list_ids: [999_999_999]}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations", "422"] => -> { post "/api/v1/my/ranking_configurations", params: {name: "Coverage ranking", settings: {bogus: 1}}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations", "429"] => -> { with_exhausted_limit { post "/api/v1/my/ranking_configurations", params: {name: "Coverage ranking"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["GET", "/api/v1/my/ranking_configurations/{id}", "200"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations/{id}", "401"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}" },
        ["GET", "/api/v1/my/ranking_configurations/{id}", "403"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/my/ranking_configurations/{id}", "404"] => -> { get "/api/v1/my/ranking_configurations/999999999", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations/{id}", "429"] => -> { with_exhausted_limit { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "200"] => -> { patch "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", params: {name: "Renamed"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "400"] => -> { patch "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", params: {}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "401"] => -> { patch "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", params: {name: "Renamed"}, as: :json },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "403"] => -> { patch "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", params: {name: "Renamed"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "404"] => -> { patch "/api/v1/my/ranking_configurations/999999999", params: {name: "Renamed"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "422"] => -> { patch "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", params: {colour: "red"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["PATCH", "/api/v1/my/ranking_configurations/{id}", "429"] => -> { with_exhausted_limit { patch "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", params: {name: "Renamed"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "200"] => lambda {
          list = ::Books::List.create!(name: "Coverage list", source: "Test", status: :active)
          post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: [list.id]}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS)
        },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "400"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: []}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "401"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: [1]}, as: :json },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "403"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: [1]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "404"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: [999_999_999]}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "422"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: [1], colour: "red"}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations/{id}/lists", "429"] => -> { with_exhausted_limit { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists", params: {list_ids: [1]}, as: :json, headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}/lists", "200"] => lambda {
          list = ::Books::List.create!(name: "Coverage list", source: "Test", status: :active)
          delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists?list_ids=#{list.id}", headers: bearer(ApiTokenSecrets::RANKINGS)
        },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}/lists", "400"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists" + "?list_ids=abc", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}/lists", "401"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists" + "?list_ids=1" },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}/lists", "403"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists" + "?list_ids=1", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}/lists", "404"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists" + "?list_ids=999999999", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}/lists", "429"] => -> { with_exhausted_limit { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/lists" + "?list_ids=1", headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["GET", "/api/v1/my/ranking_configurations/{id}/available_lists", "200"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/available_lists", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations/{id}/available_lists", "400"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/available_lists" + "?page=0", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations/{id}/available_lists", "401"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/available_lists" },
        ["GET", "/api/v1/my/ranking_configurations/{id}/available_lists", "403"] => -> { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/available_lists", headers: bearer(ApiTokenSecrets::MUSIC_ONLY) },
        ["GET", "/api/v1/my/ranking_configurations/{id}/available_lists", "404"] => -> { get "/api/v1/my/ranking_configurations/999999999/available_lists", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["GET", "/api/v1/my/ranking_configurations/{id}/available_lists", "429"] => -> { with_exhausted_limit { get "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/available_lists", headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "202"] => lambda {
          ::RankingConfigurations::RefreshJob.stubs(:perform_async)
          post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/refresh", headers: bearer(ApiTokenSecrets::RANKINGS)
        },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "401"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/refresh" },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "403"] => -> { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/refresh", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "404"] => -> { post "/api/v1/my/ranking_configurations/999999999/refresh", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "409"] => lambda {
          ranking_configurations(:books_user).update_columns(refresh_status: ::RankingConfiguration.refresh_statuses[:running], refresh_requested_at: Time.current)
          post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/refresh", headers: bearer(ApiTokenSecrets::RANKINGS)
        },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "429"] => -> { with_exhausted_limit { post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/refresh", headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["POST", "/api/v1/my/ranking_configurations/{id}/refresh", "503"] => lambda {
          ranking_configurations(:books_user).update_columns(refresh_status: ::RankingConfiguration.refresh_statuses[:idle])
          ::RankingConfigurations::RefreshJob.stubs(:perform_async).raises(Redis::CannotConnectError)
          post "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}/refresh", headers: bearer(ApiTokenSecrets::RANKINGS)
        },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}", "200"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}", "401"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}" },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}", "403"] => -> { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}", "404"] => -> { delete "/api/v1/my/ranking_configurations/999999999", headers: bearer(ApiTokenSecrets::RANKINGS) },
        ["DELETE", "/api/v1/my/ranking_configurations/{id}", "429"] => -> { with_exhausted_limit { delete "/api/v1/my/ranking_configurations/#{ranking_configurations(:books_user).id}", headers: bearer(ApiTokenSecrets::RANKINGS) } },
        ["POST", "/api/v1/my/lists/{list}/books", "200"] => -> { post "/api/v1/my/lists/want_to_read/books", params: {books: [books_books(:war_and_peace).slug]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists/{list}/books", "400"] => -> { post "/api/v1/my/lists/want_to_read/books", params: {books: []}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists/{list}/books", "401"] => -> { post "/api/v1/my/lists/want_to_read/books", params: {books: [books_books(:war_and_peace).slug]}, as: :json },
        ["POST", "/api/v1/my/lists/{list}/books", "403"] => -> { post "/api/v1/my/lists/want_to_read/books", params: {books: [books_books(:war_and_peace).slug]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["POST", "/api/v1/my/lists/{list}/books", "404"] => -> { post "/api/v1/my/lists/bogus/books", params: {books: [books_books(:war_and_peace).slug]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists/{list}/books", "422"] => -> { post "/api/v1/my/lists/favorites/books", params: {books: [books_books(:war_and_peace).slug], completed_on: "2024-03-01"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["POST", "/api/v1/my/lists/{list}/books", "429"] => lambda {
          ::Services::Api::LibraryBudget.reserve(users(:regular_user), 1_000)
          post "/api/v1/my/lists/want_to_read/books", params: {books: [books_books(:war_and_peace).slug]}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY)
        },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "200"] => -> { patch "/api/v1/my/lists/read/books/#{books_books(:clash).slug}", params: {completed_on: "2024-03-01"}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "400"] => -> { patch "/api/v1/my/lists/read/books/#{books_books(:clash).slug}", params: {}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "401"] => -> { patch "/api/v1/my/lists/read/books/#{books_books(:clash).slug}", params: {position: 1}, as: :json },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "403"] => -> { patch "/api/v1/my/lists/read/books/#{books_books(:clash).slug}", params: {position: 1}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "404"] => -> { patch "/api/v1/my/lists/bogus/books/#{books_books(:clash).slug}", params: {position: 1}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "422"] => -> { patch "/api/v1/my/lists/read/books/#{books_books(:clash).slug}", params: {position: 99}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["PATCH", "/api/v1/my/lists/{list}/books/{slug}", "429"] => lambda {
          ::Services::Api::LibraryBudget.reserve(users(:regular_user), 1_000)
          patch "/api/v1/my/lists/read/books/#{books_books(:clash).slug}", params: {position: 1}, as: :json, headers: bearer(ApiTokenSecrets::LIBRARY)
        },
        ["DELETE", "/api/v1/my/lists/{list}/books", "200"] => -> { delete "/api/v1/my/lists/want_to_read/books?books=#{books_books(:war_and_peace).slug}", headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["DELETE", "/api/v1/my/lists/{list}/books", "400"] => -> { delete "/api/v1/my/lists/want_to_read/books", headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["DELETE", "/api/v1/my/lists/{list}/books", "401"] => -> { delete "/api/v1/my/lists/want_to_read/books?books=x" },
        ["DELETE", "/api/v1/my/lists/{list}/books", "403"] => -> { delete "/api/v1/my/lists/want_to_read/books?books=x", headers: bearer(ApiTokenSecrets::LIBRARY_READ) },
        ["DELETE", "/api/v1/my/lists/{list}/books", "404"] => -> { delete "/api/v1/my/lists/bogus/books?books=#{books_books(:war_and_peace).slug}", headers: bearer(ApiTokenSecrets::LIBRARY) },
        ["DELETE", "/api/v1/my/lists/{list}/books", "422"] => lambda {
          ::Services::UserLists::RemoveItems.stubs(:call).returns(::Services::UserLists::MutationResult.stale_item)
          delete "/api/v1/my/lists/want_to_read/books?books=#{books_books(:war_and_peace).slug}", headers: bearer(ApiTokenSecrets::LIBRARY)
        },
        ["DELETE", "/api/v1/my/lists/{list}/books", "429"] => lambda {
          ::Services::Api::LibraryBudget.reserve(users(:regular_user), 1_000)
          delete "/api/v1/my/lists/want_to_read/books?books=#{books_books(:war_and_peace).slug}", headers: bearer(ApiTokenSecrets::LIBRARY)
        }
      }.freeze

      setup do
        host! "dev-new.thegreatestbooks.org"
        RankedItem.create!(item: books_books(:war_and_peace), ranking_configuration: ranking_configurations(:books_global), rank: 1, score: 100)
        RankedItem.create!(item: books_authors(:tolstoy), ranking_configuration: ranking_configurations(:books_authors_global), rank: 1, score: 100)
        # One active books list, weighted on the primary and carrying one
        # resolved item, so every lists response in the map renders a row. The
        # fixtures cannot supply it: none is active, and the two that carry
        # items point at a book that does not exist or at a movie.
        @list = ::Books::List.create!(name: "Coverage list", status: :active)
        ListItem.create!(list: @list, listable: books_books(:war_and_peace), position: 1)
        RankedList.create!(list: @list, ranking_configuration: ranking_configurations(:books_global), weight: 10)
      end

      test "the map and the document describe the same responses" do
        # .to_a on both: openapi_first exposes routes and responses as lazy
        # enumerators, and request_method is already upcased ("GET").
        documented = OpenapiFirst::Test[:default].routes.to_a.flat_map do |route|
          route.responses.to_a.map { |resp| [route.request_method, route.path, resp.status.to_s] }
        end.uniq

        assert_equal documented.sort, EXERCISES.keys.sort,
          "documented responses and EXERCISES disagree -- add the missing entry to whichever side lacks it"
      end

      test "every documented response is reachable and conforms" do
        EXERCISES.each do |(_method, _path, status), exercise|
          # The map outgrew the member tier's 60 requests a minute, which counts
          # per account across all entries; each entry gets a fresh window.
          Rails.application.config.x.rate_limit_store.clear
          instance_exec(&exercise)
          # Request validation would reject the deliberately bad page=0 request.
          assert_api_response_conform(status: Integer(status))
          # The 200 and 503 search entries stub the index; clear it so the next
          # entry is not answered by a stub.
          ::Search::Books::Search::BookGeneral.unstub(:call)
        end
      end

      private

      def with_exhausted_ip_window
        minute = Services::Api::RateLimiter::Window.new(limit: 60, remaining: 0, reset_at: 30.seconds.from_now, exceeded: true)
        Services::Api::RateLimiter.stubs(:hit_unauthenticated).returns(Services::Api::RateLimiter::Verdict.new(minute: minute, day: nil))
        yield
      ensure
        Services::Api::RateLimiter.unstub(:hit_unauthenticated)
      end
    end
  end
end
