# frozen_string_literal: true

require "test_helper"

module Services
  module Lists
    class YearListCandidatesTest < ActiveSupport::TestCase
      setup do
        @main = ranking_configurations(:books_global)
      end

      def candidate_names
        YearListCandidates.call.map { |c| c[:name] }
      end

      test "includes a list on no ranking and a list on the main ranking" do
        loose = ::Books::List.create!(name: "100 Notable Books of 2022", status: :active)
        on_main = ::Books::List.create!(name: "Best of 2019", status: :active)
        RankedList.create!(list: on_main, ranking_configuration: @main, weight: 1)

        rows = YearListCandidates.call.index_by { |c| c[:id] }

        assert_equal 2022, rows[loose.id][:name_year]
        assert_equal [], rows[loose.id][:ranking_ids]
        assert_equal [@main.id], rows[on_main.id][:ranking_ids]
        assert_equal 2019, rows[on_main.id][:name_year]
      end

      test "excludes multi-year names, generated, rejected and already-tagged lists" do
        ::Books::List.create!(name: "Booker 2001–2025", status: :active)
        ::Books::List.create!(name: "Generated 2020", status: :active, auto_generated_kind: :year_top, auto_generated_year: 2020)
        ::Books::List.create!(name: "Rejected 2018", status: :rejected)
        ::Books::List.create!(name: "Tagged 2025", status: :active, covered_year: 2025)
        ::Books::List.create!(name: "Ancient 1850", status: :active)

        assert_empty candidate_names.grep(/Booker|Generated|Rejected|Tagged|Ancient/)
      end

      test "excludes a decade list" do
        ::Books::List.create!(name: "The Best Books of the 2000s", status: :active, num_years_covered: 10)
        ::Books::List.create!(name: "Best Books of the 1990s", status: :active)

        assert_empty candidate_names.grep(/2000s|1990s/)
      end

      test "excludes a list that is only on a year ranking" do
        year = ranking_configurations(:books_year_2025)
        list = ::Books::List.create!(name: "Best of 2025", status: :active)
        RankedList.create!(list: list, ranking_configuration: year, weight: 1)

        assert_not_includes candidate_names, "Best of 2025"
      end
    end
  end
end
