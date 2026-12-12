# frozen_string_literal: true

# Runs every minute and is the only pump of the cover sweep. Does nothing while the
# sweep is off or paused (Sweep::Switch).
# Takes a short lock first (SchedulerLock): a run that cannot take it does
# nothing, so overlapping runs never pop the same books. Each run:
#
# 1. Refreshes the in-flight mark of every parked book (books waiting for a
#    Goodreads fetch slot or the day's budget; see Parked) so none lapses.
# 2. Pops parked books, oldest first, into SweepFetchJob while fetching slots are
#    free, the day's budget is not spent and the Goodreads gate is not refusing
#    ordinary turns (a block, or its daily cap reached). The job claims its slot itself.
# 3. Tops the book_covers queue up with the next books to try, only while it is
#    below the low-water mark and fewer than sweep_max_parked books are parked.
#    Books in flight or parked are never handed out again.
class Books::Covers::SweepSchedulerJob
  include Sidekiq::Job

  def perform
    settings = Rails.application.config.x.book_covers
    return unless sweep::Switch.running?

    sweep::SchedulerLock.new.synchronize { run(settings) }
  end

  private

  def run(settings)
    in_flight = sweep::InFlight.new
    parked = sweep::Parked.new
    in_flight.add(parked.ids)
    pop_parked(parked, settings)

    return if Sidekiq::Queue.new("book_covers").size >= settings.sweep_low_water
    return if parked.size >= settings.sweep_max_parked

    ids = sweep::Candidates.ids(limit: settings.sweep_batch_size, exclude: (in_flight.ids | parked.ids))
    return if ids.empty?

    in_flight.add(ids)
    ids.each { |id| Books::Covers::SweepBookJob.perform_async(id) }
  end

  def pop_parked(parked, settings)
    return if sweep::FetchBudget.new.spent?
    # A block or a spent day refuses every ordinary turn: popping would only
    # claim, refuse and re-park each book. Wait for the gate to reopen.
    return if ::Books::Goodreads::FetchGate.new.reopens_at

    free = settings.sweep_max_waiting_fetches - sweep::Fetching.new.ids.size
    parked.pop_oldest(free).each { |_id, args| Books::Covers::SweepFetchJob.perform_async(*args) }
  end

  def sweep = ::Services::Books::Covers::Sweep
end
