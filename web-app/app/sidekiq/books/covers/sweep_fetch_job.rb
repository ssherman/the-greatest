# frozen_string_literal: true

# Fetches one Goodreads page for the cover sweep, on the goodreads_fetch capsule,
# and nothing else: no cover is downloaded here. Like FetchPageJob it takes a
# turn in the gate's line and reschedules itself rather than sleeping, with
# three limits so the sweep cannot starve the imports that share that line:
#
# - The sweep's daily budget (FetchBudget) counts reservations: one is taken
#   when the gate grants a turn (a wait or a fetch), none for a refusal or for a
#   job coming back with a turn it already holds (due).
# - At most sweep_max_waiting_fetches books hold a reservation at once
#   (Fetching); a job that finds them full tries again in 30 seconds without
#   reserving.
# - Every reschedule re-marks the book in flight, so the mark cannot lapse
#   while a job for it is scheduled.
#
# A page that answered (found, not found, unreadable) goes back to SweepBookJob
# with fetched = true and the prior it was given. No answer at all (fetcher down,
# Goodreads unavailable) is tried again in an hour, up to sweep_fetch_attempts;
# a block, or giving up, clears the marks with no ledger row (the book is
# picked again later). Does nothing while the sweep is off or once the book is
# no longer a candidate.
class Books::Covers::SweepFetchJob
  include Sidekiq::Job

  sidekiq_options queue: :goodreads_fetch, retry: 3

  ANSWERED = %i[found not_found unparseable].freeze
  FULL_RETRY = 30.seconds
  UNANSWERED_RETRY = 1.hour
  NO_REOPEN_RETRY = 1.hour

  def perform(book_id, goodreads_book_id, due = false, attempt = 1, prior = nil)
    book = ::Books::Book.find_by(id: book_id)
    return clear(book_id) unless Rails.application.config.x.book_covers.sweep_enabled && book && sweep::Candidates.eligible?(book)

    @args = [book_id, goodreads_book_id, prior]
    unless due
      return later(next_midnight, false, attempt) if budget.spent?
      return later(FULL_RETRY.from_now, false, attempt) unless fetching.claim(book_id)
    end

    turn = ::Books::Goodreads::GateTurn.call(gate: gate, due: due)
    if turn.action == :refused
      fetching.release(book_id)
      return later(gate.reopens_at || NO_REOPEN_RETRY.from_now, false, attempt)
    end
    budget.take! unless due
    return later(turn.wait.seconds.from_now, true, attempt) if turn.action == :wait

    fetch(book_id, goodreads_book_id, attempt, prior)
  end

  private

  def fetch(book_id, goodreads_book_id, attempt, prior)
    outcome = ::Services::Books::GoodreadsPages::FetchPage.call(goodreads_book_id: goodreads_book_id, refresh: true).data[:outcome]
    ::Books::Goodreads::GateTurn.after_fetch(gate: gate, outcome: outcome)
    fetching.release(book_id)

    if ANSWERED.include?(outcome)
      Books::Covers::SweepBookJob.perform_async(book_id, true, prior)
    elsif %i[unavailable fetcher_down].include?(outcome) && attempt < Rails.application.config.x.book_covers.sweep_fetch_attempts
      later(UNANSWERED_RETRY.from_now, false, attempt + 1)
    else
      clear(book_id)
    end
  end

  # Re-marks the book in flight, then schedules this job again.
  def later(time, due, attempt)
    book_id, goodreads_book_id, prior = @args
    in_flight.add([book_id])
    self.class.perform_at(time, book_id, goodreads_book_id, due, attempt, prior)
  end

  def clear(book_id)
    in_flight.remove(book_id)
    fetching.release(book_id)
  end

  def next_midnight = Time.current.utc.tomorrow.beginning_of_day

  def sweep = ::Services::Books::Covers::Sweep

  def gate = (@gate ||= ::Books::Goodreads::FetchGate.new)

  def budget = (@budget ||= sweep::FetchBudget.new)

  def in_flight = (@in_flight ||= sweep::InFlight.new)

  def fetching = (@fetching ||= sweep::Fetching.new)
end
