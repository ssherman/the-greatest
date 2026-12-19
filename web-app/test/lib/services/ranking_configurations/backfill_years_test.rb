# frozen_string_literal: true

require "test_helper"

module Services
  module RankingConfigurations
    class BackfillYearsTest < ActiveSupport::TestCase
      def backfill
        BackfillYears.call(config_class: ::Books::RankingConfiguration)
      end

      def build(name, **attrs)
        ::Books::RankingConfiguration.create!({name: name, global: true, primary: false, year: nil}.merge(attrs))
      end

      test "sets the year from the name and skips a name without one" do
        named = build("The Best Books of 1990")
        weird = build("Weird name")

        result = backfill

        assert_equal 1990, named.reload.year
        assert_nil weird.reload.year
        assert_includes result.data[:set].map { |r| r[:id] }, named.id
        assert_includes result.data[:skipped].map { |r| r[:id] }, weird.id
      end

      test "skips an archived ranking" do
        archived = build("The Best Books of 1991", archived: true)

        result = backfill

        assert_nil archived.reload.year
        assert_not_includes result.data[:set].map { |r| r[:id] }, archived.id
      end

      test "skips a ranking whose year is already taken, without raising" do
        dupe = build("The Best Books of 2025 (copy)")

        result = backfill

        assert_nil dupe.reload.year
        assert_includes result.data[:skipped].map { |r| r[:id] }, dupe.id
      end

      test "leaves the primary ranking alone" do
        main = ranking_configurations(:books_global)
        main.update_columns(name: "The Best Books of 1999", year: nil)

        backfill

        assert_nil main.reload.year
      end
    end
  end
end
