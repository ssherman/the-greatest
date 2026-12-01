# frozen_string_literal: true

require "test_helper"

module Services
  module RankingConfigurations
    class RemoveListsTest < ActiveSupport::TestCase
      setup do
        @config = ranking_configurations(:books_user)
        @one = ::Books::List.create!(name: "One", source: "T", status: :active)
        @two = ::Books::List.create!(name: "Two", source: "T", status: :active)
        @other = ::Books::List.create!(name: "Other", source: "T", status: :active)
        [@one, @two].each { |list| ::RankedList.create!(list: list, ranking_configuration: @config) }
        @config.update_columns(needs_refresh: false)
      end

      test "removes the given lists, returns the count and marks the config stale" do
        result = RemoveLists.call(config: @config, list_ids: [@one.id, @two.id])

        assert result.success?
        assert_equal 2, result.data[:removed]
        assert_empty @config.ranked_lists.reload
        assert @config.reload.needs_refresh?
      end

      test "ignores ids not on the config and leaves needs_refresh alone" do
        result = RemoveLists.call(config: @config, list_ids: [@other.id, 0])

        assert result.success?
        assert_equal 0, result.data[:removed]
        assert_equal 2, @config.ranked_lists.count
        refute @config.reload.needs_refresh?
      end

      test "does not touch another configuration's lists" do
        other_config = ranking_configurations(:books_global)
        ::RankedList.create!(list: @one, ranking_configuration: other_config)

        RemoveLists.call(config: @config, list_ids: [@one.id])

        assert other_config.ranked_lists.exists?(list_id: @one.id)
      end
    end
  end
end
