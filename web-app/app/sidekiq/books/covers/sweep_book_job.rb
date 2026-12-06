# frozen_string_literal: true

# One book's turn in the cover sweep, on its own book_covers queue (and capsule)
# so the downloads never hold up the goodreads_fetch capsule. A book whose
# Goodreads page is not held yet is parked (Parked) with the args for
# SweepFetchJob, including the prior of its edition walk; the scheduler pops it
# when a fetch slot and budget are free, and the fetch job comes back here with
# fetched = true and that prior once the page has answered. Does nothing while the sweep is off.
class Books::Covers::SweepBookJob
  include Sidekiq::Job

  sidekiq_options queue: :book_covers, retry: 3

  sidekiq_retries_exhausted do |job, _exception|
    book_id = job["args"].first
    ::Services::Books::Covers::Sweep::InFlight.new.remove(book_id)
    ::Services::Books::Covers::Sweep::Fetching.new.release(book_id)
    ::Services::Books::Covers::Sweep::Parked.new.remove(book_id)
  end

  def perform(book_id, fetched = false, prior = nil)
    return clear(book_id) unless Rails.application.config.x.book_covers.sweep_enabled

    book = ::Books::Book.find_by(id: book_id)
    return clear(book_id) unless book && sweep::Candidates.eligible?(book)

    result = sweep::RunBook.call(book: book, fetched: fetched, prior: prior)
    if result.data[:status] == :needs_fetch && !fetched
      sweep::Parked.new.add(book_id, [book_id, result.data[:goodreads_book_id], false, 1, result.data[:prior]])
    else
      clear(book_id)
    end
  end

  private

  def sweep = ::Services::Books::Covers::Sweep

  def clear(book_id)
    sweep::InFlight.new.remove(book_id)
    sweep::Fetching.new.release(book_id)
    sweep::Parked.new.remove(book_id)
  end
end
