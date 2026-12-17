# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class StatusTest < ActiveSupport::TestCase
        def pair(type, status, a)
          DuplicateCandidate.create!(item_type: type, item_a_id: a, item_b_id: a + 1, source: :author_check, status: status)
        end

        test "reports authors checked and due" do
          DueAuthors.stubs(:count).returns(12)
          author = ::Books::Author.create!(name: "Jane Quill")
          ::Books::AuthorDuplicateCheck.create!(author: author, checked_at: Time.current)

          out = Status.call
          assert_match(/checked: 1\b/, out)
          assert_match(/due: 12\b/, out)
        end

        test "counts this source's pairs by state for books and authors apart, and the dismissed share" do
          DueAuthors.stubs(:count).returns(0)
          pair("Books::Book", :pending, 10)
          pair("Books::Book", :merged, 20)
          pair("Books::Book", :not_duplicate, 30)
          pair("Books::Book", :not_duplicate, 40)
          pair("Books::Author", :merged, 50)
          DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: 60, item_b_id: 61, source: :ai, status: :pending)

          lines = Status.call.lines.map(&:strip)
          assert_includes lines, "books: 1 waiting, 1 merged, 2 dismissed (67% of resolved dismissed)"
          assert_includes lines, "authors: 0 waiting, 1 merged, 0 dismissed (0% of resolved dismissed)"
        end

        test "no division by zero when nothing is resolved" do
          DueAuthors.stubs(:count).returns(0)
          assert_match(/books: 0 waiting, 0 merged, 0 dismissed \(none resolved yet\)/, Status.call)
        end
      end
    end
  end
end
