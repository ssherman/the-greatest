require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class DeleteCreatedTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          @user = User.create!(email: "delete-created@example.com", role: :user, email_verified: false)
          @import = ::Books::GoodreadsImport.create!(user: @user, status: :failed, review_status: :rejected)
          @author = ::Books::Author.create!(name: "Delete Created Author", provisional: true)
          @book = ::Books::Book.create!(title: "Delete Created Book", provisional: true)
          ::Books::BookAuthor.create!(book: @book, author: @author, position: 1)
          [@book, @author].each { |record| @import.records.create!(record: record, action: :created) }
          @edition = goodreads_edition(title: "Delete Created Book", book: @book, resolution: :created, resolved_at: Time.current)
        end

        test "deletes the provisional books and authors the import created, and reports their ids" do
          result = DeleteCreated.call(import: @import)

          assert result.success?
          assert_equal [[@book.id], [@author.id]], [result.data[:book_ids], result.data[:author_ids]]
          assert_not ::Books::Book.exists?(@book.id)
          assert_not ::Books::Author.exists?(@author.id)
          assert_nil @edition.reload.book_id
        end

        test "a book another import's rows name is kept, and so is its author" do
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :complete)
          other.rows.create!(row_number: 1, goodreads_edition: @edition)

          result = DeleteCreated.call(import: @import)

          assert_equal [[], []], [result.data[:book_ids], result.data[:author_ids]]
          assert ::Books::Book.exists?(@book.id)
          assert ::Books::Author.exists?(@author.id)
        end

        test "a book that has been approved is never deleted" do
          @book.update!(provisional: false)
          @author.update!(provisional: false)

          assert_equal [[], []], DeleteCreated.call(import: @import).data.values_at(:book_ids, :author_ids)
          assert ::Books::Book.exists?(@book.id)
        end

        test "a book a member's list holds is kept" do
          ::Services::UserLists::EnsureDefaults.call(user: users(:regular_user), domain: :books, existing: [])
          ::Books::UserList.find_by!(user: users(:regular_user), list_type: :read).user_list_items.create!(listable: @book)

          assert_empty DeleteCreated.call(import: @import).data[:book_ids]
          assert ::Books::Book.exists?(@book.id)
        end

        test "an author with a book still credited is kept" do
          ::Books::BookAuthor.where(book: @book).delete_all
          other = ::Books::Book.create!(title: "Delete Created Other", provisional: true)
          ::Books::BookAuthor.create!(book: other, author: @author, position: 1)

          assert_empty DeleteCreated.call(import: @import).data[:author_ids]
          assert ::Books::Author.exists?(@author.id)
        end

        # Runs the block once, right after the first read of the books or
        # authors the import created: the moment between that read and the
        # lock each record is deleted under.
        def after_first_read(table)
          done = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if done || !payload[:sql].start_with?("SELECT") || !payload[:sql].include?(%("#{table}")) || payload[:sql].include?("FOR UPDATE")

            done = true
            yield
          end
          yield_result = nil
          begin
            yield_result = DeleteCreated.call(import: @import)
          ensure
            ActiveSupport::Notifications.unsubscribe(subscriber)
          end
          yield_result
        end

        test "a book published after it was read is not deleted" do
          result = after_first_read("books_books") { ::Books::Book.where(id: @book.id).update_all(provisional: false) }

          assert_empty result.data[:book_ids]
          assert ::Books::Book.exists?(@book.id)
        end

        test "a book is read again under a row lock that still requires it to be provisional" do
          statements = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

          DeleteCreated.call(import: @import)

          locks = statements.select { |sql| sql.include?('FROM "books_books"') && sql.include?("FOR UPDATE") }
          assert locks.any? { |sql| sql.include?("provisional") && sql.include?("SKIP LOCKED") }
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "a book another running import's edition was linked to after it was read survives, still linked" do
          other = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :resolving)
          linked = goodreads_edition(title: "Delete Created Linked")
          other.rows.create!(row_number: 1, goodreads_edition: linked)

          result = after_first_read("books_books") { linked.update!(book: @book, resolution: :matched, resolved_at: Time.current) }

          assert_empty result.data[:book_ids]
          assert_equal @book.id, linked.reload.book_id
        end

        test "an author credited on another book after it was read survives" do
          result = after_first_read("books_authors") do
            other = ::Books::Book.create!(title: "Delete Created Credited", provisional: true)
            ::Books::BookAuthor.create!(book: other, author: @author, position: 1)
          end

          assert_empty result.data[:author_ids]
          assert ::Books::Author.exists?(@author.id)
        end
      end
    end
  end
end
