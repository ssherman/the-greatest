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

      test "clearing a bookshop pin stores nil and queues a recheck" do
        @link.update!(pinned_code: "999", status: :available)
        sign_in_as(@admin_user, stub_auth: true)
        patch admin_books_buy_link_path(@link), params: {buy_link: {pinned_code: ""}}
        @link.reload
        assert_nil @link.pinned_code
        assert_nil @link.checked_at
      end

      test "clearing an amazon pin leaves checked_at alone" do
        stamp = 2.days.ago.change(usec: 0)
        link = BuyLink.create!(purchasable: @book, store: :amazon, code: "B1", status: :available, pinned_code: "B2", checked_at: stamp)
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
        @link.update!(variantable: edition, pinned_code: "5", hidden: true) if edition
        get admin_books_book_path(@book)
        assert_response :success
        BuyLink.where(purchasable: @book).delete_all
        get admin_books_book_path(@book)
        assert_response :success
      end
    end
  end
end
