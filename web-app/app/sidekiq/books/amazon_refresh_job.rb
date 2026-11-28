# frozen_string_literal: true

# Re-reads one book's Amazon data. Runs alone in the amazon_refresh capsule and
# takes its slots from a limiter of its own, so the books import jobs keep the
# rest of the account's quota. Handles the service result as
# Books::AmazonProductEnrichmentJob does, except for stamping: a locked result is
# left for the scheduler to pick up again; only a failure that will repeat on
# every run (the book cannot be searched) is stamped at once; anything else is
# retried unstamped, and stamped only when the retries run out.
class Books::AmazonRefreshJob
  include Sidekiq::Job

  sidekiq_options queue: :amazon_refresh, retry: 3

  # A failure that never clears would otherwise stay unstamped, stay due, and
  # lead every ranked batch forever, spending Amazon and AI calls each time.
  # Stamping here sends it to the back of the 90-day cycle instead.
  sidekiq_retries_exhausted do |job, _exception|
    ::Books::Book.where(id: job["args"].first).update_all(amazon_enriched_at: Time.current)
  end

  def initialize(limiter: nil)
    @limiter = limiter
  end

  def perform(book_id)
    book = ::Books::Book.find_by!(id: book_id)

    # A duplicate enqueue: the book was refreshed moments ago.
    return if book.amazon_enriched_at && book.amazon_enriched_at > 1.day.ago

    # Amazon throttled recently: come back once the pause is over.
    if (remaining = ::Books::AmazonRefreshPause.remaining)
      self.class.perform_in(remaining.ceil + 1, book_id)
      return
    end

    limiter.acquire!

    result = ::Services::Books::AmazonProductService.call(book: book)

    # Another process holds this book's lock. Not stamped, so it stays due.
    return if result[:locked]

    if result[:success]
      book.update_column(:amazon_enriched_at, Time.current)
      return
    end

    error_message = result[:error] || result[:errors]&.join(", ") || "Unknown error"
    ::Books::AmazonRefreshPause.start! if error_message.include?("responded 429")

    # Only a book that cannot be searched at all (no title or authors) is stamped
    # now. Anything else (Amazon unreachable or throttling, the AI call, the
    # buy-link sync, an unexpected error) stays unstamped so Sidekiq's retry is
    # not skipped by the one-day guard; retries_exhausted stamps it at the end.
    if ::Services::Books::AmazonProductService::PERMANENT_ERRORS.include?(error_message)
      book.update_column(:amazon_enriched_at, Time.current)
    end

    Rails.logger.error "Failed to refresh Amazon data for book #{book.id}: #{error_message}"
    raise StandardError, "Amazon refresh failed: #{error_message}"
  end

  private

  def limiter
    @limiter ||= ::DistributedRateLimiter.new(
      key: "amazon:refresh",
      limit: Rails.configuration.x.buy_links.refresh_books_per_minute,
      window: 60.0
    )
  end
end
