# frozen_string_literal: true

module Services
  module WorkQueue
    # Hands an agent a batch of rows under one lease token, for any queue that
    # describes itself with a Definition. Several agents claim at once, so each
    # pass picks its rows FOR UPDATE SKIP LOCKED and marks them claimed in the
    # same transaction: a concurrent claim skips them instead of waiting for
    # them or taking the same ones.
    #
    # A row already handed out `max_claims` times (its leases expired
    # unanswered each time) goes to the queue's `give_up`, and a row the queue's
    # `keep` rejects was closed by the queue. Both leave a hole in the batch, so
    # up to MAX_PASSES passes top it up.
    class Claim
      Result = Lease::Result

      MAX_LIMIT = 25
      DEFAULT_LIMIT = 10
      MAX_PASSES = 3

      def self.call(queue:, user:, limit: DEFAULT_LIMIT, scope: nil)
        new(queue: queue, user: user, limit: limit, scope: scope).call
      end

      def initialize(queue:, user:, limit:, scope:)
        @queue = queue
        @user = user
        @limit = limit
        @scope = scope
      end

      def call
        unless @limit.is_a?(Integer) && (1..MAX_LIMIT).cover?(@limit)
          return Lease.failure(:invalid, "limit must be between 1 and #{MAX_LIMIT}")
        end

        @token = SecureRandom.uuid
        @expires_at = Time.current + @queue.lease_duration
        items = []
        needed = @limit
        MAX_PASSES.times do
          picked, closed = pass(needed)
          items.concat(picked)
          needed = closed
          break if needed.zero?
        end

        Lease.success(
          items: items,
          lease_token: items.empty? ? nil : @token,
          lease_expires_at: items.empty? ? nil : @expires_at,
          remaining: unleased(narrowed(@queue.claimable.call)).count
        )
      end

      private

      def narrowed(relation)
        relation = @scope.call(relation) if @scope
        relation
      end

      def unleased(relation)
        Lease.unleased(relation)
      end

      def table = @queue.model.quoted_table_name

      # One transaction: pick, mark. Returns [rows handed out, count closed].
      def pass(needed)
        @queue.model.transaction do
          ids = unleased(narrowed(@queue.claimable.call)).order(*@queue.order).limit(needed)
            .lock("FOR UPDATE OF #{table} SKIP LOCKED").pluck(:id)
          next [[], 0] if ids.empty?

          rows = @queue.model.where(id: ids).index_by(&:id).values_at(*ids)
          given_up, claimable = rows.partition { |row| row[@queue.counter] >= @queue.max_claims }
          @queue.give_up.call(given_up.map(&:id)) if given_up.any?
          mark_claimed(claimable)

          # One read for all of them, in claim order, now that they are marked.
          handed_out = @queue.model.where(id: claimable.map(&:id)).index_by(&:id).values_at(*claimable.map(&:id))
          kept = @queue.keep ? handed_out.select { |row| @queue.keep.call(row) } : handed_out
          [kept, given_up.size + (handed_out.size - kept.size)]
        end
      end

      def mark_claimed(rows)
        return if rows.empty?

        counter = @queue.model.connection.quote_column_name(@queue.counter)
        columns = {lease_token: @token, lease_expires_at: @expires_at, claimed_by_id: @user&.id, updated_at: Time.current}
        columns[@queue.counter] = Arel.sql("#{counter} + 1")
        @queue.model.where(id: rows.map(&:id)).update_all(columns.merge(@queue.claim_columns))
      end
    end
  end
end
