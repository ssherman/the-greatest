# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module BuyLinks
      class LegacyBookshopImportTest < ActiveSupport::TestCase
        LegacyRow = Struct.new(:id, :primary_bookshop_org_url)

        setup do
          @book = books_books(:crime_and_punishment)
          @other = books_books(:war_and_peace)
        end

        def import(rows, dry_run: false) = LegacyBookshopImport.call(dry_run: dry_run, scope: rows)

        def url(tail) = "https://bookshop.org/a/105133/#{tail}"

        def row(book) = book.buy_links.reload.find_by(store: :bookshop_org)

        test "a valid url creates a displayable unchecked row" do
          result = import([LegacyRow.new(@book.id, url("9780385474542"))])

          assert result.success?
          assert_equal 1, result.data[:imported]
          link = row(@book)
          assert_equal "9780385474542", link.legacy_code
          assert_equal "9780385474542", link.code
          assert link.unchecked?
          assert_nil link.checked_at
          assert link.displayable?
        end

        test "a row created between the preload and the save is handled, not raised" do
          BuyLink.create!(purchasable: @book, store: :bookshop_org, status: :unchecked)
          real = ::BuyLink.where(purchasable_type: "Books::Book", purchasable_id: @book.id, store: :bookshop_org)
          # The preload misses the row; the re-find after the conflict sees it.
          ::BuyLink.stubs(:where).returns(stub(index_by: {})).then.returns(real)

          result = import([LegacyRow.new(@book.id, url("9780385474542"))])

          assert result.success?, result.errors.inspect
          assert_equal 1, result.data[:imported]
          link = row(@book)
          assert_equal ["9780385474542", "9780385474542"], [link.legacy_code, link.code]
        end

        test "a valid ISBN-10 is stored as its ISBN-13" do
          import([LegacyRow.new(@book.id, url("0385474547"))])

          assert_equal "9780385474542", row(@book).legacy_code
        end

        test "a book missing from the new database counts skipped_missing_book" do
          result = import([LegacyRow.new(0, url("9780385474542"))])

          assert_equal [0, 1], [result.data[:imported], result.data[:skipped_missing_book]]
        end

        test "garbage and blank urls count skipped_bad_url" do
          result = import([
            LegacyRow.new(@book.id, url("not-an-isbn")),
            LegacyRow.new(@other.id, "")
          ])

          assert_equal 2, result.data[:skipped_bad_url]
          assert_equal 0, result.data[:imported]
          assert_nil row(@book)
        end

        test "an existing checked row keeps its code, pin and hide and gains legacy_code" do
          @book.buy_links.create!(store: :bookshop_org, code: "9781111111111", pinned_code: "9780306406157",
            hidden: true, status: :available, checked_at: 1.day.ago)

          result = import([LegacyRow.new(@book.id, url("9780385474542"))])

          assert_equal 1, result.data[:imported]
          link = row(@book)
          assert_equal "9780385474542", link.legacy_code
          assert_equal "9781111111111", link.code
          assert_equal "9780306406157", link.pinned_code
          assert link.hidden?
          assert link.available?
          assert_not_nil link.checked_at
        end

        test "an unavailable row with no code is not resurrected and settles to unchanged" do
          @book.buy_links.create!(store: :bookshop_org, code: nil, status: :unavailable, checked_at: 1.day.ago)
          rows = [LegacyRow.new(@book.id, url("9780385474542"))]

          first = import(rows)
          link = row(@book)
          assert_equal 1, first.data[:imported]
          assert_equal "9780385474542", link.legacy_code
          assert_nil link.code
          assert link.unavailable?
          assert_not link.displayable?
          assert_nil link.checked_at

          second = import(rows)
          assert_equal [0, 1], [second.data[:imported], second.data[:unchanged]]
        end

        test "an unchanged legacy code on an unavailable row keeps its checked_at" do
          stamp = 1.day.ago.change(usec: 0)
          @book.buy_links.create!(store: :bookshop_org, code: nil, legacy_code: "9780385474542", status: :unavailable, checked_at: stamp)

          result = import([LegacyRow.new(@book.id, url("9780385474542"))])

          assert_equal 1, result.data[:unchanged]
          assert_equal stamp, row(@book).checked_at
        end

        test "a hidden unavailable row keeps its checked_at when the legacy code changes" do
          stamp = 1.day.ago.change(usec: 0)
          @book.buy_links.create!(store: :bookshop_org, code: nil, status: :unavailable, hidden: true, checked_at: stamp)

          import([LegacyRow.new(@book.id, url("9780385474542"))])

          assert_equal stamp, row(@book).checked_at
        end

        test "hidden and pinned rows with blank code gain only legacy_code" do
          @book.buy_links.create!(store: :bookshop_org, code: nil, hidden: true)
          @other.buy_links.create!(store: :bookshop_org, code: nil, pinned_code: "9780306406157")

          import([
            LegacyRow.new(@book.id, url("9780385474542")),
            LegacyRow.new(@other.id, url("9780385474542"))
          ])

          [@book, @other].each do |book|
            link = row(book)
            assert_equal "9780385474542", link.legacy_code
            assert_nil link.code
          end
        end

        test "dry run writes nothing but counts" do
          result = import([LegacyRow.new(@book.id, url("9780385474542"))], dry_run: true)

          assert_equal 1, result.data[:imported]
          assert_nil row(@book)
        end

        test "a second run reports everything unchanged" do
          rows = [LegacyRow.new(@book.id, url("9780385474542"))]
          import(rows)

          result = import(rows)

          assert_equal [0, 1], [result.data[:imported], result.data[:unchanged]]
        end
      end
    end
  end
end
