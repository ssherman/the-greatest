# frozen_string_literal: true

require "test_helper"

module Books
  class BookshopCheckDueQueryTest < ActiveSupport::TestCase
    setup do
      @config = ::Books::RankingConfiguration.default_primary
      @now = Time.current
      @ranked = books_books(:war_and_peace)
      @unranked = books_books(:crime_and_punishment)
      @pinned = books_books(:got)
      @hidden = books_books(:clash)
      RankedItem.where(item_type: "Books::Book").delete_all
      BuyLink.where(store: :bookshop_org).delete_all
    end

    def link(book, **attrs)
      BuyLink.create!({purchasable: book, store: :bookshop_org}.merge(attrs))
    end

    def query(limit: 50)
      BookshopCheckDueQuery.new(limit: limit, now: @now).call
    end

    test "ranked books come first, then the rest by row id" do
      link(@unranked)
      link(@ranked)
      RankedItem.create!(item: @ranked, ranking_configuration: @config, rank: 1, score: 1)
      assert_equal [@ranked.id, @unranked.id], query
    end

    test "pinned and hidden rows are skipped" do
      link(@pinned, pinned_code: "9780140447934")
      link(@hidden, hidden: true)
      link(@unranked)
      assert_equal [@unranked.id], query
    end

    test "recently checked rows are not due, old or never checked ones are" do
      link(@ranked, checked_at: @now - 10.days)
      link(@unranked, checked_at: @now - 100.days)
      assert_equal [@unranked.id], query
    end

    test "amazon rows are ignored and the limit applies" do
      link(@ranked, store: :amazon)
      link(@unranked)
      link(@pinned)
      assert_equal 1, query(limit: 1).size
      assert_not_includes query, @ranked.id
    end
  end
end
