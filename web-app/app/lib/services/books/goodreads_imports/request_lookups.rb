# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Takes an import's turns in the Goodreads lookup line. An edition that
      # finds no match only waits (ResolveEdition); this is what asks Goodreads
      # for its page, at most lookups_in_line Goodreads ids at a time per
      # import, so one big upload cannot fill the shared line ahead of every
      # other member's. It runs after each edition that starts waiting, after
      # each page settles (which makes room) and in the recovery sweep, so
      # calling it again is harmless: it asks only for what is not already
      # asked for.
      #
      # The unit is the Goodreads id: editions of one id are one lookup, and
      # an id any import already asked for counts towards this import's share
      # without being asked for twice.
      #
      # Candidates are chosen without locks (the ids already in line that
      # still have an unasked edition of this import's, then the next unasked
      # ones that fit the share), because an import can wait on thousands of
      # editions. What to do with each is decided only from the editions
      # locked afterwards, in one statement in id order, since another import
      # or the settle job may have changed them in between. Per id: no
      # waiting edition left, or any with a wait Goodreads set (lookup_after),
      # means nothing, so a new sibling neither jumps the wait nor clears it;
      # an id already asked for gives this import's unasked editions of it the
      # earliest request time, with no new request, so the sweep's lost-page
      # recovery reaches them whichever import asked first; otherwise every
      # edition of the id is marked and the id is requested.
      #
      # Nothing is asked for while the import is finished, rejected or
      # stopped, or while the gate is blocked or the day's cap is spent: the
      # editions stay unasked and are picked up once the gate reopens (the
      # sweep). The cheap checks come first so a call that does nothing never
      # reaches Redis.
      class RequestLookups
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        POSTGRES_ERRORS = [ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished].freeze

        def self.call(import:, gate: nil)
          new(import: import, gate: gate).call
        end

        # An id was settled or ran out of tries, which frees a place in the
        # line: every running import with a row on it asks for its next
        # lookups, after the stop rule (StopLookups), since this answer may be
        # the one that shows Goodreads does not know the import's file. One
        # import's error is logged and never stops the others or the caller's
        # own next step; Postgres errors re-raise.
        def self.for_goodreads_id(goodreads_book_id)
          editions = ::Books::GoodreadsEdition.where(goodreads_book_id: goodreads_book_id).select(:id)
          ::Books::GoodreadsImport.in_progress
            .where(id: ::Books::GoodreadsImportRow.where(goodreads_edition_id: editions).select(:import_id)).find_each do |import|
            stop_then_ask(import: import)
          rescue *POSTGRES_ERRORS
            raise
          rescue => e
            Rails.logger.error("#{name}: asking for Goodreads lookups for import #{import.id} failed: #{e.class}: #{e.message}")
          end
        end

        # The stop rule, then this import's next lookups: the pair every
        # caller outside a resolving run uses (a settled page, the sweep), so
        # an import that should have stopped never goes on asking, and one
        # stopped here has its waiting rows set aside before it asks.
        def self.stop_then_ask(import:)
          StopLookups.call(import: import)
          call(import: import)
        end

        def initialize(import:, gate:)
          @import = import
          @gate = gate
        end

        def call
          return done([]) unless askable?
          gate = @gate || ::Books::Goodreads::FetchGate.new
          return done([]) if gate.reopens_at

          ids = []
          # FOR NO KEY UPDATE still serializes calls for this import, but does
          # not conflict with the foreign-key check of SetAside handing an
          # edition to it (KEY SHARE), which deadlocked.
          @import.with_lock("FOR NO KEY UPDATE") do
            # Re-read under the lock: the import may have finished or been
            # rejected since the check above.
            next unless askable?

            ids = take_turns
            # Only once the surrounding transaction commits, so a rolled-back
            # run (a dry run) asks for nothing.
            ActiveRecord.after_all_transactions_commit { ::Books::Goodreads::FetchPageJob.request(ids) } if ids.any?
          end
          done(ids)
        end

        private

        def askable?
          @import.in_progress? && !@import.review_rejected? && !@import.lookups_stopped?
        end

        def take_turns
          now = Time.current
          pending = ::Books::GoodreadsEdition.verification_pending
          awaited = pending.where(id: @import.rows.awaiting_goodreads.select(:goodreads_edition_id))
          in_line = pending.where.not(lookup_requested_at: nil)
            .where(goodreads_book_id: awaited.select(:goodreads_book_id)).group(:goodreads_book_id).minimum(:lookup_requested_at)
          candidates = candidate_ids(pending, awaited, in_line, now)
          return [] if candidates.empty?

          locked = pending.where(goodreads_book_id: candidates).order(:id).lock.to_a.group_by(&:goodreads_book_id)
          mine = @import.rows.where(goodreads_edition_id: locked.values.flatten.map(&:id)).pluck(:goodreads_edition_id).to_set
          requested = []
          candidates.each do |id|
            editions = locked.fetch(id, [])
            next if editions.none? { |edition| mine.include?(edition.id) }
            next if editions.any? { |edition| edition.lookup_after&.>(now) }

            stamped = editions.filter_map(&:lookup_requested_at)
            if stamped.any?
              unasked = editions.select { |edition| edition.lookup_requested_at.nil? && mine.include?(edition.id) }
              ::Books::GoodreadsEdition.where(id: unasked.map(&:id)).update_all(lookup_requested_at: stamped.min, updated_at: now)
            else
              ::Books::GoodreadsEdition.where(id: editions.map(&:id)).update_all(lookup_requested_at: now, lookup_after: nil, updated_at: now)
              requested << id
            end
          end
          requested
        end

        # Ids already in line that still have an unasked edition of this
        # import's, then the next unasked ids that fit the share, by lowest
        # edition id. Only a guess: take_turns decides from locked rows.
        def candidate_ids(pending, awaited, in_line, now)
          unasked = awaited.where(lookup_requested_at: nil)
          shared = in_line.empty? ? [] : unasked.where(goodreads_book_id: in_line.keys).distinct.pluck(:goodreads_book_id)
          room = Rails.application.config.x.goodreads_imports.lookups_in_line - in_line.size
          return shared unless room.positive?

          waiting = pending.where("lookup_after > ?", now).select(:goodreads_book_id)
          shared + unasked.where.not(goodreads_book_id: in_line.keys).where.not(goodreads_book_id: waiting)
            .group(:goodreads_book_id).order(Arel.sql("MIN(books_goodreads_editions.id)")).limit(room).pluck(:goodreads_book_id)
        end

        def done(ids)
          Result.new(success?: true, data: {requested: ids}, errors: [])
        end
      end
    end
  end
end
