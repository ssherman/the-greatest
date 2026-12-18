# frozen_string_literal: true

module Services
  module Books
    module BookSubmissions
      # What every review service shares: the result shape, the lease rules, the
      # input rules and the acting reviewer.
      #
      # The result shape and the lease rules (`success`, `failure`, `via!`,
      # `lease_failure`, `guard`) are Services::WorkQueue::Lease's, forwarded
      # here. The module keeps its name because the review services,
      # PromoteProvisionalBook and several tests call it. What stays here is this
      # queue's own: the admin-row refusal, the acting reviewer, the columns a
      # decision stamps and the note and source input rules.
      #
      # A lease lives on the submission row (lease_token, lease_expires_at,
      # claimed_by_id). An admin-origin row is refused before anything else
      # (ADMIN_ROW_REFUSAL): its agent re-requests it, so no lease or state is
      # looked at.
      module Lease
        Result = ::Services::WorkQueue::Lease::Result

        DURATION = 30.minutes
        ADMIN_ROW_REFUSAL = "This book was requested by an admin agent; only that agent re-requests it."
        MAX_SOURCES = 20
        MAX_URL = 2_000
        # Review statuses an admin or an agent may still decide: what `reviewable`
        # selects, minus the status half (for the claim) and the origin half (the
        # claim only hands out reader rows).
        OPEN_REVIEWS = %w[pending needs_human].freeze

        module_function

        def success(data = {}) = ::Services::WorkQueue::Lease.success(data)

        def failure(code, detail) = ::Services::WorkQueue::Lease.failure(code, detail)

        def via!(via) = ::Services::WorkQueue::Lease.via!(via)

        # Sets Current's reviewer for the call, so the merger's and the
        # promotion's own closing of other readers' rows is attributed, and puts
        # back what was there afterwards.
        def acting(user, via)
          previous = [Current.acting_user, Current.acting_via]
          Current.acting_user = user
          Current.acting_via = via
          yield
        ensure
          Current.acting_user, Current.acting_via = previous
        end

        def lease_failure(row, token, via) = ::Services::WorkQueue::Lease.lease_failure(row, token, via)

        def guard(scope, token, via) = ::Services::WorkQueue::Lease.guard(scope, token, via)

        # The columns a decision stamps on the row it closes.
        def closing(review_status, user:, via:, note:, sources:)
          {review_status: review_status, reviewed_by_id: user.id, reviewed_via: via, reviewed_at: Time.current,
           review_note: note, review_sources: sources, lease_token: nil, lease_expires_at: nil, updated_at: Time.current}
        end

        # nil when the note (and, if required, the sources) are usable. Everything
        # that will be written is checked here, before anything permanent: text
        # with a NUL or invalid UTF-8 would raise at the write, and in Merge
        # that is after the merge.
        def input_failure(note:, sources:, sources_required: false)
          note_failure = ::Services::WorkQueue::Lease.note_failure(note, required: true)
          return note_failure if note_failure
          sources = [] if sources.nil?
          unless sources.is_a?(Array) && sources.size <= MAX_SOURCES
            return failure(:invalid, "sources must be a list of at most #{MAX_SOURCES} urls")
          end
          return failure(:invalid, "sources must name at least one url") if sources_required && sources.empty?
          return nil if sources.all? { |source| url?(source) }

          failure(:invalid, "every one of sources must be an http or https url of at most #{MAX_URL} characters")
        end

        def url?(source)
          return false unless source.is_a?(String) && ::Services::WorkQueue::Lease.clean?(source) && source.length <= MAX_URL

          uri = URI.parse(source)
          uri.is_a?(URI::HTTP) && uri.host.present?
        rescue URI::InvalidURIError
          false
        end
      end
    end
  end
end
