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
      # without being asked for twice. An edition of an id already in line
      # takes that id's request time (the earliest), without a new request, so
      # the sweep's lost-page recovery reaches it whichever import stamped the
      # id first. The wait Goodreads set (lookup_after) belongs to the id too:
      # it is ready only when none of its waiting editions must still be left
      # alone, so a new sibling neither jumps the wait nor clears it. Two
      # imports sharing an id cannot both ask for it: the candidate editions
      # are locked, in id order, and only ids still unasked once locked are
      # marked and requested. Nothing is asked for while the import is
      # finished, rejected or stopped, or while the gate is blocked or the
      # day's cap is spent: the editions stay unasked and are picked up once
      # the gate reopens (the sweep). The cheap checks come first so a call
      # that does nothing never reaches Redis.
      class RequestLookups
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:, gate: nil)
          new(import: import, gate: gate).call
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
          @import.with_lock do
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
          share_requests(awaited, in_line)
          room = Rails.application.config.x.goodreads_imports.lookups_in_line - in_line.size
          return [] unless room.positive?

          waiting = pending.where("lookup_after > ?", now).select(:goodreads_book_id)
          ids = awaited.where(lookup_requested_at: nil)
            .where.not(goodreads_book_id: in_line.keys).where.not(goodreads_book_id: waiting)
            .group(:goodreads_book_id).order(Arel.sql("MIN(books_goodreads_editions.id)")).limit(room).pluck(:goodreads_book_id)
          ask_for(pending, ids, now)
        end

        # This import's unasked editions of an id already in line.
        def share_requests(awaited, in_line)
          return if in_line.empty?

          unasked = awaited.where(lookup_requested_at: nil, goodreads_book_id: in_line.keys).order(:id).lock.to_a
          unasked.group_by(&:goodreads_book_id).each do |id, editions|
            ::Books::GoodreadsEdition.where(id: editions.map(&:id), lookup_requested_at: nil)
              .update_all(lookup_requested_at: in_line.fetch(id), updated_at: Time.current)
          end
        end

        # The selection above ran without locks, so another import may have
        # asked for some of these ids since: lock their editions and keep the
        # ids nobody has.
        def ask_for(pending, ids, now)
          return [] if ids.empty?

          editions = pending.where(goodreads_book_id: ids).order(:id).lock.to_a
          asked = editions.select(&:lookup_requested_at).map(&:goodreads_book_id).to_set
          ids -= asked.to_a
          ::Books::GoodreadsEdition.where(id: editions.reject { |e| asked.include?(e.goodreads_book_id) }.map(&:id))
            .update_all(lookup_requested_at: now, lookup_after: nil, updated_at: now)
          ids
        end

        def done(ids)
          Result.new(success?: true, data: {requested: ids}, errors: [])
        end
      end
    end
  end
end
