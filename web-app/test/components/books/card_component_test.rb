# frozen_string_literal: true

require "test_helper"

module Books
  class CardComponentTest < ViewComponent::TestCase
    setup do
      @book = Books::Book.includes(:buy_links).find(books_books(:war_and_peace).id)
    end

    test "renders the rank with a screen-reader label" do
      render_inline(Books::CardComponent.new(book: @book, rank: 42, index: 0))

      assert_selector ".badge", text: "#42"
      assert_selector ".sr-only", text: "Rank"
    end

    test "links once to the book detail page" do
      render_inline(Books::CardComponent.new(book: @book, rank: 42, index: 0))

      assert_selector "a[href='/book/war-and-peace']", count: 1
    end

    test "renders the publication year" do
      render_inline(Books::CardComponent.new(book: @book, rank: 42, index: 0))

      assert_text "1869"
    end

    test "carries listable data attributes for the increment 3 user-list widget" do
      render_inline(Books::CardComponent.new(book: @book, rank: 42, index: 0))

      assert_selector "[data-listable-type='Books::Book'][data-listable-id='#{@book.id}']"
    end

    test "renders an aria-hidden placeholder when the book has no cover" do
      render_inline(Books::CardComponent.new(book: @book, rank: 42, index: 0))

      assert_selector "[aria-hidden='true']"
      refute_text "No Image"
    end

    test "eagerly loads the first six covers and lazy-loads the rest" do
      assert_equal "eager", Books::CardComponent.new(book: @book, rank: 42, index: 5).send(:loading_strategy)
      assert_equal "lazy", Books::CardComponent.new(book: @book, rank: 42, index: 6).send(:loading_strategy)
    end

    test "a caller that omits index gets lazy loading, not eager" do
      component = Books::CardComponent.new(book: @book)

      assert_equal "lazy", component.send(:loading_strategy)
      assert_equal "auto", component.send(:fetch_priority)
    end

    test "omits the rank badge when the book has no rank" do
      render_inline(Books::CardComponent.new(book: @book, rank: nil, index: 0))

      assert_no_selector ".badge"
      assert_selector "a[href='/book/war-and-peace']", count: 1
    end

    test "renders without a rank or index" do
      render_inline(Books::CardComponent.new(book: @book))

      assert_selector "a[href='/book/war-and-peace']", count: 1
      assert_no_selector ".badge"
    end

    test "renders the add-to-list widget above the stretched link overlay" do
      render_inline(Books::CardComponent.new(book: @book, rank: 1, index: 0))

      assert_selector ".relative.z-10 [data-controller='user-list-widget']"
      assert_selector "[data-user-list-widget-listable-type-value='Books::Book']"
      assert_selector "[data-user-list-widget-listable-id-value='#{@book.id}']"
    end

    test "renders the buy line when the book has a displayable link, above the actions" do
      BuyLink.create!(purchasable: @book, store: :amazon, code: "0140447938", status: :available)
      book = Books::Book.includes(:buy_links).find(@book.id)

      render_inline(Books::CardComponent.new(book: book, rank: 42, index: 0))

      assert_selector "[data-testid='buy-links-card-line'] a[href*='amazon.com/dp/0140447938']"
      assert_selector "[data-testid='buy-links-card-line'] + .card-actions"
    end

    test "renders no buy line when the book has no displayable link" do
      render_inline(Books::CardComponent.new(book: @book, rank: 42, index: 0))

      assert_no_selector "[data-testid='buy-links-card-line']"
    end
  end
end
