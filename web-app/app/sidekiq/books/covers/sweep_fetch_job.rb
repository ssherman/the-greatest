# frozen_string_literal: true

# Fetches one Goodreads page for the cover sweep, on the goodreads_fetch capsule,
# and nothing else: no cover is downloaded here. The sweep has its own daily
# budget (FetchBudget) inside the gate's shared daily cap. Like FetchPageJob it
# takes a turn in the gate's line and reschedules itself rather than sleeping.
#
# A page that answered (found, not found, unreadable) goes back to SweepBookJob
# with fetched = true. A block, a fetcher that is down or no answer at all ends
# the job with no ledger row: the book is picked again later.
class Books::Covers::SweepFetchJob
  include Sidekiq::Job

  sidekiq_options queue: :goodreads_fetch, retry: 3

  ANSWERED = %i[found not_found unparseable].freeze
  RETRY_AFTER_NO_REOPEN = 1.hour

  def perform(book_id, goodreads_book_id, due = false)
    return in_flight.remove(book_id) unless ::Books::Book.exists?(book_id)
    return wait_until(next_midnight, book_id, goodreads_book_id) if budget.spent?

    turn = ::Books::Goodreads::GateTurn.call(gate: gate, due: due)
    case turn.action
    when :wait
      in_flight.touch(book_id)
      return self.class.perform_in(turn.wait, book_id, goodreads_book_id, true)
    when :refused
      return wait_until(gate.reopens_at || RETRY_AFTER_NO_REOPEN.from_now, book_id, goodreads_book_id)
    end

    budget.take!
    outcome = ::Services::Books::GoodreadsPages::FetchPage.call(goodreads_book_id: goodreads_book_id, refresh: true).data[:outcome]
    ::Books::Goodreads::GateTurn.after_fetch(gate: gate, outcome: outcome)

    if ANSWERED.include?(outcome)
      Books::Covers::SweepBookJob.perform_async(book_id, true)
    else
      in_flight.remove(book_id)
    end
  end

  private

  def wait_until(time, book_id, goodreads_book_id)
    in_flight.touch(book_id)
    self.class.perform_at(time, book_id, goodreads_book_id)
  end

  def next_midnight = Time.current.utc.tomorrow.beginning_of_day

  def gate = (@gate ||= ::Books::Goodreads::FetchGate.new)

  def budget = (@budget ||= ::Services::Books::Covers::Sweep::FetchBudget.new)

  def in_flight = (@in_flight ||= ::Services::Books::Covers::Sweep::InFlight.new)
end
