# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # The recovery sweep for member imports (Books::Goodreads::RecoverImportsJob,
      # every 10 minutes). Ways an import gets stuck with no one told:
      #
      # 1. Its run stopped mid-phase (parsing, resolving, writing): a crash, or
      #    a deploy whose pushed-back job was lost. A run touches its import as
      #    it progresses, so one untouched for recover_after has stopped. That
      #    counts as a failed run (RunFailure): the import goes back to queued
      #    with a conditional update on the id, status and updated_at it was
      #    seen with, a run is queued after the usual delay only if that update
      #    took (an overlapping sweep, or a run that moved meanwhile, wins),
      #    and the fourth time in a row it fails with its email, so a file
      #    that kills its worker every time is not tried for ever. A deploy's
      #    hand-back (RunImportJob, Sidekiq::Shutdown) is not counted. Taking
      #    the import adds one to its run_number, so the quiet run, if it wakes,
      #    can change nothing (RunImport).
      # 2. It waits in verifying for a wake-up SettleEditionsJob never sent:
      #    RunImport.resume_waiting.
      # 3. An edition one of its pending rows waits on lost its fetch job (a
      #    crash, a Redis flush), or every try at it raises an error nobody
      #    counts: once it has waited longer than any turn in the line takes
      #    it counts as one failed try (NoUsableAnswer, which sets a row aside
      #    on the third), leaves the line and is asked for again at once, in
      #    the step below, so it can never wait for ever. An import that set
      #    the row aside, or was rejected or stopped, no longer waits.
      # 4. Editions wait unasked because the line was closed (blocked, or the
      #    day's cap spent) when they were last tried, or an import never got
      #    to the stop rule (a shutdown between resolving an edition and
      #    judging the file): the stop rule runs and then RequestLookups asks
      #    for what is left, as after every settled page. A stopped import has
      #    its waiting rows set aside here, and is resumed in the same sweep.
      #    Then each verifying import with a settled book nobody saved (the
      #    settle job's save failed, or another import's match ended its wait)
      #    has it saved to the lists (SaveSettled), before the resume above
      #    can finish the import.
      # 5. A run was scheduled and its job was lost (Redis lost its scheduled
      #    jobs, or a new upload's job never ran): a verifying import with a
      #    book whose match retry is due, and a queued import whose retry_at
      #    has passed or, with none, that nothing has touched for
      #    QUEUED_GRACE, get a run queued. Every sweep queues another until
      #    one claims the import; a spare job claims nothing before retry_at
      #    (RunImport), so it cannot spend the retries early.
      # 6. A lookup or a run was creating a book while an admin rejected the
      #    import, and committed it after Revert looked: for a day after the
      #    rejection the sweep deletes what the import created that is still
      #    provisional and nothing uses (DeleteCreated), as Revert does.
      #
      # One import's error in any step is logged and never stops the others;
      # Postgres errors re-raise.
      #
      # Member imports only (finishing-legacy imports are member imports):
      # replay imports never run through RunImport's phases. Rejected imports
      # are never revived. It never re-checks the provisional books created
      # unverified; that spends Goodreads fetches, and books:goodreads:verify_unverified
      # does it when an admin asks.
      class RecoverImports
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        # A queued import nothing has touched for this long has lost its job.
        QUEUED_GRACE = 10.minutes
        # How long after a rejection the sweep still looks for books made for it.
        CLEANUP_WINDOW = 24.hours
        POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze

        def self.call(now: Time.current)
          new(now: now).call
        end

        def initialize(now:)
          @now = now
        end

        def call
          requeued = requeue_quiet_runs
          fetches = request_lost_pages
          # Before the step below, so an error there cannot keep a due run
          # from being queued.
          retried = queue_due_retries
          # Before the resumes: an import this sets the last waiting row aside
          # on is resumed in this same sweep.
          request_lookups
          # Before the resumes: the finished import must find its books saved.
          # No heartbeat, so a save here never hides a dead run.
          SaveSettled.for_verifying_imports
          RunImport.resume_waiting
          cleaned = delete_created_by_rejected
          Result.new(success?: true, data: {requeued: requeued, retried: retried, fetches: fetches, cleaned: cleaned}, errors: [])
        end

        private

        # Runs the block for one import. An error is logged and returns nil, so
        # the next import is still looked at.
        def isolated(import_id)
          yield
        rescue *POSTGRES_ERRORS
          raise
        rescue => e
          Rails.logger.error("#{self.class.name}: import #{import_id} failed: #{e.class}: #{e.message}")
          nil
        end

        def requeue_quiet_runs
          quiet = ::Books::GoodreadsImport.member.where(status: ::Books::Goodreads::RunImportJob::HANDED_BACK)
            .where.not(review_status: :rejected)
            .where(updated_at: ...(@now - Rails.application.config.x.goodreads_imports.recover_after))
          quiet.pluck(:id, :status, :updated_at, :run_number).filter_map do |id, status, updated_at, run_number|
            isolated(id) do
              failed = RunFailure.call(import_id: id, status: status, run_number: run_number, takes_over: true,
                seen_updated_at: updated_at, message: "RuntimeError: the run went quiet in #{status}")
              id if failed == :retry_queued
            end
          end
        end

        def queue_due_retries
          member = ::Books::GoodreadsImport.member.where.not(review_status: :rejected)
          due_rows = ::Books::GoodreadsImportRow.awaiting_match.where(retry_at: ..@now).select(:import_id)
          lost = member.queued.where(retry_at: ..@now).or(member.queued.where(retry_at: nil, updated_at: ...(@now - QUEUED_GRACE)))
          due = member.verifying.where(id: due_rows).pluck(:id, :run_number) + lost.pluck(:id, :run_number)
          # The number the import has now: the job already waiting for it keeps
          # its place, and whichever of the two comes second claims nothing.
          due.filter_map do |id, run_number|
            isolated(id) do
              ::Books::Goodreads::RunImportJob.push(id, run_number: run_number)
              id
            end
          end
        end

        # Returns the ids of the imports a book or author was deleted for.
        def delete_created_by_rejected
          rejected = ::Books::GoodreadsImport.member.review_rejected.where(reviewed_at: (@now - CLEANUP_WINDOW)..)
          rejected.find_each.filter_map do |import|
            isolated(import.id) do
              deleted = DeleteCreated.call(import: import).data
              import.id if deleted[:book_ids].any? || deleted[:author_ids].any?
            end
          end
        end

        def request_lookups
          ::Books::GoodreadsImport.member.in_progress.find_each do |import|
            isolated(import.id) { RequestLookups.stop_then_ask(import: import) }
          end
        end

        # Each edition of an id a pending row of a running import waits on,
        # past the longest wait for a page, counts one failed try and leaves
        # the line with no wait, so request_lookups asks for it again at once.
        # Editions of the id nobody's pending row names go with it: they share
        # the lost job. Returns the ids counted.
        def request_lost_pages
          running = ::Books::GoodreadsImport.member.in_progress.where.not(review_status: :rejected).where.not(lookups: :stopped)
          counted = []
          running.find_each do |import|
            isolated(import.id) do
              waited_on = ::Books::GoodreadsEdition.where(id: import.rows.pending.select(:goodreads_edition_id))
              ids = ::Books::GoodreadsEdition.waiting_too_long.where(id: waited_on).distinct.pluck(:goodreads_book_id)
              next if ids.empty?

              late = ::Books::GoodreadsEdition.waiting_too_long.where(goodreads_book_id: ids)
              counted.concat(NoUsableAnswer.call(editions: late, retry_after: 0.seconds).data[:counted])
            end
          end
          ::Books::GoodreadsEdition.where(id: counted).distinct.order(:goodreads_book_id).pluck(:goodreads_book_id)
        end
      end
    end
  end
end
