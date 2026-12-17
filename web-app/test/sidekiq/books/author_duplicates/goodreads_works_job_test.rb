# frozen_string_literal: true

require "test_helper"

class Books::AuthorDuplicates::GoodreadsWorksJobTest < ActiveSupport::TestCase
  setup do
    @settings = Rails.configuration.x.author_duplicates
    @original = @settings.enabled
    @settings.enabled = true
    @a = book("Dune", "Frank Herbert", "7001")
    @b = book("Dune", "F. Herbert", "7001")
  end

  teardown { @settings.enabled = @original }

  def book(title, author_name, goodreads_id)
    ::Books::Book.create!(title: title).tap do |b|
      ::Books::BookAuthor.create!(book: b, author: ::Books::Author.create!(name: author_name), position: 1)
      ::Identifier.create!(identifiable: b, identifier_type: :books_work_goodreads_id, value: goodreads_id)
    end
  end

  def pairs = DuplicateCandidate.where(item_type: "Books::Book", item_a_id: [@a.id, @b.id])

  test "raises the pairs as author_check rows judged by a rule" do
    Books::AuthorDuplicates::GoodreadsWorksJob.new.perform

    row = pairs.sole
    assert row.raised_by_author_check?
    assert_equal [@a.id, @b.id].sort, [row.item_a_id, row.item_b_id]
    assert_equal "Both are editions of one Goodreads work, under different authors.", row.evidence["reason"]
    assert_equal ["medium", "rule"], [row.evidence["confidence"], row.evidence["decided_by"]]
  end

  test "does nothing when the switch is off" do
    @settings.enabled = false
    Books::AuthorDuplicates::GoodreadsWorksJob.new.perform
    assert_empty pairs
  end

  test "a second run adds nothing" do
    Books::AuthorDuplicates::GoodreadsWorksJob.new.perform
    assert_no_difference -> { DuplicateCandidate.count } do
      Books::AuthorDuplicates::GoodreadsWorksJob.new.perform
    end
    assert_equal 1, pairs.sole.occurrences
  end
end
