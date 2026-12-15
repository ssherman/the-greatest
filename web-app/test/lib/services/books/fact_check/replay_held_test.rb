require "test_helper"

module Services
  module Books
    module FactCheck
      class ReplayHeldTest < ActiveSupport::TestCase
        def held_row(book, facts, outcome: :nothing_to_apply)
          book.enrichments.create!(kind: "books.fact_check", mode: :agent, provider: "agent", outcome: outcome, recognized: true, facts: facts)
        end

        def entry(old:, value:, reason: "held", confidence: "medium", sources: ["https://example.org/a"], **extra)
          {"old" => old, "value" => value, "verdict" => "corrected", "confidence" => confidence, "sources" => sources,
           "applied" => false, "reason" => reason}.merge(extra.stringify_keys)
        end

        test "a dry run writes nothing and reports would_write" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          result = ReplayHeld.call

          assert result.success?
          assert_equal 1922, book.reload.first_published_year
          assert_equal ["would_write"], result.data[:lines].map(&:outcome)
          assert_equal "held", row.reload.facts["first_published_year"]["reason"]
        end

        test "apply writes a held medium year and marks the entry written and replayed" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          result = ReplayHeld.call(apply: true)

          assert_equal 1924, book.reload.first_published_year
          e = row.reload.facts["first_published_year"]
          assert_equal [true, "corrected", 1924], e.values_at("applied", "reason", "value")
          assert e["replayed_at"].present?
          assert_equal "applied", row.outcome
          assert_equal [1, 0], result.data.values_at(:written, :skipped)
        end

        test "apply writes a different_title correction" do
          book = ::Books::Book.create!(title: "Madame Tellier's Establisment")
          held_row(book, {"title" => entry(old: "Madame Tellier's Establisment", value: "Madame Tellier's Establishment",
            reason: "different_title", confidence: "high")})
          ReplayHeld.call(apply: true)

          assert_equal "Madame Tellier's Establishment", book.reload.title
        end

        test "a field edited since the check is skipped as changed_since" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1930)
          row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          result = ReplayHeld.call(apply: true)

          assert_equal 1930, book.reload.first_published_year
          assert_equal [["skipped", "changed_since"]], result.data[:lines].map { [it.outcome, it.reason] }
          assert_equal "held", row.reload.facts["first_published_year"]["reason"]
        end

        test "a protected field is skipped" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          book.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})

          assert_equal ["protected"], ReplayHeld.call(apply: true).data[:lines].map(&:reason)
          assert_equal 1922, book.reload.first_published_year
        end

        test "a low held entry stays unwritten" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1924, confidence: "low")})

          assert_equal [["skipped", "low_confidence"]], ReplayHeld.call(apply: true).data[:lines].map { [it.outcome, it.reason] }
          assert_equal 1922, book.reload.first_published_year
        end

        test "a second run finds nothing to do" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          ReplayHeld.call(apply: true)

          assert_empty ReplayHeld.call(apply: true).data[:lines]
        end

        test "two stuck fields on one row: the changed one is skipped, the other written" do
          book = ::Books::Book.create!(title: "Krakatit", subtitle: "edited since", first_published_year: 1922)
          row = held_row(book, {"first_published_year" => entry(old: 1922, value: 1924),
                                "subtitle" => entry(old: "a novel", value: "A Novel")})
          ReplayHeld.call(apply: true)

          assert_equal [1924, "edited since"], [book.reload.first_published_year, book.subtitle]
          assert_equal [true, false], row.reload.facts.values_at("first_published_year", "subtitle").map { it["applied"] }
        end

        test "a deleted book is reported as book_gone and the run continues" do
          gone = ::Books::Book.create!(title: "Gone", first_published_year: 1922)
          held_row(gone, {"first_published_year" => entry(old: 1922, value: 1924)})
          kept = ::Books::Book.create!(title: "Kept", first_published_year: 1922)
          held_row(kept, {"first_published_year" => entry(old: 1922, value: 1924)})
          gone.delete # skips dependent: :destroy; enrichable has no FK, so the ledger row stays

          result = ReplayHeld.call(apply: true)
          assert_includes result.data[:lines].map(&:reason), "book_gone"
          assert_equal 1924, kept.reload.first_published_year
        end

        test "an invalid book save is skipped as invalid and the run continues" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          ::Books::Book.any_instance.stubs(:update!).raises(ActiveRecord::RecordInvalid.new(::Books::Book.new))

          result = ReplayHeld.call(apply: true)
          assert_equal [["skipped", "invalid"]], result.data[:lines].map { [it.outcome, it.reason] }
          assert_equal 1922, book.reload.first_published_year
        end

        test "a held entry on an older row is superseded by the book's newer check" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1922, reason: "confirmed", confidence: "high")})

          result = ReplayHeld.call(apply: true)
          assert_equal [["skipped", "superseded"]], result.data[:lines].map { [it.outcome, it.reason] }
          assert_equal 1922, book.reload.first_published_year
        end

        test "a failed newer row does not supersede the held one" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          held_row(book, {"first_published_year" => entry(old: 1922, value: 1924)})
          held_row(book, {}, outcome: :failed)

          ReplayHeld.call(apply: true)
          assert_equal 1924, book.reload.first_published_year
        end

        test "a replayed line can be reverted, language included" do
          french = languages(:french)
          russian = languages(:russian)
          book = ::Books::Book.create!(title: "Krakatit", original_language: russian)
          row = held_row(book, {"original_language" => entry(old: "Russian", value: "French", old_id: russian.id, value_id: french.id)})
          ReplayHeld.call(apply: true)
          assert_equal french.id, book.reload.original_language_id

          result = Revert.call(enrichment: row.reload, field: "original_language", user: users(:admin_user))
          assert result.success?
          assert_equal russian.id, book.reload.original_language_id
        end
      end
    end
  end
end
