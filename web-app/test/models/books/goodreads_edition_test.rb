require "test_helper"

# == Schema Information
#
# Table name: books_goodreads_editions
#
#  id                        :bigint           not null, primary key
#  additional_authors        :string           default([]), not null, is an Array
#  book_format               :string
#  isbn10                    :string
#  isbn13                    :string
#  lookup_after              :datetime
#  lookup_requested_at       :datetime
#  original_publication_year :integer
#  pages                     :integer
#  primary_author            :string           not null
#  publisher                 :string
#  resolution                :integer
#  resolved_at               :datetime
#  series_name               :string
#  series_number             :string
#  signature                 :string           not null
#  title                     :string           not null
#  verification              :integer          default("not_needed"), not null
#  year_published            :integer
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  book_id                   :bigint
#  goodreads_book_id         :bigint           not null
#  match_decision_id         :bigint
#  pending_import_id         :bigint
#
# Indexes
#
#  idx_on_goodreads_book_id_signature_8e389d2d73                  (goodreads_book_id,signature) UNIQUE
#  index_books_goodreads_editions_on_book_id                      (book_id)
#  index_books_goodreads_editions_on_lookup_requested_at_pending  (lookup_requested_at) WHERE (verification = 1)
#  index_books_goodreads_editions_on_match_decision_id            (match_decision_id)
#  index_books_goodreads_editions_on_pending_import_id            (pending_import_id)
#  index_books_goodreads_editions_on_signature                    (signature)
#
# Foreign Keys
#
#  fk_rails_...  (book_id => books_books.id) ON DELETE => nullify
#  fk_rails_...  (match_decision_id => match_decisions.id) ON DELETE => nullify
#  fk_rails_...  (pending_import_id => books_goodreads_imports.id) ON DELETE => nullify
#
module Books
  class GoodreadsEditionTest < ActiveSupport::TestCase
    test "a Goodreads id may carry a second signature but never the same one twice" do
      honest = books_goodreads_editions(:war_and_peace_edition)
      hostile = GoodreadsEdition.new(goodreads_book_id: honest.goodreads_book_id,
        signature: Goodreads::ExportRow.signature("Invented Book", "Nobody"), title: "Invented Book", primary_author: "Nobody")
      duplicate = GoodreadsEdition.new(goodreads_book_id: honest.goodreads_book_id, signature: honest.signature,
        title: honest.title, primary_author: honest.primary_author)

      assert hostile.valid?
      assert_not duplicate.valid?
    end

    test "the fixture signatures are what ExportRow computes" do
      edition = books_goodreads_editions(:unresolved_edition)

      assert_equal Goodreads::ExportRow.signature(edition.title, edition.primary_author), edition.signature
    end

    test "deleting its book unlinks the edition" do
      book = Book.create!(title: "Ephemeral")
      edition = books_goodreads_editions(:unresolved_edition)
      edition.update!(book: book, resolution: :created, resolved_at: Time.current)

      book.destroy!

      assert_nil edition.reload.book_id
    end

    test "awaiting_goodreads: editions waiting for their page, and those created before it could be read" do
      waiting = GoodreadsEdition.create!(goodreads_book_id: 1, signature: "a", title: "A", primary_author: "X", verification: :pending)
      unverified = GoodreadsEdition.create!(goodreads_book_id: 2, signature: "b", title: "B", primary_author: "X",
        resolution: :created, verification: :unverified, book: books_books(:war_and_peace), resolved_at: Time.current)
      GoodreadsEdition.create!(goodreads_book_id: 3, signature: "c", title: "C", primary_author: "X",
        resolution: :created, verification: :verified, book: books_books(:war_and_peace), resolved_at: Time.current)
      GoodreadsEdition.create!(goodreads_book_id: 4, signature: "d", title: "D", primary_author: "X",
        resolution: :matched, verification: :not_needed, book: books_books(:war_and_peace), resolved_at: Time.current)

      # Created unverified, then its book deleted: the finder's to resolve again.
      GoodreadsEdition.create!(goodreads_book_id: 5, signature: "e", title: "E", primary_author: "X",
        resolution: :created, verification: :unverified, book: nil, resolved_at: Time.current)

      assert_equal [waiting, unverified].sort_by(&:id), GoodreadsEdition.awaiting_goodreads.order(:id).to_a
    end

    test "unsettled: no book and not parked, however resolved it once was" do
      make = ->(id, **attrs) { GoodreadsEdition.create!(goodreads_book_id: id, signature: "s#{id}", title: "T", primary_author: "X", **attrs) }
      fresh = make.call(1)
      lost_book = make.call(2, resolved_at: Time.current, resolution: :created)
      matched = make.call(3, resolved_at: Time.current, resolution: :matched, book: books_books(:war_and_peace))
      parked = make.call(4, resolved_at: Time.current, resolution: :parked)

      assert_equal [fresh, lost_book], GoodreadsEdition.unsettled.where(id: [fresh, lost_book, matched, parked]).order(:id).to_a
    end

    test "waiting_too_long: pending past a day, a full day's fetch line and the margin" do
      late = GoodreadsEdition.create!(goodreads_book_id: 1, signature: "a", title: "A", primary_author: "X", verification: :pending)
      recent = GoodreadsEdition.create!(goodreads_book_id: 2, signature: "b", title: "B", primary_author: "X", verification: :pending)
      settled = GoodreadsEdition.create!(goodreads_book_id: 3, signature: "c", title: "C", primary_author: "X")
      late.update_column(:lookup_requested_at, 38.hours.ago)
      # A full day's line is 3,000 turns 15 s apart (12.5 h), and a line filled at noon
      # runs past midnight into the next day's turns: thirty hours is a turn not yet come.
      recent.update_column(:lookup_requested_at, 30.hours.ago)
      settled.update_column(:lookup_requested_at, 38.hours.ago)

      assert_equal [late], GoodreadsEdition.waiting_too_long.to_a
    end

    test "waiting_too_long counts from when the page was asked for, and ignores editions not asked for" do
      late = GoodreadsEdition.create!(goodreads_book_id: 1, signature: "a", title: "A", primary_author: "X",
        verification: :pending, lookup_requested_at: 38.hours.ago)
      GoodreadsEdition.create!(goodreads_book_id: 2, signature: "b", title: "B", primary_author: "X",
        verification: :pending, lookup_requested_at: 30.hours.ago)
      GoodreadsEdition.create!(goodreads_book_id: 3, signature: "c", title: "C", primary_author: "X",
        verification: :pending).update_column(:updated_at, 3.days.ago)

      assert_equal [late], GoodreadsEdition.waiting_too_long.to_a
    end

    test "restart_wait puts the waiting editions of an id at the back of the line, asked for now" do
      freeze_time
      first = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "a", title: "A", primary_author: "X",
        verification: :pending, lookup_requested_at: 20.hours.ago)
      unasked = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "b", title: "B", primary_author: "X", verification: :pending)
      other_id = GoodreadsEdition.create!(goodreads_book_id: 8, signature: "c", title: "C", primary_author: "X",
        verification: :pending, lookup_requested_at: 20.hours.ago)
      settled = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "d", title: "D", primary_author: "X",
        lookup_requested_at: 20.hours.ago)

      GoodreadsEdition.restart_wait(7)

      assert_equal [Time.current, nil, 20.hours.ago, 20.hours.ago],
        [first, unasked, other_id, settled].map { |edition| edition.reload.lookup_requested_at }
    end

    test "postpone_lookup takes the waiting editions of an id out of the line until the time, counting nothing" do
      freeze_time
      first = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "a", title: "A", primary_author: "X",
        verification: :pending, lookup_requested_at: 1.hour.ago)
      second = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "b", title: "B", primary_author: "X",
        verification: :pending, lookup_requested_at: 2.hours.ago)
      other_id = GoodreadsEdition.create!(goodreads_book_id: 8, signature: "c", title: "C", primary_author: "X",
        verification: :pending, lookup_requested_at: 2.hours.ago)
      older = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "d", title: "D", primary_author: "X",
        verification: :unverified, lookup_requested_at: 3.hours.ago)
      until_time = 1.hour.from_now

      GoodreadsEdition.postpone_lookup(7, until_time)

      assert_equal [[nil, until_time], [nil, until_time]], [first, second].map { |e| e.reload.values_at(:lookup_requested_at, :lookup_after) }
      assert_not_nil other_id.reload.lookup_requested_at
      assert_equal [3.hours.ago, nil], [older.reload.lookup_requested_at, older.lookup_after]
    end

    test "postpone_lookup leaves an edition already out of the line, so a counted day's wait is not shortened" do
      freeze_time
      waiting = GoodreadsEdition.create!(goodreads_book_id: 9, signature: "a", title: "A", primary_author: "X",
        verification: :pending, lookup_after: 24.hours.from_now)

      GoodreadsEdition.postpone_lookup(9, 1.hour.from_now)

      assert_equal 24.hours.from_now, waiting.reload.lookup_after
    end
  end
end
