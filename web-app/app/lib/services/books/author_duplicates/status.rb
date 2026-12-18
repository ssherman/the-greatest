# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # The sweep in a few lines for a person: authors checked and due, and what became of the pairs
      # this check raised. The dismissed share is how often the AI was wrong about a resolved pair, so
      # pairs a rule raised (no AI judged them) are counted on their own line.
      module Status
        module_function

        def call
          lines = [
            "authors checked: #{::Books::AuthorDuplicateCheck.where.not(checked_at: nil).count}",
            "authors due: #{DueAuthors.count}"
          ]
          lines << failing_line
          author_check = ::DuplicateCandidate.where(source: :author_check)
          {"Books::Book" => "book pairs", "Books::Author" => "author pairs"}.each do |item_type, label|
            scope = author_check.where(item_type: item_type).where("evidence->>'decided_by' IS DISTINCT FROM 'rule'")
            lines << pair_line(label, scope.group(:status).count)
          end
          rule = author_check.where(item_type: "Books::Book").where("evidence->>'decided_by' = 'rule'").group(:status).count
          waiting, merged, dismissed = counts_of(rule)
          lines << "book pairs from Goodreads data: #{waiting} waiting, #{merged} merged, #{dismissed} dismissed"
          lines << "imports matched to a book we hold: #{ImportMatches.count(since: 7.days.ago)} in the last 7 days, #{ImportMatches.count} in all"
          lines.join("\n")
        end

        def failing_line
          line = "checks failing in the last hour: #{FailureBrake.recent_failures}"
          FailureBrake.on? ? "#{line} (paused: #{FailureBrake::LIMIT} or more)" : line
        end
        private_class_method :failing_line

        def counts_of(counts) = %w[pending merged not_duplicate].map { |status| counts.fetch(status, 0) }
        private_class_method :counts_of

        def pair_line(label, counts)
          waiting, merged, dismissed = counts_of(counts)
          resolved = merged + dismissed
          share = resolved.zero? ? "none resolved yet" : "#{(100.0 * dismissed / resolved).round}% of resolved dismissed"
          "#{label}: #{waiting} waiting, #{merged} merged, #{dismissed} dismissed (#{share})"
        end
        private_class_method :pair_line
      end
    end
  end
end
