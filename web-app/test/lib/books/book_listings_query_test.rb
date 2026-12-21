require "test_helper"

module Books
  class BookListingsQueryTest < ActiveSupport::TestCase
    setup do
      @config = ranking_configurations(:books_global)
      @book = books_books(:war_and_peace)
    end

    def list_with(name, weight: :none, status: :active, book: @book)
      list = ::Books::List.create!(name: name, status: status)
      ListItem.create!(list: list, listable: book, position: 1)
      RankedList.create!(list: list, ranking_configuration: @config, weight: weight) unless weight == :none
      list
    end

    def rows(fed_only:, configuration: @config)
      ::Books::BookListingsQuery.call(book: @book, ranking_configuration: configuration, fed_only: fed_only).to_a
    end

    test "fed_only orders weight desc, nulls last, then name, then id" do
      b = list_with("B", weight: 50)
      a = list_with("A", weight: 50)
      top = list_with("Z", weight: 80)
      blank = list_with("Y", weight: nil)
      same1 = list_with("Same", weight: 10)
      same2 = list_with("Same", weight: 10)

      assert_equal [top, a, b, same1, same2, blank].map(&:id), rows(fed_only: true).map(&:list_id)
    end

    test "fed_only excludes lists the configuration does not feed, and inactive lists" do
      fed = list_with("Fed", weight: 5)
      list_with("Unfed")
      list_with("Approved", weight: 9, status: :approved)

      assert_equal [fed.id], rows(fed_only: true).map(&:list_id)
    end

    test "not fed_only keeps unfed active lists with a nil weight, last" do
      fed = list_with("Fed", weight: 5)
      unfed = list_with("Unfed")

      result = rows(fed_only: false)
      assert_equal [fed.id, unfed.id], result.map(&:list_id)
      assert_equal [5, nil], result.map(&:weight)
    end

    test "a nil configuration gives every active list with nil weight in name order" do
      list_with("B", weight: 5)
      list_with("A")
      list_with("Approved", status: :approved)

      result = rows(fed_only: false, configuration: nil)
      assert_equal %w[A B], result.map { |r| r.list.name }
      assert_equal [nil, nil], result.map(&:weight)
    end

    test "a nil configuration with fed_only is empty" do
      list_with("A", weight: 5)

      assert_empty rows(fed_only: true, configuration: nil)
    end

    test "each row exposes weight and the preloaded list" do
      list_with("A", weight: 5)

      row = rows(fed_only: true).first
      assert_equal 5, row.weight
      assert row.association(:list).loaded?
    end

    test "item_counts counts catalog book items per list" do
      list = list_with("A", weight: 5)
      provisional = ::Books::Book.create!(title: "Draft", provisional: true)
      ListItem.create!(list: list, listable: provisional, position: 2)

      assert_equal({list.id => 1}, ::Books::BookListingsQuery.item_counts([list.id]))
      assert_equal({}, ::Books::BookListingsQuery.item_counts([]))
    end

    test "catalog_book_items excludes non-book listable types and provisional books" do
      list = list_with("A", weight: 5)
      other = list_with("B", weight: 5, book: books_books(:crime_and_punishment))
      other.list_items.first.update_column(:listable_type, "Music::Album")
      provisional = ::Books::Book.create!(title: "Draft", provisional: true)
      ListItem.create!(list: list, listable: provisional, position: 2)

      kept = ::Books::BookListingsQuery.catalog_book_items(ListItem.where(list_id: [list.id, other.id]))
      assert_equal [list.id], kept.map(&:list_id)
      assert_equal [@book.id], kept.map(&:listable_id)
    end

    test "year_listings carries year and weight from public year rankings only" do
      year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(year)
      list = ::Books::List.create!(name: "Year list", status: :active)
      ListItem.create!(list: list, listable: @book, position: 3)
      RankedList.create!(list: list, ranking_configuration: year, weight: 33)
      list_with("Main list", weight: 70)

      rows = ::Books::BookListingsQuery.year_listings(book: @book)

      assert_equal [list.id], rows.map(&:list_id)
      assert_equal [2025, 33], [rows.first.year, rows.first.weight]
    end

    test "year_listings excludes lists on a year ranking that is not public" do
      year = ranking_configurations(:books_year_2025)
      RankedItem.where(ranking_configuration_id: year.id).delete_all
      list = ::Books::List.create!(name: "Hidden year list", status: :active)
      ListItem.create!(list: list, listable: @book, position: 1)
      RankedList.create!(list: list, ranking_configuration: year, weight: 33)

      assert_empty ::Books::BookListingsQuery.year_listings(book: @book)
    end
  end
end
