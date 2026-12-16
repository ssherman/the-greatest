# frozen_string_literal: true

# Settles every edition of one Goodreads id that a page could settle, against
# the page we fetched for it (Goodreads import spec §6), never a legacy row.
# Kept off the fetch capsule, so creating books never holds up the next fetch.
# Without a page nothing is settled: an edition never gets a book from the
# file alone.
#
# One failing edition never stops the rest: its waiting rows carry the error,
# and the edition counts a failed day (NoUsableAnswer): it is asked for again
# after a day, and its rows are set aside after a few. Postgres errors
# re-raise.
class Books::Goodreads::SettleEditionsJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 3

  POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze

  def perform(goodreads_book_id)
    page = ::Books::GoodreadsPage.authoritative.find_by(goodreads_book_id: goodreads_book_id)
    ::Books::GoodreadsEdition.awaiting_goodreads.where(goodreads_book_id: goodreads_book_id).order(:id).each do |edition|
      ::Services::Books::GoodreadsImports::SettleEdition.call(edition: edition, page: page)
      # A run that failed before left its error on the rows; settled, it no
      # longer applies (ResolveImport clears its own the same way).
      edition.import_rows.where.not(error: nil).update_all(error: nil, updated_at: Time.current)
    rescue *POSTGRES_ERRORS
      raise
    rescue => e
      Rails.logger.error("#{self.class.name}: Goodreads edition #{edition.id} failed: #{e.class}: #{e.message}")
      edition.import_rows.pending.update_all(error: "verification failed: #{e.class}: #{e.message}", updated_at: Time.current)
      count_failed_day(edition)
    end
    # A settled page frees a place in the line for each import that had asked
    # for it.
    ::Services::Books::GoodreadsImports::RequestLookups.for_goodreads_id(goodreads_book_id)
    # An import that waited on these editions in verifying writes its
    # library once nothing it names is still waiting.
    ::Services::Books::GoodreadsImports::RunImport.resume_waiting(goodreads_book_id: goodreads_book_id)
  end

  private

  def count_failed_day(edition)
    ::Services::Books::GoodreadsImports::NoUsableAnswer.call(editions: ::Books::GoodreadsEdition.where(id: edition.id))
  rescue *POSTGRES_ERRORS
    raise
  rescue => e
    Rails.logger.error("#{self.class.name}: Goodreads edition #{edition.id} could not be given a failed day: #{e.class}: #{e.message}")
  end
end
