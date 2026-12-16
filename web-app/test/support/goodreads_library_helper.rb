# frozen_string_literal: true

# Builders and snapshots for comparing how a Goodreads import saves a
# member's library (library_in_pieces_test.rb). A library is described as a
# spec: a list of row hashes
#   {book:, exclusive_shelf:, shelves:, shelf_positions:, date_read:,
#    date_added:, rating:, review_body:}
# where `book` is a title. build_library writes it as an import whose rows sit
# on editions with no book yet; settle_rows gives chosen rows their book, the
# way the resolver does, so a test can save a library in pieces.
module GoodreadsLibraryHelper
  LIBRARY_CREATED_AT = Time.utc(2026, 9, 1, 12)
  FIXTURE_TITLES = ["War and Peace", "Crime and Punishment", "A Game of Thrones", "A Clash of Kings",
    "Of Mice and Men", "Cannery Row"].freeze
  EXTRA_TITLES = ["Judge Extra One", "Judge Extra Two", "Judge Extra Three", "Judge Extra Four"].freeze
  CUSTOM_SHELVES = %w[classics favorites abandoned].freeze
  EXCLUSIVE_SHELVES = %w[read to-read currently-reading abandoned].freeze
  DEFAULT_LIST_TYPES = %i[read want_to_read reading].freeze

  # A book by title: a fixture where one has it, else created once.
  def library_book(title)
    ::Books::Book.find_by(title: title) || ::Books::Book.create!(title: title)
  end

  # The import for `user` and `spec`. `before` is what the member already had:
  # {items: [[list, title, completed_on]], reviews: [[title, rating, body]]},
  # a list being :read, :want_to_read, :reading or a custom list's name.
  def build_library(user:, spec:, before: {})
    ::Services::UserLists::EnsureDefaults.call(user: user, domain: :books, existing: [])
    build_existing_library(user, before)
    import = ::Books::GoodreadsImport.create!(user: user, status: :writing, created_at: LIBRARY_CREATED_AT)
    @library_books ||= {}
    @library_books[import.id] = {}
    spec.each_with_index do |entry, index|
      number = index + 1
      book = library_book(entry.fetch(:book))
      edition = ::Books::GoodreadsEdition.create!(
        goodreads_book_id: 80_000_000 + ::Books::GoodreadsEdition.count,
        signature: ::Books::Goodreads::ExportRow.signature("#{book.title} #{number}", "Judge Author"),
        title: "#{book.title} #{number}", primary_author: "Judge Author"
      )
      import.rows.create!(row_number: number, goodreads_edition: edition,
        exclusive_shelf: entry[:exclusive_shelf], shelves: entry[:shelves] || [],
        shelf_positions: entry[:shelf_positions] || {}, date_read: entry[:date_read],
        date_added: entry[:date_added], rating: entry[:rating], review_body: entry[:review_body])
      @library_books[import.id][number] = book
    end
    import
  end

  # Gives the editions of these rows their book, as a resolved match.
  def settle_rows(import, row_numbers)
    row_numbers.each do |number|
      row = import.rows.find_by!(row_number: number)
      row.goodreads_edition.update!(book: @library_books.fetch(import.id).fetch(number), resolution: :matched,
        resolved_at: LIBRARY_CREATED_AT)
    end
  end

  # What the member's library holds after an import, with no ids and no
  # updated_at, so two libraries built separately compare equal. order: false
  # leaves positions out and sorts items by title, to compare membership only.
  def library_snapshot(user, import, order: true)
    lists = ::Books::UserList.where(user: user).includes(user_list_items: :listable).order(:name).to_h do |list|
      items = list.user_list_items.sort_by(&:position).map do |item|
        row = [item.listable.title, item.completed_on, item.created_at]
        order ? row.insert(1, item.position) : row
      end
      [list.name, order ? items : items.sort_by(&:first)]
    end
    reviews = ::Review.where(user: user).includes(:reviewable).map do |review|
      [review.reviewable.title, review.rating, review.body, review.created_at]
    end
    rows = import.rows.reload.order(:row_number).map { |row| [row.row_number, row.outcome, row.outcome_detail, row.error] }
    {lists: lists, reviews: reviews.sort_by(&:first), rows: rows}
  end

  # A random library from `random`: {before:, rows:}. Fixed seeds make a
  # failure reproducible. Several rows share a book, and a book can be read
  # and being read; shelves keep one spelling each.
  def random_library(random:)
    titles = (FIXTURE_TITLES + EXTRA_TITLES).sample(random.rand(4..10), random: random)
    rows = Array.new(random.rand(6..25)) { random_row(random, titles.sample(random: random)) }
    {before: random_before(random, titles), rows: rows}
  end

  # The kinds of case a library holds, so a test can show the random ones
  # cover them.
  def library_features(library)
    rows = library[:rows]
    by_book = rows.group_by { |row| row[:book] }
    had_items = library[:before][:items]
    had_reviews = library[:before][:reviews]
    {
      several_rows_one_book: by_book.values.any? { |group| group.size > 1 },
      read_and_currently_reading: by_book.values.any? { |group| (group.map { |row| row[:exclusive_shelf] } & %w[read currently-reading]).size == 2 },
      book_already_on_a_list: had_items.any? { |_list, title, _date| by_book.key?(title) },
      book_already_dated_blank: had_items.any? { |_list, title, date| date.nil? && by_book.key?(title) },
      book_already_reviewed: had_reviews.any? { |title, _rating, _body| by_book[title]&.any? { |row| row[:rating] || row[:review_body] } },
      over_long_review: rows.any? { |row| row[:review_body].to_s.length > ::Review::MAX_BODY_LENGTH },
      rated_after_text_only: by_book.values.any? { |group| group.each_cons(2).any? { |a, b| a[:rating].nil? && a[:review_body] && b[:rating]&.positive? } },
      positions_out_of_order: rows.each_cons(2).any? { |a, b| a[:shelf_positions].any? && b[:shelf_positions].any? && b[:shelf_positions].values.min < a[:shelf_positions].values.min }
    }
  end

  private

  def build_existing_library(user, before)
    lists = ::Books::UserList.where(user: user).to_a
    (before[:items] || []).each do |list_key, title, completed_on|
      list = if list_key.is_a?(Symbol)
        lists.find { |candidate| candidate.default? && candidate.list_type.to_sym == list_key }
      else
        ::Books::UserList.custom.find_by(user: user, name: list_key) || ::Books::UserList.create!(user: user, list_type: :custom, name: list_key)
      end
      list.user_list_items.create!(listable: library_book(title), completed_on: completed_on, created_at: LIBRARY_CREATED_AT - 30.days)
    end
    (before[:reviews] || []).each do |title, rating, body|
      ::Review.create!(user: user, reviewable: library_book(title), rating: rating, body: body, created_at: LIBRARY_CREATED_AT - 30.days)
    end
  end

  def random_row(random, title)
    exclusive = (random.rand < 0.45) ? "read" : EXCLUSIVE_SHELVES.sample(random: random)
    shelves = CUSTOM_SHELVES.select { random.rand < 0.3 }
    shelves |= [exclusive] if random.rand < 0.5
    positions = shelves.select { random.rand < 0.5 }.to_h { |shelf| [shelf, random.rand(1..8)] }
    {book: title, exclusive_shelf: exclusive, shelves: shelves, shelf_positions: positions,
     date_read: (random_date(random) if random.rand < 0.6), date_added: (random_date(random) if random.rand < 0.5),
     rating: [nil, nil, 0, 1, 2, 3, 3.5, 4, 4.25, 5].sample(random: random), review_body: random_review(random)}
  end

  def random_review(random)
    roll = random.rand
    if roll < 0.55 then nil
    elsif roll < 0.62 then "x" * (::Review::MAX_BODY_LENGTH + 1 + random.rand(0..50))
    elsif roll < 0.8 then "First line.<br/>Second line #{random.rand(100)}."
    else "A review, number #{random.rand(100)}."
    end
  end

  def random_date(random)
    Date.new(2020, 1, 1) + random.rand(0..1500)
  end

  def random_before(random, titles)
    list_keys = DEFAULT_LIST_TYPES + ["Classics"]
    items = titles.select { random.rand < 0.25 }.map { |title| [list_keys.sample(random: random), title, (random_date(random) if random.rand < 0.5)] }
    reviews = titles.select { random.rand < 0.2 }.map { |title| [title, [nil, 2, 5].sample(random: random), "My own words on #{title}."] }
    {items: items.uniq { |list, title, _date| [list, title] }, reviews: reviews}
  end
end
