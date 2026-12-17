# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Raises the AI's groups as pairs on the duplicate queue. Each group is walked in preference
      # order and every member after the first is paired with the first earlier member it has not been
      # ruled "not a duplicate" with, or with nobody. Raises through Flag only, which never reopens a
      # merged or dismissed pair. Returns how many pairs were new to the queue.
      class RaisePairs
        # `groups` are {ids:, confidence:, reason:}; `hints` (book groups only) adds the evidence kinds
        # that hold both records.
        # `decided_by` is "ai" unless a rule raised them.
        def self.call(item_type:, groups:, hints: nil, decided_by: "ai")
          new(item_type, hints, decided_by).call(groups)
        end

        def initialize(item_type, hints, decided_by)
          @item_type = item_type
          @hints = hints
          @decided_by = decided_by
        end

        def call(groups)
          groups.sum { |group| raise_group(group) }
        end

        private

        def raise_group(group)
          alive = @item_type.constantize.where(id: group[:ids]).pluck(:id)
          ordered = (@item_type == "Books::Book") ? Preference.books(alive) : Preference.authors(alive)
          ordered.each_with_index.sum do |id, index|
            anchor = ordered.first(index).find { |earlier| !dismissed?(earlier, id) }
            anchor ? raise_pair(anchor, id, group) : 0
          end
        end

        def raise_pair(a, b, group)
          low, high = [a, b].minmax
          existed = ::DuplicateCandidate.exists?(item_type: @item_type, item_a_id: low, item_b_id: high)
          result = Services::DuplicateCandidates::Flag.call(item_type: @item_type, ids: [a, b], source: :author_check, evidence: {
            reason: group[:reason], confidence: group[:confidence], decided_by: @decided_by, hints: @hints ? @hints.between(low, high) : []
          })
          (result.success? && !existed) ? 1 : 0
        end

        def dismissed?(a, b)
          low, high = [a, b].minmax
          ::DuplicateCandidate.not_duplicate.exists?(item_type: @item_type, item_a_id: low, item_b_id: high)
        end
      end
    end
  end
end
