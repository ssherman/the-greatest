module Services
  module Corrections
    # Files a correction on behalf of an agent (through the admin API), for a
    # mistake it found but has no tool to fix. Never sends mail: AdminMailer's
    # new_correction is for public reader submissions only.
    #
    # Repeat filings on one book fold into the book's open agent-filed correction,
    # so an admin reads one row, not one per finding. A correction anyone holds a
    # live lease on blocks the filing outright: a reviewer is mid-edit and a write
    # now would change what they are looking at.
    class AgentFiling
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      QUEUE_KEYS = (::Services::AgentQueues::Catalog::KEYS + %w[list_audit new_lists series findings_backlog]).freeze
      MIN_NOTES_LENGTH = 20
      MAX_SOURCES = 10
      MAX_SOURCE_LENGTH = 2_048

      def self.call(book:, notes:, sources:, queue:, user:)
        new(book: book, notes: notes, sources: sources, queue: queue, user: user).call
      end

      def initialize(book:, notes:, sources:, queue:, user:)
        @book = book
        @raw_notes = notes
        @raw_sources = sources
        @queue = queue.presence
        @user = user
      end

      def call
        # Text with a NUL or invalid UTF-8 would raise at the first string operation or at the write.
        return invalid(["notes and sources must be valid text"]) unless clean_input?

        @notes = @raw_notes.to_s.strip
        @sources = Array(@raw_sources)
        errors = validation_errors
        return invalid(errors) if errors.any?

        @book.with_lock { file }
      end

      private

      def file
        scope = ::Correction.where(correctable: @book)
        if scope.where.not(id: ::Services::WorkQueue::Lease.unleased(scope).select(:id)).exists?
          return Result.new(success?: false, data: {reason: :conflict},
            errors: ["a correction on this book is under a live lease"])
        end

        # The book lock does not cover the correction row: a claim (FOR UPDATE SKIP LOCKED) or a
        # resolve/reject/skip (lock!) can act on it between this read and the append. Locking it in
        # the same statement closes that gap: a row someone else holds is skipped (the finding
        # gets a new row), and Postgres re-checks pending and unleased against any newer
        # committed version, so a row closed meanwhile is never appended to. The lock is held
        # to the end of the book's transaction, so a claim cannot take the row mid-append.
        existing = ::Services::WorkQueue::Lease.unleased(scope.pending.agent)
          .order(id: :desc).lock("FOR UPDATE SKIP LOCKED").first
        if existing
          combined = [existing.notes, "", "--- #{Date.current.iso8601} (#{@queue || "manual"}) ---", block].join("\n")
          if combined.length <= ::Correction::MAX_NOTES_LENGTH
            existing.update!(notes: combined)
            return success(existing, true)
          end
        end

        correction = ::Correction.new(correctable: @book, user: @user, notes: block,
          source: :agent, source_queue: @queue)
        return invalid(correction.errors.full_messages) unless correction.save

        success(correction, false)
      end

      def block
        ([@notes, "", "Sources:"] + @sources.map { "- #{it}" }).join("\n")
      end

      def success(correction, appended)
        Result.new(success?: true, data: {correction: correction, appended: appended}, errors: [])
      end

      def invalid(errors)
        Result.new(success?: false, data: {reason: :invalid}, errors: errors)
      end

      def validation_errors
        errors = []
        unless @notes.length.between?(MIN_NOTES_LENGTH, ::Correction::MAX_NOTES_LENGTH)
          errors << "notes must be #{MIN_NOTES_LENGTH} to #{::Correction::MAX_NOTES_LENGTH} characters"
        end
        if @notes.length >= MIN_NOTES_LENGTH && block.length > ::Correction::MAX_NOTES_LENGTH
          errors << "notes plus sources must fit in #{::Correction::MAX_NOTES_LENGTH} characters; shorten the notes"
        end
        unless @sources.size.between?(1, MAX_SOURCES) && @sources.all? { absolute_http_url?(it) }
          errors << "sources must be 1 to #{MAX_SOURCES} absolute http(s) URLs of at most #{MAX_SOURCE_LENGTH} characters"
        end
        errors << "queue is not a known queue key" if @queue && !QUEUE_KEYS.include?(@queue)
        errors
      end

      def clean_input?
        strings = [@raw_notes] + Array(@raw_sources)
        strings.all? { !it.is_a?(String) || ::Services::WorkQueue::Lease.clean?(it) }
      end

      def absolute_http_url?(value)
        return false unless value.is_a?(String) && value.length <= MAX_SOURCE_LENGTH

        uri = URI.parse(value)
        uri.is_a?(URI::HTTP) && uri.host.present?
      rescue URI::InvalidURIError
        false
      end
    end
  end
end
