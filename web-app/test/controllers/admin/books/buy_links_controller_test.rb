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

      test "clearing a pin leaves variantable alone" do
        edition = books_editions(:wp_maude)
        amazon = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available, pinned_code: "B0ABCDEFG2", variantable: edition)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(amazon), params: {buy_link: {pinned_code: ""}}
        assert_equal edition, amazon.reload.variantable
      end

      test "clearing a bookshop pin stores nil and queues a recheck" do
        @link.update!(pinned_code: "9780140447934", status: :available)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: ""}}
        @link.reload
        assert_nil @link.pinned_code
        assert_nil @link.checked_at
      end

      test "clearing an amazon pin leaves checked_at alone" do
        stamp = 2.days.ago.change(usec: 0)
        link = BuyLink.create!(purchasable: @book, store: :amazon, code: "B0ABCDEFG1", status: :available, pinned_code: "B0ABCDEFG2", checked_at: stamp)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(link), params: {buy_link: {pinned_code: ""}}
        link.reload
        assert_nil link.pinned_code
        assert_equal stamp, link.checked_at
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
