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

      def self.call(book:, notes:, sources:, queue:, user:)
        new(book: book, notes: notes, sources: sources, queue: queue, user: user).call
      end

      def initialize(book:, notes:, sources:, queue:, user:)
        @book = book
        @notes = notes.to_s.strip
        @sources = Array(sources)
        @queue = queue.presence
        @user = user
      end

      def call
        errors = validation_errors
        return invalid(errors) if errors.any?

        @book.with_lock { file }
      end

      private

      def file
        scope = ::Correction.where(correctable: @book)
        if scope.where("lease_expires_at > ?", Time.current).exists?
          return Result.new(success?: false, data: {reason: :conflict},
            errors: ["a correction on this book is under a live lease"])
        end

        existing = scope.pending.agent.where("lease_expires_at IS NULL OR lease_expires_at <= ?", Time.current)
          .order(:id).last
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
        unless @sources.size.between?(1, MAX_SOURCES) && @sources.all? { absolute_http_url?(it) }
          errors << "sources must be 1 to #{MAX_SOURCES} absolute http(s) URLs"
        end
        errors << "queue is not a known queue key" if @queue && !QUEUE_KEYS.include?(@queue)
        errors
      end

      def absolute_http_url?(value)
        uri = URI.parse(value.to_s)
        uri.is_a?(URI::HTTP) && uri.host.present?
      rescue URI::InvalidURIError
        false
      end
    end
  end
end
