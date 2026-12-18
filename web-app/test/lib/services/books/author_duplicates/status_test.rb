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
          assert_includes lines, "book pairs: 1 waiting, 1 merged, 2 dismissed (67% of resolved dismissed)"
          assert_includes lines, "author pairs: 0 waiting, 1 merged, 0 dismissed (0% of resolved dismissed)"
        end

        test "pairs a rule raised get their own line and are not counted with the AI's" do
          DueAuthors.stubs(:count).returns(0)
          pair("Books::Book", :not_duplicate, 10)
          rule = pair("Books::Book", :pending, 20)
          rule.update!(evidence: {"decided_by" => "rule"})
          merged = pair("Books::Book", :merged, 30)
          merged.update!(evidence: {"decided_by" => "rule"})
          pair("Books::Book", :not_duplicate, 40).update!(evidence: {"decided_by" => "rule"})

          lines = Status.call.lines.map(&:strip)
          assert_includes lines, "book pairs: 0 waiting, 0 merged, 1 dismissed (100% of resolved dismissed)"
          assert_includes lines, "book pairs from Goodreads data: 1 waiting, 1 merged, 1 dismissed"
        end

        test "counts the imports the author list matched to a book we hold, in the last 7 days and in all" do
          DueAuthors.stubs(:count).returns(0)
          prefix = ::DataImporters::Books::Book::Finder::AUTHOR_LIST_REASON
          make = lambda do |reason, age, outcome: :matched|
            ::MatchDecision.create!(finder: ::DataImporters::Books::Book::Finder.name, record: books_books(:war_and_peace),
              outcome: outcome, confidence: :high, decided_by: :ai, reason: reason, created_at: age)
          end
          make.call("#{prefix} a", 1.day.ago)
          make.call("#{prefix} b", 30.days.ago)
          make.call("Same title and author.", 1.day.ago)
          make.call("#{prefix} c", 1.day.ago, outcome: :unmatched)

          assert_includes Status.call.lines.map(&:strip), "imports matched to a book we hold: 1 in the last 7 days, 2 in all"
        end

        test "says how many checks failed in the last hour, and when the brake is on" do
          DueAuthors.stubs(:count).returns(0)
          FailureBrake.stubs(:recent_failures).returns(3)
          FailureBrake.stubs(:on?).returns(false)
          assert_includes Status.call.lines.map(&:strip), "checks failing in the last hour: 3"

          FailureBrake.stubs(:recent_failures).returns(25)
          FailureBrake.stubs(:on?).returns(true)
          assert_includes Status.call.lines.map(&:strip), "checks failing in the last hour: 25 (paused: 20 or more)"
        end

        test "no division by zero when nothing is resolved" do
          DueAuthors.stubs(:count).returns(0)
          assert_match(/book pairs: 0 waiting, 0 merged, 0 dismissed \(none resolved yet\)/, Status.call)
        end
      end
    end
  end
end
