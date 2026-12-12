# frozen_string_literal: true

require "test_helper"

module Books
  class AmazonRefreshDueQueryTest < ActiveSupport::TestCase
    setup do
      @config = ::Books::RankingConfiguration.default_primary
      @now = Time.current
      @ranked_first = books_books(:war_and_peace)
      @ranked_second = books_books(:crime_and_punishment)
      @unranked = books_books(:got)
      ::Books::Book.update_all(amazon_enriched_at: @now, created_at: @now - 30.days)
      ::Books::Book.where(id: [@ranked_first, @ranked_second, @unranked].map(&:id)).update_all(amazon_enriched_at: nil)
      RankedItem.where(item_type: "Books::Book").delete_all
    end

    def rank!(book, rank)
      RankedItem.create!(item: book, ranking_configuration: @config, rank: rank, score: 1)
    end

    def query(limit: 50)
      AmazonRefreshDueQuery.new(limit: limit, now: @now).call
    end

    test "a ranked due book comes before an unranked one with a lower id" do
      ranked = [@ranked_first, @ranked_second, @unranked].max_by(&:id)
      rank!(ranked, 1)
      ids = query
      assert_equal ranked.id, ids.first
      assert_equal 3, ids.size
    end

    test "a book created within the last day is not due" do
      rank!(@ranked_first, 1)
      @ranked_first.update_column(:created_at, @now - 1.hour)
      assert_not_includes query, @ranked_first.id
    end

    test "ranked books come back in rank order" do
      rank!(@ranked_first, 2)
      rank!(@ranked_second, 1)
      assert_equal [@ranked_second.id, @ranked_first.id], query.first(2)
    end

    test "unranked books appear only when ranked due books fall short of the limit" do
      rank!(@ranked_first, 1)
      rank!(@ranked_second, 2)
      assert_equal [@ranked_first.id, @ranked_second.id], query(limit: 2)
      assert_equal [@ranked_first.id, @ranked_second.id, @unranked.id], query(limit: 3)
    end

    test "a ranked book enriched 10 days ago is not due, one enriched 100 days ago is" do
      rank!(@ranked_first, 1)
      rank!(@ranked_second, 2)
      @ranked_first.update_column(:amazon_enriched_at, @now - 10.days)
      @ranked_second.update_column(:amazon_enriched_at, @now - 100.days)
      ids = query
      assert_not_includes ids, @ranked_first.id
      assert_includes ids, @ranked_second.id
    end

    test "the first pass cutoff makes an older enrichment due, and nil does not" do
      rank!(@ranked_first, 1)
      @ranked_first.update_column(:amazon_enriched_at, @now - 10.days)

      with_cutoff(nil) { assert_not_includes query, @ranked_first.id }
      with_cutoff(@now - 5.days) { assert_includes query, @ranked_first.id }
    end

    test "a null rank does not count as ranked" do
      rank!(@ranked_first, nil)
      rank!(@ranked_second, 1)
      ids = query
      assert_equal @ranked_second.id, ids.first
      assert_equal [@unranked.id, @ranked_first.id].sort, ids.drop(1)
    end

    test "unranked due books come back most-listed first, then by id" do
      ids = [@ranked_first, @ranked_second, @unranked].map(&:id)
      ::Books::Book.find(@ranked_second.id).update_column(:user_list_users_count, 5)
      ::Books::Book.find(@unranked.id).update_column(:user_list_users_count, 9)
      assert_equal [@unranked.id, @ranked_second.id, @ranked_first.id], query
      ::Books::Book.where(id: ids).update_all(user_list_users_count: 0)
      assert_equal ids.sort, query
    end

    test "ranked due books still come before more-listed unranked ones" do
      rank!(@ranked_first, 1)
      @unranked.update_column(:user_list_users_count, 100)
      assert_equal @ranked_first.id, query.first
    end

    private

    def with_cutoff(value)
      settings = Rails.configuration.x.buy_links
      original = settings.first_pass_cutoff
      settings.first_pass_cutoff = value
      yield
    ensure
      settings.first_pass_cutoff = original
    end
  end
end
