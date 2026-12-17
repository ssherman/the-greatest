# == Schema Information
#
# Table name: books_goodreads_imports
#
#  id                        :bigint           not null, primary key
#  ai_calls_count            :integer          default(0), not null
#  created_count             :integer          default(0), not null
#  editions_count            :integer          default(0), not null
#  email_when_done           :boolean          default(FALSE), not null
#  emailed_at                :datetime
#  error                     :text
#  finished_at               :datetime
#  flagged_count             :integer          default(0), not null
#  list_orders               :jsonb            not null
#  lookups                   :integer          default("open"), not null
#  matched_count             :integer          default(0), not null
#  parked_count              :integer          default(0), not null
#  retry_at                  :datetime
#  review_status             :integer          default("pending"), not null
#  reviewed_at               :datetime
#  rows_count                :integer          default(0), not null
#  run_failures              :integer          default(0), not null
#  run_number                :integer          default(0), not null
#  shelf_lists               :jsonb            not null
#  skipped_count             :integer          default(0), not null
#  source                    :integer          default("member"), not null
#  started_at                :datetime
#  status                    :integer          default("queued"), not null
#  total_rows                :integer
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  finishes_legacy_import_id :integer
#  legacy_import_id          :integer
#  ordered_item_id           :bigint
#  reviewed_by_id            :bigint
#  user_id                   :bigint           not null
#
# Indexes
#
#  index_books_goodreads_imports_on_finishes_legacy_import_id  (finishes_legacy_import_id) UNIQUE WHERE (finishes_legacy_import_id IS NOT NULL)
#  index_books_goodreads_imports_on_legacy_import_id           (legacy_import_id) UNIQUE WHERE (legacy_import_id IS NOT NULL)
#  index_books_goodreads_imports_on_reviewed_by_id             (reviewed_by_id)
#  index_books_goodreads_imports_on_user_id                    (user_id)
#  index_books_goodreads_imports_one_in_progress_per_user      (user_id) UNIQUE WHERE (status = ANY (ARRAY[0, 1, 2, 3, 4]))
#
# Foreign Keys
#
#  fk_rails_...  (reviewed_by_id => users.id)
#  fk_rails_...  (user_id => users.id)
#
module Books
  class GoodreadsImport < ApplicationRecord
    belongs_to :user
    belongs_to :reviewed_by, class_name: "User", optional: true
    has_many :rows, class_name: "Books::GoodreadsImportRow", foreign_key: :import_id, inverse_of: :import,
      dependent: :delete_all
    has_many :records, class_name: "Books::GoodreadsImportRecord", foreign_key: :import_id, inverse_of: :import,
      dependent: :delete_all
    has_many :editions, -> { distinct }, through: :rows, source: :goodreads_edition
    has_many :pending_editions, class_name: "Books::GoodreadsEdition", foreign_key: :pending_import_id,
      inverse_of: :pending_import, dependent: :nullify
    # The upload as received, Private Notes included, so it lives on the
    # private service only (spec §3). Rows store the parsed fields without it.
    has_one_attached :file, service: :private_imports

    enum :source, {member: 0, legacy_replay: 1}
    enum :status, {queued: 0, parsing: 1, resolving: 2, verifying: 3, writing: 4, complete: 5, failed: 6}
    enum :review_status, {pending: 0, approved: 1, rejected: 2}, prefix: :review
    # Whether the run may still ask Goodreads for pages: stopped when Goodreads
    # has shown it does not know the file (StopLookups), forced when an admin
    # reruns a stopped import.
    enum :lookups, {open: 0, stopped: 1, forced: 2}, prefix: true

    # The statuses the one-in-progress-per-user index covers.
    IN_PROGRESS = %w[queued parsing resolving verifying writing].freeze

    scope :in_progress, -> { where(status: IN_PROGRESS) }

    validates :legacy_import_id, uniqueness: true, allow_nil: true
    validates :finishes_legacy_import_id, uniqueness: true, allow_nil: true

    def in_progress?
      IN_PROGRESS.include?(status)
    end

    # The rows in the uploaded file. rows_count is set only once they are all
    # parsed; an import from before total_rows was kept has just that.
    def total
      total_rows || rows_count
    end

    # What the member is told, whatever the run is doing underneath.
    def reader_status
      return :removed if review_rejected?
      return :importing if in_progress?

      failed? ? :stopped : :finished
    end

    # Whether the member can still ask for the email about this import: they
    # uploaded it (nobody asked for a finished legacy import), it has not gone
    # out, and they have an address.
    def reader_email_offered?
      finishes_legacy_import_id.nil? && emailed_at.nil? && user.email.present?
    end

    # A finished member upload still waiting for an admin's approval.
    def approvable?
      member? && complete? && review_pending?
    end

    # A row is waiting on a Goodreads page or on a scheduled match retry.
    def waiting?
      rows.awaiting_goodreads.exists? || rows.awaiting_match.exists?
    end

    # No progress for stuck_after, however long ago it started. An import
    # waiting on Goodreads, or on a retry it has scheduled, is working as
    # designed, however quiet it is.
    def stuck?(now = Time.current)
      in_progress? &&
        updated_at < now - Rails.application.config.x.goodreads_imports.stuck_after &&
        !(verifying? && waiting?) &&
        !(retry_at && retry_at > now)
    end

    # What the admin page's Rerun button offers and Rerun accepts, so the two
    # cannot disagree: a failed or stuck member import, or one that completed
    # because its lookups were stopped (it is run again as forced). A rejected
    # import is never rerun.
    def rerunnable?
      member? && !review_rejected? && (failed? || stuck? || (complete? && lookups_stopped?))
    end

    # What the admin page's Reject button offers and Revert accepts, so the
    # two cannot disagree: any member import not already rejected, whatever it
    # is doing. A running one is failed as it is rejected (Revert).
    def rejectable?
      member? && !review_rejected?
    end

    # Ids one key of every row's `applied` names: "list_item_ids" (arrays)
    # or "review_id".
    def applied_ids(key)
      rows.where("applied ? :key", key: key).pluck(Arel.sql("applied -> #{self.class.connection.quote(key)}"))
        .flat_map { |value| Array(value) }.map(&:to_i)
    end
  end
end
