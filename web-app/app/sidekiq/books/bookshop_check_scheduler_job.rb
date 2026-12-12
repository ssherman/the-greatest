# frozen_string_literal: true

# Runs every minute. Tops the bookshop_check queue up with the books whose
# Bookshop.org link is due a stock check, ranked ones first, once the queue has
# drained below the low-water mark.
class Books::BookshopCheckSchedulerJob
  include Sidekiq::Job

  def perform
    settings = Rails.configuration.x.buy_links
    return unless settings.bookshop_checks_enabled
    return if Sidekiq::Queue.new("bookshop_check").size >= settings.scheduler_low_water

    ::Books::BookshopCheckDueQuery.new(limit: settings.scheduler_batch_size).call.each do |book_id|
      Books::BookshopCheckJob.perform_async(book_id)
    end
  end
end
