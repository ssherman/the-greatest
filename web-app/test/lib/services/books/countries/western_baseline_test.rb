require "test_helper"

module Services
  module Books
    module Countries
      class WesternBaselineTest < ActiveSupport::TestCase
        setup do
          @list = ::Books::List.create!(name: "Baseline List", status: :approved)
          ListItem.create!(list: @list, listable: books_books(:of_mice_and_men), position: 1)
        end

        def row_for(list) = WesternBaseline.call.data[:rows].find { it[:list_id] == list.id }

        test "reports each list's western percentage" do
          row = row_for(@list)

          assert_equal "Baseline List", row[:name]
          assert_kind_of Float, row[:percentage_western]
        end

        test "skips location specific lists" do
          @list.update!(location_specific: true)

          assert_nil row_for(@list)
        end

        test "includes lists where location_specific is nil" do
          @list.update_column(:location_specific, nil)

          assert row_for(@list)
        end

        test "skips a list with no books" do
          empty = ::Books::List.create!(name: "Empty Baseline", status: :approved)

          assert_nil row_for(empty)
        end
      end
    end
  end
end
