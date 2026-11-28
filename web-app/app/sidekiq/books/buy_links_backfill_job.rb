# frozen_string_literal: true

# Day-one fill: writes the Amazon BuyLink row from each book's current editions,
# 500 books at a time, then re-enqueues itself after the last id until no book
# with editions remains. Local data only; no Amazon calls. Safe to re-run.
class Books::BuyLinksBackfillJob
  include Sidekiq::Job

  sidekiq_options queue: :low

  def self.batch_size = 500

  def perform(after_id = 0)
    ids = ::Books::Book.where("books_books.id > ?", after_id)
      .where(id: ::Books::Edition.select(:book_id))
      .order(:id).limit(self.class.batch_size).pluck(:id)
    return if ids.empty?

    ::Books::Book.where(id: ids).order(:id).each do |book|
      Services::Books::BuyLinks::Sync.call(book: book)
    end

    self.class.perform_async(ids.last)
  end
end
