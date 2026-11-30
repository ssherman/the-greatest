# frozen_string_literal: true

# After an admin rejects (or restores) an ISBN, EAN or ASIN for a book:
# re-picks the buy edition, and sends a Bookshop.org row that still holds a now-rejected ISBN back
# to the scheduled check. A pinned or hidden row is an admin decision and stays.
class Books::IdentifierRejectionBuyLinksJob
  include Sidekiq::Job

  def perform(book_id)
    book = ::Books::Book.find_by(id: book_id)
    return unless book

    ::Services::Books::BuyLinks::Sync.call(book: book)

    row = book.buy_links.find_by(store: :bookshop_org)
    return if row.nil? || row.hidden? || row.pinned_code.present? || row.code.blank?

    return unless ::Services::Books::IdentifierRejections::Check.new(book).rejected?("books_edition_isbn13", row.code)

    row.update!(code: nil, checked_at: nil)
  end
end
