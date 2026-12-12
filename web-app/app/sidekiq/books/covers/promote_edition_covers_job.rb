# frozen_string_literal: true

# One-off: gives each book with no usable cover the best image among its
# editions' primary images. Batches by book id and re-enqueues itself after the
# last id until none are left. Writes no ledger row. Safe to re-run.
class Books::Covers::PromoteEditionCoversJob
  include Sidekiq::Job

  sidekiq_options queue: :low

  def perform(after_id = 0, batch = 500)
    books = ::Books::Book.where("books_books.id > ?", after_id)
      .where(Services::Books::Covers::Rules.needs_cover_sql)
      .where(id: ::Books::Edition.joins(:images).select(:book_id))
      .order(:id).limit(batch).to_a
    return if books.empty?

    books.each { |book| Services::Books::Covers::EditionCover.call(book: book) }

    self.class.perform_async(books.last.id, batch) if books.size == batch
  end
end
