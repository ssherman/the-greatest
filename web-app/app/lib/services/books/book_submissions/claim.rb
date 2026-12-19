# frozen_string_literal: true

module Services
  module Books
    module BookSubmissions
      # Hands an agent a batch of submissions to review under one lease token. The
      # claim and lease rules are Services::WorkQueue::Claim's; this says which
      # rows may be handed out and what giving up on one means.
      #
      # The rows are those `reviewable` selects: a pending review, or a request
      # with no book (needs_details, failed). A row flagged needs_human is never
      # one of them.
      #
      # `claims` counts the times a row was handed out. It is its own column
      # because `attempts` belongs to the lookup's retry schedule while a request
      # is in progress, so a row that retried twice would look half-abandoned the
      # first time an agent saw it. A row handed out 3 times unanswered is
      # needs_human, noted "abandoned by agents".
      class Claim
        ABANDONED = "abandoned by agents"

        def self.call(user:, limit: ::Services::WorkQueue::Claim::DEFAULT_LIMIT)
          ::Services::WorkQueue::Claim.call(queue: definition, user: user, limit: limit)
        end

        def self.definition
          ::Services::WorkQueue::Definition.new(
            model: ::Books::BookSubmission,
            claimable: -> { ::Books::BookSubmission.reviewable },
            order: [:created_at, :id],
            lease_duration: Lease::DURATION,
            give_up: ->(ids) { abandon(ids) }
          )
        end

        def self.abandon(ids)
          now = Time.current
          ::Books::BookSubmission.where(id: ids).update_all(
            review_status: :needs_human, review_note: ABANDONED, reviewed_via: :system, reviewed_by_id: nil,
            reviewed_at: now, lease_token: nil, lease_expires_at: nil, updated_at: now
          )
        end

        private_class_method :definition, :abandon
      end
    end
  end
end
