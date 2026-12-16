# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # A day on which Goodreads gave an edition no usable answer (the fetcher
      # kept failing, or the page could not be read, or settling it raised).
      # Each pending row of a member import waiting on the edition counts one
      # failed day (a legacy replay import never waits for a page). A row
      # that reaches lookup_failure_limit is set aside as unchecked (SetAside),
      # for its import only: the edition goes on waiting while another import
      # still has a pending row on it. An edition still waiting leaves the
      # lookup line and is asked for again after a day (or at once, when the
      # caller gives a zero wait: the recovery sweep counts an edition whose
      # fetch job was lost as one failed try, and RequestLookups asks for it
      # again straight away).
      #
      # Only an edition in the line (lookup_requested_at set) counts, and it
      # leaves the line, so two jobs for one id on one day count once. Only
      # waiting editions are touched: a book created unverified earlier has
      # nothing to give up on. A block, an exhausted day or an unreachable
      # fetcher is not this: it is no failure of the edition, and
      # GoodreadsEdition.postpone_lookup waits it out without counting.
      #
      # The editions are locked in id order first and everything is decided
      # from the locked rows, in one transaction, so a retry cannot count a
      # day twice.
      class NoUsableAnswer
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        DETAIL = "could not be checked with Goodreads"
        RETRY_AFTER = 24.hours

        def self.call(editions:, retry_after: RETRY_AFTER)
          new(editions: editions, retry_after: retry_after).call
        end

        def initialize(editions:, retry_after:)
          @editions = editions
          @retry_after = retry_after
        end

        def call
          counted = []
          ActiveRecord::Base.transaction do
            ids = @editions.verification_pending.where.not(lookup_requested_at: nil).order(:id).lock.pluck(:id)
            next if ids.empty?

            counted = ids
            rows = ::Books::GoodreadsImportRow.pending.where(goodreads_edition_id: ids, import_id: ::Books::GoodreadsImport.member.select(:id))
            rows.update_all(["lookup_failures = lookup_failures + 1, updated_at = ?", Time.current])
            limit = Rails.application.config.x.goodreads_imports.lookup_failure_limit
            SetAside.call(rows: rows.where("lookup_failures >= ?", limit), detail: DETAIL)
            ::Books::GoodreadsEdition.verification_pending.where(id: ids)
              .update_all(lookup_requested_at: nil, lookup_after: (@retry_after.from_now unless @retry_after.zero?), updated_at: Time.current)
          end
          Result.new(success?: true, data: {counted: counted}, errors: [])
        end
      end
    end
  end
end
