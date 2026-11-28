# frozen_string_literal: true

# Runs every minute. Tops the amazon_refresh queue up with the books whose Amazon
# data is due, ranked ones first, but only once the queue has drained below the
# low-water mark so a rank change is never stuck behind a long queue.
class Books::AmazonRefreshSchedulerJob
  include Sidekiq::Job

  def perform
    settings = Rails.configuration.x.buy_links
    return unless settings.books_refresh_enabled
    return if ::Books::AmazonRefreshPause.remaining
    return if Sidekiq::Queue.new("amazon_refresh").size >= settings.scheduler_low_water

    ::Books::AmazonRefreshDueQuery.new(limit: settings.scheduler_batch_size).call.each do |book_id|
      Books::AmazonRefreshJob.perform_async(book_id)
    end
  end
end
