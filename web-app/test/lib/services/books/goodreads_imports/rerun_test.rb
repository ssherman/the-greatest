require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class RerunTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          @user = User.create!(email: "rerun@example.com", role: :user, email_verified: false)
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :failed, error: "boom", finished_at: Time.current)
        end

        test "a failed import is queued again with its unwritten failed rows reset" do
          edition = goodreads_edition(title: "Rerun Book")
          retried = @import.rows.create!(row_number: 1, goodreads_edition: edition, outcome: :failed, error: "resolution failed")
          unparsed = @import.rows.create!(row_number: 2, outcome: :failed, error: "columns do not line up")
          # Rerun takes the import from any run still holding it: the number goes from 0 to 1, stored and pushed.
          ::Books::Goodreads::RunImportJob.expects(:perform_async).with(@import.id, 1)

          assert Rerun.call(import: @import).success?

          assert_equal ["queued", nil, nil, 1], [@import.reload.status, @import.error, @import.finished_at, @import.run_number]
          assert_equal ["pending", nil], [retried.reload.outcome, retried.error]
          assert unparsed.reload.failed?
        end

        test "a run that claimed the import after Rerun loaded it is not taken from, and the number goes up only once" do
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          @import.update!(status: :resolving, started_at: 3.hours.ago)
          @import.update_column(:updated_at, 3.hours.ago)
          stale = ::Books::GoodreadsImport.find(@import.id)
          assert stale.rerunnable?
          # A run claims the import in between: it is working again and holds the next number.
          ::Books::GoodreadsImport.where(id: @import.id).update_all(["status = ?, run_number = 1, updated_at = ?",
            ::Books::GoodreadsImport.statuses[:parsing], Time.current])

          result = Rerun.call(import: stale)

          assert_not result.success?
          assert_equal ["parsing", 1], @import.reload.slice(:status, :run_number).values
        end

        test "rerun locks the import before it asks whether it can run again, without blocking foreign-key checks" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

          Rerun.call(import: @import)

          assert statements.any? { |sql| sql.include?("books_goodreads_imports") && sql.include?("FOR NO KEY UPDATE") }
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "a stuck import can be rerun; a running or complete one cannot" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          @import.update!(status: :resolving, started_at: 3.hours.ago)
          @import.update_column(:updated_at, 3.hours.ago)
          assert Rerun.call(import: @import).success?

          @import.update!(status: :resolving, started_at: Time.current)
          assert_not Rerun.call(import: @import).success?

          @import.update!(status: :complete)
          assert_not Rerun.call(import: @import).success?
        end

        test "a rerun import starts its clock again, so it is not stuck the moment it is queued" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          @import.update!(started_at: 3.hours.ago)
          @import.update_column(:updated_at, 3.hours.ago)

          Rerun.call(import: @import)

          assert_not @import.reload.stuck?
        end

        test "an import that completed with its lookups stopped is rerun as forced, to be reviewed again" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          @import.update!(status: :complete, lookups: :stopped, review_status: :approved, reviewed_by: users(:admin_user),
            reviewed_at: Time.current)

          assert Rerun.call(import: @import).success?

          @import.reload
          assert_equal ["queued", "forced", "pending", nil, nil, nil],
            [@import.status, @import.lookups, @import.review_status, @import.reviewed_by_id, @import.reviewed_at, @import.finished_at]
        end

        test "a failed import whose lookups were stopped is forced by the rerun" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          @import.update!(status: :failed, lookups: :stopped)

          assert Rerun.call(import: @import).success?

          assert_equal ["queued", "forced"], @import.reload.slice(:status, :lookups).values
        end

        test "a complete import whose lookups were not stopped, or were forced, is not rerun" do
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          @import.update!(status: :complete)
          assert_not Rerun.call(import: @import).success?

          @import.update!(lookups: :forced)
          assert_not Rerun.call(import: @import).success?
        end

        test "a rejected import is not rerun, stopped or not" do
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          @import.update!(status: :complete, lookups: :stopped, review_status: :rejected)

          assert_not Rerun.call(import: @import).success?
        end

        test "unchecked rows go back to pending with the failed ones, with their errors, retries and failure counts cleared" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          @import.update!(retry_at: 1.hour.from_now, run_failures: 2)
          unchecked = @import.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(title: "A"), outcome: :unchecked,
            outcome_detail: "could not be checked with Goodreads", lookup_failures: 3, match_failures: 1, retry_at: 1.hour.from_now)
          failed = @import.rows.create!(row_number: 2, goodreads_edition: goodreads_edition(title: "B"), outcome: :failed,
            error: "boom", match_failures: 2, retry_at: 1.hour.from_now)
          parked = @import.rows.create!(row_number: 3, goodreads_edition: goodreads_edition(title: "C"), outcome: :parked,
            outcome_detail: "not found on Goodreads")

          assert Rerun.call(import: @import).success?

          [unchecked, failed].each do |row|
            assert_equal ["pending", nil, nil, nil, 0, 0], row.reload.slice(:outcome, :outcome_detail, :error, :retry_at, :lookup_failures, :match_failures).values
          end
          assert_equal ["parked", "not found on Goodreads"], parked.reload.slice(:outcome, :outcome_detail).values
          assert_equal [0, nil], [@import.reload.run_failures, @import.retry_at]
        end

        test "a stuck queued import with nothing else to reset is no longer stuck after the rerun" do
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          @import.update!(status: :queued, error: nil, started_at: nil, finished_at: nil)
          @import.update_column(:updated_at, 3.hours.ago)
          assert @import.stuck?

          assert Rerun.call(import: @import).success?

          assert_not @import.reload.stuck?
        end

        test "a stopped import cannot rerun while the member has another in progress, and nothing is reset" do
          @import.update!(status: :complete, lookups: :stopped)
          row = @import.rows.create!(row_number: 1, goodreads_edition: goodreads_edition, outcome: :unchecked)
          @user.goodreads_imports.create!(status: :parsing)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never

          assert_not Rerun.call(import: @import).success?
          assert_equal ["complete", "stopped", "unchecked"], [@import.reload.status, @import.lookups, row.reload.outcome]
        end

        test "a failed import cannot rerun while the member has another in progress" do
          @user.goodreads_imports.create!(status: :parsing)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never

          assert_not Rerun.call(import: @import).success?
        end
      end
    end
  end
end
