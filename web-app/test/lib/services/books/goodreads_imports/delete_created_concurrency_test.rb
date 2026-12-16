# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      # Rejecting an import while something else holds a record it created, on
      # real connections (as create_book_concurrency_test.rb): transactional
      # tests are off, so teardown deletes every row the test wrote. A lock
      # timeout on this connection makes a regression that waits fail instead
      # of hanging.
      class DeleteCreatedConcurrencyTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        self.use_transactional_tests = false

        TITLE = "Delete Created Concurrency Novel"
        AUTHOR = "Dee Concurrency"

        # Loaded before any thread starts: autoloading in a thread while this
        # one holds the load interlock would deadlock.
        PRELOADED = [CreateBook, Revert, SetAside, DeleteCreated, RecoverImports, ::DataImporters::ImportResult,
          ::Books::GoodreadsImportRecord, ::Books::BookAuthor, ::Books::Author, ::MatchDecision, ::SearchIndexRequest].freeze

        # Creates the book as the importer would, crediting the author the
        # import created earlier, then waits to be released with its
        # transaction open (so the credit holds a key share on the author).
        class PausingImporter
          def initialize(author:, created:, release:)
            @author = author
            @created = created
            @release = release
          end

          def call(title:, **)
            book = ::Books::Book.create!(title: title, provisional: true)
            book.book_authors.create!(author: @author, position: 1)
            @created << true
            @release.pop(timeout: 10)
            ::DataImporters::ImportResult.new(item: book, provider_results: [], success: true, created: true)
          end
        end

        setup do
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
          ::Books::Goodreads::FetchPageJob.stubs(:request)
          ::Books::Goodreads::RunImportJob.stubs(:perform_async)
          RunImport.stubs(:resume_waiting)
          stub_fetch_gate
          @paused = []
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :resolving, started_at: Time.current)
          @author = ::Books::Author.create!(name: AUTHOR, provisional: true)
          @book = ::Books::Book.create!(title: TITLE, provisional: true)
          ::Books::BookAuthor.create!(book: @book, author: @author, position: 1)
          [@book, @author].each { |record| @import.records.create!(record: record, action: :created) }
          @edition = goodreads_edition(title: "#{TITLE} Edition", verification: :pending, pending_import: @import)
          @import.rows.create!(row_number: 1, goodreads_edition: @edition)
          ActiveRecord::Base.connection.execute("SET lock_timeout = '4s'")
        end

        # Every step runs even if an earlier one fails: a thread that raised
        # re-raises from join, and the rows it leaves behind would break every
        # later test in this database (the import records have no fixture
        # file to clear them).
        teardown do
          # Whatever a failed test left paused finishes first, so nothing
          # commits after the cleanup below.
          @paused.each do |thread, release|
            release << true
            waiting { thread.join(10) }
          rescue
            nil
          end
        ensure
          begin
            ActiveRecord::Base.connection.execute("RESET lock_timeout")
          ensure
            cleanup
          end
        end

        test "a rejection does not wait for a create that holds the author, and the sweep removes the book that create commits" do
          created = Thread::Queue.new
          release = Thread::Queue.new
          importer = PausingImporter.new(author: @author, created: created, release: release)
          match = unmatched_match(subject: @edition)
          creating = Thread.new do
            in_connection { CreateBook.call(edition: @edition, import: @import, match: match, importer: importer) }
          end
          creating.report_on_exception = false
          @paused << [creating, release]
          assert waiting { created.pop(timeout: 10) }, "the create never reached the importer"

          assert Revert.call(import: ::Books::GoodreadsImport.find(@import.id), reviewer: users(:admin_user)).success?
          release << true
          assert_equal :created, waiting { creating.value }.data[:outcome]
          new_book_id = ::Books::GoodreadsImportRecord.where(import_id: @import.id, record_type: "Books::Book").where.not(record_id: @book.id).pick(:record_id)
          assert ::Books::Book.exists?(new_book_id), "the create committed a book for the rejected import"

          RecoverImports.call

          assert_not ::Books::Book.exists?(new_book_id)
          assert_not ::Books::Author.exists?(@author.id)
        end

        test "a publish that commits between the read and the lock keeps the book" do
          publishing, release = hold { ::Books::Book.find(@book.id).update!(provisional: false) }
          main = Thread.current
          committed = false
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            next if committed || !Thread.current.equal?(main)
            next unless payload[:sql].start_with?("SELECT") && payload[:sql].include?('"books_books"') && !payload[:sql].include?("FOR UPDATE")

            committed = true
            release << true
            waiting { publishing.value }
          end

          result = DeleteCreated.call(import: @import)

          assert committed, "the first read never happened"
          assert_empty result.data[:book_ids]
          assert_equal false, ::Books::Book.find(@book.id).provisional
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        test "a book another transaction holds is skipped, and deleted by a later call once it is free" do
          holder, release = hold { ::Books::Book.lock.find(@book.id) }

          skipped = DeleteCreated.call(import: @import)
          assert_equal [[], []], [skipped.data[:book_ids], skipped.data[:author_ids]]
          assert ::Books::Book.exists?(@book.id)

          release << true
          waiting { holder.value }
          later = DeleteCreated.call(import: @import)

          assert_equal [[@book.id], [@author.id]], [later.data[:book_ids], later.data[:author_ids]]
        end

        private

        def cleanup
          book_ids = ::Books::Book.where("title LIKE ?", "#{TITLE}%").pluck(:id)
          author_ids = ::Books::Author.where(name: AUTHOR).pluck(:id)
          edition_ids = ::Books::GoodreadsEdition.where("title LIKE ?", "#{TITLE}%").pluck(:id)
          steps = [
            -> { ::Books::GoodreadsImportRecord.where(import_id: @import.id).delete_all },
            -> { ::Books::GoodreadsImportRow.where(import_id: @import.id).delete_all },
            -> { ::Books::GoodreadsEdition.where(id: edition_ids).delete_all },
            -> { ::MatchDecision.where(subject_type: "Books::GoodreadsEdition", subject_id: edition_ids).delete_all },
            -> { ::Books::BookAuthor.where(book_id: book_ids).delete_all },
            -> { ::SearchIndexRequest.where(parent_type: "Books::Book", parent_id: book_ids).delete_all },
            -> { ::SearchIndexRequest.where(parent_type: "Books::Author", parent_id: author_ids).delete_all },
            -> { ::Books::Book.where(id: book_ids).delete_all },
            -> { ::Books::Author.where(id: author_ids).delete_all },
            -> { ::Books::GoodreadsImport.where(id: @import.id).delete_all }
          ]
          errors = steps.filter_map do |step|
            step.call
            nil
          rescue => e
            e
          end
          raise errors.first if errors.any?
        end

        # Runs the block in its own connection and transaction, then holds the
        # transaction open until the returned queue is released.
        def hold
          ready = Thread::Queue.new
          release = Thread::Queue.new
          thread = Thread.new do
            in_connection do
              ActiveRecord::Base.transaction do
                yield
                ready << true
                release.pop(timeout: 10)
              end
            end
          end
          thread.report_on_exception = false
          @paused << [thread, release]
          assert waiting { ready.pop(timeout: 10) }, "the holder never got its lock"
          [thread, release]
        end

        def in_connection(&block)
          ActiveRecord::Base.connection_pool.with_connection(&block)
        end

        def waiting(&block)
          ActiveSupport::Dependencies.interlock.permit_concurrent_loads(&block)
        end
      end
    end
  end
end
