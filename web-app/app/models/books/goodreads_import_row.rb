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
  class GoodreadsImportRow < ApplicationRecord
    belongs_to :import, class_name: "Books::GoodreadsImport", inverse_of: :rows
    belongs_to :goodreads_edition, class_name: "Books::GoodreadsEdition", optional: true, inverse_of: :import_rows

    enum :outcome, {pending: 0, applied: 1, parked: 2, skipped: 3, failed: 4, unchecked: 5}
    # The legacy replay's comparison with the book legacy chose (spec §12.4).
    enum :replay_finding, {agrees: 0, duplicate: 1, disagrees: 2, unmatched: 3, no_legacy_choice: 4, awaiting_full_pass: 5},
      prefix: :replay

    # What the member's summary page says about a row (Goodreads import spec §11).
    MEMBER_STATUS_LABELS = {
      working: "Working on it",
      matched: "Matched",
      new_pending_review: "Added, waiting for review",
      flagged: "Matched, but we're not sure",
      not_found: "Not found on Goodreads",
      skipped: "Already on your lists",
      failed: "Couldn't import",
      unchecked: "Couldn't check with Goodreads"
    }.freeze

    # Rows whose edition waits for its Goodreads page. An edition that has a
    # book needs no page, whatever its verification still says (a match
    # written from a copy that never saw it wait): the row is ready to write,
    # and the edition is put right when a page settles it.
    scope :awaiting_goodreads, -> {
      pending.joins(:goodreads_edition).merge(GoodreadsEdition.verification_pending.where(book_id: nil))
    }

    # Rows waiting for a match retry (ResolveImport sets retry_at after a
    # failed match): the edition has no book, is not parked and is not waiting
    # for a page.
    scope :awaiting_match, -> {
      pending.where.not(retry_at: nil).joins(:goodreads_edition)
        .merge(GoodreadsEdition.unsettled.where.not(verification: :pending))
    }

    validates :row_number, presence: true, uniqueness: {scope: :import_id}
    # 0 is Goodreads' "not rated"; anything else is a (possibly fractional) rating.
    validates :rating, numericality: {greater_than_or_equal_to: 0, less_than_or_equal_to: 5}, allow_nil: true

    def member_status
      return :working if pending?
      return :not_found if parked?
      return :skipped if skipped?
      return :failed if failed?
      return :unchecked if unchecked?

      book = goodreads_edition&.book
      return :skipped if book.nil?
      return :new_pending_review if book.provisional?
      return :flagged if goodreads_edition.match_decision&.needs_review?

      :matched
    end
  end
end
