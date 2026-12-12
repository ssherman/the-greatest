# frozen_string_literal: true

require "test_helper"

class Books::BookshopCheckJobTest < ActiveSupport::TestCase
  setup { @book = books_books(:crime_and_punishment) }

  test "perform checks the book" do
    ::Services::Books::BuyLinks::BookshopCheck.expects(:call).with(book: @book)

    Books::BookshopCheckJob.new.perform(@book.id)
  end

  test "skips a book checked within the last day" do
    @book.buy_links.create!(store: :bookshop_org, checked_at: 1.hour.ago)
    ::Services::Books::BuyLinks::BookshopCheck.expects(:call).never

    Books::BookshopCheckJob.new.perform(@book.id)
  end

  test "checks a book whose checked_at is nil" do
    @book.buy_links.create!(store: :bookshop_org, checked_at: nil)
    ::Services::Books::BuyLinks::BookshopCheck.expects(:call).once

    Books::BookshopCheckJob.new.perform(@book.id)
  end

  test "checks a book last checked two days ago" do
    @book.buy_links.create!(store: :bookshop_org, checked_at: 2.days.ago)
    ::Services::Books::BuyLinks::BookshopCheck.expects(:call).once

    Books::BookshopCheckJob.new.perform(@book.id)
  end

  test "a missing book is ignored" do
    ::Services::Books::BuyLinks::BookshopCheck.expects(:call).never

    Books::BookshopCheckJob.new.perform(0)
  end

  test "retries exhausted stamps checked_at only" do
    row = @book.buy_links.create!(store: :bookshop_org, status: :unchecked, code: "9780140449136", legacy_code: "9780140449136")

    Books::BookshopCheckJob.sidekiq_retries_exhausted_block.call({"args" => [@book.id]}, RuntimeError.new("x"))

    row.reload
    assert_not_nil row.checked_at
    assert_equal ["unchecked", "9780140449136"], [row.status, row.code]
  end

  test "retries exhausted without a row creates one stamped and unchecked" do
    Books::BookshopCheckJob.sidekiq_retries_exhausted_block.call({"args" => [@book.id]}, RuntimeError.new("x"))

    row = @book.buy_links.find_by(store: :bookshop_org)
    assert row.unchecked?
    assert_not_nil row.checked_at
  end
end
