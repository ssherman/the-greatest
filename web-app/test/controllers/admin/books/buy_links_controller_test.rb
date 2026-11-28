require "test_helper"

module Admin
  module Books
    class BuyLinksControllerTest < ActionDispatch::IntegrationTest
      setup do
        stub_workflow_dispatch
        @admin_user = users(:admin_user)
        @regular_user = users(:regular_user)
        @book = books_books(:war_and_peace)
        @link = BuyLink.create!(purchasable: @book, store: :bookshop_org, code: "123", status: :unavailable, checked_at: 1.day.ago)
        host! Rails.application.config.domains[:books]
      end

      # The book's only ASIN-bearing physical edition, so a re-sync picks it.
      def buyable_edition
        @book.editions.each { |e| e.identifiers.where(identifier_type: :books_edition_asin).destroy_all }
        edition = books_editions(:wp_volume_one)
        edition.update!(book_binding: :hardcover)
        edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B0ABCDEFG3")
        edition
      end

      test "pinning a code makes the link available" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: "9780140447934"}}
        assert_redirected_to admin_books_book_path(@book)
        @link.reload
        assert_equal ["9780140447934", "available"], [@link.pinned_code, @link.status]
      end

      test "a hyphenated ISBN is stored as the bare ISBN-13" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: "978-0-14-044793-4"}}
        assert_equal "9780140447934", @link.reload.pinned_code
      end

      test "garbage and injection pins are rejected with nothing changed" do
        sign_in_as(@admin_user, stub_auth: true)
        amazon = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :unavailable)
        before = [@link.attributes, amazon.attributes]
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: "not an isbn"}}
        assert_redirected_to admin_books_book_path(@book)
        patch admin_books_buy_link_path(amazon), params: {buy_link: {pinned_code: "B0XXXX?tag=other#"}}
        assert_redirected_to admin_books_book_path(@book)
        assert_equal before, [@link.reload.attributes, amazon.reload.attributes]
      end

      test "pinning an edition's ASIN sets variantable to that edition" do
        edition = books_editions(:wp_volume_one)
        edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B0ABCDEFG3")
        amazon = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available, variantable: books_editions(:wp_maude))
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(amazon), params: {buy_link: {pinned_code: "b0abcdefg3"}}
        assert_equal edition, amazon.reload.variantable
      end

      test "pinning an unknown valid ASIN sets variantable to nil" do
        amazon = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available, variantable: books_editions(:wp_maude))
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(amazon), params: {buy_link: {pinned_code: "B0ZZZZZZZ9"}}
        assert_equal "B0ZZZZZZZ9", amazon.reload.pinned_code
        assert_nil amazon.variantable
      end

      test "clearing a bookshop pin leaves variantable alone" do
        edition = books_editions(:wp_maude)
        @link.update!(pinned_code: "9780140447934", status: :available, variantable: edition)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: ""}}
        assert_equal edition, @link.reload.variantable
      end

      test "clearing a bookshop pin stores nil and queues a recheck" do
        @link.update!(pinned_code: "9780140447934", status: :available)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: ""}}
        @link.reload
        assert_nil @link.pinned_code
        assert_nil @link.checked_at
      end

      test "clearing an amazon pin re-syncs the row from the book's editions" do
        edition = buyable_edition
        link = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available, pinned_code: "B0ABCDEFG2", checked_at: 2.days.ago)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(link), params: {buy_link: {pinned_code: ""}}
        link.reload
        assert_nil link.pinned_code
        assert_equal ["B0ABCDEFG3", "available"], [link.code, link.status]
      end

      test "clearing an amazon pin with no qualifying edition leaves the row unavailable, not stale" do
        link = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available, pinned_code: "B0ABCDEFG2")
        @book.editions.each { |e| e.identifiers.where(identifier_type: :books_edition_asin).destroy_all }
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(link), params: {buy_link: {pinned_code: ""}}
        assert_nil link.reload.code
        assert link.unavailable?
      end

      test "pinning an amazon code makes the bookshop row due again" do
        @link.update!(checked_at: 1.day.ago)
        amazon = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(amazon), params: {buy_link: {pinned_code: "B0ABCDEFG3"}}
        assert_nil @link.reload.checked_at
      end

      test "an amazon pin change leaves a pinned or hidden bookshop row alone" do
        stamp = 1.day.ago.change(usec: 0)
        @link.update!(checked_at: stamp, hidden: true)
        amazon = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(amazon), params: {buy_link: {pinned_code: "B0ABCDEFG3"}}
        assert_equal stamp, @link.reload.checked_at
      end

      test "clearing a bookshop pin resets status to unchecked" do
        @link.update!(pinned_code: "9780140447934", status: :available)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: ""}}
        assert @link.reload.unchecked?
      end

      test "unhiding an amazon row re-syncs it" do
        buyable_edition
        link = BuyLink.create!(purchasable: @book, store: :amazon, status: :unavailable, hidden: true)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(link), params: {buy_link: {hidden: "0"}}
        link.reload
        assert_not link.hidden
        assert_equal ["B0ABCDEFG3", "available"], [link.code, link.status]
      end

      test "hidden toggles" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {hidden: "1"}}
        assert @link.reload.hidden
        patch admin_books_buy_link_path(@link), params: {buy_link: {hidden: "0"}}
        assert_not @link.reload.hidden
      end

      test "other attributes are not permitted" do
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {code: "evil", status: "available"}}
        assert_equal ["123", "unavailable"], [@link.reload.code, @link.status]
      end

      test "non-admin is redirected and nothing changes" do
        sign_in_as(@regular_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: "1"}}
        assert_redirected_to books_root_path
        assert_nil @link.reload.pinned_code
      end

      test "admin book page renders with and without buy links" do
        sign_in_as(@admin_user, stub_auth: true)
        get admin_books_book_path(@book)
        assert_response :success
        edition = @book.editions.first
        @link.update!(variantable: edition, pinned_code: "9780140447934", hidden: true) if edition
        get admin_books_book_path(@book)
        assert_response :success
        BuyLink.where(purchasable: @book).delete_all
        get admin_books_book_path(@book)
        assert_response :success
      end
    end
  end
end
