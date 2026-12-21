require "test_helper"

module Books
  class BooksControllerTest < ActionDispatch::IntegrationTest
    setup do
      host! "dev-new.thegreatestbooks.org"
      @rc = ranking_configurations(:books_global)
      @book = books_books(:war_and_peace)
    end

    def attach_cover(record, metadata)
      image = Image.new(parent: record, primary: true)
      image.file.attach(ActiveStorage::Blob.create_and_upload!(
        io: File.open(file_fixture("test_image.png")), filename: "c.png",
        content_type: "image/png", metadata: metadata
      ))
      image.save!
      image
    end

    test "a qualifying cover becomes og:image with the title as alt" do
      image = attach_cover(@book, {width: 300, height: 450, analyzed: true})

      get "/book/#{@book.slug}"

      assert_response :success
      cdn = Rails.application.config.domain_settings[:books][:images_cdn][:default]
      assert_equal "#{cdn}/#{image.file.key}", css_select("meta[property='og:image']").first["content"]
      assert_select "meta[property='og:image:alt'][content=?]", @book.title
      assert_select "meta[name='twitter:card'][content=summary]"
    end

    test "og:title is title by authors with no site suffix" do
      names = @book.book_authors.map { |ba| ba.author.name }.join(", ")
      assert_predicate names, :present?

      get "/book/#{@book.slug}"

      assert_select "meta[property='og:title'][content=?]", "#{@book.title} by #{names}"
    end

    test "og:title is the bare title for a book with no authors" do
      @book.book_authors.destroy_all

      get "/book/#{@book.slug}"

      assert_response :success
      assert_select "meta[property='og:title'][content=?]", @book.title
    end

    test "a book without a cover has no og:image" do
      @book.images.destroy_all

      get "/book/#{@book.slug}"

      assert_response :success
      assert_select "meta[property='og:image']", 0
      assert_select "meta[property='og:image:alt']", 0
    end

    test "a cover without measured dimensions has no og:image" do
      @book.images.destroy_all
      attach_cover(@book, {identified: true})

      get "/book/#{@book.slug}"

      assert_response :success
      assert_select "meta[property='og:image']", 0
    end

    IMESSAGE_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) " \
      "Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0"
    OLD_SAFARI_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) " \
      "Version/9.0.1 Safari/601.2.4"

    test "a link-preview fetcher gets the book page" do
      get "/book/#{@book.slug}", headers: {"User-Agent" => IMESSAGE_UA}

      assert_response :success
    end

    test "an old browser still gets the unsupported-browser page" do
      get "/book/#{@book.slug}", headers: {"User-Agent" => OLD_SAFARI_UA}

      assert_response :not_acceptable
    end

    test "the canonical link is the bare book path" do
      get "/book/#{@book.slug}?ref=x"

      assert_equal "http://dev-new.thegreatestbooks.org/book/#{@book.slug}",
        css_select("link[rel=canonical]").first&.[]("href")
    end

    test "the canonical link drops the ranking configuration" do
      get "/rc/#{@rc.id}/book/#{@book.slug}"

      assert_equal "http://dev-new.thegreatestbooks.org/book/#{@book.slug}",
        css_select("link[rel=canonical]").first&.[]("href")
    end

    test "renders a book by slug" do
      get "/book/#{@book.slug}"
      assert_response :success
    end

    test "the location group shows each direct location once, as a trail" do
      book = books_books(:war_and_peace)
      book.category_items.destroy_all
      na = ::Books::Category.create!(name: "North America", category_type: :location)
      us = ::Books::Category.create!(name: "United States", category_type: :location, parent: na)
      chicago = ::Books::Category.create!(name: "Chicago", category_type: :location, parent: us)
      CategoryItem.create!(category: chicago, item: book)
      Categories::AncestorReconciler.call(item_ids: [book.id])

      get "/book/#{book.slug}"

      assert_response :success
      assert_select "[data-testid='location-trail']", 1
      assert_select("[data-testid='location-trail']") { |el| refute_includes el.text.squish, " ," }
    end

    test "404s for an unknown slug" do
      get "/book/no-such-book"
      assert_response :not_found
    end

    test "does not fall back to a primary key lookup" do
      get "/book/#{@book.id}"
      assert_response :not_found
    end

    test "marks a ranked book indexable" do
      RankedItem.create!(item: @book, ranking_configuration: @rc, rank: 1, score: 100)

      get "/book/#{@book.slug}"

      assert @controller.view_assigns["indexable"]
    end

    test "marks an unranked book not indexable" do
      get "/book/#{@book.slug}"

      refute @controller.view_assigns["indexable"]
    end

    test "renders a book whose slug is purely numeric" do
      numeric = Books::Book.create!(title: "Nineteen Eighty-Four Vol 1", slug: "1984")

      get "/book/1984"

      assert_response :success
      assert_equal numeric.id, @controller.view_assigns["book"].id
    end

    test "sanitizes description content before rendering" do
      Description.create!(
        describable: @book,
        kind: :summary,
        locale: "en",
        source: :manual,
        content: "Nice book. <img src=x onerror=alert(1)>"
      )

      get "/book/#{@book.slug}"

      assert_response :success
      refute_includes response.body, "onerror"
    end
    test "treats a book with a null rank as unranked instead of raising" do
      item = RankedItem.new(item: @book, ranking_configuration: @rc, rank: nil, score: 10)
      item.save!(validate: false)

      get "/book/#{@book.slug}"

      assert_response :success
      assert_nil @controller.view_assigns["ranked_item"]
      assert_nil @controller.view_assigns["ranked_count"]
      refute @controller.view_assigns["indexable"]
    end

    def add_fed_list(book, name:, weight:, position: 1, rc: @rc)
      list = Books::List.create!(name: name, status: :active)
      RankedList.create!(list: list, ranking_configuration: rc, weight: weight)
      ListItem.create!(list: list, listable: book, position: position)
      list
    end

    test "show assigns the book's lists heaviest first" do
      light = add_fed_list(@book, name: "Light", weight: 20)
      heavy = add_fed_list(@book, name: "Heavy", weight: 90)
      none = add_fed_list(@book, name: "Aardvark", weight: nil)

      get "/book/#{@book.slug}"

      listings = @controller.view_assigns["listings"]
      assert_equal [heavy.id, light.id, none.id], listings.map(&:list_id)
      assert_equal [90, 20], listings.first(2).map { |l| l.weight.to_i }
      assert_nil listings.last.weight
    end

    test "show assigns batched item counts for the lists" do
      list = add_fed_list(@book, name: "Counted", weight: 50)
      ListItem.create!(list: list, listable: books_books(:crime_and_punishment), position: 2)

      get "/book/#{@book.slug}"

      assert_equal({list.id => 2}, @controller.view_assigns["list_item_counts"])
    end

    test "a ranked book assigns the configuration's ranked count" do
      RankedItem.create!(item: @book, ranking_configuration: @rc, rank: 1, score: 10)

      get "/book/#{@book.slug}"

      expected = @rc.ranked_items.where.not(rank: nil).count
      assert_equal expected, @controller.view_assigns["ranked_count"]
      assert_select "[data-testid='rank-stats']"
    end

    test "an unranked book assigns no ranked count" do
      get "/book/#{@book.slug}"

      assert_nil @controller.view_assigns["ranked_count"]
      assert_select "[data-testid='rank-stats']", 0
    end

    test "under another configuration the lists and weights are that configuration's" do
      rc = ranking_configurations(:books_inherited)
      other = add_fed_list(@book, name: "Only on inherited", weight: 70, rc: rc)
      RankedItem.create!(item: @book, ranking_configuration: @rc, rank: 1, score: 10)
      inherited_item = RankedItem.create!(item: @book, ranking_configuration: rc, rank: 2, score: 77.5)

      get "/rc/#{rc.id}/book/#{@book.slug}"

      assert_equal inherited_item, @controller.view_assigns["ranked_item"]
      assert_equal rc.ranked_items.where.not(rank: nil).count, @controller.view_assigns["ranked_count"]
      assert_select "a[href=?]", "/rc/#{rc.id}/lists/#{other.id}"

      listing = @controller.view_assigns["listings"].find { |l| l.list_id == other.id }
      assert_equal 70, listing.weight.to_i

      get "/book/#{@book.slug}"

      assert_not_includes @controller.view_assigns["listings"].map(&:list_id), other.id
      assert_select "a[href=?]", "/lists/#{other.id}", 0
    end

    test "rendering many lists costs the same number of queries" do
      book = books_books(:crime_and_punishment)
      add_fed_list(book, name: "List 0", weight: 10)

      get "/book/#{book.slug}"
      baseline = count_queries { get "/book/#{book.slug}" }

      (1..29).each { |i| add_fed_list(book, name: "List #{i}", weight: 10 + i) }
      with_more = count_queries { get "/book/#{book.slug}" }

      assert_select "[data-testid='book-list-row']", 30
      assert_equal baseline, with_more, "rendering lists must not issue a query per list"
    end

    test "list names on the book page link to the list" do
      book = books_books(:war_and_peace)
      list = Books::List.create!(name: "Guardian 100", status: :active)
      RankedList.create!(list: list, ranking_configuration: @rc, weight: 50)
      ListItem.create!(list: list, listable: book, position: 1)

      get "/book/#{book.slug}"

      assert_response :success
      assert_select "a[href=?]", "/lists/#{list.id}"
    end

    test "assigns the review summary and only the written reviews" do
      get "/book/#{@book.slug}"

      assert_response :success
      assert_equal review_summaries(:war_and_peace), @controller.view_assigns["review_summary"]
      assert_equal 2, @controller.view_assigns["reviews"].size
      assert @controller.view_assigns["reviews"].all? { |review| review.body.present? }
    end

    test "orders the reviews newest first" do
      older = Review.create!(user: users(:password_user), reviewable: @book, rating: 2, body: "<p>Older.</p>")
      older.update_columns(created_at: 5.years.ago)

      get "/book/#{@book.slug}"

      assert_equal older.id, @controller.view_assigns["reviews"].last.id
    end

    test "renders the summary line and the reviews card for a rated book" do
      get "/book/#{@book.slug}"

      assert_select "[data-testid='review-summary-line']"
      assert_select "#ratings-reviews"
      assert_select "[data-testid='review']", 2
    end

    test "renders the card without a review list for a book rated but not reviewed" do
      book = books_books(:crime_and_punishment)

      get "/book/#{book.slug}"

      assert_select "#ratings-reviews"
      assert_select "[data-testid='review']", 0
    end

    test "renders no rating surface at all for an unrated book" do
      book = books_books(:got)

      get "/book/#{book.slug}"

      assert_response :success
      assert_select "[data-testid='review-summary-line']", 0
      assert_select "#ratings-reviews", 0
    end

    test "renders review bodies as markup rather than escaping them" do
      get "/book/#{@book.slug}"

      assert_select "[data-testid='review-body'] p", text: "Worth every one of its twelve hundred pages."
    end

    # The N+1 guard. Written as a comparison rather than a fixed count so that an
    # unrelated query added to #show does not fail it -- what must hold is that the
    # number of queries is independent of the number of reviews rendered.
    test "renders any number of reviews with the same number of queries" do
      book = books_books(:crime_and_punishment)
      Review.create!(user: users(:editor_user), reviewable: book, rating: 5, body: "<p>One.</p>")

      # One throwaway request first. BookSimilar memoises the Fiction/Nonfiction
      # category ids per process, so the very first #show in a worker pays one extra
      # query that no later request does. Measuring baseline cold made this test fail
      # roughly one run in two, depending on whether the seed happened to put another
      # test that touches BookSimilar ahead of it. Warming costs the guard nothing:
      # both measurements are still taken warm, so a genuine per-review N+1 shows up
      # exactly as before.
      get "/book/#{book.slug}"
      baseline = count_queries { get "/book/#{book.slug}" }

      Review.create!(user: users(:admin_user), reviewable: book, rating: 4, body: "<p>Two.</p>")
      Review.create!(user: users(:password_user), reviewable: book, rating: 3, body: "<p>Three.</p>")
      with_more = count_queries { get "/book/#{book.slug}" }

      # Without this, the comparison above passes trivially if CardComponent#render?
      # ever returns false or the card is dropped from the view -- zero queries would
      # equal zero queries either way. Pin that the reviews actually rendered so the
      # query-count comparison is guarding something real.
      assert_select "[data-testid='review']", 3

      assert_equal baseline, with_more,
        "rendering reviews must not issue a query per review"
    end

    test "renders the rating widget for every visitor" do
      get "/book/#{@book.slug}"

      assert_select "#review_widget [data-controller='reviews--widget']"
    end

    test "renders the widget with no user-specific state for an anonymous visitor" do
      get "/book/#{@book.slug}"

      # Mirrors the component's own pinned neutral-fill selector
      # (test/components/reviews/widget_component_test.rb) -- the stars span is
      # always present (Task 6), so "no user-specific state" now means a zero
      # fill rather than an absent element.
      assert_select "#review_widget [data-testid='review-widget-stars'] [data-testid='star-fill'][style='width: 0.0%']", count: 5
    end

    # The very first rating on an unrated book has to have something to replace.
    test "renders an empty summary-line target for an unrated book" do
      get "/book/#{books_books(:got).slug}"

      assert_response :success
      assert_select "#review_summary_line"
    end

    test "renders the summary-line target for a rated book" do
      get "/book/#{@book.slug}"

      assert_select "#review_summary_line [data-testid='review-summary-line']"
    end

    # --- Author, category and country links, and the details card ---

    test "the author name links to the author page" do
      get "/book/#{@book.slug}"

      assert_select "a[href=?]", "/author/leo-tolstoy", text: "Leo Tolstoy"
    end

    test "the author link carries the ranking configuration prefix" do
      rc = ranking_configurations(:books_inherited)

      get "/rc/#{rc.id}/book/#{@book.slug}"

      assert_select "a[href=?]", "/rc/#{rc.id}/author/leo-tolstoy"
    end

    test "each category links to that category's filtered list" do
      get "/book/#{@book.slug}"

      assert_select "a[href=?]", "/the-greatest/classics/books", text: "Classics"
      assert_select "a[href=?]", "/the-greatest/novels/books", text: "Novels"
    end

    # A location category routes through the same grammar as a genre -- the filter
    # params resolve any active Books::Category by slug, with no type restriction.
    test "a location category links through the same filter grammar as a genre" do
      CategoryItem.create!(category: categories(:books_france_location), item: @book)

      get "/book/#{@book.slug}"

      assert_select "a[href=?]", "/the-greatest/france/books", text: "France"
    end

    test "category links carry the ranking configuration prefix" do
      rc = ranking_configurations(:books_inherited)

      get "/rc/#{rc.id}/book/#{@book.slug}"

      assert_select "a[href=?]", "/rc/#{rc.id}/the-greatest/novels/books"
    end

    # Asserted on the assigned order and on the group's data-category-type, never on
    # the heading copy: "Locations" is a display string a designer may freely change
    # (the browse pages already call the same axis "Book Settings"), whereas the
    # order of the types is the behaviour this controller decides.
    test "groups the categories genre, then subject, then location" do
      CategoryItem.create!(category: categories(:books_france_location), item: @book)
      CategoryItem.create!(category: categories(:books_politics_subject), item: @book)

      get "/book/#{@book.slug}"

      assert_equal %w[genre subject location],
        @controller.view_assigns["categories_by_type"].map(&:first)
    end

    test "an audience group sits between genres and subjects" do
      CategoryItem.create!(category: categories(:books_france_location), item: @book)
      CategoryItem.create!(category: categories(:books_politics_subject), item: @book)
      CategoryItem.create!(category: Books::Category.create!(name: "Young Adult", category_type: :audience), item: @book)

      get "/book/#{@book.slug}"

      assert_equal %w[genre audience subject location],
        @controller.view_assigns["categories_by_type"].map(&:first)
    end

    test "renders the category groups in the order the controller assigned" do
      CategoryItem.create!(category: categories(:books_france_location), item: @book)
      CategoryItem.create!(category: categories(:books_politics_subject), item: @book)

      get "/book/#{@book.slug}"

      assert_equal %w[genre subject location],
        css_select("[data-category-type]").map { |group| group["data-category-type"] }
    end

    test "sorts the categories by name within a group" do
      # Created last, so its id sorts after both fixture genres. The two fixtures
      # already come back from the database in name order, so without a row whose
      # id order and name order disagree this assertion passes whether or not the
      # sort exists.
      adventure = Books::Category.create!(name: "Adventure", category_type: :genre)
      CategoryItem.create!(category: adventure, item: @book)

      get "/book/#{@book.slug}"

      assert_equal ["Adventure", "Classics", "Novels"],
        @controller.view_assigns["categories_by_type"].first.last.map(&:name)
    end

    test "renders the details a book has values for" do
      # page_range drives book_length through the model's derive callback, so this
      # sets both.
      @book.update!(page_range: "1200-1300")

      get "/book/#{@book.slug}"

      assert_equal "1869", detail_value("published")
      assert_equal "French", detail_value("origin")
      assert_equal "Very Long", detail_value("length")
      assert_equal "1200-1300", detail_value("pages")
      assert_equal "Russian", detail_value("original-language")
      assert_equal "Voyna i mir", detail_value("alternate-titles")
    end

    test "the origin links to the country-filtered list" do
      get "/book/#{@book.slug}"

      assert_select "[data-testid='detail-origin'] a[href=?]",
        "/the-greatest-books/written-by/french/authors", text: "French"
    end

    # Books::Country.filterable hides the Unknown row from /countries, so linking it
    # here would route readers into a page the site otherwise conceals. 27% of the
    # corpus sits on that row.
    test "omits an unknown origin rather than linking it" do
      book = books_books(:got)
      book.book_countries.destroy_all
      Books::BookCountry.create!(book: book, country: books_countries(:unknown))

      get "/book/#{book.slug}"

      assert_response :success
      assert_select "[data-testid='detail-origin']", 0
    end

    test "omits a detail row the book has no value for" do
      get "/book/#{@book.slug}"

      assert_select "[data-testid='detail-published']", 1
      assert_select "[data-testid='detail-pages']", 0
      assert_select "[data-testid='detail-length']", 0
    end

    test "renders no details card at all for a book with no metadata" do
      book = Books::Book.create!(title: "A Book With Nothing Known About It")

      get "/book/#{book.slug}"

      assert_response :success
      assert_select "[data-testid='book-details']", 0
    end

    test "shows every alternate title inline when there are five or fewer" do
      @book.update!(alternate_titles: ["Voyna i mir", "La Guerre et la Paix"])

      get "/book/#{@book.slug}"

      assert_equal ["La Guerre et la Paix", "Voyna i mir"],
        css_select("[data-testid='alternate-titles-visible'] li").map { |item| item.text.strip }
      assert_select "[data-testid='alternate-titles-rest']", 0
    end

    test "hides alternate titles past the fifth behind an expander" do
      @book.update!(alternate_titles: %w[Golf Foxtrot Echo Delta Charlie Bravo Alpha])

      get "/book/#{@book.slug}"

      assert_equal %w[Alpha Bravo Charlie Delta Echo],
        css_select("[data-testid='alternate-titles-visible'] li").map { |item| item.text.strip }
      assert_equal %w[Foxtrot Golf],
        css_select("[data-testid='alternate-titles-rest'] li").map { |item| item.text.strip }
    end

    test "show assigns similar books" do
      ::Services::Books::SimilarBooks.stubs(:call).returns(
        ::Services::Books::SimilarBooks::Result.new(
          success?: true,
          data: {books: [::Books::Book.includes(:buy_links).find(books_books(:war_and_peace).id)], more_available: false},
          errors: []
        )
      )

      get book_url(slug: books_books(:crime_and_punishment).slug)

      assert_response :success
      assert_equal [books_books(:war_and_peace).id], @controller.view_assigns["similar_books"].map(&:id)
    end

    test "show renders when the similarity search fails" do
      ::Search::Books::Search::BookSimilar.stubs(:call).raises(StandardError, "opensearch down")

      get book_url(slug: books_books(:crime_and_punishment).slug)

      assert_response :success
      assert_empty @controller.view_assigns["similar_books"]
    end

    test "the book page still renders when the similarity search is down" do
      ::Search::Books::Search::BookSimilar.stubs(:call).raises(Faraday::ConnectionFailed, "down")

      get book_url(slug: books_books(:crime_and_punishment).slug)

      assert_response :success
      assert_empty @controller.view_assigns["similar_books"]
    end

    # --- The full similar-books page ---

    test "similar responds successfully" do
      get book_similar_url(slug: books_books(:crime_and_punishment).slug)

      assert_response :success
    end

    # config.action_dispatch.show_exceptions is :rescuable in the test env, so
    # ActiveRecord::RecordNotFound (a rescuable exception with a registered 404
    # response) is rendered rather than raised through an integration test --
    # confirmed against the identical "404s for an unknown slug" test for #show
    # above, which uses the same assert_response :not_found shape.
    test "similar 404s for an unknown slug" do
      get book_similar_url(slug: "no-such-book")

      assert_response :not_found
    end

    # @indexable is computed AFTER the service call and AND'd with the results,
    # not merely with @ranked_item.present? -- see the two tests below.
    test "marks the similar page indexable when the book is ranked and similar books were found" do
      book = books_books(:crime_and_punishment)
      RankedItem.create!(item: book, ranking_configuration: @rc, rank: 1, score: 100)
      ::Services::Books::SimilarBooks.stubs(:call).returns(
        ::Services::Books::SimilarBooks::Result.new(
          success?: true,
          data: {books: [::Books::Book.includes(:buy_links).find(books_books(:war_and_peace).id)], more_available: false},
          errors: []
        )
      )

      get book_similar_url(slug: book.slug)

      assert @controller.view_assigns["indexable"]
    end

    # A ranked book whose similarity query returns nothing renders only "No
    # similar books found for this title" -- there is no content on the page
    # to index, even though the book itself is ranked.
    test "marks the similar page not indexable when no similar books were found, even for a ranked book" do
      book = books_books(:crime_and_punishment)
      RankedItem.create!(item: book, ranking_configuration: @rc, rank: 1, score: 100)
      ::Services::Books::SimilarBooks.stubs(:call).returns(
        ::Services::Books::SimilarBooks::Result.new(success?: true, data: {books: [], more_available: false}, errors: [])
      )

      get book_similar_url(slug: book.slug)

      refute @controller.view_assigns["indexable"]
    end

    # The corrections DDoS came from a route inside scope "(/rc/:ranking_configuration_id)"
    # whose controller never read the segment: every distinct value returned 200 with a
    # 24h public cache, so each one was a fresh cache key and a full render. This action
    # calls load_ranking_configuration, so garbage 404s instead of being cached.
    # The rc axis is the one that actually caused the outage, so it earns the same
    # depth of proof as assert_unroutable: not just a 404, but that nothing here is
    # cacheable. assert_unroutable's literal shape doesn't fit, though: unlike the
    # corrections routes' rc-axis case (the route sits OUTSIDE that scope and never
    # reaches a controller, so no Cache-Control header is set at all), this route
    # deliberately sits INSIDE the scope and does reach the controller --
    # load_ranking_configuration raises RecordNotFound, which ApplicationController's
    # global `rescue_from ActiveRecord::RecordNotFound, with: :render_not_found`
    # renders, and that handler explicitly calls prevent_caching (Cacheable sets
    # "private, no-store") before rendering. So the header here is not absent, it
    # is stronger -- an explicit no-store -- and that is what this asserts instead
    # of reusing assert_unroutable's assert_nil verbatim (confirmed empirically:
    # assert_unroutable fails this path with "private, no-store" where it expects
    # nil).
    test "similar 404s for an unknown ranking configuration id" do
      get book_similar_url(slug: books_books(:crime_and_punishment).slug, ranking_configuration_id: 999_999)

      assert_response :not_found
      assert_equal "private, no-store", response.headers["Cache-Control"]
    end

    test "similar requests the page limit rather than the card limit" do
      ::Services::Books::SimilarBooks
        .expects(:call)
        .with(anything, limit: Rails.application.config.x.book_similarity[:page_limit])
        .returns(::Services::Books::SimilarBooks::Result.new(
          success?: true, data: {books: [], more_available: false}, errors: []
        ))

      get book_similar_url(slug: books_books(:crime_and_punishment).slug)

      assert_response :success
    end

    test "similar is not routable with a non-html format" do
      assert_unroutable "/book/crime-and-punishment/similar.json"
    end

    test "similar does not N+1 across the grid" do
      # Hoisted above assert_queries_count, deliberately: evaluating a fixture
      # accessor inside the measured block issues its own Book Load, and the
      # block must measure only the request's own queries (see also the comment
      # on the assertion below).
      book = books_books(:war_and_peace)
      # war_and_peace is given a second credited author here so the viewed
      # book's own book_authors: :author preload is actually exercised. A
      # single-author book's query count is identical whether that association
      # is preloaded or lazy-loaded -- Rails still issues exactly one BookAuthor
      # query and one Author query either way -- so it would leave this test
      # blind to a regression on @book's preload the same way crime_and_punishment
      # (no authors at all) left it blind before. With two authors, dropping the
      # preload turns the single batched Author query into two.
      Books::BookAuthor.create!(book: book, author: books_authors(:garnett), position: 2)

      similar_books = ::Books::Book
        .where(id: [books_books(:got).id, books_books(:clash).id])
        .includes(:buy_links, book_authors: :author)
        .includes(primary_image: {file_attachment: {blob: {variant_records: {image_attachment: :blob}}}})
        .to_a

      ::Services::Books::SimilarBooks.stubs(:call).returns(
        ::Services::Books::SimilarBooks::Result.new(
          success?: true, data: {books: similar_books, more_available: false}, errors: []
        )
      )

      # No warm-up call here, deliberately. assert_queries_count ignores any query
      # AR's SQL cache serves as a hit (ActiveRecord::Testing::QueryAssertions::
      # SQLCounter#call returns early on payload[:cached]), and that cache stays
      # enabled for this whole test method. A warm-up get would populate it with
      # every query the page issues -- including a per-card N+1 -- so the measured
      # get would replay identical SQL and count 0 regardless of whether the N+1
      # exists. Measuring a single, uncached request is what makes this assertion
      # able to fail: confirmed by re-running with the stubbed grid books'
      # `.includes` removed, which raised this count from 5 to 10 (got and clash
      # share an author fixture, so one of the two grid books' Author lookups is
      # itself an AR query-cache hit -- otherwise this would be 11 -- but an
      # Image Load and a BookAuthor Load still land fresh for each book), and
      # separately by dropping @book's own book_authors: :author preload, which
      # raised it from 5 to 6 (two distinct Author queries, one per credited
      # author, instead of one batched query). Confirmed the count does not scale
      # with grid size: a third stubbed grid book left it at 5.
      assert_queries_count(5) do
        get book_similar_url(slug: book.slug)
      end

      assert_response :success
    end

    test "a book page under a shared user-owned configuration is never cached" do
      config = ranking_configurations(:books_user_shared)

      get "/rc/#{config.id}/book/#{@book.slug}"

      assert_response :success
      assert_match "no-store", response.headers["Cache-Control"].to_s
    end

    test "a book page under a private user-owned configuration 404s for a non-owner" do
      get "/rc/#{ranking_configurations(:books_user).id}/book/#{@book.slug}"
      assert_response :not_found
    end

    # Deliberately not declared `private`, for the same reason count_queries below
    # is not.
    def detail_value(key)
      css_select("[data-testid='detail-#{key}'] dd").map { |value| value.text.strip }.first
    end

    # Asserts both halves of the corrections fix at once: the 404 proves nothing was
    # rendered, and the absent Cache-Control proves Cloudflare has nothing to key on.
    # A 200 that merely forgot to cache would pass on the header check alone.
    #
    # Deliberately not declared `private`, for the same reason count_queries below
    # is not.
    test "a provisional book renders but is never indexable, even when ranked" do
      @book.update!(provisional: true)
      RankedItem.create!(item: @book, ranking_configuration: @rc, rank: 1, score: 100)

      get "/book/#{@book.slug}"

      assert_response :success
      refute @controller.view_assigns["indexable"]
      assert_select "meta[name=robots][content^=noindex]"
    end

    test "the similar page of a provisional book is never indexable" do
      book = books_books(:crime_and_punishment)
      book.update!(provisional: true)
      RankedItem.create!(item: book, ranking_configuration: @rc, rank: 1, score: 100)
      ::Services::Books::SimilarBooks.stubs(:call).returns(
        ::Services::Books::SimilarBooks::Result.new(
          success?: true,
          data: {books: [::Books::Book.includes(:buy_links).find(books_books(:war_and_peace).id)], more_available: false},
          errors: []
        )
      )

      get book_similar_url(slug: book.slug)

      assert_response :success
      refute @controller.view_assigns["indexable"]
    end

    def assert_unroutable(path)
      get path

      assert_response :not_found
      assert_nil response.headers["Cache-Control"],
        "#{path} still answers with a cache header, so it is still a cacheable origin hit"
    end

    # Deliberately not declared `private`. Minitest only collects public `test_`
    # methods, so a `private` keyword here would silently stop every test defined
    # after it in the file from running.
    def count_queries
      count = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA"
        next if payload[:sql].start_with?("BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE")

        count += 1
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end

    # --- year rankings are public only once they have lists and ranked books ---

    def year_paths(rc)
      author = books_books(:war_and_peace).authors.first
      ["/rc/#{rc.id}", "/rc/#{rc.id}/book/#{@book.slug}", "/rc/#{rc.id}/author/#{author.slug}"]
    end

    test "an empty year ranking is a 404 on the ranking, book and author pages" do
      year = ranking_configurations(:books_year_2025)

      year_paths(year).each do |path|
        get path
        assert_response :not_found, path
      end
    end

    test "a year ranking with an active list but no ranked books is a 404" do
      year = ranking_configurations(:books_year_2025)
      RankedList.create!(ranking_configuration: year, list: lists(:books_list).tap { |l| l.update!(status: :active) })

      year_paths(year).each do |path|
        get path
        assert_response :not_found, path
      end
    end

    test "a year ranking with an active list and a ranked book is public" do
      year = ranking_configurations(:books_year_2025)
      RankedList.create!(ranking_configuration: year, list: lists(:books_list).tap { |l| l.update!(status: :active) })
      RankedItem.create!(ranking_configuration: year, item: @book, rank: 1, score: 100)

      year_paths(year).each do |path|
        get path
        assert_response :success, path
      end
    end

    test "the book page separates year lists from main ranking lists" do
      year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(year)
      year_list = Books::List.create!(name: "Best of 2025", status: :active)
      ListItem.create!(list: year_list, listable: @book, position: 1)
      RankedList.create!(list: year_list, ranking_configuration: year, weight: 20)

      get "/book/#{@book.slug}"

      assert_response :success
      assert_equal [year_list.id], @controller.view_assigns["year_listings"].map(&:list_id)
      assert_not_includes @controller.view_assigns["listings"].map(&:list_id), year_list.id
    end

    test "under a public year configuration the year list shows once, in the first collection" do
      year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(year)
      year_list = Books::List.create!(name: "Best of 2025", status: :active)
      ListItem.create!(list: year_list, listable: @book, position: 1)
      RankedList.create!(list: year_list, ranking_configuration: year, weight: 20)

      get "/rc/#{year.id}/book/#{@book.slug}"

      assert_response :success
      assert_includes @controller.view_assigns["listings"].map(&:list_id), year_list.id
      assert_not_includes @controller.view_assigns["year_listings"].map(&:list_id), year_list.id
      assert_includes @controller.view_assigns["list_item_counts"].keys, year_list.id
    end
  end
end
