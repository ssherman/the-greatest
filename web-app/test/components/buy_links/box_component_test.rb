# frozen_string_literal: true

require "test_helper"

class BuyLinks::BoxComponentTest < ViewComponent::TestCase
  setup do
    @book = books_books(:war_and_peace)
    BuyLink.create!(purchasable: @book, store: :amazon, code: "0140447938", status: :available)
    BuyLink.create!(purchasable: @book, store: :bookshop_org, code: "9780140447934", status: :available)
  end

  def book_with_links
    Books::Book.includes(:buy_links).find(@book.id)
  end

  test "renders Bookshop.org then Amazon with sponsored, new-tab links" do
    render_inline(BuyLinks::BoxComponent.new(purchasable: book_with_links))

    hrefs = page.all("a").map { |a| a[:href] }
    assert_equal 2, hrefs.size
    assert_match %r{\Ahttps://bookshop\.org/a/105133/9780140447934\z}, hrefs.first
    assert_match %r{\Ahttps://www\.amazon\.com/dp/0140447938\?tag=}, hrefs.last
    page.all("a").each do |a|
      assert_equal "_blank", a[:target]
      assert_includes a[:rel].split, "sponsored"
    end
  end

  test "each link's accessible name carries the book title and the store" do
    render_inline(BuyLinks::BoxComponent.new(purchasable: book_with_links))

    assert_equal [
      "Buy #{@book.title} at Bookshop.org (opens in a new tab)",
      "Buy #{@book.title} at Amazon (opens in a new tab)"
    ], page.all("a").map { |a| a[:"aria-label"] }
  end

  test "renders nothing without displayable rows" do
    BuyLink.where(purchasable: @book).update_all(hidden: true)

    render_inline(BuyLinks::BoxComponent.new(purchasable: book_with_links))

    assert_no_selector "[data-testid='buy-links-box']"
  end

  test "raises when buy_links is not preloaded" do
    error = assert_raises(ArgumentError) do
      render_inline(BuyLinks::BoxComponent.new(purchasable: Books::Book.find(@book.id)))
    end
    assert_equal "buy_links not preloaded", error.message
  end
end
