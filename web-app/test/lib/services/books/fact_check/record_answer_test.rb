require "test_helper"

module Services
  module Books
    module FactCheck
      class RecordAnswerTest < ActiveSupport::TestCase
        SOURCE = ["https://example.org/a"]

        # Every field confirmed at the stored value; a test overrides one.
        def record(book, recognized: true, citations: SOURCE, extra_facts: {}, **overrides)
          fields = {
            first_published_year: check("confirmed", book.first_published_year),
            original_language: check("confirmed", book.original_language&.name),
            title: check("confirmed", book.title),
            subtitle: check("confirmed", book.subtitle)
          }.merge(overrides)
          RecordAnswer.call(book: book, answer: {recognized: recognized, fields: fields, note: nil},
            citations: citations, extra_facts: extra_facts)
        end

        def check(verdict, value, confidence: "high", sources: SOURCE)
          {verdict: verdict, value: value, confidence: confidence, sources: sources}
        end

        def corrected(value, **opts) = check("corrected", value, **opts)

        test "a high correction of a stored year with a source overwrites it and keeps the old value" do
          book = ::Books::Book.create!(title: "Surprised by Sin", first_published_year: 1971)
          row = record(book, first_published_year: corrected(1967))

          assert_equal [1967, "applied"], [book.reload.first_published_year, row.outcome]
          assert_equal({"old" => 1971, "value" => 1967, "verdict" => "corrected", "confidence" => "high",
                        "sources" => SOURCE, "applied" => true, "reason" => "corrected"}, row.facts["first_published_year"])
        end

        test "a medium correction is written and a low one is not" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, first_published_year: corrected(1924, confidence: "medium"))
          assert_equal 1924, book.reload.first_published_year
          assert_equal [true, "corrected"], row.facts["first_published_year"].values_at("applied", "reason")
          assert_equal "applied", row.outcome

          other = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(other, first_published_year: corrected(1924, confidence: "low"))
          assert_equal 1922, other.reload.first_published_year
          assert_equal [false, "low_confidence"], row.facts["first_published_year"].values_at("applied", "reason")
          assert_equal "nothing_to_apply", row.outcome
        end

        test "a high correction with no sources is no_source" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, first_published_year: corrected(1924, sources: []))

          assert_equal 1922, book.reload.first_published_year
          assert_equal "no_source", row.facts["first_published_year"]["reason"]
        end

        test "no new row records the reason held" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, first_published_year: corrected(1924, confidence: "low"), title: corrected("Other Words", sources: []))
          assert_not_includes row.facts.values.filter_map { it["reason"] if it.is_a?(Hash) }, "held"
        end

        test "a blank year is filled at medium" do
          book = ::Books::Book.create!(title: "From the Antipodes")
          row = record(book, first_published_year: corrected(1950, confidence: "medium", sources: []))

          assert_equal 1950, book.reload.first_published_year
          assert_equal [true, "filled"], row.facts["first_published_year"].values_at("applied", "reason")
        end

        test "a blank year is not filled at low" do
          book = ::Books::Book.create!(title: "From the Antipodes")
          row = record(book, first_published_year: corrected(1950, confidence: "low"))

          assert_nil book.reload.first_published_year
          assert_equal "low_confidence", row.facts["first_published_year"]["reason"]
        end

        test "a protected field is never written" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          book.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)
          row = record(book, first_published_year: corrected(1924))

          assert_equal 1922, book.reload.first_published_year
          assert_equal [false, "human_set"], row.facts["first_published_year"].values_at("applied", "reason")
        end

        test "confirmed and unsure write nothing" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, first_published_year: check("confirmed", 1924), title: check("unsure", "Other"))

          assert_equal [1922, "Krakatit"], [book.reload.first_published_year, book.title]
          assert_equal "confirmed", row.facts["first_published_year"]["reason"]
          assert_equal "unsure", row.facts["title"]["reason"]
          assert_equal "nothing_to_apply", row.outcome
        end

        test "an unknown verdict is invalid" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, first_published_year: check("maybe", 1924))

          assert_equal 1922, book.reload.first_published_year
          assert_equal "invalid", row.facts["first_published_year"]["reason"]
        end

        test "a capitalisation fix to the title is written; the slug and alternate titles are unchanged" do
          book = ::Books::Book.create!(title: "Confucian china and its modern fate", alternate_titles: ["Other"])
          slug = book.slug
          row = record(book, title: corrected("Confucian China and Its Modern Fate"))

          book.reload
          assert_equal "Confucian China and Its Modern Fate", book.title
          assert_equal [slug, ["Other"]], [book.slug, book.alternate_titles]
          assert_equal "Confucian china and its modern fate", row.facts["title"]["old"]
          assert_equal book.title, row.facts["title"]["value"]
          assert_equal "corrected", row.facts["title"]["reason"]
        end

        test "a title with different words is written; the slug and alternate titles are unchanged" do
          book = ::Books::Book.create!(title: "Transit Maps of the World")
          slug = book.slug
          row = record(book, title: corrected("Metro Maps of the World"))

          book.reload
          assert_equal "Metro Maps of the World", book.title
          assert_equal "corrected", row.facts["title"]["reason"]
          assert_equal slug, book.slug
          assert_not_includes book.alternate_titles, "Transit Maps of the World"
        end

        test "a title that adds accents is written" do
          book = ::Books::Book.create!(title: "Na vlnach TSF")
          row = record(book, title: corrected("Na vlnách TSF"))

          assert_equal "Na vlnách TSF", book.reload.title
          assert_equal "corrected", row.facts["title"]["reason"]
        end

        test "a subtitle corrected to null clears it" do
          book = ::Books::Book.create!(title: "Whatever It Takes: Inside the Fight", subtitle: "Inside the Fight")
          row = record(book, subtitle: corrected(nil))

          assert_nil book.reload.subtitle
          assert_equal "Whatever It Takes: Inside the Fight", book.title
          assert_equal [true, "corrected", "Inside the Fight"], row.facts["subtitle"].values_at("applied", "reason", "old")
        end

        test "a subtitle the title already ends with is refused" do
          book = ::Books::Book.create!(title: "Whatever It Takes: Inside the Fight")
          row = record(book, subtitle: corrected("Inside the Fight"))

          assert_nil book.reload.subtitle
          assert_equal "in_title", row.facts["subtitle"]["reason"]
        end

        test "a year later than next year is invalid; a negative year is written" do
          book = ::Books::Book.create!(title: "Epic", first_published_year: 1900)
          row = record(book, first_published_year: corrected(2999))
          assert_equal 1900, book.reload.first_published_year
          assert_equal "invalid", row.facts["first_published_year"]["reason"]

          ancient = ::Books::Book.create!(title: "Ancient")
          row = record(ancient, first_published_year: corrected(-750))
          assert_equal(-750, ancient.reload.first_published_year)
          assert_equal "filled", row.facts["first_published_year"]["reason"]
        end

        test "a null year for a stored year is invalid" do
          book = ::Books::Book.create!(title: "Epic", first_published_year: 1900)
          row = record(book, first_published_year: corrected(nil))

          assert_equal 1900, book.reload.first_published_year
          assert_equal "invalid", row.facts["first_published_year"]["reason"]
        end

        test "a language not in the table is no_match; the same language in other case is unchanged" do
          book = ::Books::Book.create!(title: "Krakatit", original_language: languages(:russian))
          row = record(book, original_language: corrected("Klingon"))
          assert_equal languages(:russian), book.reload.original_language
          assert_equal "no_match", row.facts["original_language"]["reason"]

          row = record(book, original_language: corrected("rUSSIAN"))
          assert_equal "unchanged", row.facts["original_language"]["reason"]
          assert_equal languages(:russian), book.reload.original_language
        end

        test "a corrected language writes its id and records both names and ids" do
          book = ::Books::Book.create!(title: "Krakatit", original_language: languages(:russian))
          row = record(book, original_language: corrected("french"))

          assert_equal languages(:french), book.reload.original_language
          entry = row.facts["original_language"]
          assert_equal ["Russian", "French", languages(:russian).id, languages(:french).id, true, "corrected"],
            entry.values_at("old", "value", "old_id", "value_id", "applied", "reason")
        end

        test "recognized false writes nothing and records unrecognized" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, recognized: false, first_published_year: corrected(1924))

          assert_equal 1922, book.reload.first_published_year
          assert_equal ["unrecognized", false], [row.outcome, row.recognized]
          assert_equal "unrecognized", row.facts["first_published_year"]["reason"]
        end

        test "the row carries kind, mode agent, provider agent, citations and extra_facts" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, extra_facts: {"context" => "agent", "queue_request_id" => 7})

          assert_equal ["books.fact_check", "agent", "agent", SOURCE, "nothing_to_apply"],
            [row.kind, row.mode, row.provider, row.citations, row.outcome]
          assert_nil row.model
          assert_nil row.confidence
          assert_equal ["agent", 7], row.facts.values_at("context", "queue_request_id")
        end

        test "a quote-style or whitespace-only title change is unchanged" do
          book = ::Books::Book.create!(title: "Don't Panic")
          row = record(book, title: corrected("Don\u2019t Panic"))
          assert_equal ["unchanged", "nothing_to_apply"], [row.facts["title"]["reason"], row.outcome]

          row = record(book, title: corrected("Don't Panic "))
          assert_equal ["unchanged", "nothing_to_apply"], [row.facts["title"]["reason"], row.outcome]
        end

        test "a padded subtitle equal to the stored one is unchanged; a padded correction is written stripped" do
          book = ::Books::Book.create!(title: "Epic", subtitle: "A Novel")
          row = record(book, subtitle: corrected(" A Novel "))
          assert_equal "unchanged", row.facts["subtitle"]["reason"]

          row = record(book, subtitle: corrected("  The Reader in Paradise Lost "))
          assert_equal "The Reader in Paradise Lost", book.reload.subtitle
          assert_equal "The Reader in Paradise Lost", row.facts["subtitle"]["value"]
          assert_equal "applied", row.outcome
        end

        test "a source that is blank or not a web URL does not count" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          [[""], ["ftp://x.org/a"], []].each do |sources|
            row = record(book, first_published_year: corrected(1924, sources: sources))
            assert_equal 1922, book.reload.first_published_year
            assert_equal "no_source", row.facts["first_published_year"]["reason"]
          end
        end

        test "the decision uses the locked, reloaded row, not a stale in-memory one" do
          book = ::Books::Book.create!(title: "Surprised by Sin", first_published_year: 1971)
          stale = ::Books::Book.find(book.id)
          other = ::Books::Book.find(book.id)
          other.update!(first_published_year: 1967)
          other.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)

          row = record(stale, first_published_year: corrected(1950))

          assert_equal [false, "human_set", 1967], row.facts["first_published_year"].values_at("applied", "reason", "old")
          assert_equal 1967, ::Books::Book.find(book.id).first_published_year
        end

        test "verdict and confidence are compared case-insensitively and recorded normalised" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          row = record(book, first_published_year: check(" Corrected ", 1924, confidence: "High"))

          assert_equal 1924, book.reload.first_published_year
          assert_equal ["corrected", "high", "corrected"], row.facts["first_published_year"].values_at("verdict", "confidence", "reason")
        end

        test "a blank stored subtitle answered corrected with null writes nothing" do
          ["", nil].each do |stored|
            book = ::Books::Book.create!(title: "Krakatit")
            book.update_columns(subtitle: stored)
            row = record(book, subtitle: corrected(nil))

            assert_equal [false, "unchanged"], row.facts["subtitle"].values_at("applied", "reason")
            assert_equal "nothing_to_apply", row.outcome
          end
        end

        test "a write is not recorded as a person's edit" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          record(book, first_published_year: corrected(1924))

          assert_equal 1924, book.reload.first_published_year
          assert_empty book.human_set_fields
        end

        test "a failed ledger insert rolls the book write back" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          failing = mock("enrichments")
          failing.stubs(:create!).raises(ActiveRecord::RecordInvalid)
          book.stubs(:enrichments).returns(failing)

          assert_raises(ActiveRecord::RecordInvalid) { record(book, first_published_year: corrected(1924)) }
          assert_equal 1922, ::Books::Book.find(book.id).first_published_year
        end

        test "the answer schema output accepts a complete answer" do
          field = {"verdict" => "confirmed", "value" => "x", "confidence" => "high", "sources" => ["https://example.org"]}
          answer = {"recognized" => true, "note" => nil, "fields" => {
            "first_published_year" => field.merge("value" => 1967),
            "original_language" => field, "title" => field, "subtitle" => field.merge("value" => nil)
          }}
          schema = JSONSchemer.schema(AnswerSchema.to_json_schema.deep_stringify_keys)

          assert schema.valid?(answer)
          refute schema.valid?(answer.merge("recognized" => "yes"))
        end
      end
    end
  end
end
