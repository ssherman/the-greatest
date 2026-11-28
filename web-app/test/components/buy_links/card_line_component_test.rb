# frozen_string_literal: true

require "test_helper"

class BuyLinks::CardLineComponentTest < ViewComponent::TestCase
  setup do
    @book = books_books(:war_and_peace)
    BuyLink.create!(purchasable: @book, store: :amazon, code: "0140447938", status: :available)
    BuyLink.create!(purchasable: @book, store: :bookshop_org, code: "9780140447934", status: :available)
  end

  def book_with_links
    Books::Book.includes(:buy_links).find(@book.id)
  end

  test "renders short-named links, Bookshop first" do
    render_inline(BuyLinks::CardLineComponent.new(purchasable: book_with_links))

    links = page.all("a")
    assert_equal %w[Bookshop Amazon], links.map(&:text)
    assert_match %r{\Ahttps://bookshop\.org/a/105133/}, links.first[:href]
    assert_match %r{\Ahttps://www\.amazon\.com/dp/0140447938\?tag=}, links.last[:href]
    links.each do |a|
      assert_equal "_blank", a[:target]
      assert_includes a[:rel].split, "sponsored"
    end
  end

  test "each link's accessible name carries the book title and the store" do
    render_inline(BuyLinks::CardLineComponent.new(purchasable: book_with_links))

    assert_equal [
      "Buy #{@book.title} at Bookshop.org (opens in a new tab)",
      "Buy #{@book.title} at Amazon (opens in a new tab)"
    ], page.all("a").map { |a| a[:"aria-label"] }
  end

  test "renders nothing without displayable rows" do
    BuyLink.where(purchasable: @book).update_all(hidden: true)

    render_inline(BuyLinks::CardLineComponent.new(purchasable: book_with_links))

    assert_no_selector "[data-testid='buy-links-card-line']"
  end

  test "renders nothing when the card line is switched off" do
    Rails.configuration.x.buy_links.stubs(:card_line_enabled).returns(false)

    render_inline(BuyLinks::CardLineComponent.new(purchasable: book_with_links))

    assert_no_selector "[data-testid='buy-links-card-line']"
  end

  test "raises when buy_links is not preloaded" do
    error = assert_raises(ArgumentError) do
      render_inline(BuyLinks::CardLineComponent.new(purchasable: Books::Book.find(@book.id)))
    end
    assert_equal "buy_links not preloaded", error.message
  end
end
