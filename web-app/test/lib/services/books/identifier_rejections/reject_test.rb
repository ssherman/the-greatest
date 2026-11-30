# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module IdentifierRejections
      class RejectTest < ActiveSupport::TestCase
        setup do
          @book = books_books(:war_and_peace)
          @admin = users(:admin_user)
        end

        def add(holder, type, value, source: :amazon)
          Identifier.create!(identifiable: holder, identifier_type: type, value: value, source: source)
        end

        def reject(identifier, note: "Tolkien deluxe ISBN", book: @book)
          Sidekiq::Testing.fake! { Reject.call(book: book, identifier: identifier, note: note, user: @admin) }
        end

        test "removing an edition-held ISBN removes every form on the book and its editions" do
          ed = add(books_editions(:wp_maude), :books_edition_isbn10, "0544273443")
          add(books_editions(:wp_volume_one), :books_edition_ean13, "9780544273443", source: :legacy)
          add(@book, :books_work_isbn13, "9780544273443", source: :open_library)

          result = reject(ed)

          assert result.success?
          assert_equal 3, result.data[:removed].size
          assert_equal ["isbn", "9780544273443"], [result.data[:rejection].family, result.data[:rejection].value]
          assert_equal 3, result.data[:rejection].removed_rows.size
          holders = [@book.id, *@book.edition_ids]
          assert_not Identifier.where(value: %w[0544273443 9780544273443], identifiable_type: %w[Books::Book Books::Edition], identifiable_id: holders).exists?
        end

        test "a hyphenated stored ISBN-10 on an edition goes with the clean ISBN-13 on the book" do
          dirty = add(books_editions(:wp_maude), :books_edition_isbn10, "054427344-3")
          clean = add(@book, :books_work_isbn13, "9780544273443")

          result = reject(clean)

          assert result.success?
          assert_not Identifier.exists?(dirty.id)
          assert_not Identifier.exists?(clean.id)
          assert_equal 2, result.data[:removed].size
        end

        test "the removed row snapshot has the restore shape" do
          row = add(books_editions(:wp_maude), :books_edition_isbn13, "9780544273443")

          removed = reject(row).data[:removed].first

          assert_equal({"holder_type" => "Books::Edition", "holder_id" => row.identifiable_id,
                        "identifier_type" => "books_edition_isbn13", "value" => "9780544273443", "source" => "amazon"}, removed)
        end

        test "the same value on another book is untouched" do
          row = add(@book, :books_work_isbn13, "9780544273443")
          other = add(books_books(:crime_and_punishment), :books_work_isbn13, "9780544273443")

          reject(row)

          assert Identifier.exists?(other.id)
        end

        test "an identifier of another book is not_found and changes nothing" do
          other = add(books_books(:crime_and_punishment), :books_work_isbn13, "9780544273443")

          result = reject(other)

          assert_not result.success?
          assert_equal :not_found, result.data[:code]
          assert Identifier.exists?(other.id)
          assert_equal 0, ::Books::IdentifierRejection.where(book: @book).count
        end

        test "a second removal of the same key reuses the rejection and appends removed_rows" do
          first = add(@book, :books_work_isbn13, "9780544273443")
          rejection = reject(first).data[:rejection]
          # The backstop refuses a rejected value, so a row that slipped in earlier is inserted around it.
          inserted = Identifier.insert_all!([{identifiable_type: "Books::Edition", identifiable_id: books_editions(:wp_maude).id,
                                              identifier_type: Identifier.identifier_types["books_edition_isbn10"], value: "0544273443",
                                              created_at: Time.current, updated_at: Time.current}])
          row = Identifier.find(inserted.rows.first.first)

          result = reject(row, note: "second")

          assert_equal rejection.id, result.data[:rejection].id
          assert_equal 1, ::Books::IdentifierRejection.where(book: @book).count
          assert_equal 2, result.data[:rejection].reload.removed_rows.size
          assert_includes result.data[:rejection].note, "Tolkien deluxe ISBN"
          assert_includes result.data[:rejection].note, "second"
        end

        test "removing a bare Goodreads id also removes a slug-form row of the same id" do
          bare = add(@book, :books_work_goodreads_id, "56269269", source: :goodreads)
          slug = add(books_editions(:wp_maude), :books_edition_goodreads_id, "56269269-this-thing-between-us", source: :legacy)

          result = reject(bare)

          assert result.success?
          assert_equal ["goodreads", "56269269"], [result.data[:rejection].family, result.data[:rejection].value]
          refute Identifier.exists?(slug.id)
          refute Identifier.exists?(bare.id)
        end

        test "an ISBN removal enqueues the buy-link job" do
          row = add(@book, :books_work_isbn13, "9780544273443")

          Sidekiq::Testing.fake! do
            assert_difference -> { ::Books::IdentifierRejectionBuyLinksJob.jobs.size }, 1 do
              Reject.call(book: @book, identifier: row, note: "n", user: @admin)
            end
          end
        end

        test "a Goodreads id removal does not enqueue the buy-link job" do
          row = add(@book, :books_work_goodreads_id, "12345", source: :goodreads)

          Sidekiq::Testing.fake! do
            assert_no_difference -> { ::Books::IdentifierRejectionBuyLinksJob.jobs.size } do
              result = Reject.call(book: @book, identifier: row, note: "n", user: @admin)
              assert_equal "goodreads", result.data[:rejection].family
            end
          end
        end
      end
    end
  end
end
