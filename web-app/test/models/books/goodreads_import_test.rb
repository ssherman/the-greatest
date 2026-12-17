require "test_helper"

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
  class GoodreadsImportTest < ActiveSupport::TestCase
    test "a user has at most one import in progress" do
      user = users(:editor_user)
      GoodreadsImport.create!(user: user, status: :queued)

      assert_raises(ActiveRecord::RecordNotUnique) { GoodreadsImport.create!(user: user, status: :resolving) }
    end

    test "a finished import does not block a new one" do
      assert books_goodreads_imports(:regular_user_import).complete?

      assert GoodreadsImport.create!(user: users(:regular_user), status: :queued).persisted?
    end

    test "a legacy import id is replayed into one import only" do
      GoodreadsImport.create!(user: users(:regular_user), source: :legacy_replay, legacy_import_id: 42)

      assert_not GoodreadsImport.new(user: users(:editor_user), source: :legacy_replay, legacy_import_id: 42).valid?
    end

    test "a legacy import is finished by one member import only" do
      GoodreadsImport.create!(user: users(:regular_user), finishes_legacy_import_id: 42, status: :complete)

      assert_not GoodreadsImport.new(user: users(:editor_user), finishes_legacy_import_id: 42).valid?
    end

    test "editions lists an edition once however many rows name it" do
      import = books_goodreads_imports(:regular_user_import)
      import.rows.create!(row_number: 2, goodreads_edition: books_goodreads_editions(:war_and_peace_edition))

      assert_equal [books_goodreads_editions(:war_and_peace_edition)], import.editions.to_a
    end

    test "destroying the user takes the import, its rows and its provenance" do
      user = User.create!(email: "importer@example.com", role: :user, email_verified: false)
      import = GoodreadsImport.create!(user: user, status: :complete)
      import.rows.create!(row_number: 1)
      import.records.create!(record: books_books(:war_and_peace), action: :created)

      user.destroy!

      assert_equal [0, 0, 0], [GoodreadsImport.where(id: import.id).count,
        GoodreadsImportRow.where(import_id: import.id).count, GoodreadsImportRecord.where(import_id: import.id).count]
    end

    test "deleting an import leaves the editions it was waiting on, with nobody waiting" do
      import = GoodreadsImport.create!(user: users(:regular_user), status: :resolving)
      edition = books_goodreads_editions(:unresolved_edition)
      edition.update!(verification: :pending, pending_import: import)

      import.destroy!

      assert_nil edition.reload.pending_import_id
      assert edition.verification_pending?
    end

    test "stuck means no progress for stuck_after, whenever it started" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :resolving, started_at: 3.days.ago)

      assert_not import.stuck?
      import.update_column(:updated_at, 3.hours.ago)
      assert import.stuck?
      assert_not import.stuck?(import.updated_at + 1.hour)
      import.update!(status: :complete)
      assert_not import.stuck?
    end

    test "rerunnable? is a member import that failed, is stuck, or completed with its lookups stopped, and was not rejected" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :failed)
      assert import.rerunnable?

      import.update!(status: :resolving)
      assert_not import.rerunnable?
      import.update_column(:updated_at, 3.hours.ago)
      assert import.rerunnable?

      import.update!(status: :complete)
      assert_not import.rerunnable?
      import.update!(lookups: :stopped)
      assert import.rerunnable?
      import.update!(lookups: :forced)
      assert_not import.rerunnable?

      import.update!(lookups: :stopped, review_status: :rejected)
      assert_not import.rerunnable?
      import.update!(review_status: :pending, source: :legacy_replay)
      assert_not import.rerunnable?
    end

    test "rejectable? is every member import that is not already rejected, whatever it is doing" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :resolving)
      assert import.rejectable?

      %i[queued parsing verifying writing complete failed].each do |status|
        import.update!(status: status)
        assert import.rejectable?, status.to_s
      end

      import.update!(review_status: :rejected)
      assert_not import.rejectable?
      import.update!(review_status: :pending, source: :legacy_replay)
      assert_not import.rejectable?
    end

    test "an import waiting for Goodreads or for a retry is never stuck" do
      waiting = GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
      waiting.rows.create!(row_number: 1, goodreads_edition: GoodreadsEdition.create!(goodreads_book_id: 1, signature: "a",
        title: "A", primary_author: "X", verification: :pending))
      waiting.update_column(:updated_at, 3.days.ago)
      assert_not waiting.stuck?
      waiting.rows.sole.update!(outcome: :unchecked)
      assert waiting.reload.stuck?
      waiting.update_columns(status: 0, retry_at: 1.hour.from_now)
      assert_not waiting.reload.stuck?
    end

    test "waiting? is true while a row awaits Goodreads or a match retry" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :verifying)
      assert_not import.waiting?
      row = import.rows.create!(row_number: 1, goodreads_edition: GoodreadsEdition.create!(goodreads_book_id: 1, signature: "a",
        title: "A", primary_author: "X", verification: :verified))
      assert_not import.waiting?
      row.update!(retry_at: 1.hour.from_now)
      assert import.waiting?
    end

    test "lookups say whether the import may still ask Goodreads" do
      assert_equal %w[open stopped forced], GoodreadsImport.lookups.keys
      assert GoodreadsImport.new.lookups_open?
    end

    test "applied_ids gathers one key across every row" do
      import = GoodreadsImport.create!(user: users(:editor_user), status: :complete)
      import.rows.create!(row_number: 1, applied: {"list_item_ids" => [3, 4], "review_id" => 9})
      import.rows.create!(row_number: 2, applied: {"list_item_ids" => [5]})
      import.rows.create!(row_number: 3)

      assert_equal [3, 4, 5], import.applied_ids("list_item_ids").sort
      assert_equal [9], import.applied_ids("review_id")
    end

    test "keeps the upload on the private imports service" do
      assert_equal :private_imports, Books::GoodreadsImport.reflect_on_attachment(:file).options[:service_name]
    end

    test "approvable? is true only for a completed member import awaiting review" do
      user = User.create!(email: "approvable@example.com", role: :user, email_verified: false)
      import = user.goodreads_imports.create!(status: :complete)
      assert import.approvable?

      assert_not user.goodreads_imports.create!(status: :complete, source: :legacy_replay, legacy_import_id: 9301).approvable?
      import.update!(review_status: :approved)
      assert_not import.approvable?
      import.update!(review_status: :rejected)
      assert_not import.approvable?
    end

    test "reader_status is what the member is told, whatever the run is doing" do
      user = User.create!(email: "reader-status@example.com", role: :user, email_verified: false)
      import = user.goodreads_imports.create!(status: :queued)
      told = Books::GoodreadsImport.statuses.keys.to_h { |status| [status, import.tap { |i| i.status = status }.reader_status] }

      assert_equal Books::GoodreadsImport::IN_PROGRESS.to_h { |status| [status, :importing] }.merge("complete" => :finished, "failed" => :stopped), told
      import.review_status = :rejected
      assert_equal :removed, import.reader_status
    end

    test "total is the uploaded file's row count, or the parsed one for an older import" do
      assert_equal [484, 12, 0], [GoodreadsImport.new(total_rows: 484, rows_count: 10), GoodreadsImport.new(rows_count: 12),
        GoodreadsImport.new].map(&:total)
    end

    test "approvable? is false while the import is still in progress" do
      user = User.create!(email: "approvable-2@example.com", role: :user, email_verified: false)
      Books::GoodreadsImport::IN_PROGRESS.each do |status|
        import = user.goodreads_imports.create!(status: status)
        assert_not import.approvable?, status
        import.update!(status: :failed)
      end
    end
  end
end
