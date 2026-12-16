require "test_helper"

# == Schema Information
#
# Table name: books_goodreads_import_rows
#
#  id                   :bigint           not null, primary key
#  applied              :jsonb            not null
#  date_added           :date
#  date_read            :date
#  error                :text
#  exclusive_shelf      :string
#  lookup_failures      :integer          default(0), not null
#  match_failures       :integer          default(0), not null
#  notes                :string           default([]), not null, is an Array
#  outcome              :integer          default("pending"), not null
#  outcome_detail       :string
#  rating               :decimal(3, 2)
#  raw                  :jsonb            not null
#  read_count           :integer
#  replay_finding       :integer
#  retry_at             :datetime
#  review_body          :text
#  row_number           :integer          not null
#  shelf_positions      :jsonb            not null
#  shelves              :string           default([]), not null, is an Array
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  goodreads_edition_id :bigint
#  import_id            :bigint           not null
#  legacy_book_id       :bigint
#
# Indexes
#
#  index_books_goodreads_import_rows_on_goodreads_edition_id      (goodreads_edition_id)
#  index_books_goodreads_import_rows_on_import_id_and_row_number  (import_id,row_number) UNIQUE
#  index_books_goodreads_import_rows_on_legacy_book_id            (legacy_book_id)
#  index_books_goodreads_import_rows_on_replay_finding            (replay_finding)
#
# Foreign Keys
#
#  fk_rails_...  (goodreads_edition_id => books_goodreads_editions.id)
#  fk_rails_...  (import_id => books_goodreads_imports.id) ON DELETE => cascade
#
module Books
  class GoodreadsImportRowTest < ActiveSupport::TestCase
    test "a rating is 0 to 5 or absent" do
      row = books_goodreads_import_rows(:war_and_peace_row)

      assert row.tap { |r| r.rating = 0 }.valid?
      assert row.tap { |r| r.rating = nil }.valid?
      assert_not row.tap { |r| r.rating = 6 }.valid?
    end

    test "a row number is used once per import" do
      existing = books_goodreads_import_rows(:war_and_peace_row)

      assert_not GoodreadsImportRow.new(import: existing.import, row_number: existing.row_number).valid?
    end

    test "replay findings use the replay_ prefix" do
      assert_equal %w[agrees duplicate disagrees unmatched no_legacy_choice awaiting_full_pass],
        GoodreadsImportRow.replay_findings.keys
      assert_respond_to GoodreadsImportRow.new, :replay_agrees?
    end

    test "member_status reads the row's outcome, its book and its decision" do
      import = books_goodreads_imports(:regular_user_import)
      edition = books_goodreads_editions(:war_and_peace_edition)
      row = import.rows.create!(row_number: 50, goodreads_edition: edition, outcome: :applied)

      edition.update!(book: books_books(:war_and_peace), match_decision: nil)
      assert_equal :matched, row.reload.member_status

      edition.book.update_column(:provisional, true)
      assert_equal :new_pending_review, row.reload.member_status
      edition.book.update_column(:provisional, false)

      decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition, outcome: :matched,
        confidence: :medium, decided_by: :ai, needs_review: true)
      edition.update!(match_decision: decision)
      assert_equal :flagged, row.reload.member_status

      assert_equal [:not_found, :skipped, :failed, :working],
        %i[parked skipped failed pending].map { |outcome| row.tap { |r| r.outcome = outcome }.member_status }
      assert(GoodreadsImportRow::MEMBER_STATUS_LABELS.keys.to_set >= %i[working matched new_pending_review flagged not_found skipped failed].to_set)
    end

    test "a fractional rating is valid, zero means unrated, above five is not" do
      import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :parsing)
      assert import.rows.new(row_number: 1, rating: "3.75").valid?
      assert import.rows.new(row_number: 2, rating: 0).valid?
      assert_not import.rows.new(row_number: 3, rating: "5.5").valid?
      assert_not import.rows.new(row_number: 4, rating: "-1").valid?
    end

    test "awaiting_goodreads: a pending row whose edition waits for its page" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
      edition = ->(id, **attrs) { GoodreadsEdition.create!(goodreads_book_id: id, signature: "s#{id}", title: "T", primary_author: "X", **attrs) }
      row = import.rows.create!(row_number: 1, goodreads_edition: edition.call(1, verification: :pending))
      import.rows.create!(row_number: 2, goodreads_edition: edition.call(2, verification: :verified))
      import.rows.create!(row_number: 3, goodreads_edition: edition.call(3, verification: :pending), outcome: :applied)
      import.rows.create!(row_number: 4)

      assert_equal [row], GoodreadsImportRow.awaiting_goodreads.to_a
    end

    test "awaiting_goodreads: not a row whose edition has a book, whatever its verification says" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
      edition = GoodreadsEdition.create!(goodreads_book_id: 1, signature: "s1", title: "T", primary_author: "X",
        verification: :pending, book: books_books(:war_and_peace), resolution: :matched, resolved_at: Time.current)
      import.rows.create!(row_number: 1, goodreads_edition: edition)

      assert_empty GoodreadsImportRow.awaiting_goodreads
      assert_not import.waiting?
    end

    test "awaiting_match: a pending row with a retry set, whose edition is neither resolved nor waiting for its page" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
      edition = ->(id, **attrs) { GoodreadsEdition.create!(goodreads_book_id: id, signature: "s#{id}", title: "T", primary_author: "X", **attrs) }
      later = 1.hour.from_now
      row = import.rows.create!(row_number: 1, goodreads_edition: edition.call(1), retry_at: later)
      import.rows.create!(row_number: 2, goodreads_edition: edition.call(2))
      import.rows.create!(row_number: 3, goodreads_edition: edition.call(3), retry_at: later, outcome: :applied)
      import.rows.create!(row_number: 4, goodreads_edition: edition.call(4, resolved_at: Time.current, resolution: :matched, book: books_books(:war_and_peace)), retry_at: later)
      import.rows.create!(row_number: 5, goodreads_edition: edition.call(5, verification: :pending), retry_at: later)
      import.rows.create!(row_number: 6, goodreads_edition: edition.call(6, resolved_at: Time.current, resolution: :parked), retry_at: later)

      assert_equal [row], GoodreadsImportRow.awaiting_match.to_a
    end

    test "awaiting_match includes a row whose edition lost its book, which is resolved again" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
      edition = GoodreadsEdition.create!(goodreads_book_id: 7, signature: "s7", title: "T", primary_author: "X",
        resolved_at: Time.current, resolution: :created, book: nil)
      row = import.rows.create!(row_number: 1, goodreads_edition: edition, retry_at: 1.hour.from_now)

      assert_equal [row], GoodreadsImportRow.awaiting_match.to_a
    end

    test "an unchecked row tells the member Goodreads could not be reached" do
      row = GoodreadsImportRow.new(outcome: :unchecked)

      assert_equal :unchecked, row.member_status
      assert_equal "Couldn't check with Goodreads", GoodreadsImportRow::MEMBER_STATUS_LABELS.fetch(:unchecked)
    end
  end
end
