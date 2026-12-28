# frozen_string_literal: true

require "test_helper"

module ItemRankings
  module Books
    class CalculatorTest < ActiveSupport::TestCase
      setup do
        @config = ranking_configurations(:books_global)
        @list = lists(:books_list)
        # books_list is the only list ranked by books_global. Its fixture item points
        # at a book that does not exist (see list_items.yml); replace it with two real
        # ones, and make the list active so prepare_lists reads it.
        @list.update!(status: :active)
        ListItem.where(list: @list).delete_all
        @catalog_book = books_books(:war_and_peace)
        @provisional_book = books_books(:got)
        ListItem.create!(list: @list, listable: @catalog_book, position: 1)
        ListItem.create!(list: @list, listable: @provisional_book, position: 2)
        @provisional_book.update!(provisional: true)
        RankedItem.where(ranking_configuration: @config).delete_all
      end

      test "ranks catalog books and leaves provisional books out" do
        result = ItemRankings::Books::Calculator.new(@config).call

        assert result.success?, "expected success, got #{result.errors}"
        ranked_ids = RankedItem.where(ranking_configuration: @config).pluck(:item_id)
        assert_includes ranked_ids, @catalog_book.id
        refute_includes ranked_ids, @provisional_book.id
      end

      test "a book ranked before it became provisional loses its ranked item" do
        RankedItem.create!(item: @provisional_book, ranking_configuration: @config, rank: 1, score: 100)

        ItemRankings::Books::Calculator.new(@config).call

        refute RankedItem.exists?(item: @provisional_book, ranking_configuration: @config)
      end

      test "a year ranking with no lists ranks nothing and succeeds" do
        year = Services::RankingConfigurations::CreateYear.call(
          config_class: ::Books::RankingConfiguration, year: 1999
        ).data[:ranking_configuration]

        result = ItemRankings::Books::Calculator.new(year).call

        assert result.success?, "expected success, got #{result.errors}"
        assert_equal 0, RankedItem.where(ranking_configuration: year).count
      end

      # 2026-12-27: about 100 short lists pulled the median from 25 to 22, which raised
      # the position bonus on every existing list and changed the #1 book.
      test "with a fixed length, adding short lists leaves an existing book's score alone" do
        @config.update!(typical_list_length: 35)
        before = score_for(@catalog_book)

        add_short_lists

        assert_equal before, score_for(@catalog_book)
      end

      test "with no fixed length, the median of all lists still sets the bonus" do
        ::List.stubs(:median_list_count).returns(35)
        from_median = score_for(@catalog_book)
        ::List.stubs(:median_list_count).returns(10)
        assert_operator score_for(@catalog_book), :>, from_median

        @config.update!(typical_list_length: 35)
        assert_equal from_median, score_for(@catalog_book)
      end

      private

      # The list's weight is raised so the position bonus is far from the 1-point floor.
      def score_for(book)
        RankedList.where(ranking_configuration: @config, list: @list).update_all(weight: 40)
        result = ItemRankings::Books::Calculator.new(@config).call
        assert result.success?, "expected success, got #{result.errors}"
        RankedItem.find_by!(ranking_configuration: @config, item: book).score
      end

      # Active but on no ranking, like a year list: they move the site-wide median only.
      def add_short_lists
        median = -> { ::List.median_list_count(type: "Books::List") }
        before = median.call
        books = [books_books(:war_and_peace), books_books(:got), books_books(:clash)]
        30.times do |n|
          list = ::Books::List.create!(name: "Short #{n}", status: :active, year_published: 2020)
          books.each_with_index { |book, i| ListItem.create!(list: list, listable: book, position: i + 1) }
        end
        assert_not_equal before, median.call
      end
    end
  end
end
