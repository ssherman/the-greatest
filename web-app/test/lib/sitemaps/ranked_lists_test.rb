require "test_helper"

module Sitemaps
  class RankedListsTest < ActiveSupport::TestCase
    setup do
      @rc = ranking_configurations(:books_global)
      @list = lists(:books_list)
      @list.update!(status: :active)
      RankedList.find_or_create_by!(list: @list, ranking_configuration: @rc) { |rl| rl.weight = 10 }
    end

    def source
      Sitemaps::RankedLists.new(key: "lists", list_class: ::Books::List,
        ranking_configuration_class: ::Books::RankingConfiguration, path_prefix: "/lists/")
    end

    def paths = source.entries(offset: 0, limit: 1000).map(&:path)

    test "key is the one given" do
      assert_equal "lists", source.key
    end

    test "includes an active ranked list with updated_at as lastmod" do
      entry = source.entries(offset: 0, limit: 1000).find { |e| e.path == "/lists/#{@list.id}" }
      assert entry
      assert_equal @list.updated_at, entry.lastmod
    end

    test "excludes the list once it is no longer active" do
      @list.update!(status: :approved)
      assert_not_includes paths, "/lists/#{@list.id}"
    end

    test "excludes an active list with no ranked_lists row" do
      unranked = ::Books::List.create!(name: "Unranked", status: :active)
      assert_not_includes paths, "/lists/#{unranked.id}"
    end

    test "excludes a list ranked only in another configuration" do
      RankedList.where(list: @list).delete_all
      RankedList.create!(list: @list, ranking_configuration: ranking_configurations(:books_user), weight: 1)
      assert_not_includes paths, "/lists/#{@list.id}"
    end

    test "count matches entries and lastmod is the max updated_at" do
      all = source.entries(offset: 0, limit: 1000)
      assert_equal all.size, source.count
      assert_equal all.map(&:lastmod).max, source.lastmod
    end

    test "is empty when there is no primary configuration" do
      ::Books::RankingConfiguration.stubs(:default_primary).returns(nil)
      assert_equal 0, source.count
      assert_equal [], source.entries(offset: 0, limit: 10)
    end

    test "include_public_years adds lists on public year rankings" do
      year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(year)
      year_list = ::Books::List.create!(name: "Best of 2025", status: :active)
      RankedList.create!(list: year_list, ranking_configuration: year, weight: 10)
      with_years = Sitemaps::RankedLists.new(key: "lists", list_class: ::Books::List,
        ranking_configuration_class: ::Books::RankingConfiguration, path_prefix: "/lists/",
        include_public_years: true)

      assert_includes with_years.entries(offset: 0, limit: 1000).map(&:path), "/lists/#{year_list.id}"
      assert_includes with_years.entries(offset: 0, limit: 1000).map(&:path), "/lists/#{@list.id}"
      assert_not_includes paths, "/lists/#{year_list.id}"
    end

    test "the books registry lists year lists, and the games registry source is the plain one" do
      year = ranking_configurations(:books_year_2025)
      make_year_ranking_public(year)
      year_list = ::Books::List.create!(name: "Best of 2025", status: :active)
      RankedList.create!(list: year_list, ranking_configuration: year, weight: 10)

      ::Books::PublicIndexing.stubs(:enabled?).returns(true)
      books_paths = Sitemaps::Registry.find(:books, "lists").entries(offset: 0, limit: 1000).map(&:path)
      assert_includes books_paths, "/lists/#{year_list.id}"

      games_source = Sitemaps::Registry.find(:games, "lists")
      assert_instance_of Sitemaps::RankedLists, games_source
      assert_equal ::Games::List.where(id: ::Games::RankingConfiguration.default_primary.ranked_lists.select(:list_id), status: :active).count,
        games_source.count
    end
  end
end
