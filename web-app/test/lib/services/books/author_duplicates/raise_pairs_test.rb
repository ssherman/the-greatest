# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module AuthorDuplicates
      class RaisePairsTest < ActiveSupport::TestCase
        setup do
          @a, @b, @c = %w[Alpha Beta Gamma].map { |t| ::Books::Book.create!(title: t) }
          @ids = [@a.id, @b.id, @c.id]
          # Rank makes the order A, B, C whatever the ids are.
          config = ::Books::RankingConfiguration.default_primary
          [@a, @b, @c].each_with_index { |book, i| RankedItem.create!(item: book, ranking_configuration: config, rank: i + 1) }
        end

        def group(*books) = {ids: books.map(&:id), confidence: "high", reason: "same work"}

        def pairs = DuplicateCandidate.where(item_type: "Books::Book", item_a_id: @ids).pluck(:item_a_id, :item_b_id).map(&:sort).sort

        def dismiss(x, y)
          DuplicateCandidate.create!(item_type: "Books::Book", item_a_id: [x.id, y.id].min, item_b_id: [x.id, y.id].max,
            source: :agent, status: :not_duplicate)
        end

        test "a group of three becomes two pairs with the preferred record" do
          hints = Hints.new(title: [[@a.id, @b.id]], isbn: [], goodreads_work: [])

          count = RaisePairs.call(item_type: "Books::Book", groups: [group(@c, @a, @b)], hints: hints)

          assert_equal 2, count
          assert_equal [[@a.id, @b.id], [@a.id, @c.id]].map(&:sort).sort, pairs
          row = DuplicateCandidate.find_by!(item_a_id: [@a.id, @b.id].min, item_b_id: [@a.id, @b.id].max)
          assert_predicate row, :raised_by_author_check?
          assert_equal({"reason" => "same work", "confidence" => "high", "decided_by" => "ai", "hints" => ["title"]}, row.evidence)
        end

        test "a dismissed pair with the anchor pairs the book with the next member instead" do
          dismiss(@a, @c)

          RaisePairs.call(item_type: "Books::Book", groups: [group(@a, @b, @c)])

          assert_equal [[@a.id, @b.id], [@b.id, @c.id]].map(&:sort).sort, DuplicateCandidate.pending.where(item_a_id: @ids).pluck(:item_a_id, :item_b_id).map(&:sort).sort
        end

        test "when every pair is dismissed nothing is raised" do
          dismiss(@a, @b)

          assert_no_difference "DuplicateCandidate.where(item_a_id: @ids).count" do
            assert_equal 0, RaisePairs.call(item_type: "Books::Book", groups: [group(@a, @b)])
          end
          assert_predicate DuplicateCandidate.find_by!(item_a_id: [@a.id, @b.id].min, item_b_id: [@a.id, @b.id].max), :not_duplicate?
        end

        test "raising again returns 0 and adds no row" do
          RaisePairs.call(item_type: "Books::Book", groups: [group(@a, @b)])

          assert_no_difference "DuplicateCandidate.where(item_a_id: @ids).count" do
            assert_equal 0, RaisePairs.call(item_type: "Books::Book", groups: [group(@a, @b)])
          end
        end

        test "a record deleted since the list was read is left out" do
          ids = [@a.id, @b.id, @c.id]
          @a.destroy!

          assert_equal 1, RaisePairs.call(item_type: "Books::Book", groups: [{ids: ids, confidence: "medium", reason: "r"}])
          assert_equal [[@b.id, @c.id].sort], pairs

          @c.destroy!
          assert_equal 0, RaisePairs.call(item_type: "Books::Book", groups: [{ids: ids, confidence: "medium", reason: "r"}])
        end

        test "authors are raised as author pairs with no hints" do
          x, y = %w[Xa Ya].map { |n| ::Books::Author.create!(name: n) }

          assert_equal 1, RaisePairs.call(item_type: "Books::Author", groups: [{ids: [x.id, y.id], confidence: "high", reason: "same"}])
          assert_equal [], DuplicateCandidate.find_by!(item_type: "Books::Author", item_a_id: [x.id, y.id].min).evidence["hints"]
        end
      end
    end
  end
end
