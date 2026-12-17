# frozen_string_literal: true

module Services
  module WorkQueue
    # Everything a queue says about itself to the claim-and-lease core; the core
    # names no model, domain or status. A queue's rows need `lease_token`,
    # `lease_expires_at`, `claimed_by_id` and the `counter` column.
    #
    # claimable: a lambda returning the relation of rows the queue may hand out
    #   (the core adds the "no live lease" condition).
    # order: an array passed to `.order`.
    # give_up: `->(ids) { }`, closes rows already handed out `max_claims` times.
    # claim_columns: extra columns written with the lease on every row a claim
    #   hands out, cast like any `update_all` hash (an enum takes its symbol).
    #   They are written before `keep` is asked.
    # keep: optional `->(row) { true | false }`; false means the queue closed the
    #   row itself, so it is not handed out.
    Definition = Struct.new(:model, :claimable, :order, :give_up, :keep, :counter, :max_claims, :lease_duration, :claim_columns, keyword_init: true) do
      def initialize(**attributes)
        super
        self.counter ||= :claims
        self.max_claims ||= 3
        self.lease_duration ||= 30.minutes
        self.claim_columns ||= {}
      end
    end
  end
end
