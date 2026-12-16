# frozen_string_literal: true

# Fetches one Goodreads page, when Books::Goodreads::FetchGate allows, and
# hands the id's waiting editions to SettleEditionsJob once there is an answer
# (Goodreads import spec §6). On the goodreads_fetch capsule: one job at a
# time, and the only caller of FetchPage.
#
# A job first takes a turn in the gate's line and reschedules itself for it;
# it never sleeps. A page, a "not found" or a cached answer settles the
# editions. Without an answer nothing is ever settled and no book is created
# from the file alone: the editions wait and are asked for again.
# - A refused turn (a block, the day's cap spent), a challenge page or an
#   unreachable fetcher is no failure of the book: the editions leave the
#   lookup line until the gate reopens (10 minutes when it does not say; an
#   hour for the fetcher) and count nothing, however long it lasts. The next
#   sweep asks for them again, and no job spins meanwhile.
# - No answer at all (Goodreads' 503 page, a timeout) is tried again through
#   the line, up to fetch_attempts, and its wait for the line starts again
#   (GoodreadsEdition.restart_wait); an unrecognizable page leaves the gate
#   open. Either, with no answer left, counts one failed day for the editions
#   (NoUsableAnswer), which gives a row up after a few.
class Books::Goodreads::FetchPageJob
  include Sidekiq::Job

  sidekiq_options queue: :goodreads_fetch, retry: 3

  FETCHER_DOWN_WAIT = 1.hour
  GATE_CLOSED_WAIT = 10.minutes

  # Asks for an answer for each id: settled at once from a page already
  # fetched, otherwise fetched through the line.
  def self.request(goodreads_book_ids)
    answered = ::Books::GoodreadsPage.authoritative.where(goodreads_book_id: goodreads_book_ids).pluck(:goodreads_book_id).to_set
    goodreads_book_ids.each do |goodreads_book_id|
      if answered.include?(goodreads_book_id)
        ::Books::Goodreads::SettleEditionsJob.perform_async(goodreads_book_id)
      else
        perform_async(goodreads_book_id)
      end
    end
  end

  def perform(goodreads_book_id, due = false, attempt = 1)
    return settle(goodreads_book_id) if ::Books::GoodreadsPage.authoritative.exists?(goodreads_book_id: goodreads_book_id)
    return unless ::Books::GoodreadsEdition.awaiting_goodreads.exists?(goodreads_book_id: goodreads_book_id)

    turn = ::Books::Goodreads::GateTurn.call(gate: gate, due: due)
    case turn.action
    when :refused then return postpone(goodreads_book_id)
    when :wait then return self.class.perform_in(turn.wait, goodreads_book_id, true, attempt)
    end

    outcome = ::Services::Books::GoodreadsPages::FetchPage.call(goodreads_book_id: goodreads_book_id).data[:outcome]
    ::Books::Goodreads::GateTurn.after_fetch(gate: gate, outcome: outcome)
    case outcome
    when :found, :not_found then settle(goodreads_book_id)
    when :blocked then postpone(goodreads_book_id)
    when :fetcher_down then ::Books::GoodreadsEdition.postpone_lookup(goodreads_book_id, FETCHER_DOWN_WAIT.from_now)
    when :unavailable
      if attempt < Rails.application.config.x.goodreads.fetch_attempts
        ::Books::GoodreadsEdition.restart_wait(goodreads_book_id)
        self.class.perform_async(goodreads_book_id, false, attempt + 1)
      else
        give_up(goodreads_book_id)
      end
    else give_up(goodreads_book_id)
    end
  end

  private

  def gate = (@gate ||= ::Books::Goodreads::FetchGate.new)

  def settle(goodreads_book_id)
    ::Books::Goodreads::SettleEditionsJob.perform_async(goodreads_book_id)
  end

  def postpone(goodreads_book_id)
    ::Books::GoodreadsEdition.postpone_lookup(goodreads_book_id, gate.reopens_at || GATE_CLOSED_WAIT.from_now)
  end

  # A day with no usable answer. The give-up may free the import: nothing it
  # waits on is left, and the lookups of the ids behind this one can start.
  def give_up(goodreads_book_id)
    ::Services::Books::GoodreadsImports::NoUsableAnswer.call(
      editions: ::Books::GoodreadsEdition.verification_pending.where(goodreads_book_id: goodreads_book_id)
    )
    ::Services::Books::GoodreadsImports::RequestLookups.for_goodreads_id(goodreads_book_id)
    ::Services::Books::GoodreadsImports::RunImport.resume_waiting(goodreads_book_id: goodreads_book_id)
  end
end
