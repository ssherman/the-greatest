require "test_helper"

module Services
  module Books
    module FactCheck
      class RevertTest < ActiveSupport::TestCase
        setup do
          @user = users(:admin_user)
          @book = ::Books::Book.create!(title: "Revert Book", first_published_year: 1967)
        end

        def row(facts)
          @book.enrichments.create!(kind: "books.fact_check", mode: :agent, provider: "agent", outcome: :applied, recognized: true, facts: facts)
        end

        def year_entry(old: 1971, value: 1967)
          {"old" => old, "value" => value, "applied" => true, "reason" => "corrected"}
        end

        test "puts the old value back through AdminUpdate, so it becomes a person's set, and marks the line" do
          enrichment = row("first_published_year" => year_entry)
          result = Revert.call(enrichment: enrichment, field: "first_published_year", user: @user)
          assert result.success?
          assert_equal 1971, @book.reload.first_published_year
          assert @book.human_set_fields.exists?(field_name: "first_published_year")
          entry = enrichment.reload.facts["first_published_year"]
          assert entry["reverted_at"].present?
          assert_equal @user.id, entry["reverted_by_id"]
        end

        test "refuses when the field has changed since the check wrote it" do
          @book.update!(first_published_year: 1990)
          enrichment = row("first_published_year" => year_entry)
          result = Revert.call(enrichment: enrichment, field: "first_published_year", user: @user)
          assert_not result.success?
          assert_equal :changed_since, result.errors.first[:code]
          assert_equal 1990, @book.reload.first_published_year
          assert_nil enrichment.reload.facts["first_published_year"]["reverted_at"]
        end

        test "refuses a held line" do
          enrichment = row("title" => {"old" => "A", "value" => "B", "applied" => false, "reason" => "held"})
          result = Revert.call(enrichment: enrichment, field: "title", user: @user)
          assert_equal :not_written, result.errors.first[:code]
        end

        test "refuses a second revert" do
          enrichment = row("first_published_year" => year_entry)
          assert Revert.call(enrichment: enrichment, field: "first_published_year", user: @user).success?
          @book.update!(first_published_year: 1967)
          result = Revert.call(enrichment: enrichment.reload, field: "first_published_year", user: @user)
          assert_equal :already_reverted, result.errors.first[:code]
        end

        test "refuses a field that is not a fact-check field" do
          enrichment = row("first_published_year" => year_entry)
          result = Revert.call(enrichment: enrichment, field: "context", user: @user)
          assert_equal :not_written, result.errors.first[:code]
        end

        test "reports a deleted book" do
          enrichment = row("first_published_year" => year_entry)
          ::Enrichment.where(id: enrichment.id).update_all(enrichable_id: 0)
          result = Revert.call(enrichment: ::Enrichment.find(enrichment.id), field: "first_published_year", user: @user)
          assert_equal :book_gone, result.errors.first[:code]
        end

        test "a reverted fill clears the field and records a person's clear" do
          enrichment = row("first_published_year" => year_entry(old: nil))
          result = Revert.call(enrichment: enrichment, field: "first_published_year", user: @user)
          assert result.success?
          assert_nil @book.reload.first_published_year
          assert @book.cleared_fields.exists?(field_name: "first_published_year")
        end

        test "a reverted language uses old_id" do
          english = languages(:english)
          other = Language.where.not(id: english.id).first || Language.create!(name: "Zzyzx", slug: "zzyzx")
          @book.update!(original_language: english)
          enrichment = row("original_language" => {"old" => other.name, "value" => english.name, "old_id" => other.id, "value_id" => english.id, "applied" => true, "reason" => "corrected"})
          result = Revert.call(enrichment: enrichment, field: "original_language", user: @user)
          assert result.success?
          assert_equal other.id, @book.reload.original_language_id
        end

        test "an invalid restore fails with :invalid and leaves the line unmarked" do
          enrichment = row("title" => {"old" => "", "value" => "Revert Book", "applied" => true, "reason" => "corrected"})
          result = Revert.call(enrichment: enrichment, field: "title", user: @user)
          assert_equal :invalid, result.errors.first[:code]
          assert_equal "Revert Book", @book.reload.title
          assert_nil enrichment.reload.facts["title"]["reverted_at"]
        end
      end
    end
  end
end
