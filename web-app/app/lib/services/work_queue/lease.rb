# frozen_string_literal: true

module Services
  module WorkQueue
    # The lease rules every queue shares. A lease lives on the row (lease_token,
    # lease_expires_at). Through the API (`via: "api"`) every write needs the
    # live matching token; the admin page (`via: "admin_ui"`) needs none, because
    # an admin may act on a row an agent holds.
    #
    # Check order: state and lease are judged first (:conflict), input second
    # (:invalid), so a caller with a stale token always hears "conflict". Every
    # final write then repeats the lease condition through `guard`, so two
    # callers cannot both win.
    module Lease
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      VIAS = %w[api admin_ui].freeze
      MAX_NOTE = 1_000

      module_function

      def success(data = {}) = Result.new(success?: true, data: data, errors: [])

      def failure(code, detail) = Result.new(success?: false, data: nil, errors: [{code: code, detail: detail}])

      def via!(via)
        via = via.to_s
        raise ArgumentError, "via must be one of #{VIAS.join(", ")}" unless VIAS.include?(via)

        via
      end

      # nil when the caller may write; otherwise a :conflict result.
      def lease_failure(row, token, via)
        return nil if via!(via) == "admin_ui"
        return failure(:conflict, "the lease token does not match this item") unless token_matches?(row, token)
        return failure(:conflict, "the lease has expired") unless row.lease_expires_at && row.lease_expires_at > Time.current

        nil
      end

      # The rule for queues whose rows are also written outside a run (match
      # decisions, duplicate pairs). `held` is whether an agent holds the row now
      # (open and under a live lease). A held row needs its own token; a row that
      # is not held needs none, so a late answer still counts, but a token that is
      # sent must match, so a row someone else has since claimed is a conflict.
      # nil when the caller may write; otherwise a :conflict result.
      def holder_failure(row, token, via, held:)
        return nil if via!(via) == "admin_ui"
        return nil if token.nil? && !held
        return nil if token_matches?(row, token)

        if token.nil?
          failure(:conflict, "another worker holds this item until #{row.lease_expires_at.iso8601}: drop it and move on")
        else
          failure(:conflict, "the lease token does not match this item, so it is no longer yours: drop it and move on " \
            "(if you never claimed it, send no lease_token)")
        end
      end

      def token_matches?(row, token)
        token.is_a?(String) && row.lease_token.present? && ActiveSupport::SecurityUtils.secure_compare(row.lease_token, token)
      end

      # The write's own lease condition, so a lease lost since the read loses.
      def guard(relation, token, via)
        return relation if via!(via) == "admin_ui"

        relation.where(lease_token: token.to_s).where("lease_expires_at > ?", Time.current)
      end

      # Rows with no lease, or one that has run out.
      def unleased(relation)
        table = relation.klass.quoted_table_name
        relation.where("#{table}.lease_expires_at IS NULL OR #{table}.lease_expires_at <= ?", Time.current)
      end

      # The columns that clear a lease when a row is closed.
      def released = {lease_token: nil, lease_expires_at: nil}

      # nil when the note is usable. Text with a NUL or invalid UTF-8 would
      # raise at the write, so it is refused here, before anything permanent.
      def note_failure(note, required:)
        return nil if note.nil? && !required
        return nil if note.is_a?(String) && clean?(note) && note.length <= MAX_NOTE && (!required || note.strip.present?)

        failure(:invalid, "note must be #{required ? "1" : "0"} to #{MAX_NOTE} characters of valid text")
      end

      def clean?(text) = text.dup.force_encoding(Encoding::UTF_8).valid_encoding? && !text.include?("\u0000")
    end
  end
end
