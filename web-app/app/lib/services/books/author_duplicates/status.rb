# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # The sweep in a few lines for a person: authors checked and due, and what became of the pairs
      # this check raised. The dismissed share is how often the check was wrong about a resolved pair.
      module Status
        module_function

        def call
          lines = [
            "authors checked: #{::Books::AuthorDuplicateCheck.where.not(checked_at: nil).count}",
            "authors due: #{DueAuthors.count}"
          ]
          {"Books::Book" => "books", "Books::Author" => "authors"}.each do |item_type, label|
            lines << pair_line(label, ::DuplicateCandidate.where(item_type: item_type, source: :author_check).group(:status).count)
          end
          lines.join("\n")
        end

        def pair_line(label, counts)
          waiting, merged, dismissed = %w[pending merged not_duplicate].map { |status| counts.fetch(status, 0) }
          resolved = merged + dismissed
          share = resolved.zero? ? "none resolved yet" : "#{(100.0 * dismissed / resolved).round}% of resolved dismissed"
          "#{label}: #{waiting} waiting, #{merged} merged, #{dismissed} dismissed (#{share})"
        end
        private_class_method :pair_line
      end
    end
  end
end
