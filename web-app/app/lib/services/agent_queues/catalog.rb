# frozen_string_literal: true

module Services
  module AgentQueues
    # The books agent queues in the order a runner should work them, each with how many rows
    # wait, the lease an agent holds a claim for, the claim size, and the single-batch prompt
    # (the queue's Copy prompt, trimmed to one session). The order is the dependency order:
    # duplicates and fact checks shrink or feed the queues after them. Books is the only domain.
    class Catalog
      Entry = Struct.new(:key, :label, :lease_minutes, :batch_limit, :waiting, :prompt, keyword_init: true)

      KEYS = %w[book_submissions corrections unapproved_lists match_decisions duplicates
        book_facts fact_check author_facts origin categories cover].freeze

      def self.call(domain:, claims: {}, default_claims: 1)
        new(domain: domain.to_s, claims: claims, default_claims: default_claims).call
      end

      def initialize(domain:, claims:, default_claims:)
        @domain = domain
        @claims = claims.to_h.transform_keys(&:to_s)
        @default_claims = default_claims
      end

      def call
        entries.map do |entry|
          single_batch = {claims: @claims.fetch(entry.key, @default_claims), batch_limit: entry.batch_limit, key: entry.key}
          {key: entry.key, label: entry.label, waiting: entry.waiting.call(@domain), lease_minutes: entry.lease_minutes,
           batch_limit: entry.batch_limit, prompt: entry.prompt.call(@domain, single_batch)}
        end
      end

      private

      def entries
        by_key = fixed_entries.index_by(&:key).merge(enrichment_entries.index_by(&:key))
        KEYS.map { by_key.fetch(it) }
      end

      def fixed_entries
        [
          Entry.new(key: "book_submissions", label: "Book submissions", lease_minutes: 30, batch_limit: 10,
            waiting: ->(_domain) { ::Services::WorkQueue::Lease.unleased(::Books::BookSubmission.reviewable).count },
            prompt: queue_prompt(:book_submissions)),
          Entry.new(key: "corrections", label: "Corrections", lease_minutes: 30, batch_limit: 10,
            waiting: ->(domain) {
              types = ::Services::Corrections::TypeRegistry.types_for_domain(domain)
              ::Services::WorkQueue::Lease.unleased(::Correction.pending.where(correctable_type: types)).count
            },
            prompt: queue_prompt(:corrections)),
          Entry.new(key: "unapproved_lists", label: "Unapproved lists", lease_minutes: 180, batch_limit: 1,
            waiting: ->(_domain) { ::Services::Lists::Intake::Queue.waiting_count },
            prompt: ->(_domain, single_batch) { ::Services::AgentPrompts.for_unapproved_lists(single_batch: single_batch) }),
          Entry.new(key: "match_decisions", label: "Match decisions", lease_minutes: 60, batch_limit: 10,
            waiting: ->(domain) { ::Services::MatchDecisions::Queue.waiting(domain).count },
            prompt: queue_prompt(:match_decisions)),
          Entry.new(key: "duplicates", label: "Duplicates", lease_minutes: 60, batch_limit: 25,
            waiting: ->(domain) { ::Services::DuplicateCandidates::Queue.waiting(domain).count },
            prompt: queue_prompt(:duplicates))
        ]
      end

      def enrichment_entries
        ::Services::EnrichmentQueue::Registry.for_domain(@domain).map do |type|
          Entry.new(key: type.slug, label: type.label, lease_minutes: 30, batch_limit: 5,
            waiting: ->(_domain) { ::Services::WorkQueue::Lease.unleased(::EnrichmentRequest.for_kind(type.kind).claimable).count },
            prompt: ->(_domain, single_batch) { ::Services::AgentPrompts.for_enrichment(type, single_batch: single_batch) })
        end
      end

      def queue_prompt(queue)
        ->(domain, single_batch) { ::Services::AgentPrompts.call(domain: domain, queue: queue, single_batch: single_batch) }
      end
    end
  end
end
