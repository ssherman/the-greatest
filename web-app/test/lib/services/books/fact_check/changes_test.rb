require "test_helper"

module Services
  module Books
    module FactCheck
      class ChangesTest < ActiveSupport::TestCase
        def row(book, facts)
          book.enrichments.create!(kind: "books.fact_check", mode: :agent, provider: "agent", outcome: :applied, recognized: true, facts: facts)
        end

        def entry(applied:, reason:, **extra)
          {"old" => 1971, "value" => 1967, "confidence" => "high", "sources" => ["https://example.org/a"], "applied" => applied, "reason" => reason}.merge(extra.stringify_keys)
        end

        setup do
          @book = ::Books::Book.create!(title: "Changes Book", first_published_year: 1967)
          @written = row(@book, {"first_published_year" => entry(applied: true, reason: "corrected"),
                                 "title" => entry(applied: false, reason: "held"),
                                 "context" => {"value" => "x", "applied" => false, "reason" => "input"}})
          @held = row(@book, {"subtitle" => entry(applied: false, reason: "held")})
          @none = row(@book, {"title" => entry(applied: false, reason: "confirmed")})
        end

        test "scope written holds rows with an applied field, newest first" do
          assert_includes Changes.scope, @written
          assert_not_includes Changes.scope, @held
          assert_not_includes Changes.scope, @none
          other = row(@book, {"first_published_year" => entry(applied: true, reason: "filled")})
          other.update_columns(created_at: 1.day.from_now)
          assert_equal other, Changes.scope.first
        end

        test "written lines are one per applied field and revertable" do
          lines = Changes.lines(@written)
          assert_equal ["first_published_year"], lines.map(&:field)
          assert_equal [1971, 1967], [lines.first.old, lines.first.new]
          assert lines.first.revertable?
        end

        test "lines skip held and other unapplied fields" do
          assert_equal ["first_published_year"], Changes.lines(@written).map(&:field)
          assert_empty Changes.lines(@held)
        end

        test "a reverted line is not revertable" do
          reverted = row(@book, {"first_published_year" => entry(applied: true, reason: "corrected", reverted_at: Time.current.iso8601, reverted_by_id: 1)})
          assert_not Changes.lines(reverted).first.revertable?
        end
      end
    end
  end
end
