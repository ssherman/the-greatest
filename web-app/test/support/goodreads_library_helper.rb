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
  # read- is a custom shelf that spells the default Read after normalising.
  CUSTOM_SHELVES = %w[classics favorites abandoned sci-fi read-].freeze
  EXCLUSIVE_SHELVES = %w[read to-read currently-reading abandoned].freeze
  DEFAULT_LIST_TYPES = %i[read want_to_read reading].freeze

  # A book by title: a fixture where one has it, else created once.
  def library_book(title)
    @library_book_cache ||= {}
    @library_book_cache[title] ||= ::Books::Book.find_by(title: title) || ::Books::Book.create!(title: title)
  end

  # A member with no lists at all. User.create! also makes default lists for
  # every site through a callback; build_library makes the books ones itself,
  # and a library is judged on those alone.
  def library_user(label)
    id = ::User.insert_all!([{email: "#{label}-#{SecureRandom.hex(4)}@example.com", role: ::User.roles.fetch(:user),
                              email_verified: false}], returning: %w[id]).rows.first.first
    ::User.find(id)
  end

  # The import for `user` and `spec`. `before` is what the member already had:
  # {items: [[list, title, completed_on]], reviews: [[title, rating, body]]},
  # a list being :read, :want_to_read, :reading or a custom list's name.
  def build_library(user:, spec:, before: {})
    ::Services::UserLists::EnsureDefaults.call(user: user, domain: :books, existing: [])
    build_existing_library(user, before)
    import = ::Books::GoodreadsImport.create!(user: user, status: :writing, created_at: LIBRARY_CREATED_AT)
    books = spec.map { |entry| library_book(entry.fetch(:book)) }
    # Unique across the libraries of one test: an edition is one Goodreads id
    # under one signature.
    @library_edition_serial ||= 80_000_000
    editions = ::Books::GoodreadsEdition.insert_all!(spec.each_index.map do |index|
      title = "#{books[index].title} #{index + 1}"
      {goodreads_book_id: @library_edition_serial += 1,
       signature: ::Books::Goodreads::ExportRow.signature(title, "Judge Author"), title: title, primary_author: "Judge Author"}
    end, returning: %w[id]).rows.flatten
    ::Books::GoodreadsImportRow.insert_all!(spec.each_with_index.map do |entry, index|
      {import_id: import.id, row_number: index + 1, goodreads_edition_id: editions[index],
       exclusive_shelf: entry[:exclusive_shelf], shelves: entry[:shelves] || [],
       shelf_positions: entry[:shelf_positions] || {}, date_read: entry[:date_read],
       date_added: entry[:date_added], rating: entry[:rating], review_body: entry[:review_body]}
    end)
    @library_settle ||= {}
    @library_settle[import.id] = spec.each_index.to_h { |index| [index + 1, [editions[index], books[index].id]] }
    import
  end

  # Gives the editions of these rows their book, as a resolved match: one
  # update per book, none when there is nothing to settle.
  def settle_rows(import, row_numbers)
    row_numbers.map { |number| @library_settle.fetch(import.id).fetch(number) }.group_by(&:last).each do |book_id, pairs|
      ::Books::GoodreadsEdition.where(id: pairs.map(&:first)).update_all(book_id: book_id, resolution: ::Books::GoodreadsEdition.resolutions.fetch(:matched),
        resolved_at: LIBRARY_CREATED_AT)
    end
  end

  # What the member's library holds after an import, with no ids and no
  # updated_at, so two libraries built separately compare equal. order: false
  # leaves positions out and sorts items by title, to compare membership only.
  def library_snapshot(user, import, order: true)
    # Pairs, not a hash by name: two lists may share a name and both count.
    lists = ::Books::UserList.where(user: user).includes(user_list_items: :listable).map do |list|
      items = list.user_list_items.sort_by(&:position).map do |item|
        row = [item.listable.title, item.completed_on, item.created_at]
        order ? row.insert(1, item.position) : row
      end
      [list.name, order ? items : items.sort_by(&:first)]
    end.sort_by { |name, items| [name, items.inspect] }
    reviews = ::Review.where(user: user).includes(:reviewable).map do |review|
      [review.reviewable.title, review.rating, review.body, review.created_at]
    end
    rows = import.rows.reload.order(:row_number).includes(goodreads_edition: :book).to_a
    {lists: lists, reviews: reviews.sort_by(&:first),
     rows: rows.map { |row| [row.row_number, row.outcome, row.outcome_detail, row.error] },
     recorded: recorded_by_book(user, rows)}
  end

  # What the import recorded for Revert, per book and not per row: whether a
  # review was recorded (true when the recorded id is the member's current
  # review of the book, "gone" when it names one that no longer is) and the
  # names of the lists the recorded item ids are on ("gone" for an id whose
  # item no longer exists). Which row holds an id is the one thing a save in
  # pieces may legitimately change.
  def recorded_by_book(user, rows)
    ids = rows.flat_map { |row| row.applied["list_item_ids"] || [] }
    names = ::UserListItem.where(id: ids).includes(:user_list).to_h { |item| [item.id, item.user_list.name] }
    current = ::Review.where(user: user, reviewable_type: "Books::Book").pluck(:reviewable_id, :id).to_h
    rows.select { |row| row.goodreads_edition.book }.group_by { |row| row.goodreads_edition.book.title }.sort.map do |title, book_rows|
      review_ids = book_rows.filter_map { |row| row.applied["review_id"].presence }
      review = if review_ids.empty? then false
      else
        review_ids.include?(current[book_rows.first.goodreads_edition.book_id]) || "gone"
      end
      [title, review, book_rows.flat_map { |row| row.applied["list_item_ids"] || [] }.map { |id| names.fetch(id, "gone") }.sort]
    end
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
    groups = by_book.values
    had_items = library[:before][:items]
    had_reviews = library[:before][:reviews]
    long = ->(row) { row[:review_body].to_s.length > ::Review::MAX_BODY_LENGTH }
    reviewable = ->(row) { row[:rating]&.positive? || row[:review_body].present? }
    {
      several_rows_one_book: groups.any? { |group| group.size > 1 },
      read_and_currently_reading: groups.any? { |group| (group.map { |row| row[:exclusive_shelf] } & %w[read currently-reading]).size == 2 },
      book_already_on_a_list: had_items.any? { |_list, title, _date| by_book.key?(title) },
      book_already_dated_blank: had_items.any? { |_list, title, date| date.nil? && by_book.key?(title) },
      book_already_reviewed: had_reviews.any? { |title, _rating, _body| by_book[title]&.any?(&reviewable) },
      over_long_review: rows.any?(&long),
      over_long_review_wins_over_valid: groups.any? { |group| (winner = library_winner(group)) && long.call(winner) && group.any? { |row| reviewable.call(row) && !long.call(row) } },
      body_blank_after_sanitising: groups.any? { |group| blank_winner?(group, had_reviews) },
      rated_after_text_only: groups.any? { |group| group.each_cons(2).any? { |a, b| a[:rating].nil? && a[:review_body] && b[:rating]&.positive? } },
      later_date_read_in_later_row: groups.any? { |group| group.each_cons(2).any? { |a, b| a[:date_read] && b[:date_read] && b[:date_read] > a[:date_read] } },
      earlier_date_added_in_later_row: groups.any? { |group| group.each_cons(2).any? { |a, b| a[:date_added] && b[:date_added] && b[:date_added] < a[:date_added] } },
      reading_item_removed_by_read_row: had_items.any? { |list, title, _date| list == :reading && by_book[title]&.any? { |row| row[:exclusive_shelf] == "read" } },
      positions_out_of_order: rows.each_cons(2).any? { |a, b| a[:shelf_positions].any? && b[:shelf_positions].any? && b[:shelf_positions].values.min < a[:shelf_positions].values.min },
      hyphenated_shelf_with_positions: rows.any? { |row| row[:shelf_positions].key?("sci-fi") }
    }
  end

  # The row whose review a book gets, by the import's rule (test-side, only to
  # measure coverage).
  def library_winner(group)
    group.each_with_index.select { |row, _| row[:rating]&.positive? || row[:review_body].present? }
      .min_by { |row, index| [row[:rating]&.positive? ? 0 : 1, -(row[:date_read]&.jd || 0), index] }&.first
  end

  private

  # A group whose winner has a body that is blank once sanitised and no
  # rating, on a book the member did not review: the one case that leaves the
  # row's error and writes no review.
  def blank_winner?(group, had_reviews)
    winner = library_winner(group)
    winner && winner[:review_body] == "<br/>" && !winner[:rating]&.positive? &&
      had_reviews.none? { |title, _rating, _body| title == winner[:book] }
  end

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
    body = random_review(random)
    # An over-long review is often the rated one, so it wins over a valid one.
    rated_long = body && body.length > ::Review::MAX_BODY_LENGTH && random.rand < 0.7
    {book: title, exclusive_shelf: exclusive, shelves: shelves, shelf_positions: positions,
     date_read: (random_date(random) if random.rand < 0.6), date_added: (random_date(random) if random.rand < 0.5),
     rating: random_rating(random, body, rated_long), review_body: body}
  end

  # A blank-once-sanitised body is mostly unrated, so it can win its book.
  def random_rating(random, body, rated_long)
    return [4, 5].sample(random: random) if rated_long
    return nil if body == "<br/>" && random.rand < 0.85

    [nil, nil, 0, 1, 2, 3, 3.5, 4, 4.25, 5].sample(random: random)
  end

  def random_review(random)
    roll = random.rand
    if roll < 0.5 then nil
    elsif roll < 0.6 then "<br/>"
    elsif roll < 0.7 then "x" * (::Review::MAX_BODY_LENGTH + 1 + random.rand(0..50))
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
