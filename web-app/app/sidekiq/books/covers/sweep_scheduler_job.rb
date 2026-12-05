# frozen_string_literal: true

# Runs every minute. Tops the book_covers queue up with the next books the cover
# sweep should try, but only once the queue has drained below the low-water mark.
# Each book is marked in flight until its job finishes, so a book is never handed
# out twice. Does nothing unless BOOKS_COVER_SWEEP_ENABLED is set.
class Books::Covers::SweepSchedulerJob
  include Sidekiq::Job

  def perform
    settings = Rails.application.config.x.book_covers
    return unless settings.sweep_enabled
    return if Sidekiq::Queue.new("book_covers").size >= settings.sweep_low_water

    in_flight = ::Services::Books::Covers::Sweep::InFlight.new
    ids = ::Services::Books::Covers::Sweep::Candidates.ids(limit: settings.sweep_batch_size, exclude: in_flight.ids)
    return if ids.empty?

    in_flight.add(ids)
    ids.each { |id| Books::Covers::SweepBookJob.perform_async(id) }
  end
end
