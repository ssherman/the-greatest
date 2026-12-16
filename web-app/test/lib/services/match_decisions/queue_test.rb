require "test_helper"

module Services
  module MatchDecisions
    class QueueTest < ActiveSupport::TestCase
      WIKIDATA = "Services::Books::Authors::ResolveWikidata"
      VIAF = "Services::Books::Authors::ResolveViaf"
      BOOK_FINDER = "DataImporters::Books::Book::Finder"

      setup do
        @admin = users(:admin_user)
        # Fixtures must not interfere: only what a test creates is pending.
        ::MatchDecision.update_all(needs_review: false)
      end

      def link(author: books_authors(:tolstoy), **attrs)
        ::MatchDecision.create!({finder: WIKIDATA, subject: author, outcome: :matched,
                                 confidence: :medium, decided_by: :ai, needs_review: true}.merge(attrs))
      end

      def claimed_ids(**options) = Queue.claim(user: @admin, domain: :books, limit: 25, **options).data[:items].map(&:id)

      test "claims pending books decisions oldest first for an hour" do
        newer = link(author: books_authors(:king), created_at: 1.day.ago)
        older = link(author: books_authors(:tolstoy), created_at: 2.days.ago)
        music = ::MatchDecision.create!(finder: "DataImporters::Music::Album::Finder", outcome: :unmatched,
          confidence: :low, decided_by: :rule, needs_review: true)

        result = Queue.claim(user: @admin, domain: :books, limit: 25)

        assert result.success?
        assert_equal [older.id, newer.id], result.data[:items].map(&:id)
        assert_not_includes result.data[:items].map(&:id), music.id
        assert_in_delta 1.hour.from_now, result.data[:lease_expires_at], 5.seconds
        assert_equal 1, result.data[:items].map(&:claims).uniq.sole
        assert_equal @admin, older.reload.claimed_by
        assert_equal result.data[:lease_token], older.lease_token
      end

      test "never hands out what an agent cannot settle" do
        assert_not_includes claimed_ids, link(verify: true).id
        assert_not_includes claimed_ids, link(reviewed_at: Time.current).id
        assert_not_includes claimed_ids, link(needs_human_at: Time.current).id
        assert_not_includes claimed_ids, link(outcome: :unmatched, decided_by: :fallback).id
        unplaced = ::MatchDecision.create!(finder: BOOK_FINDER, outcome: :unmatched, confidence: :low,
          decided_by: :rule, needs_review: true, record: nil)
        assert_not_includes claimed_ids, unplaced.id

        unplaced.update!(record: books_books(:got))
        assert_includes claimed_ids, unplaced.id
      end

      test "a fallback that created a book is still handed out" do
        created = ::MatchDecision.create!(finder: BOOK_FINDER, outcome: :unmatched, confidence: :low,
          decided_by: :fallback, needs_review: true, record: books_books(:got))

        assert_includes claimed_ids, created.id
      end

      test "entity narrows the claim and what remains" do
        link(author: books_authors(:tolstoy))
        viaf = link(author: books_authors(:king), finder: VIAF)

        result = Queue.claim(user: @admin, domain: :books, limit: 25, entity: "viaf-link")

        assert_equal [viaf.id], result.data[:items].map(&:id)
        assert_equal 0, result.data[:remaining]
      end

      test "one author is never worked by two agents" do
        first = link(created_at: 2.days.ago)
        second = link(finder: VIAF, created_at: 1.day.ago)

        assert_equal [first.id], Queue.claim(user: @admin, domain: :books, limit: 1).data[:items].map(&:id)
        assert_empty claimed_ids

        first.review!(by: @admin)
        assert_empty claimed_ids

        first.update_columns(lease_expires_at: 1.minute.ago)
        assert_equal [second.id], claimed_ids
      end

      test "one claim may hold both decisions of an author" do
        first = link(created_at: 2.days.ago)
        second = link(finder: VIAF, created_at: 1.day.ago)

        assert_equal [first.id, second.id], claimed_ids
      end

      test "gives up after 3 claims" do
        decision = link
        decision.update_columns(claims: 3, lease_token: "old", lease_expires_at: 1.minute.ago)

        assert_empty claimed_ids

        decision.reload
        assert_not_nil decision.needs_human_at
        assert_equal "abandoned by agents", decision.needs_human_reason
        assert_equal "old", decision.lease_token
        assert_nil decision.lease_expires_at
      end

      test "giving up stands alone as the reason when there was none, and is added after an earlier one" do
        bare = link
        bare.update_columns(claims: 3, lease_token: "old", lease_expires_at: 1.minute.ago)
        earlier = link(author: books_authors(:king))
        earlier.update_columns(claims: 3, lease_token: "old", lease_expires_at: 1.minute.ago, needs_human_reason: "disputed")

        assert_empty claimed_ids

        assert_equal "abandoned by agents", bare.reload.needs_human_reason
        assert_equal "disputed\nabandoned by agents", earlier.reload.needs_human_reason
      end

      test "return_to_queue puts a waiting decision back with its reason" do
        decision = link
        decision.update_columns(needs_human_at: Time.current, needs_human_reason: "disputed", claims: 2)

        assert Queue.return_to_queue(decision)

        decision.reload
        assert_nil decision.needs_human_at
        assert_equal 0, decision.claims
        assert_equal "disputed", decision.needs_human_reason
        assert_includes claimed_ids, decision.id
      end

      test "return_to_queue leaves a closed decision alone" do
        decision = link
        decision.update_columns(needs_human_at: Time.current, needs_human_reason: "disputed", claims: 2)
        decision.review!(by: @admin)
        before = decision.reload.attributes

        assert_not Queue.return_to_queue(decision)
        assert_equal before, decision.reload.attributes
      end

      test "return_to_queue refuses a decision that is not waiting for a person" do
        assert_not Queue.return_to_queue(link)
      end

      test "a waiting decision that closes another way stops waiting" do
        reviewed = link(needs_human_at: Time.current)
        unflagged = link(author: books_authors(:king), needs_human_at: Time.current)

        assert_includes Queue.needing_a_person(:books), reviewed
        assert_includes Queue.needing_a_person(:books), unflagged

        reviewed.review!(by: @admin)
        unflagged.update!(needs_review: false)

        assert_not_includes Queue.needing_a_person(:books), reviewed
        assert_not_includes Queue.needing_a_person(:books), unflagged
      end

      test "waiting excludes held decisions" do
        decision = link
        assert_includes Queue.waiting(:books), decision

        Queue.claim(user: @admin, domain: :books, limit: 1)

        assert_not_includes Queue.waiting(:books), decision
        assert_includes Queue.claimable(:books), decision
      end
    end
  end
end
