require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class BookLineTest < ActiveSupport::TestCase
        def entry(**attrs)
          BookList::Entry.new(id: 1, title: "Orlando", subtitle: nil, alternate_titles: [], year: nil, collection: false, ranked: false).with(**attrs)
        end

        test "a bare book is its title" do
          assert_equal "Orlando", BookLine.call(entry)
        end

        test "title and subtitle are joined" do
          assert_equal "To the Lighthouse: A Novel", BookLine.call(entry(title: "To the Lighthouse", subtitle: "A Novel"))
        end

        test "alternate titles are listed, at most ten" do
          line = BookLine.call(entry(alternate_titles: (1..12).map { |n| "alt#{n}" }))

          assert_includes line, "also: alt1; alt2"
          assert_includes line, "alt10"
          refute_includes line, "alt11"
        end

        test "year, collection and ranked appear only when set" do
          assert_equal "Orlando | 1928 | collection | ranked", BookLine.call(entry(year: 1928, collection: true, ranked: true))
          assert_equal "Orlando | 1928", BookLine.call(entry(year: 1928))
        end
      end
    end
  end
end
