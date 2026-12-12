# frozen_string_literal: true

# One-off: re-reads every stored found Goodreads page that is below the current
# BookPage::VERSION and has its HTML, so the pages fetched before the parser read
# the cover URL gain it without a fetch. Batches by page id and re-enqueues
# itself while a full batch was read. Safe to re-run: a page at the current
# version is not selected.
class Books::Covers::ReparseGoodreadsPagesJob
  include Sidekiq::Job

  sidekiq_options queue: :low

  def perform(after_id = 0, batch = 500)
    pages = ::Books::GoodreadsPage.outcome_found
      .where("books_goodreads_pages.id > ?", after_id)
      .where("COALESCE(parser_version, 0) < ?", ::Books::Goodreads::BookPage::VERSION)
      .where(id: ActiveStorage::Attachment.where(record_type: "Books::GoodreadsPage", name: "html").select(:record_id))
      .order(:id).limit(batch).to_a
    return if pages.empty?

    pages.each { |page| Services::Books::GoodreadsPages::Reparse.call(page: page) }

    self.class.perform_async(pages.last.id, batch) if pages.size == batch
  end
end
