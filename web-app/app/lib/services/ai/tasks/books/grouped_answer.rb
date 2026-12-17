module Services
  module Ai
    module Tasks
      module Books
        # What the tasks that group numbered records share: checking the confidence of every group, then
        # keeping members that are in range, each in the first group that names it, in groups of two or more.
        # The including task gives the size of its list and any extra keys per group or for the whole answer.
        module GroupedAnswer
          VALID_CONFIDENCE = %w[high medium low].freeze

          private

          # A parsed group may be a struct (the schema) or a Hash.
          def value(group, key)
            group.respond_to?(key) ? group.public_send(key) : (group[key] || group[key.to_s])
          end

          def failure(message)
            Services::Ai::Result.new(success: false, error: message, ai_chat: chat)
          end

          # `extra` is merged into the answer's data; the block, if given, returns the extra keys of each group.
          def grouped_result(groups, size, extra: {}, &group_extras)
            invalid = groups.map { |group| value(group, :confidence) }.reject { |confidence| VALID_CONFIDENCE.include?(confidence) }
            return failure("Unexpected confidence value: #{invalid.first.inspect}") if invalid.any?

            Services::Ai::Result.new(success: true, data: {groups: clean(groups, size, &group_extras)}.merge(extra), ai_chat: chat)
          end

          def clean(groups, size)
            taken = Set.new
            groups.filter_map do |group|
              members = Array(value(group, :members)).select { |m| m.is_a?(Integer) && m.between?(1, size) }
                .uniq.sort.reject { |m| taken.include?(m) }
              next if members.size < 2

              taken.merge(members)
              {members: members, confidence: value(group, :confidence)}.merge(block_given? ? yield(group) : {})
            end
          end
        end
      end
    end
  end
end
