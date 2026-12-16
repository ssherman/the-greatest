require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class RevertTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          @user = User.create!(email: "revert@example.com", role: :user, email_verified: false)
          @reviewer = users(:admin_user)
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :complete)
          @read = ::Books::UserList.find_by!(user: @user, list_type: :read)
          @kept = @read.user_list_items.create!(listable: books_books(:crime_and_punishment))
          @matched = books_books(:war_and_peace)
          @author = ::Books::Author.create!(name: "Revert Author", provisional: true)
          @created = ::Books::Book.create!(title: "Revert Created Book", provisional: true)
          ::Books::BookAuthor.create!(book: @created, author: @author, position: 1)
          [@created, @author].each { |record| @import.records.create!(record: record, action: :created) }
          @created_edition = goodreads_edition(title: "Revert Created Book", book: @created, resolution: :created, resolved_at: Time.current)
          @items = [@matched, @created].map { |book| @read.user_list_items.create!(listable: book) }
          @review = ::Review.create!(user: @user, reviewable: @matched, rating: 4)
          @import.rows.create!(row_number: 1, goodreads_edition: goodreads_edition(title: "Revert Matched", book: @matched,
            resolution: :matched, resolved_at: Time.current), outcome: :applied,
            applied: {"list_item_ids" => [@items.first.id], "review_id" => @review.id})
          @import.rows.create!(row_number: 2, goodreads_edition: @created_edition, outcome: :applied,
            applied: {"list_item_ids" => [@items.last.id]})
        end

        test "removes exactly what the import wrote and the provisional records nothing else uses" do
          result = Revert.call(import: @import, reviewer: @reviewer)

          assert result.success?
          assert_equal [@kept.id], @read.user_list_items.reload.map(&:id)
          assert_equal 1, @kept.reload.position
          assert_not ::Review.exists?(@review.id)
          assert_not ::Books::Book.exists?(@created.id)
          assert_not ::Books::Author.exists?(@author.id)
          assert ::Books::Book.exists?(@matched.id)
          assert_equal ["rejected", @reviewer.id], [@import.reload.review_status, @import.reviewed_by_id]
          assert_empty @import.rows.where("applied != '{}'::jsonb")
        end

        test "a provisional book another import's rows name is kept" do
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :complete)
          other.rows.create!(row_number: 1, goodreads_edition: @created_edition)

          Revert.call(import: @import, reviewer: @reviewer)

          assert ::Books::Book.exists?(@created.id)
          assert_not ::UserListItem.exists?(@items.last.id)
        end

        test "an import another admin rejected after this request loaded it is not reverted twice" do
          ::Books::GoodreadsImport.where(id: @import.id).update_all(review_status: ::Books::GoodreadsImport.review_statuses[:rejected])

          assert_not Revert.call(import: @import, reviewer: @reviewer).success?
          assert ::UserListItem.exists?(@items.first.id)
        end

        test "editions waiting on Goodreads for the import are released from it" do
          waiting = goodreads_edition(title: "Revert Waiting Book", verification: :pending, pending_import: @import)

          Revert.call(import: @import, reviewer: @reviewer)

          assert_nil waiting.reload.pending_import_id
        end

        test "a book two rejected imports share is deleted by the second rejection" do
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :complete)
          other.rows.create!(row_number: 1, goodreads_edition: @created_edition)
          Revert.call(import: other, reviewer: @reviewer)

          Revert.call(import: @import, reviewer: @reviewer)

          assert_not ::Books::Book.exists?(@created.id)
        end

        test "identifiers the import stamped on an existing book are removed" do
          stamped = ::Identifier.create!(identifiable: @matched, identifier_type: :books_work_goodreads_id, value: "999123")
          @import.records.create!(record: stamped, action: :stamped)

          Revert.call(import: @import, reviewer: @reviewer)

          assert_not ::Identifier.exists?(stamped.id)
        end

        test "summaries are recalculated for reviewed books and goal pages purged" do
          ::Services::Reviews::SummaryRecalculator.expects(:recalculate).with("Books::Book", @matched.id)
          ::Services::Books::ReadingGoals::DestructionInvalidator.expects(:for_user).with(user: @user).returns(["u"])
          ::Books::ReadingGoals::PurgeCachedPagesJob.expects(:perform_async).with("books", ["u"])

          Revert.call(import: @import, reviewer: @reviewer)
        end

        test "an import can be rejected while it runs and while it waits, and the member can upload again" do
          %i[queued parsing resolving verifying writing].each_with_index do |status, index|
            import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: status, started_at: Time.current,
              retry_at: (1.hour.from_now if status == :queued))
            import.update_column(:updated_at, Time.current)
            ::Books::Goodreads::RunImportJob.expects(:perform_async).never

            result = Revert.call(import: import, reviewer: @reviewer)

            assert result.success?, status.to_s
            import.reload
            assert_equal ["failed", "rejected", "rejected while running", nil, @reviewer.id],
              [import.status, import.review_status, import.error, import.retry_at, import.reviewed_by_id], status.to_s
            assert users(:regular_user).goodreads_imports.create!(status: :queued), "upload after #{status} (#{index})"
            users(:regular_user).goodreads_imports.in_progress.destroy_all
          end
        end

        test "a rejected import's run, sweep and rerun can never take it again" do
          @import.update!(status: :verifying, started_at: Time.current, retry_at: 1.minute.ago)
          @import.rows.create!(row_number: 3, outcome: :pending, retry_at: 1.minute.ago, match_failures: 1)
          Revert.call(import: @import, reviewer: @reviewer)
          ::Books::Goodreads::RunImportJob.expects(:perform_async).never
          ::Books::Goodreads::RunImportJob.expects(:perform_in).never
          ::Books::Goodreads::FetchPageJob.stubs(:request)
          stub_fetch_gate

          RecoverImports.call(now: 2.hours.from_now)
          assert_equal :not_claimed, RunImport.call(import: @import.reload).data[:outcome]
          assert_not Rerun.call(import: @import).success?
          assert_equal ["failed", "rejected"], @import.reload.slice(:status, :review_status).values
        end

        test "rejecting takes the import's lock without blocking foreign-key checks on it" do
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

          Revert.call(import: @import, reviewer: @reviewer)

          assert statements.any? { |sql| sql.include?("books_goodreads_imports") && sql.include?("FOR NO KEY UPDATE") }
          assert statements.none? { |sql| sql.include?("books_goodreads_imports") && sql.match?(/FOR UPDATE/) }
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "rejecting sets the import's waiting rows aside, and hands its editions on, before it deletes anything" do
          order = sequence("reject")
          SetAside.expects(:call).with { |rows:, detail:| rows.where_values_hash["import_id"] == @import.id && detail == "import rejected" }
            .in_sequence(order).returns(SetAside::Result.new(success?: true, data: {rows: []}, errors: []))
          DeleteCreated.expects(:call).with(import: @import).in_sequence(order)
            .returns(DeleteCreated::Result.new(success?: true, data: {book_ids: [], author_ids: []}, errors: []))

          assert Revert.call(import: @import, reviewer: @reviewer).success?
        end

        test "an edition shared with another reader's running import goes to that import, and the rejected import's row is set aside" do
          @import.update!(status: :verifying, started_at: Time.current)
          reader = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying, started_at: Time.current)
          shared = goodreads_edition(title: "Revert Shared Book", verification: :pending, pending_import: @import)
          row = @import.rows.create!(row_number: 3, goodreads_edition: shared)
          reader.rows.create!(row_number: 1, goodreads_edition: shared)

          Revert.call(import: @import, reviewer: @reviewer)

          assert_equal [reader.id, "pending"], [shared.reload.pending_import_id, shared.verification]
          assert_equal ["unchecked", "import rejected"], row.reload.slice(:outcome, :outcome_detail).values
        end

        test "an approved import is rejected too: its published books stay, what it wrote for the member goes" do
          @import.update!(review_status: :approved)
          @created.update!(provisional: false)
          @author.update!(provisional: false)

          assert Revert.call(import: @import, reviewer: @reviewer).success?

          assert ::Books::Book.exists?(@created.id)
          assert ::Books::Author.exists?(@author.id)
          assert_not ::UserListItem.exists?(@items.last.id)
          assert_equal "rejected", @import.reload.review_status
        end

        test "an import rejected after some batches loses every batch, and a later save writes nothing" do
          run = ::Books::GoodreadsImport.create!(user: @user, status: :writing)
          own_before = @read.user_list_items.order(:position).pluck(:id, :position)
          reviews_before = ::Review.where(user: @user).pluck(:id)
          halfway = ::Books::Book.create!(title: "Revert Halfway Book", provisional: true)
          run.records.create!(record: halfway, action: :created)
          [books_books(:got), books_books(:clash), halfway].each_with_index do |book, index|
            edition = goodreads_edition(title: "Revert Halfway #{index}", book: book, resolution: (book.provisional? ? :created : :matched),
              resolved_at: Time.current)
            run.rows.create!(row_number: index + 1, goodreads_edition: edition, exclusive_shelf: "read", rating: 5, review_body: "Batch #{index}.")
          end
          waiting = goodreads_edition(title: "Revert Still Waiting", verification: :pending, pending_import: run)
          later = run.rows.create!(row_number: 4, goodreads_edition: waiting, exclusive_shelf: "read")
          WriteLibrary.call(import: run, limit: 2)
          WriteLibrary.call(import: run, limit: 2)
          assert_equal 3, run.rows.applied.count
          assert_operator @read.user_list_items.count, :>, own_before.size

          assert Revert.call(import: run, reviewer: @reviewer).success?

          assert_equal own_before, @read.user_list_items.order(:position).pluck(:id, :position)
          assert_equal (1..own_before.size).to_a, @read.user_list_items.order(:position).pluck(:position)
          assert_equal reviews_before, ::Review.where(user: @user).pluck(:id)
          assert_not ::Books::Book.exists?(halfway.id)
          assert_equal ["unchecked", ::Services::Books::GoodreadsImports::Revert::SET_ASIDE_DETAIL], [later.reload.outcome, later.outcome_detail]
          assert_empty run.rows.where("applied != '{}'::jsonb")

          waiting.update!(book: books_books(:of_mice_and_men), resolution: :matched, resolved_at: Time.current)
          assert_equal 0, WriteLibrary.call(import: run.reload).data[:books]
          assert_equal own_before, @read.user_list_items.order(:position).pluck(:id, :position)
        end

        test "a replay import, or one already rejected, is refused" do
          @import.update!(status: :complete, review_status: :rejected)
          assert_not Revert.call(import: @import, reviewer: @reviewer).success?

          @import.update!(review_status: :pending, source: :legacy_replay, legacy_import_id: 7002)
          assert_not Revert.call(import: @import, reviewer: @reviewer).success?
        end
      end
    end
  end
end
