# frozen_string_literal: true

require "test_helper"

class Books::IdentifierRejectionBuyLinksJobTest < ActiveSupport::TestCase
  setup do
    @book = books_books(:crime_and_punishment)
    @admin = users(:admin_user)
    @rejection = ::Books::IdentifierRejection.create!(
      book: @book, family: :isbn, value: "9780140449136", note: "wrong book", rejected_by: @admin, removed_rows: []
    )
    ::Services::Books::BuyLinks::Sync.stubs(:call)
  end

  test "re-syncs the book and marks a Bookshop row holding a rejected ISBN due" do
    row = @book.buy_links.create!(store: :bookshop_org, code: "9780140449136", status: :available, checked_at: Time.current)
    ::Services::Books::BuyLinks::Sync.expects(:call).with(book: @book)

    Books::IdentifierRejectionBuyLinksJob.new.perform(@book.id)

    row.reload
    assert_nil row.code
    assert_nil row.checked_at
  end

  test "leaves a Bookshop row holding another ISBN alone" do
    row = @book.buy_links.create!(store: :bookshop_org, code: "9780385474542", status: :available, checked_at: 1.hour.ago)

    Books::IdentifierRejectionBuyLinksJob.new.perform(@book.id)

    assert_equal "9780385474542", row.reload.code
    assert_not_nil row.checked_at
  end

  test "leaves a pinned Bookshop row alone" do
    row = @book.buy_links.create!(store: :bookshop_org, code: "9780140449136", pinned_code: "9780140449136", checked_at: 1.hour.ago)

    Books::IdentifierRejectionBuyLinksJob.new.perform(@book.id)

    assert_equal "9780140449136", row.reload.code
  end

  test "leaves a hidden Bookshop row alone" do
    row = @book.buy_links.create!(store: :bookshop_org, code: "9780140449136", hidden: true, checked_at: 1.hour.ago)

    Books::IdentifierRejectionBuyLinksJob.new.perform(@book.id)

    assert_equal "9780140449136", row.reload.code
  end

  test "does nothing for a missing book" do
    ::Services::Books::BuyLinks::Sync.expects(:call).never

    Books::IdentifierRejectionBuyLinksJob.new.perform(0)
  end
end
