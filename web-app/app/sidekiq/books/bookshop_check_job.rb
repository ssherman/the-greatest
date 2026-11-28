# frozen_string_literal: true

# Checks one book's Bookshop.org stock through the page fetcher. Runs alone in
# the bookshop_check capsule. When the retries run out the row's checked_at is
# stamped (status untouched) so the scheduler moves on to the next book.
class Books::BookshopCheckJob
  include Sidekiq::Job

  sidekiq_options queue: :bookshop_check, retry: 5

  sidekiq_retries_exhausted do |job, _exception|
    book = ::Books::Book.find_by(id: job["args"].first)
    next unless book

    book.buy_links.find_or_initialize_by(store: :bookshop_org).update!(checked_at: Time.current)
  end

  def perform(book_id)
    book = ::Books::Book.find_by(id: book_id)
    return unless book

    ::Services::Books::BuyLinks::BookshopCheck.call(book: book)
  end
end
