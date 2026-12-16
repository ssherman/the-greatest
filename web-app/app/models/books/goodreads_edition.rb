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
  # The unit an import resolves: one Goodreads id under one signature
  # (normalized title plus primary author), shared by every import and user
  # that names it. Resolved once; a later import reuses the answer while its
  # book exists (Goodreads import spec §3, §5).
  class GoodreadsEdition < ApplicationRecord
    belongs_to :book, class_name: "Books::Book", optional: true
    belongs_to :match_decision, optional: true
    # The import whose resolution waits on this edition's Goodreads page; it
    # owns what the page's answer creates.
    belongs_to :pending_import, class_name: "Books::GoodreadsImport", optional: true, inverse_of: :pending_editions
    has_many :import_rows, class_name: "Books::GoodreadsImportRow", inverse_of: :goodreads_edition,
      dependent: :restrict_with_exception

    enum :resolution, {matched: 0, created: 1, parked: 2}
    enum :verification, {not_needed: 0, pending: 1, verified: 2, not_found: 3, mismatch: 4, unverified: 5},
      prefix: true

    # Editions a Goodreads page settles: waiting to be created or parked, or
    # created before their page could be read. One whose created book was
    # since deleted is not among them: it goes back to the finder on the next
    # resolution, so a deletion sticks.
    scope :awaiting_goodreads, -> { verification_pending.or(created.verification_unverified.where.not(book_id: nil)) }

    # No book and not parked: the matcher has no answer for it, whatever it
    # once resolved to (a deleted book keeps resolved_at). The one definition
    # of "needs matching", shared by ResolveImport and the rows' retry scope.
    scope :unsettled, -> { where(book_id: nil).where("resolution IS DISTINCT FROM ?", resolutions[:parked]) }

    # Past the longest legitimate wait for a page: the rest of a day (a line
    # filled at noon runs past midnight, and the turns after it count against
    # the next day's cap), then a full day's line (daily_fetch_cap turns,
    # fetch_interval apart: 3,000 x 15 s = 12.5 hours), plus this margin.
    # Sooner, a second fetch would be queued for editions still waiting their
    # turn.
    WAIT_MARGIN = 1.hour

    # Waiting on a page for longer than any turn in the line takes: its fetch
    # job was lost (a crash, a Redis flush). Counted from when the page was
    # asked for, or last sent back through the line (restart_wait), not from
    # the row's last touch: an edition nobody has asked for yet is not late.
    scope :waiting_too_long, -> {
      config = Rails.application.config.x.goodreads
      limit = 1.day + (config.daily_fetch_cap * config.fetch_interval).seconds + WAIT_MARGIN
      verification_pending.where(lookup_requested_at: ...limit.ago)
    }

    # A try that got no answer goes to the back of the line, and its wait
    # starts again from now: the original request time would count the earlier
    # turns of the line as time lost. Only editions already in the line; locked
    # in id order, like every write to several editions.
    def self.restart_wait(goodreads_book_id)
      transaction do
        ids = verification_pending.where(goodreads_book_id: goodreads_book_id).where.not(lookup_requested_at: nil).order(:id).lock.pluck(:id)
        where(id: ids).update_all(lookup_requested_at: Time.current, updated_at: Time.current)
      end
    end

    # Takes the waiting editions of an id out of the lookup line until the
    # given time, counting nothing against them: Goodreads cannot be asked
    # (a block, the day's cap, an unreachable fetcher), which is no failure
    # of the book. Older books created unverified are not waiting and are left
    # alone, and so is one already out of the line: a second job for the id
    # must not shorten the wait a counted failure set. Locked in id order,
    # like every write to several editions.
    def self.postpone_lookup(goodreads_book_id, until_time)
      transaction do
        ids = verification_pending.where(goodreads_book_id: goodreads_book_id).where.not(lookup_requested_at: nil).order(:id).lock.pluck(:id)
        where(id: ids).update_all(lookup_requested_at: nil, lookup_after: until_time, updated_at: Time.current)
      end
    end

    validates :goodreads_book_id, :signature, :title, :primary_author, presence: true
    validates :signature, uniqueness: {scope: :goodreads_book_id}
  end
end
