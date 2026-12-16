# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      # An import giving up on an edition while a settle is creating its book,
      # on real connections (as delete_created_concurrency_test.rb):
      # transactional tests are off, so teardown deletes every row the test
      # wrote. The importer commits the give-up from another connection in the
      # middle of the create, so the order never varies.
      class SettleEditionConcurrencyTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        self.use_transactional_tests = false

        TITLE = "Settle Concurrency Novel"
        AUTHOR = "Sal Concurrency"

        # Loaded before any thread starts: autoloading in a thread while this
        # one holds the load interlock would deadlock.
        PRELOADED = [CreateBook, SettleEdition, SetAside, ::DataImporters::ImportResult, ::Books::GoodreadsImportRecord,
          ::Books::BookAuthor, ::Books::Author, ::MatchDecision, ::SearchIndexRequest].freeze

        # Creates the book as the importer would, then lets another connection
        # do what it does meanwhile.
        class InterruptedImporter
          def initialize(&meanwhile)
            @meanwhile = meanwhile
          end

          def call(title:, **)
            author = ::Books::Author.create!(name: AUTHOR, provisional: true)
            book = ::Books::Book.create!(title: title, provisional: true)
            book.book_authors.create!(author: author, position: 1)
            @meanwhile.call
            ::DataImporters::ImportResult.new(item: book, provider_results: [], success: true, created: true)
          end
        end

        setup do
          @import = import_for(users(:editor_user))
          @edition = goodreads_edition(title: TITLE, primary_author: AUTHOR, verification: :pending, pending_import: @import)
          unmatched_match(subject: @edition).decision.then { |decision| @edition.update!(match_decision: decision) }
          @row = @import.rows.create!(row_number: 1, goodreads_edition: @edition)
          @page = goodreads_page(goodreads_book_id: @edition.goodreads_book_id, title: TITLE, authors: [[AUTHOR, "Author"]])
        end

        teardown do
          book_ids = ::Books::Book.where(title: TITLE).pluck(:id)
          author_ids = ::Books::Author.where(name: AUTHOR).pluck(:id)
          import_ids = [@import, @other].compact.map(&:id)
          ::Books::GoodreadsImportRecord.where(import_id: import_ids).delete_all
          ::Books::GoodreadsImportRow.where(import_id: import_ids).delete_all
          ::Books::GoodreadsEdition.where(id: @edition.id).delete_all
          ::MatchDecision.where(subject_type: "Books::GoodreadsEdition", subject_id: @edition.id).delete_all
          ::Books::GoodreadsPage.where(id: @page.id).delete_all
          ::Books::BookAuthor.where(book_id: book_ids).delete_all
          ::SearchIndexRequest.where(parent_type: "Books::Book", parent_id: book_ids).delete_all
          ::SearchIndexRequest.where(parent_type: "Books::Author", parent_id: author_ids).delete_all
          ::Books::Book.where(id: book_ids).delete_all
          ::Books::Author.where(id: author_ids).delete_all
          ::Books::GoodreadsImport.where(id: import_ids).delete_all
        end

        def import_for(user)
          ::Books::GoodreadsImport.create!(user: user, status: :verifying)
        end

        def settle_while_giving_up
          rows = ::Books::GoodreadsImportRow.where(id: @row.id)
          importer = InterruptedImporter.new { elsewhere { SetAside.call(rows: rows, detail: "could not be checked with Goodreads") } }
          SettleEdition.call(edition: @edition, page: @page, importer: importer).data[:outcome]
        end

        def elsewhere(&work)
          thread = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&work) }
          ActiveSupport::Dependencies.interlock.permit_concurrent_loads { thread.value }
        end

        test "a book nobody waits for any more by the time it is made is not kept" do
          assert_equal :released, settle_while_giving_up

          assert_not ::Books::Book.exists?(title: TITLE)
          assert_not ::Books::Author.exists?(name: AUTHOR)
          assert_equal "unchecked", @row.reload.outcome
          @edition.reload
          assert_equal [nil, nil, true], [@edition.book_id, @edition.resolved_at, @edition.verification_not_needed?]
          assert_empty ::Books::GoodreadsImportRecord.where(import_id: @import.id)
        end

        test "a book another reader still waits for is kept for them" do
          @other = import_for(users(:regular_user))
          theirs = @other.rows.create!(row_number: 1, goodreads_edition: @edition)

          assert_equal :created, settle_while_giving_up

          assert_equal ::Books::Book.find_by!(title: TITLE), @edition.reload.book
          assert_equal %w[unchecked pending], [@row.reload.outcome, theirs.reload.outcome]
        end
      end
    end
  end
end
