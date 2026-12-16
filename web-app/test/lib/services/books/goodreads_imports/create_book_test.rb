# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class CreateBookTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          stub_resolution_services
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :resolving)
        end

        test "creates a provisional, unverified book from the edition and records everything it made" do
          edition = goodreads_edition(goodreads_book_id: 90_000_001, isbn13: "9780441013593", original_publication_year: 1977)
          match = unmatched_match(subject: edition)

          result = CreateBook.call(edition: edition, import: @import, match: match)

          edition.reload
          book = edition.book
          author = book.authors.sole
          assert_equal :created, result.data[:outcome]
          assert_equal [author.id], result.data[:created_author_ids]
          assert_equal ["The Quiet Year", 1977, true], [book.title, book.first_published_year, book.provisional?]
          assert_equal ["Anna Brenner", true], [author.name, author.provisional?]
          assert_equal [["books_work_goodreads_id", "90000001"], ["books_work_isbn13", "9780441013593"]],
            book.identifiers.map { |identifier| [identifier.identifier_type, identifier.value] }.sort
          assert_equal [true, true], [edition.created?, edition.verification_unverified?]
          assert_equal match.decision, edition.match_decision
          assert_equal book, match.decision.reload.record
          expected = [["Books::Book", book.id], ["Books::Author", author.id]] +
            book.book_authors.map { |link| ["Books::BookAuthor", link.id] } +
            book.identifiers.map { |identifier| ["Identifier", identifier.id] }
          assert_equal expected.sort, @import.records.map { |record| [record.record_type, record.record_id] }.sort
          assert @import.records.all?(&:created?)
          # A member import is enriched on admin approval (PromoteRecords), not here.
          assert_equal 0, WorkflowRun.where(enrichable: [book, author]).count
        end

        test "with a Goodreads page the book's ISBNs are the page's, never the file's" do
          edition = goodreads_edition(goodreads_book_id: 90_000_020, isbn13: "9780441013593", isbn10: "0441013597")
          page = goodreads_page(goodreads_book_id: 90_000_020, isbn13: "9780140449136")

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), page: page,
            author_names: ["Anna Brenner"])

          assert_equal [["books_work_goodreads_id", "90000020"], ["books_work_isbn13", "9780140449136"]],
            edition.reload.book.identifiers.map { |identifier| [identifier.identifier_type, identifier.value] }.sort
        end

        test "a Goodreads page with no ISBN leaves the book without one" do
          edition = goodreads_edition(goodreads_book_id: 90_000_021, isbn13: "9780441013593", isbn10: "0441013597")
          page = goodreads_page(goodreads_book_id: 90_000_021)

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), page: page,
            author_names: ["Anna Brenner"])

          assert_equal ["books_work_goodreads_id"], edition.reload.book.identifiers.map(&:identifier_type)
        end

        test "provisional: false makes a book and author that are not provisional" do
          edition = goodreads_edition(goodreads_book_id: 90_000_002)

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), provisional: false)

          book = edition.reload.book
          assert_equal [false, false], [book.provisional?, book.authors.sole.provisional?]
        end

        test "an existing author is linked, never made provisional, never recorded as created" do
          edition = goodreads_edition(title: "Hadji Murat", primary_author: "Leo Tolstoy")

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition))

          tolstoy = books_authors(:tolstoy)
          assert_equal [tolstoy], edition.reload.book.authors.to_a
          assert_not tolstoy.reload.provisional?
          assert_not @import.records.exists?(record_type: "Books::Author", record_id: tolstoy.id)
        end

        test "an edition another import resolved while this one waited is left as it is" do
          edition = goodreads_edition
          match = unmatched_match(subject: edition)
          ::Books::GoodreadsEdition.where(id: edition.id)
            .update_all(book_id: books_books(:war_and_peace).id, resolution: 0, resolved_at: Time.current)
          importer = mock("importer")
          importer.expects(:call).never

          result = CreateBook.call(edition: edition, import: @import, match: match, importer: importer)

          assert_equal [:cached, books_books(:war_and_peace)], [result.data[:outcome], edition.reload.book]
        end

        test "a book created for the same signature since the finder looked is adopted" do
          book = ::Books::Book.create!(title: "The Quiet Year", provisional: true)
          goodreads_edition(goodreads_book_id: 90_000_010, book: book, resolution: :created, resolved_at: Time.current)
          edition = goodreads_edition(goodreads_book_id: 90_000_011)
          importer = mock("importer")
          importer.expects(:call).never

          result = CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), importer: importer)

          edition.reload
          assert_equal [:matched, book, true], [result.data[:outcome], edition.book, edition.matched?]
        end

        test "a book the finder already considered and turned down is not adopted" do
          book = ::Books::Book.create!(title: "The Quiet Year", provisional: true)
          goodreads_edition(goodreads_book_id: 90_000_010, book: book, resolution: :created, resolved_at: Time.current)
          edition = goodreads_edition(goodreads_book_id: 90_000_011)
          considered = ::DataImporters::Candidate.new(record: book, sources: [:exact])

          result = CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition, candidates: [considered]))

          assert_equal :created, result.data[:outcome]
          assert_not_equal book, edition.reload.book
        end

        test "a same-signature edition that was matched, not created, is not adopted" do
          goodreads_edition(goodreads_book_id: 90_000_010, book: books_books(:war_and_peace), resolution: :matched,
            resolved_at: Time.current)
          edition = goodreads_edition(goodreads_book_id: 90_000_011)

          result = CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition))

          assert_equal :created, result.data[:outcome]
          assert_not_equal books_books(:war_and_peace), edition.reload.book
        end

        test "a book left without an author is rolled back and the edition stays unresolved" do
          ::DataImporters::Books::Author::Importer.stubs(:call).raises(RuntimeError, "author lookup down")
          edition = goodreads_edition

          assert_no_difference("::Books::Book.count") do
            assert_raises(CreateBook::CreateFailed) do
              CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition))
            end
          end
          assert_nil edition.reload.resolved_at
        end

        test "an importer that makes no book raises and leaves nothing behind" do
          edition = goodreads_edition
          failing = Object.new
          def failing.call(**)
            ::DataImporters::ImportResult.new(item: ::Books::Book.new, provider_results: [], success: false)
          end

          assert_raises(CreateBook::CreateFailed) do
            CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), importer: failing)
          end
          assert_nil edition.reload.resolved_at
          assert_equal 0, @import.records.count
        end

        test "with its Goodreads page, the book takes the page's title and authors, and the edition is verified" do
          edition = goodreads_edition(goodreads_book_id: 90_000_001, original_publication_year: 1977, pending_import: @import,
            verification: :pending)
          page = goodreads_page(goodreads_book_id: 90_000_001, title: "The Quiet Year: A Novel", isbn13: "9780441013593")

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), page: page,
            author_names: ["Anna Brenner", "Jo Ray"])

          edition.reload
          book = edition.book
          assert_equal ["The Quiet Year: A Novel", 1977, true], [book.title, book.first_published_year, book.provisional?]
          assert_equal ["Anna Brenner", "Jo Ray"], book.authors.map(&:name).sort
          assert_includes book.identifiers.map { |identifier| [identifier.identifier_type, identifier.value] },
            ["books_work_isbn13", "9780441013593"]
          assert_equal [true, true, nil], [edition.created?, edition.verification_verified?, edition.pending_import_id]
        end

        # ---- the book's title --------------------------------------------------

        def created_from(title, **attributes)
          edition = goodreads_edition(title: title, **attributes)
          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition))
          edition.reload.book
        end

        def parts(book) = [book.title, book.subtitle]

        test "a colon title is kept whole, so the part before the colon never matches another book by rule" do
          book = created_from("Night Watch: Rising")
          assert_equal ["Night Watch: Rising", nil], parts(book)
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).raises("no AI here")

          match = ::DataImporters::Books::Book::Finder.new.call(
            query: EditionQuery.call(goodreads_edition(title: "Night Watch", goodreads_book_id: 91_000_000))
          )

          assert match.unmatched?
        end

        test "a closing series note is left off the book; the edition keeps the title as it came" do
          edition = goodreads_edition(title: "BOOM goes the Bride (Brides of Nap City Book 1)")
          signature = edition.signature

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition))

          edition.reload
          assert_equal ["BOOM goes the Bride", nil], parts(edition.book)
          assert_equal ["BOOM goes the Bride (Brides of Nap City Book 1)", signature], [edition.title, edition.signature]
        end

        test "a bracket that may say which book this is stays" do
          assert_equal ["Accounting 2 (Quick Study: Business)", nil], parts(created_from("Accounting 2 (Quick Study: Business)"))
          assert_equal ["Theology (Volume 2)", nil], parts(created_from("Theology (Volume 2)"))
        end

        test "the series note stays when the author already has a book under the title without it" do
          created_from("Rising")

          assert_equal "Rising (Night Watch, Book 2)", created_from("Rising (Night Watch, Book 2)").title
          assert_equal "Rising", created_from("Rising (Night Watch, Book 2)", primary_author: "Someone Else").title
        end

        test "a Goodreads page's title loses its note too" do
          edition = goodreads_edition(goodreads_book_id: 90_000_001, verification: :pending)
          page = goodreads_page(goodreads_book_id: 90_000_001, title: "The Quiet Year (Kindle Edition)")

          CreateBook.call(edition: edition, import: @import, match: unmatched_match(subject: edition), page: page)

          assert_equal "The Quiet Year", edition.reload.book.title
        end

        # The promise that keeps imports stable: whatever CreateBook stores, the
        # same export title under another Goodreads id finds it, with no AI.
        ["Andrew Johnson: A Biography", "BOOM goes the Bride (Brides of Nap City Book 1)", "Accounting 2 (Quick Study: Business)",
          "Theology: The New Covenant (The Glory of the Lord: A Theological Aesthetics, Vol. 7)", "Theology (Volume 2)",
          "Batman/Superman: World's Finest, Vol. 2: Strange Visitor", "Batman, Vol. 2: I Am Suicide", "Enrique IV (Teatro) (Spanish Edition)",
          "Watership Down: The Graphic Novel", "The Iliad (Classics Illustrated)", "マギ 18 [Magi: Sinbad no Bouken 18]", "The Quiet Year"].each do |title|
          test "another edition titled #{title} matches the book made from it, by rule" do
            book = created_from(title)
            ::Services::Ai::Tasks::Matching::SelectCandidateTask.expects(:new).never
            other = goodreads_edition(title: title, goodreads_book_id: 91_000_000)

            match = ::DataImporters::Books::Book::Finder.new.call(query: EditionQuery.call(other), subject: other)

            assert_equal [book, :rule], [match.record, match.decided_by]
          end
        end
      end
    end
  end
end
