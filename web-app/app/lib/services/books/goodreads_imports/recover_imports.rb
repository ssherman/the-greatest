# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # The recovery sweep for member imports (Books::Goodreads::RecoverImportsJob,
      # every 10 minutes). Three ways an import gets stuck with no one told:
      #
      # 1. Its run stopped mid-phase (parsing, resolving, writing): a crash, or
      #    a deploy whose pushed-back job was lost. A run touches its import as
      #    it progresses, so one untouched for recover_after has stopped. It is
      #    set back to queued with a conditional update on the id, status and
      #    updated_at it was seen with, and a run is queued only if that update
      #    took: an overlapping sweep, or a run that moved meanwhile, wins.
      # 2. It waits in verifying for a wake-up SettleEditionsJob never sent:
      #    RunImport.resume_waiting.
      # 3. An edition one of its pending rows waits on lost its fetch job: a
      #    page is requested again for editions waiting longer than any turn
      #    in the line takes, once per such window. An import that set the row
      #    aside, or was rejected or stopped, no longer waits.
      # 4. Editions wait unasked because the line was closed (blocked, or the
      #    day's cap spent) when they were last tried: RequestLookups asks for
      #    them once it reopens.
      #
      # Member imports only (finishing-legacy imports are member imports):
      # replay imports never run through RunImport's phases. Rejected imports
      # are never revived. It never re-checks the provisional books created
      # unverified; that spends Goodreads fetches, and books:goodreads:verify_unverified
      # does it when an admin asks.
      class RecoverImports
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(now: Time.current)
          new(now: now).call
        end

        def initialize(now:)
          @now = now
        end

        def call
          requeued = requeue_quiet_runs
          RunImport.resume_waiting
          fetches = request_lost_pages
          request_lookups
          Result.new(success?: true, data: {requeued: requeued, fetches: fetches}, errors: [])
        end

        private

        def requeue_quiet_runs
          quiet = ::Books::GoodreadsImport.member.where(status: ::Books::Goodreads::RunImportJob::HANDED_BACK)
            .where.not(review_status: :rejected)
            .where(updated_at: ...(@now - Rails.application.config.x.goodreads_imports.recover_after))
          quiet.pluck(:id, :status, :updated_at).filter_map do |id, status, updated_at|
            handed = ::Books::GoodreadsImport.where(id: id, status: status, updated_at: updated_at)
              .update_all(status: ::Books::GoodreadsImport.statuses[:queued], updated_at: @now)
            next unless handed == 1

            ::Books::Goodreads::RunImportJob.perform_async(id)
            id
          end
        end

        def request_lookups
          ::Books::GoodreadsImport.member.in_progress.find_each { |import| RequestLookups.call(import: import) }
        end

        def request_lost_pages
          running = ::Books::GoodreadsImport.member.in_progress.where.not(review_status: :rejected).where.not(lookups: :stopped)
          waited_on = ::Books::GoodreadsImportRow.pending.where(import_id: running.select(:id)).select(:goodreads_edition_id)
          ids = ::Books::GoodreadsEdition.waiting_too_long.where(id: waited_on)
            .distinct.order(:goodreads_book_id).pluck(:goodreads_book_id)
          return ids if ids.empty?

          ::Books::Goodreads::FetchPageJob.request(ids)
          # Restarts the wait of each edition in the line, so it is requested
          # once per window rather than on every sweep: every request takes a
          # turn in the fetch line and counts against the day's cap, even one
          # that finds the page already settled. One made to wait
          # (lookup_after) is not in the line and stays out. Locked in id
          # order, like every write to several editions.
          ::Books::GoodreadsEdition.transaction do
            locked = ::Books::GoodreadsEdition.verification_pending.where(goodreads_book_id: ids).where.not(lookup_requested_at: nil)
              .order(:id).lock.pluck(:id)
            ::Books::GoodreadsEdition.where(id: locked).update_all(lookup_requested_at: @now)
          end
          ids
        end
      end
    end
  end
end
