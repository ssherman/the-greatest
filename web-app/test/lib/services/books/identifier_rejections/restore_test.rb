# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module IdentifierRejections
      class RestoreTest < ActiveSupport::TestCase
        setup do
          @book = books_books(:war_and_peace)
          @admin = users(:admin_user)
        end

        def add(holder, type, value, source: :amazon)
          Identifier.create!(identifiable: holder, identifier_type: type, value: value, source: source)
        end

        def reject(identifier)
          Sidekiq::Testing.fake! { Reject.call(book: @book, identifier: identifier, note: "wrong book", user: @admin) }.data[:rejection]
        end

        test "restore puts every removed row back on its holder with its source" do
          edition = books_editions(:wp_maude)
          row = add(edition, :books_edition_isbn10, "0544273443", source: :amazon)
          add(@book, :books_work_isbn13, "9780544273443", source: :open_library)
          rejection = reject(row)

          result = Restore.call(rejection: rejection)

          assert result.success?
          assert_empty result.data[:skipped]
          assert_equal 2, result.data[:restored].size
          assert_not ::Books::IdentifierRejection.exists?(rejection.id)
          back = Identifier.find_by!(identifiable: edition, identifier_type: :books_edition_isbn10, value: "0544273443")
          assert_equal "amazon", back.source
          assert_equal "open_library", Identifier.find_by!(identifiable: @book, identifier_type: :books_work_isbn13, value: "9780544273443").source
        end

        test "restoring an ISBN enqueues the buy-link job" do
          rejection = reject(add(@book, :books_work_isbn13, "9780544273443"))

          Sidekiq::Testing.fake! do
            assert_difference -> { ::Books::IdentifierRejectionBuyLinksJob.jobs.size }, 1 do
              Restore.call(rejection: rejection)
            end
            assert_equal [@book.id], ::Books::IdentifierRejectionBuyLinksJob.jobs.last["args"]
          end
        end

        test "restoring a Goodreads id does not enqueue the buy-link job" do
          rejection = reject(add(@book, :books_work_goodreads_id, "12345", source: :goodreads))

          Sidekiq::Testing.fake! do
            assert_no_difference -> { ::Books::IdentifierRejectionBuyLinksJob.jobs.size } do
              Restore.call(rejection: rejection)
            end
          end
        end

        test "restore skips and reports an edition that no longer exists" do
          edition = books_editions(:wp_maude)
          row = add(edition, :books_edition_isbn13, "9780544273443")
          add(@book, :books_work_isbn13, "9780544273443")
          rejection = reject(row)
          rejection.update!(removed_rows: rejection.removed_rows.map { |r| (r["holder_type"] == "Books::Edition") ? r.merge("holder_id" => 0) : r })

          result = Restore.call(rejection: rejection)

          assert result.success?
          assert_equal 1, result.data[:restored].size
          assert_equal ["holder no longer exists"], result.data[:skipped].map { |s| s[:reason] }
          assert_equal "Books::Edition", result.data[:skipped].first[:row]["holder_type"]
        end

        test "restore skips and reports an edition that moved to another book" do
          edition = books_editions(:wp_maude)
          row = add(edition, :books_edition_isbn13, "9780544273443")
          rejection = reject(row)
          other = books_books(:crime_and_punishment)
          edition.update_columns(book_id: other.id)

          result = Restore.call(rejection: rejection)

          assert result.success?
          assert_empty result.data[:restored]
          assert_equal ["edition now belongs to book #{other.id}"], result.data[:skipped].map { |s| s[:reason] }
          assert_not Identifier.exists?(identifiable: edition, identifier_type: :books_edition_isbn13)
        end

        test "restore skips a row that is already present" do
          row = add(@book, :books_work_isbn13, "9780544273443")
          rejection = reject(row)
          rejection.destroy!
          add(@book, :books_work_isbn13, "9780544273443", source: :admin)
          rejection = ::Books::IdentifierRejection.create!(
            book: @book, family: :isbn, value: "9780544273443", note: "again", rejected_by: @admin,
            removed_rows: [{"holder_type" => "Books::Book", "holder_id" => @book.id, "identifier_type" => "books_work_isbn13",
                            "value" => "9780544273443", "source" => "amazon"}]
          )

          result = Restore.call(rejection: rejection)

          assert result.success?
          assert_empty result.data[:restored]
          assert_equal ["already present"], result.data[:skipped].map { |s| s[:reason] }
          assert_equal 1, Identifier.where(identifiable: @book, identifier_type: :books_work_isbn13, value: "9780544273443").count
        end

        test "after restore the value can be written again" do
          row = add(@book, :books_work_isbn13, "9780544273443")
          rejection = reject(row)
          assert_raises(ActiveRecord::RecordInvalid) { add(@book, :books_work_isbn13, "9780544273443") }

          Restore.call(rejection: rejection)
          Identifier.where(identifiable: @book, identifier_type: :books_work_isbn13).destroy_all

          assert add(@book, :books_work_isbn13, "9780544273443").persisted?
        end
      end
    end
  end
end
