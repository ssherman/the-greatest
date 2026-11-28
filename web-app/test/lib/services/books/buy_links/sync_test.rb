# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module BuyLinks
      class SyncTest < ActiveSupport::TestCase
        setup do
          @book = books_books(:crime_and_punishment)
          @seq = 0
        end

        def make_edition(asin: "B00SYNC1", rank: 100)
          @seq += 1
          edition = @book.editions.create!(
            title: "Edition #{@seq}", book_binding: :hardcover, popularity: rank,
            language: languages(:english), metadata: {}
          )
          edition.identifiers.create!(identifier_type: :books_edition_asin, value: asin) if asin
          edition
        end

        def sync(**) = Sync.call(book: @book, **)

        def row(store) = @book.buy_links.reload.find_by(store: store)

        test "a failure on the bookshop row rolls the amazon row back" do
          make_edition
          Sync.any_instance.stubs(:sync_bookshop).raises(ActiveRecord::StatementInvalid, "boom")

          result = sync

          assert_not result.success?
          assert_match(/ActiveRecord::StatementInvalid: boom/, result.errors.first)
          assert_nil row(:amazon)
        end

        test "creates an available amazon row from the picked edition and marks bookshop due" do
          edition = make_edition

          result = sync

          assert result.success?
          amazon = row(:amazon)
          assert_equal "B00SYNC1", amazon.code
          assert amazon.available?
          assert_equal edition, amazon.variantable
          assert_not_nil amazon.checked_at
          assert_equal [amazon.id, row(:bookshop_org).id], [result.data[:amazon].id, result.data[:bookshop].id]
          assert_nil row(:bookshop_org).checked_at
        end

        test "unchanged amazon code leaves a checked bookshop row alone" do
          make_edition
          sync
          checked = 3.days.ago.change(usec: 0)
          row(:bookshop_org).update!(checked_at: checked)

          sync

          assert_equal checked, row(:bookshop_org).checked_at
        end

        test "changed amazon code makes the bookshop row due again" do
          old = make_edition(asin: "B00SYNC1", rank: 100)
          sync
          row(:bookshop_org).update!(checked_at: 3.days.ago)
          old.identifiers.destroy_all
          make_edition(asin: "B00SYNC2", rank: 50)

          sync

          assert_equal "B00SYNC2", row(:amazon).code
          assert_nil row(:bookshop_org).checked_at
        end

        test "no candidate edition marks the amazon row unavailable" do
          make_edition(asin: nil)
          @book.buy_links.create!(store: :amazon, code: "OLD", status: :available)

          sync

          amazon = row(:amazon)
          assert_nil amazon.code
          assert_nil amazon.variantable
          assert amazon.unavailable?
          assert_not_nil amazon.checked_at
        end

        test "a pinned or hidden amazon row is never rewritten" do
          make_edition
          pinned = @book.buy_links.create!(store: :amazon, code: "KEEP", pinned_code: "B0PINNED01", status: :unavailable)
          sync
          assert_equal ["KEEP", "B0PINNED01", "unavailable", nil], row(:amazon).then { |r| [r.code, r.pinned_code, r.status, r.checked_at] }

          pinned.destroy!
          @book.buy_links.create!(store: :amazon, code: "KEEP", hidden: true, status: :unavailable)
          sync
          assert_equal ["KEEP", "unavailable", nil], row(:amazon).then { |r| [r.code, r.status, r.checked_at] }
        end

        test "keeps legacy_code on the bookshop row" do
          make_edition
          checked = 1.day.ago.change(usec: 0)
          @book.buy_links.create!(store: :bookshop_org, legacy_code: "9780000000002", code: "9780000000002", checked_at: checked, status: :available)

          sync

          bookshop = row(:bookshop_org)
          assert_equal ["9780000000002", "9780000000002"], [bookshop.legacy_code, bookshop.code]
          assert_nil bookshop.checked_at
        end

        test "never touches a pinned or hidden bookshop row" do
          make_edition
          checked = 1.day.ago.change(usec: 0)
          @book.buy_links.create!(store: :bookshop_org, pinned_code: "9780000000002", checked_at: checked)

          sync

          assert_equal checked, row(:bookshop_org).checked_at
        end
      end
    end
  end
end
