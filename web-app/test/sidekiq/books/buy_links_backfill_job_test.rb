# frozen_string_literal: true

require "test_helper"

class Books::BuyLinksBackfillJobTest < ActiveSupport::TestCase
  setup do
    @first = books_books(:crime_and_punishment)
    @second = books_books(:war_and_peace)
    [@first, @second].each_with_index do |book, i|
      edition = book.editions.create!(title: "Ed #{i}", book_binding: :hardcover, popularity: 10,
        language: languages(:english), metadata: {})
      edition.identifiers.create!(identifier_type: :books_edition_asin, value: "B00BACK#{i}")
    end
  end

  test "writes an amazon row for each book with editions" do
    Books::BuyLinksBackfillJob.new.perform

    [@first, @second].each do |book|
      assert_not_nil book.buy_links.find_by(store: :amazon)
    end
  end

  test "re-enqueues itself with the last id when a full batch was processed" do
    Books::BuyLinksBackfillJob.stubs(:batch_size).returns(1)

    Sidekiq::Testing.fake! do
      Books::BuyLinksBackfillJob.jobs.clear
      Books::BuyLinksBackfillJob.new.perform(0)

      expected_last = ::Books::Book.joins(:editions).order(:id).first.id
      assert_equal [[expected_last]], Books::BuyLinksBackfillJob.jobs.map { |j| j["args"] }
    end
  end

  test "stops when nothing is left after after_id" do
    Sidekiq::Testing.fake! do
      Books::BuyLinksBackfillJob.jobs.clear
      Books::BuyLinksBackfillJob.new.perform(::Books::Book.maximum(:id))
      assert_empty Books::BuyLinksBackfillJob.jobs
    end
  end
end
