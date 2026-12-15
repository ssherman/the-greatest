require "test_helper"

module Services
  module Books
    module FactCheck
      class DecisionTest < ActiveSupport::TestCase
        SOURCE = ["https://example.org/a"]

        def decide(book, key, check, protected_columns: Set.new)
          Decision.call(book: book, key: key, check: check, recognized: true, protected_columns: protected_columns)
        end

        test "a medium correction of a stored value with a source is written" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "medium", sources: SOURCE})
          assert_equal [true, 1924, "corrected"], d.values_at(:applied, :write, :reason)
        end

        test "a low correction is not written" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "low", sources: SOURCE})
          assert_equal [false, "low_confidence"], d.values_at(:applied, :reason)
        end

        test "a missing confidence is not written" do
          book = ::Books::Book.create!(title: "From the Antipodes")
          d = decide(book, "first_published_year", {verdict: "corrected", value: 1950, confidence: nil, sources: []})
          assert_equal [false, "low_confidence"], d.values_at(:applied, :reason)
        end

        test "a correction of a stored value with no URL source is no_source" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "high", sources: ["a book I read"]})
          assert_equal [false, "no_source"], d.values_at(:applied, :reason)
        end

        test "a title correction that changes words is written" do
          book = ::Books::Book.create!(title: "GIRL OF INK & STARSGRAVE1")
          d = decide(book, "title", {verdict: "corrected", value: "The Girl of Ink & Stars", confidence: "high", sources: SOURCE})
          assert_equal [true, "The Girl of Ink & Stars", "corrected"], d.values_at(:applied, :write, :reason)
        end

        test "a protected field is human_set" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          d = decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "high", sources: SOURCE},
            protected_columns: Set["first_published_year"])
          assert_equal [false, "human_set"], d.values_at(:applied, :reason)
        end

        test "a corrected language returns its id to write and the language" do
          book = ::Books::Book.create!(title: "Krakatit", original_language: languages(:russian))
          d = decide(book, "original_language", {verdict: "corrected", value: "French", confidence: "medium", sources: SOURCE})
          assert_equal [true, languages(:french).id, languages(:french)], d.values_at(:applied, :write, :language)
        end

        test "the decision writes nothing to the book" do
          book = ::Books::Book.create!(title: "Krakatit", first_published_year: 1922)
          decide(book, "first_published_year", {verdict: "corrected", value: 1924, confidence: "high", sources: SOURCE})
          assert_equal 1922, book.reload.first_published_year
        end
      end
    end
  end
end
