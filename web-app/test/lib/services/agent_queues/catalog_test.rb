require "test_helper"

module Services
  module AgentQueues
    class CatalogTest < ActiveSupport::TestCase
      test "lists every queue in work order with lease and batch size" do
        rows = Catalog.call(domain: "books")
        assert_equal %w[book_submissions corrections unapproved_lists match_decisions duplicates book_facts fact_check author_facts origin categories cover], rows.map { it[:key] }
        assert_equal [30, 10], rows.first.values_at(:lease_minutes, :batch_limit)
        assert_equal [180, 1], rows.find { it[:key] == "unapproved_lists" }.values_at(:lease_minutes, :batch_limit)
        assert_equal [60, 25], rows.find { it[:key] == "duplicates" }.values_at(:lease_minutes, :batch_limit)
        assert_equal [30, 5], rows.find { it[:key] == "origin" }.values_at(:lease_minutes, :batch_limit)
      end

      test "each row carries a label, a waiting count and a single-batch prompt" do
        Catalog.call(domain: "books").each do |row|
          assert_equal %i[key label waiting lease_minutes batch_limit prompt], row.keys
          assert row[:label].present?
          assert_kind_of Integer, row[:waiting]
          assert_includes row[:prompt], "a `limit` of #{row[:batch_limit]}"
          assert_includes row[:prompt], "(\"#{row[:key]}\")"
        end
      end

      test "waiting counts what a claim would hand out" do
        pending = ::Books::Book.create!(title: "Pending Origin")
        held = ::Books::Book.create!(title: "Held Origin")
        ::EnrichmentRequest.create!(enrichable: pending, kind: "books.origin", reason: "missing")
        ::EnrichmentRequest.create!(enrichable: held, kind: "books.origin", reason: "missing",
          status: :claimed, lease_token: "t", lease_expires_at: 10.minutes.from_now)

        rows = Catalog.call(domain: "books")
        assert_equal 1, rows.find { it[:key] == "origin" }[:waiting]
      end

      test "claims override per queue" do
        rows = Catalog.call(domain: "books", claims: {"origin" => 3})
        assert_includes rows.find { it[:key] == "origin" }[:prompt], "at most 3 claims in all"
        refute_includes rows.find { it[:key] == "book_facts" }[:prompt], "claims in all"
      end

      test "default claims apply to queues without an override" do
        rows = Catalog.call(domain: "books", default_claims: 2)
        assert_includes rows.find { it[:key] == "book_facts" }[:prompt], "at most 2 claims in all"
      end
    end
  end
end
