# frozen_string_literal: true

# One book's turn in the cover sweep, on its own book_covers queue so the
# downloads never hold up the goodreads_fetch capsule. A book whose Goodreads
# page is not held yet goes to SweepFetchJob, which comes back here with
# fetched = true once the page has answered.
class Books::Covers::SweepBookJob
  include Sidekiq::Job

  sidekiq_options queue: :book_covers, retry: 3

  def perform(book_id, fetched = false)
    book = ::Books::Book.find_by(id: book_id)
    return in_flight.remove(book_id) unless book && sweep::Candidates.eligible?(book)

    result = sweep::RunBook.call(book: book, fetched: fetched)
    if result.data[:status] == :needs_fetch && !fetched
      Books::Covers::SweepFetchJob.perform_async(book_id, result.data[:goodreads_book_id])
    else
      in_flight.remove(book_id)
    end
  end

  private

  def sweep = ::Services::Books::Covers::Sweep

  def in_flight = (@in_flight ||= sweep::InFlight.new)
end
